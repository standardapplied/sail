use std::fs;
use std::io::{Cursor, Write};
use std::path::PathBuf;
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};

use serde_json::{Value, json};
use zip::ZipWriter;
use zip::write::SimpleFileOptions;

use sail_office::docx::{DocxSpec, build_docx, build_docx_from_markdown, read_docx};
use sail_office::inspect::inspect_file;
use sail_office::pdf::{PdfSpec, build_pdf, build_pdf_from_markdown, read_pdf};
use sail_office::pptx::{DeckSpec, build_pptx, read_pptx};
use sail_office::safe_io::{SafeZip, col_to_letters, parse_a1_cell, parse_a1_range};
use sail_office::xlsx_build::{WorkbookSpec, build_xlsx};
use sail_office::xlsx_eval::eval_xlsx;
use sail_office::xlsx_read::{format_sheet_as_csv, format_sheet_as_markdown, read_spreadsheet};

static DIR_SEQ: AtomicU64 = AtomicU64::new(0);

fn scratch_dir(label: &str) -> PathBuf {
    let n = DIR_SEQ.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!(
        "sail-office-test-{label}-{}-{n}",
        std::process::id()
    ));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).expect("create temp dir");
    dir
}

#[test]
fn xlsx_build_eval_preserves_charts_and_autofilter_while_updating_cached_values() {
    let dir = scratch_dir("xlsx-roundtrip");
    let out = dir.join("financials.xlsx");
    let recalc = dir.join("financials-recalc.xlsx");

    let spec: WorkbookSpec = serde_json::from_value(json!({
        "title": "Q4 Operating Model",
        "author": "Finance",
        "sheets": [
            {
                "name": "Revenue",
                "headers": ["Region", "Q3", "Q4", "Growth"],
                "column_formats": [null, "currency", "currency", "percent"],
                "autofilter": true,
                "rows": [
                    ["North America", 120000, 150000, "=(C2-B2)/B2"],
                    ["Europe", 80000, 100000, "=(C3-B3)/B3"],
                    [
                        {"value": "Total", "bold": true},
                        {"formula": "=SUM(B2:B3)", "bold": true, "format": "currency"},
                        {"formula": "=SUM(C2:C3)", "bold": true, "format": "currency"},
                        {"formula": "=(C4-B4)/B4", "bold": true, "format": "percent"}
                    ]
                ],
                "charts": [
                    {
                        "type": "column",
                        "title": "Revenue by Region",
                        "categories": "A2:A3",
                        "values": [
                            {"name": "Q3", "range": "B2:B3"},
                            {"name": "Q4", "range": "C2:C3"}
                        ],
                        "anchor": "F2"
                    }
                ]
            }
        ]
    }))
    .expect("parse workbook spec");

    let built = build_xlsx(&spec, &out).expect("build xlsx");
    assert_eq!(built.sheets, vec!["Revenue"]);
    assert_eq!(built.formula_count, 5);
    assert!(built.bytes > 1000);

    let eval = eval_xlsx(&out, Some(&recalc)).expect("eval xlsx");
    assert_eq!(eval.error_count, 0, "unexpected errors: {:?}", eval.errors);
    assert_eq!(eval.formula_count, 5);

    // Verify charts AND autoFilter survive recalculated export intact!
    let recalc_bytes = fs::read(&recalc).expect("read recalc");
    let mut zip = SafeZip::open(&recalc_bytes).expect("open recalc zip");
    assert!(
        zip.contains("xl/charts/chart1.xml"),
        "chart1.xml must survive xlsx eval --out"
    );
    let sheet_xml = zip
        .read_string("xl/worksheets/sheet1.xml")
        .expect("sheet1")
        .expect("sheet1 present");
    assert!(
        sheet_xml.contains("<autoFilter"),
        "autoFilter must survive xlsx eval --out"
    );

    // Calamine reads the IronCalc-patched cached values cleanly
    let read = read_spreadsheet(&recalc, Some("Revenue"), Some("A1:D4"), 100).expect("read");
    assert_eq!(read.data.len(), 1);
    assert_eq!(read.data[0].rows.len(), 4);
    assert_eq!(read.data[0].rows[3][1], json!(200000));
    assert_eq!(read.data[0].rows[3][2], json!(250000));

    // Huge A1 range clips safely to actual sheet bounds without OOM!
    let clipped = read_spreadsheet(&recalc, Some("Revenue"), Some("A1:XFD1048576"), 100)
        .expect("clipped read");
    assert_eq!(clipped.data[0].rows.len(), 4);
    assert_eq!(clipped.data[0].rows[0].len(), 4);

    let md = format_sheet_as_markdown(&read.data[0]);
    assert!(md.contains("North America"));
    assert!(md.contains("250000"));
    let csv = format_sheet_as_csv(&read.data[0]).expect("csv");
    assert!(csv.contains("North America,120000,150000"));

    let inspected = inspect_file(&recalc, 4000).expect("inspect xlsx");
    assert_eq!(inspected.format, "xlsx");
    assert!(inspected.preview_md.contains("North America"));
}

#[test]
fn xlsx_eval_catches_formula_errors_ignores_plain_text_na_and_exits_two() {
    let dir = scratch_dir("xlsx-errors");
    let out = dir.join("broken.xlsx");

    let spec: WorkbookSpec = serde_json::from_value(json!({
        "sheets": [{
            "name": "Audit",
            "headers": ["Metric", "Value"],
            "rows": [
                ["DivZero", "=1/0"],
                ["BadFunc", "=NONEXISTENT_FN(1,2)"],
                ["Good", "=2+2"],
                ["LiteralNote", "#N/A"]
            ]
        }]
    }))
    .expect("spec");
    build_xlsx(&spec, &out).expect("build");

    let eval = eval_xlsx(&out, None).expect("eval");
    assert_eq!(
        eval.error_count, 2,
        "expected exactly 2 formula errors (plain text '#N/A' is not an error): {:?}",
        eval.errors
    );
    let err_cells: Vec<&str> = eval.errors.iter().map(|e| e.cell.as_str()).collect();
    assert!(err_cells.contains(&"B2"));
    assert!(err_cells.contains(&"B3"));

    // Verify CLI binary exits 2 on formula errors and 0 with --allow-errors
    let bin = env!("CARGO_BIN_EXE_sail-office");
    let status = Command::new(bin)
        .args(["xlsx", "eval", out.to_str().unwrap()])
        .output()
        .expect("run sail-office");
    assert_eq!(status.status.code(), Some(2));
    let payload: Value = serde_json::from_slice(&status.stdout).expect("valid json");
    assert_eq!(payload["ok"], json!(false));
    assert_eq!(payload["data"]["error_count"], json!(2));

    let allowed = Command::new(bin)
        .args(["xlsx", "eval", out.to_str().unwrap(), "--allow-errors"])
        .output()
        .expect("run sail-office --allow-errors");
    assert_eq!(allowed.status.code(), Some(0));
}

#[test]
fn csv_read_leading_zeros_and_a1_bounds() {
    assert_eq!(col_to_letters(0), "A");
    assert_eq!(col_to_letters(25), "Z");
    assert_eq!(col_to_letters(26), "AA");
    assert_eq!(parse_a1_cell("$B$12").unwrap(), (11, 1));
    assert_eq!(parse_a1_cell("XFD1048576").unwrap(), (1_048_575, 16_383));
    assert_eq!(parse_a1_range("C3:A1").unwrap(), (0, 0, 2, 2));
    assert!(parse_a1_cell("A0").is_err());
    assert!(parse_a1_cell("ZZZZZZ1").is_err());
    assert!(parse_a1_cell("XFE1").is_err());
    assert!(parse_a1_cell("A1048577").is_err());

    let dir = scratch_dir("csv");
    let path = dir.join("metrics.csv");
    fs::write(
        &path,
        "Name,Count,Active,Zip\nAlpha,42,true,02138\nBeta,3.5,false,007\n",
    )
    .unwrap();

    // Oversized range on small CSV clips cleanly without OOM
    let res = read_spreadsheet(&path, None, Some("A1:XFD1048576"), 10).expect("read csv");
    assert_eq!(res.format, "csv");
    assert_eq!(res.data[0].rows[1][1], json!(42));
    assert_eq!(res.data[0].rows[1][2], json!(true));
    assert_eq!(res.data[0].rows[1][3], json!("02138"));
    assert_eq!(res.data[0].rows[2][1], json!(3.5));
    assert_eq!(res.data[0].rows[2][3], json!("007"));
}

#[test]
fn docx_build_ooxml_structure_and_markdown_roundtrip() {
    let dir = scratch_dir("docx");
    let json_out = dir.join("memo.docx");
    let md_out = dir.join("from-md.docx");

    let spec: DocxSpec = serde_json::from_value(json!({
        "title": "Board Update & Strategy <Q4>",
        "subtitle": "Confidential Executive Brief",
        "author": "Uday",
        "blocks": [
            {"type": "heading", "level": 1, "text": "Executive Summary"},
            {"type": "paragraph", "text": "Revenue grew **38% YoY** with *disciplined* spend and `zero` churn."},
            {"type": "bullets", "items": ["Shipped Artifacts Library", "Shipped Fast Portals"]},
            {"type": "numbered", "items": ["First list A", "First list B"]},
            {"type": "numbered", "items": ["Second list restarts at 1"]},
            {"type": "table", "headers": ["KPI", "Actual", "Plan"], "rows": [["ARR", "$4.2M", "$3.8M"], ["NRR", "128%", "120%"]]},
            {"type": "callout", "text": "Line one\nLine two"}
        ]
    }))
    .expect("docx spec");

    let built = build_docx(&spec, &json_out).expect("build docx");
    assert!(built.bytes > 500);

    // Verify valid OOXML elements (<w:tblGrid>, <w:spacing> before <w:ind>, separate numIds)
    let raw = fs::read(&json_out).unwrap();
    let mut zip = SafeZip::open(&raw).unwrap();
    let doc_xml = zip.read_string("word/document.xml").unwrap().unwrap();
    assert!(
        doc_xml.contains("<w:tblGrid><w:gridCol"),
        "must emit tblGrid"
    );
    assert!(doc_xml.contains("<w:spacing w:before=\"120\" w:after=\"140\"/><w:ind"));
    assert!(doc_xml.contains("<w:numId w:val=\"2\"/>"));
    assert!(doc_xml.contains("<w:numId w:val=\"3\"/>"));

    let read = read_docx(&json_out).expect("read docx");
    assert_eq!(read.title.as_deref(), Some("Board Update & Strategy <Q4>"));
    assert_eq!(read.author.as_deref(), Some("Uday"));
    assert_eq!(read.table_count, 1);
    assert!(read.markdown.contains("Executive Summary"));
    assert!(read.markdown.contains("Revenue grew 38% YoY"));
    assert!(read.markdown.contains("$4.2M"));

    let md = "# Launch Plan\n\nWe will ship **today**.\n\n- Step one\n- Step two\n\n| Owner | Status |\n| --- | --- |\n| Eng | Ready |\n";
    build_docx_from_markdown(md, Some("Launch".to_string()), None, &md_out).expect("md docx");
    let md_read = read_docx(&md_out).expect("read md docx");
    assert_eq!(md_read.table_count, 1);
    assert!(md_read.markdown.contains("Launch Plan"));
    assert!(md_read.markdown.contains("Step two"));

    let inspected = inspect_file(&json_out, 4000).expect("inspect docx");
    assert_eq!(inspected.format, "docx");
}

#[test]
fn pptx_build_ooxml_theme_and_reordered_slide_reading() {
    let dir = scratch_dir("pptx");
    let out = dir.join("deck.pptx");

    let spec: DeckSpec = serde_json::from_value(json!({
        "title": "Sail Company OS",
        "author": "Standard Applied",
        "theme": {"primary": "#1E3A5F", "accent": "#2563EB"},
        "slides": [
            {
                "layout": "title",
                "title": "Sail Company OS",
                "subtitle": "AI-Native Operations Platform",
                "notes": "Welcome everyone and frame the mission."
            },
            {
                "layout": "bullets",
                "title": "Why Now",
                "bullets": ["Zero-secret connectors", "Native Office artifacts", "Fast sandboxed portals"]
            },
            {
                "layout": "metrics",
                "title": "Traction",
                "metrics": [
                    {"label": "Cold Start", "value": "<10ms", "detail": "Static Rust CLI"},
                    {"label": "Formula Audit", "value": "100%", "detail": "IronCalc engine"}
                ]
            },
            {
                "layout": "two_column",
                "title": "Before vs After",
                "left": ["1.2 GB LibreOffice", "Brittle Python venvs"],
                "right": ["Single static binary", "Deterministic JSON"]
            },
            {
                "layout": "table",
                "title": "Delivery Plan",
                "headers": ["Slice", "Scope", "Status"],
                "rows": [
                    ["Slice 1", "Skills & Plugins", "Shipped"],
                    ["Slice 4", "sail-office CLI", "Shipping"]
                ],
                "notes": "Highlight the clean vertical slice cadence."
            }
        ]
    }))
    .expect("deck spec");

    let built = build_pptx(&spec, &out).expect("build pptx");
    assert_eq!(built.slide_count, 5);

    // Verify valid a:fmtScheme (>= 3 entries each)
    let raw = fs::read(&out).unwrap();
    let mut zip = SafeZip::open(&raw).unwrap();
    let theme_xml = zip.read_string("ppt/theme/theme1.xml").unwrap().unwrap();
    assert_eq!(theme_xml.matches("<a:effectStyle>").count(), 3);
    assert_eq!(theme_xml.matches("<a:ln w=").count(), 3);

    let read = read_pptx(&out).expect("read pptx");
    assert_eq!(read.slide_count, 5);
    assert_eq!(read.slides[0].title.as_deref(), Some("Sail Company OS"));
    assert_eq!(
        read.slides[0].notes.as_deref(),
        Some("Welcome everyone and frame the mission.")
    );
    assert_eq!(read.slides[4].tables.len(), 1);
    assert_eq!(read.slides[4].tables[0][2][1], "sail-office CLI");

    // Verify presentation.xml r:id order is honored even when slide2 appears before slide1!
    let reordered = dir.join("reordered.pptx");
    let mut rzip = ZipWriter::new(Cursor::new(Vec::new()));
    let opts = SimpleFileOptions::default();
    rzip.start_file("ppt/_rels/presentation.xml.rels", opts)
        .unwrap();
    rzip.write_all(br#"<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide2.xml"/></Relationships>"#).unwrap();
    rzip.start_file("ppt/presentation.xml", opts).unwrap();
    rzip.write_all(br#"<?xml version="1.0"?><p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><p:sldIdLst><p:sldId id="256" r:id="rId3"/><p:sldId id="257" r:id="rId2"/></p:sldIdLst></p:presentation>"#).unwrap();
    rzip.start_file("ppt/slides/slide1.xml", opts).unwrap();
    rzip.write_all(br#"<?xml version="1.0"?><p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:spTree><p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>Second In Deck</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>"#).unwrap();
    rzip.start_file("ppt/slides/slide2.xml", opts).unwrap();
    rzip.write_all(br#"<?xml version="1.0"?><p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:spTree><p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>First In Deck</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>"#).unwrap();
    fs::write(&reordered, rzip.finish().unwrap().into_inner()).unwrap();

    let ordered_read = read_pptx(&reordered).expect("read reordered");
    assert_eq!(
        ordered_read.slides[0].title.as_deref(),
        Some("First In Deck")
    );
    assert_eq!(
        ordered_read.slides[1].title.as_deref(),
        Some("Second In Deck")
    );

    let inspected = inspect_file(&out, 4000).expect("inspect pptx");
    assert_eq!(inspected.format, "pptx");
    assert!(inspected.preview_md.contains("Sail Company OS"));
}

#[test]
fn pdf_build_winansi_utf16be_metadata_and_tall_box_pagination() {
    let dir = scratch_dir("pdf");
    let out = dir.join("brief.pdf");
    let tall_out = dir.join("tall-callout.pdf");

    let spec: PdfSpec = serde_json::from_value(json!({
        "title": "Q4 Résumé — Café €100",
        "subtitle": "Prepared by Sail™",
        "author": "Üday",
        "blocks": [
            {"type": "heading", "level": 1, "text": "Summary"},
            {"type": "paragraph", "text": "All systems met SLO targets with zero critical incidents."},
            {"type": "table", "headers": ["Service", "Uptime"], "rows": [["API", "99.99%"], ["Portals", "99.95%"]]},
            {"type": "callout", "text": "Next milestone: global multi-host runner rollout."}
        ]
    }))
    .expect("pdf spec");

    let built = build_pdf(&spec, &out).expect("build pdf");
    assert_eq!(built.page_count, 1);

    let pdf_raw = fs::read(&out).unwrap();
    let pdf_str = String::from_utf8_lossy(&pdf_raw);
    assert!(
        pdf_str.contains("/WinAnsiEncoding"),
        "PDF fonts must specify WinAnsiEncoding"
    );

    let read = read_pdf(&out, None).expect("read pdf");
    assert_eq!(read.page_count, 1);
    assert_eq!(read.title.as_deref(), Some("Q4 Résumé — Café €100"));
    assert_eq!(read.author.as_deref(), Some("Üday"));
    assert!(read.markdown.contains("99.99%"));

    // Tall Callout + CodeBlock (>80 lines) must paginate cleanly instead of clipping off-page
    let mut big_code = String::new();
    for i in 1..=90 {
        big_code.push_str(&format!("let line_{i:03} = \"payload-{i:03}\";\n"));
    }
    let tall_md = format!("# Paginated Blocks\n\n```rust\n{big_code}```\n");
    let multi = build_pdf_from_markdown(
        &tall_md,
        Some("Tall Code Test".to_string()),
        None,
        &tall_out,
    )
    .expect("build tall pdf");
    assert!(
        multi.page_count >= 2,
        "expected >=2 pages, got {}",
        multi.page_count
    );

    let tall_read = read_pdf(&tall_out, None).expect("read tall pdf");
    assert!(
        tall_read.markdown.contains("line_090"),
        "final line of tall code block must survive pagination"
    );
    assert!(read_pdf(&tall_out, Some("999")).is_err());

    let inspected = inspect_file(&out, 4000).expect("inspect pdf");
    assert_eq!(inspected.format, "pdf");
}

#[test]
fn zip_bomb_is_rejected_safely() {
    // 2 MiB of zeros compresses to ~2 KiB -> ratio ~1000x > 100x limit
    let payload = vec![0u8; 2 * 1024 * 1024];
    let mut zip = ZipWriter::new(Cursor::new(Vec::new()));
    let opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    zip.start_file("word/document.xml", opts).unwrap();
    zip.write_all(&payload).unwrap();
    let bomb = zip.finish().unwrap().into_inner();

    let err = SafeZip::validate_zip_bounds(&bomb).expect_err("must reject zip bomb");
    assert!(err.contains("compression ratio"), "unexpected error: {err}");
}

#[test]
fn cli_end_to_end_version_and_xlsx_build_eval_stdin() {
    let bin = env!("CARGO_BIN_EXE_sail-office");
    let ver = Command::new(bin).arg("version").output().expect("version");
    assert!(ver.status.success());
    let ver_json: Value = serde_json::from_slice(&ver.stdout).expect("version json");
    assert_eq!(ver_json["ok"], json!(true));
    assert_eq!(ver_json["data"]["name"], json!("sail-office"));

    let dir = scratch_dir("cli-stdin");
    let out = dir.join("stdin.xlsx");
    let spec_str = r#"{"sheets":[{"name":"S1","headers":["A","B"],"rows":[[10,"=A2*3"]],"charts":[{"type":"column","categories":"A2:A2","values":[{"range":"B2:B2"}]}]}]}"#;
    let mut child = Command::new(bin)
        .args([
            "xlsx",
            "build",
            "--spec",
            "-",
            "--out",
            out.to_str().unwrap(),
            "--eval",
        ])
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .expect("spawn sail-office");
    child
        .stdin
        .as_mut()
        .unwrap()
        .write_all(spec_str.as_bytes())
        .unwrap();
    let res = child.wait_with_output().expect("wait");
    assert!(
        res.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&res.stderr)
    );
    let parsed: Value = serde_json::from_slice(&res.stdout).expect("json");
    assert_eq!(parsed["ok"], json!(true));
    assert_eq!(parsed["data"]["eval"]["formulas"][0]["value"], json!(30.0));

    // Chart must still be present in out.xlsx after --eval!
    let bytes = fs::read(&out).unwrap();
    let mut z = SafeZip::open(&bytes).unwrap();
    assert!(z.contains("xl/charts/chart1.xml"));
}
