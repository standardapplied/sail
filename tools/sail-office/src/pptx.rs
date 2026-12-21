use std::collections::HashMap;
use std::io::Cursor;
use std::path::Path;

use quick_xml::Reader;
use quick_xml::events::Event;
use serde::{Deserialize, Serialize};
use zip::ZipWriter;
use zip::write::SimpleFileOptions;

use crate::docx::{attr_val, attr_val_prefixed, local_name, resolve_xml_entity, write_zip_entry};
use crate::safe_io::{SafeZip, atomic_write, escape_md_cell, escape_xml, read_bounded_file};

/// 16:9 widescreen slide dimensions in EMUs (13.333" x 7.5").
const SLIDE_CX: i64 = 12_192_000;
const SLIDE_CY: i64 = 6_858_000;

#[derive(Debug, Serialize)]
pub struct SlideSummary {
    pub index: usize,
    pub title: Option<String>,
    pub texts: Vec<String>,
    pub tables: Vec<Vec<Vec<String>>>,
    pub notes: Option<String>,
}

#[derive(Debug, Serialize)]
pub struct PptxReadResult {
    pub slide_count: usize,
    pub slides: Vec<SlideSummary>,
    pub markdown: String,
}

#[derive(Debug, Deserialize)]
pub struct DeckSpec {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub author: Option<String>,
    #[serde(default)]
    pub theme: Option<DeckTheme>,
    pub slides: Vec<SlideSpec>,
}

#[derive(Debug, Deserialize, Clone)]
pub struct DeckTheme {
    #[serde(default = "default_primary")]
    pub primary: String,
    #[serde(default = "default_accent")]
    pub accent: String,
    #[serde(default = "default_bg")]
    pub background: String,
    #[serde(default = "default_text")]
    pub text: String,
}

fn default_primary() -> String {
    "1E3A5F".to_string()
}
fn default_accent() -> String {
    "2563EB".to_string()
}
fn default_bg() -> String {
    "FFFFFF".to_string()
}
fn default_text() -> String {
    "1E293B".to_string()
}

impl Default for DeckTheme {
    fn default() -> Self {
        Self {
            primary: default_primary(),
            accent: default_accent(),
            background: default_bg(),
            text: default_text(),
        }
    }
}

#[derive(Debug, Deserialize)]
pub struct SlideSpec {
    #[serde(default = "default_layout")]
    pub layout: String,
    pub title: String,
    #[serde(default)]
    pub subtitle: Option<String>,
    #[serde(default)]
    pub bullets: Vec<String>,
    #[serde(default)]
    pub left: Vec<String>,
    #[serde(default)]
    pub right: Vec<String>,
    #[serde(default)]
    pub headers: Vec<String>,
    #[serde(default)]
    pub rows: Vec<Vec<String>>,
    #[serde(default)]
    pub metrics: Vec<MetricItem>,
    #[serde(default)]
    pub notes: Option<String>,
}

fn default_layout() -> String {
    "bullets".to_string()
}

#[derive(Debug, Deserialize)]
pub struct MetricItem {
    pub label: String,
    pub value: String,
    #[serde(default)]
    pub detail: Option<String>,
}

#[derive(Debug, Serialize)]
pub struct PptxBuildResult {
    pub out: String,
    pub bytes: usize,
    pub slide_count: usize,
}

pub fn read_pptx(path: &Path) -> Result<PptxReadResult, String> {
    let bytes = read_bounded_file(path)?;
    read_pptx_bytes(&bytes)
}

pub fn read_pptx_bytes(bytes: &[u8]) -> Result<PptxReadResult, String> {
    let mut zip = SafeZip::open(bytes)?;
    let slide_paths = resolve_slide_order(&mut zip)?;
    let mut slides = Vec::with_capacity(slide_paths.len());
    let mut md_sections = Vec::with_capacity(slide_paths.len());

    for (idx, slide_path) in slide_paths.iter().enumerate() {
        let Some(xml) = zip.read_string(slide_path)? else {
            continue;
        };
        let (title, texts, tables) = parse_slide_xml(&xml)?;
        let notes = read_slide_notes(&mut zip, slide_path)?;

        let mut md = String::new();
        let heading = title
            .as_deref()
            .filter(|t| !t.is_empty())
            .unwrap_or("Untitled Slide");
        md.push_str(&format!("## Slide {}: {}\n", idx + 1, heading));
        for t in &texts {
            if title.as_deref() != Some(t.as_str()) {
                md.push_str(&format!("- {t}\n"));
            }
        }
        for table in &tables {
            if !table.is_empty() {
                md.push('\n');
                let width = table.iter().map(Vec::len).max().unwrap_or(0);
                if width > 0 {
                    let hdr: Vec<String> = (0..width)
                        .map(|c| escape_md_cell(table[0].get(c).map(String::as_str).unwrap_or("")))
                        .collect();
                    md.push_str(&format!("| {} |\n|", hdr.join(" | ")));
                    for _ in 0..width {
                        md.push_str(" --- |");
                    }
                    md.push('\n');
                    for row in table.iter().skip(1) {
                        let cells: Vec<String> = (0..width)
                            .map(|c| escape_md_cell(row.get(c).map(String::as_str).unwrap_or("")))
                            .collect();
                        md.push_str(&format!("| {} |\n", cells.join(" | ")));
                    }
                }
            }
        }
        if let Some(n) = &notes {
            md.push_str(&format!("\n> Notes: {n}\n"));
        }
        md_sections.push(md);

        slides.push(SlideSummary {
            index: idx + 1,
            title,
            texts,
            tables,
            notes,
        });
    }

    Ok(PptxReadResult {
        slide_count: slides.len(),
        slides,
        markdown: md_sections.join("\n"),
    })
}

pub fn build_pptx(spec: &DeckSpec, out_path: &Path) -> Result<PptxBuildResult, String> {
    if spec.slides.is_empty() {
        return Err("pptx spec must contain at least one slide".to_string());
    }
    let theme = sanitize_theme(spec.theme.clone().unwrap_or_default())?;

    let cursor = Cursor::new(Vec::new());
    let mut zip = ZipWriter::new(cursor);
    let opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);

    let slide_count = spec.slides.len();
    let has_notes: Vec<bool> = spec
        .slides
        .iter()
        .map(|s| s.notes.as_deref().is_some_and(|n| !n.trim().is_empty()))
        .collect();

    write_zip_entry(
        &mut zip,
        "[Content_Types].xml",
        &pptx_content_types(slide_count, &has_notes),
        opts,
    )?;
    write_zip_entry(&mut zip, "_rels/.rels", PPTX_ROOT_RELS, opts)?;
    write_zip_entry(
        &mut zip,
        "docProps/core.xml",
        &pptx_core_xml(spec.title.as_deref(), spec.author.as_deref()),
        opts,
    )?;
    write_zip_entry(
        &mut zip,
        "ppt/presentation.xml",
        &pptx_presentation_xml(slide_count),
        opts,
    )?;
    write_zip_entry(
        &mut zip,
        "ppt/_rels/presentation.xml.rels",
        &pptx_pres_rels(slide_count),
        opts,
    )?;
    write_zip_entry(
        &mut zip,
        "ppt/theme/theme1.xml",
        &render_theme_xml(&theme),
        opts,
    )?;
    write_zip_entry(
        &mut zip,
        "ppt/slideMasters/slideMaster1.xml",
        PPTX_SLIDE_MASTER_XML,
        opts,
    )?;
    write_zip_entry(
        &mut zip,
        "ppt/slideMasters/_rels/slideMaster1.xml.rels",
        PPTX_SLIDE_MASTER_RELS,
        opts,
    )?;
    write_zip_entry(
        &mut zip,
        "ppt/slideLayouts/slideLayout1.xml",
        PPTX_SLIDE_LAYOUT_XML,
        opts,
    )?;
    write_zip_entry(
        &mut zip,
        "ppt/slideLayouts/_rels/slideLayout1.xml.rels",
        PPTX_SLIDE_LAYOUT_RELS,
        opts,
    )?;

    for (idx, slide) in spec.slides.iter().enumerate() {
        let num = idx + 1;
        let slide_xml = render_slide_xml(slide, num, slide_count, &theme);
        write_zip_entry(
            &mut zip,
            &format!("ppt/slides/slide{num}.xml"),
            &slide_xml,
            opts,
        )?;
        write_zip_entry(
            &mut zip,
            &format!("ppt/slides/_rels/slide{num}.xml.rels"),
            &slide_rels_xml(has_notes[idx], num),
            opts,
        )?;
        if has_notes[idx] {
            let notes_text = slide.notes.as_deref().unwrap_or("");
            write_zip_entry(
                &mut zip,
                &format!("ppt/notesSlides/notesSlide{num}.xml"),
                &render_notes_xml(notes_text),
                opts,
            )?;
            write_zip_entry(
                &mut zip,
                &format!("ppt/notesSlides/_rels/notesSlide{num}.xml.rels"),
                &notes_rels_xml(num),
                opts,
            )?;
        }
    }

    let bytes = zip
        .finish()
        .map_err(|e| format!("failed to finalize pptx zip: {e}"))?
        .into_inner();
    atomic_write(out_path, &bytes)?;

    Ok(PptxBuildResult {
        out: out_path.display().to_string(),
        bytes: bytes.len(),
        slide_count,
    })
}

fn sanitize_theme(mut theme: DeckTheme) -> Result<DeckTheme, String> {
    theme.primary = clean_hex(&theme.primary)?;
    theme.accent = clean_hex(&theme.accent)?;
    theme.background = clean_hex(&theme.background)?;
    theme.text = clean_hex(&theme.text)?;
    Ok(theme)
}

fn clean_hex(raw: &str) -> Result<String, String> {
    let hex = raw.trim().trim_start_matches('#');
    if hex.len() != 6 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(format!("expected 6-digit hex color in theme, got '{raw}'"));
    }
    Ok(hex.to_ascii_uppercase())
}

fn resolve_slide_order(zip: &mut SafeZip<'_>) -> Result<Vec<String>, String> {
    let mut rel_targets: HashMap<String, String> = HashMap::new();
    if let Some(rels_xml) = zip.read_string("ppt/_rels/presentation.xml.rels")? {
        let mut r = Reader::from_str(&rels_xml);
        loop {
            match r.read_event() {
                Ok(Event::Start(ref e)) | Ok(Event::Empty(ref e)) => {
                    if local_name(e.name().as_ref()) == "Relationship"
                        && let (Some(id), Some(target)) = (attr_val(e, "Id"), attr_val(e, "Target"))
                    {
                        rel_targets.insert(id, normalize_ppt_target(&target));
                    }
                }
                Ok(Event::Eof) | Err(_) => break,
                _ => {}
            }
        }
    }

    let mut ordered = Vec::new();
    if let Some(pres_xml) = zip.read_string("ppt/presentation.xml")? {
        let mut r = Reader::from_str(&pres_xml);
        loop {
            match r.read_event() {
                Ok(Event::Start(ref e)) | Ok(Event::Empty(ref e)) => {
                    if local_name(e.name().as_ref()) == "sldId"
                        && let Some(rid) = attr_val_prefixed(e, "r:id")
                        && let Some(target) = rel_targets.get(&rid)
                    {
                        ordered.push(target.clone());
                    }
                }
                Ok(Event::Eof) | Err(_) => break,
                _ => {}
            }
        }
    }

    if !ordered.is_empty() {
        return Ok(ordered);
    }

    // Fallback: lexicographic slideN.xml discovery
    let mut fallback: Vec<(usize, String)> = zip
        .entry_names()
        .into_iter()
        .filter_map(|name| {
            let rest = name
                .strip_prefix("ppt/slides/slide")?
                .strip_suffix(".xml")?;
            let n = rest.parse::<usize>().ok()?;
            Some((n, name))
        })
        .collect();
    fallback.sort_by_key(|(n, _)| *n);
    Ok(fallback.into_iter().map(|(_, n)| n).collect())
}

fn normalize_ppt_target(target: &str) -> String {
    let trimmed = target.trim_start_matches('/');
    if trimmed.starts_with("ppt/") {
        trimmed.to_string()
    } else if let Some(rest) = trimmed.strip_prefix("../") {
        rest.to_string()
    } else {
        format!("ppt/{trimmed}")
    }
}

fn read_slide_notes(zip: &mut SafeZip<'_>, slide_path: &str) -> Result<Option<String>, String> {
    let file_name = slide_path.rsplit('/').next().unwrap_or(slide_path);
    let rels_path = format!("ppt/slides/_rels/{file_name}.rels");
    let Some(rels_xml) = zip.read_string(&rels_path)? else {
        return Ok(None);
    };
    let mut notes_target: Option<String> = None;
    let mut r = Reader::from_str(&rels_xml);
    loop {
        match r.read_event() {
            Ok(Event::Start(ref e)) | Ok(Event::Empty(ref e)) => {
                if local_name(e.name().as_ref()) == "Relationship" {
                    let typ = attr_val(e, "Type").unwrap_or_default();
                    if typ.ends_with("/notesSlide")
                        && let Some(t) = attr_val(e, "Target")
                    {
                        let resolved = if let Some(rest) = t.strip_prefix("../") {
                            format!("ppt/{rest}")
                        } else {
                            normalize_ppt_target(&t)
                        };
                        notes_target = Some(resolved);
                        break;
                    }
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    let Some(path) = notes_target else {
        return Ok(None);
    };
    let Some(notes_xml) = zip.read_string(&path)? else {
        return Ok(None);
    };
    let (_, texts, _) = parse_slide_xml(&notes_xml)?;
    let joined = texts.join("\n").trim().to_string();
    if joined.is_empty() {
        Ok(None)
    } else {
        Ok(Some(joined))
    }
}

type ParsedSlide = (Option<String>, Vec<String>, Vec<Vec<Vec<String>>>);

fn parse_slide_xml(xml: &str) -> Result<ParsedSlide, String> {
    let mut reader = Reader::from_str(xml);
    let mut title: Option<String> = None;
    let mut texts: Vec<String> = Vec::new();
    let mut tables: Vec<Vec<Vec<String>>> = Vec::new();

    let mut in_table = false;
    let mut current_table: Vec<Vec<String>> = Vec::new();
    let mut current_row: Vec<String> = Vec::new();
    let mut in_cell = false;
    let mut current_cell = String::new();

    let mut in_shape = false;
    let mut shape_is_title = false;
    let mut in_para = false;
    let mut current_para = String::new();
    let mut in_text = false;

    loop {
        match reader.read_event() {
            Ok(Event::Start(ref e)) => match local_name(e.name().as_ref()) {
                "tbl" => {
                    in_table = true;
                    current_table.clear();
                }
                "tr" if in_table => current_row.clear(),
                "tc" if in_table => {
                    in_cell = true;
                    current_cell.clear();
                }
                "sp" => {
                    in_shape = true;
                    shape_is_title = false;
                }
                "ph" if in_shape => {
                    if let Some(t) = attr_val(e, "type")
                        && matches!(t.as_str(), "title" | "ctrTitle")
                    {
                        shape_is_title = true;
                    }
                }
                "p" => {
                    in_para = true;
                    current_para.clear();
                }
                "t" if in_para => in_text = true,
                _ => {}
            },
            Ok(Event::Empty(ref e)) => {
                if local_name(e.name().as_ref()) == "ph"
                    && in_shape
                    && let Some(t) = attr_val(e, "type")
                    && matches!(t.as_str(), "title" | "ctrTitle")
                {
                    shape_is_title = true;
                }
            }
            Ok(Event::Text(ref e)) if in_text => {
                current_para.push_str(&e.xml10_content());
            }
            Ok(Event::GeneralRef(ref e)) if in_text => {
                if let Some(s) = resolve_xml_entity(e) {
                    current_para.push_str(&s);
                }
            }
            Ok(Event::End(ref e)) => match local_name(e.name().as_ref()) {
                "t" => in_text = false,
                "p" => {
                    let trimmed = current_para.trim().to_string();
                    if in_cell {
                        if !trimmed.is_empty() {
                            if !current_cell.is_empty() {
                                current_cell.push(' ');
                            }
                            current_cell.push_str(&trimmed);
                        }
                    } else if !trimmed.is_empty() {
                        if shape_is_title && title.is_none() {
                            title = Some(trimmed.clone());
                        }
                        texts.push(trimmed);
                    }
                    in_para = false;
                    current_para.clear();
                }
                "sp" => {
                    in_shape = false;
                    shape_is_title = false;
                }
                "tc" if in_table => {
                    current_row.push(current_cell.trim().to_string());
                    in_cell = false;
                    current_cell.clear();
                }
                "tr" if in_table => {
                    if !current_row.is_empty() {
                        current_table.push(std::mem::take(&mut current_row));
                    }
                }
                "tbl" => {
                    if !current_table.is_empty() {
                        tables.push(std::mem::take(&mut current_table));
                    }
                    in_table = false;
                }
                _ => {}
            },
            Ok(Event::Eof) => break,
            Err(e) => return Err(format!("XML parse error in slide XML: {e}")),
            _ => {}
        }
    }

    if title.is_none() && !texts.is_empty() {
        title = Some(texts[0].clone());
    }
    Ok((title, texts, tables))
}

fn render_slide_xml(slide: &SlideSpec, num: usize, total: usize, theme: &DeckTheme) -> String {
    let mut shapes = String::new();
    let layout = slide.layout.to_ascii_lowercase();
    let is_dark = matches!(layout.as_str(), "title" | "section");
    let bg_color = if is_dark {
        &theme.primary
    } else {
        &theme.background
    };

    match layout.as_str() {
        "title" | "section" => {
            shapes.push_str(&text_box(
                2,
                "Title",
                true,
                914_400,
                2_100_000,
                10_363_200,
                1_400_000,
                &[&slide.title],
                4200,
                true,
                "FFFFFF",
                false,
            ));
            if let Some(sub) = &slide.subtitle {
                shapes.push_str(&text_box(
                    3,
                    "Subtitle",
                    false,
                    914_400,
                    3_700_000,
                    10_363_200,
                    900_000,
                    &[sub.as_str()],
                    2200,
                    false,
                    "CBD5E1",
                    false,
                ));
            }
        }
        "two_column" => {
            shapes.push_str(&slide_header(2, &slide.title, theme));
            let left_refs: Vec<&str> = slide.left.iter().map(String::as_str).collect();
            let right_refs: Vec<&str> = slide.right.iter().map(String::as_str).collect();
            shapes.push_str(&text_box(
                3,
                "Left Column",
                false,
                685_800,
                1_500_000,
                5_200_000,
                4_600_000,
                &left_refs,
                1800,
                false,
                &theme.text,
                true,
            ));
            shapes.push_str(&text_box(
                4,
                "Right Column",
                false,
                6_300_000,
                1_500_000,
                5_200_000,
                4_600_000,
                &right_refs,
                1800,
                false,
                &theme.text,
                true,
            ));
        }
        "table" => {
            shapes.push_str(&slide_header(2, &slide.title, theme));
            shapes.push_str(&render_ppt_table(3, &slide.headers, &slide.rows, theme));
        }
        "metrics" => {
            shapes.push_str(&slide_header(2, &slide.title, theme));
            let count = slide.metrics.len().clamp(1, 4);
            let gap = 280_000i64;
            let total_w = 10_820_400i64;
            let card_w = (total_w - gap * (count as i64 - 1)) / count as i64;
            for (i, m) in slide.metrics.iter().take(4).enumerate() {
                let x = 685_800 + (i as i64) * (card_w + gap);
                shapes.push_str(&metric_card(
                    3 + i as u32,
                    x,
                    1_800_000,
                    card_w,
                    3_200_000,
                    m,
                    theme,
                ));
            }
        }
        _ => {
            shapes.push_str(&slide_header(2, &slide.title, theme));
            let mut items: Vec<&str> = slide.bullets.iter().map(String::as_str).collect();
            if items.is_empty()
                && let Some(sub) = &slide.subtitle
            {
                items.push(sub.as_str());
            }
            shapes.push_str(&text_box(
                3,
                "Body",
                false,
                685_800,
                1_500_000,
                10_820_400,
                4_600_000,
                &items,
                2000,
                false,
                &theme.text,
                true,
            ));
        }
    }

    if !is_dark {
        let footer = format!("{num} / {total}");
        shapes.push_str(&text_box(
            99,
            "Footer",
            false,
            10_400_000,
            6_350_000,
            1_200_000,
            320_000,
            &[footer.as_str()],
            1100,
            false,
            "64748B",
            false,
        ));
    }

    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:cSld>
    <p:bg><p:bgPr><a:solidFill><a:srgbClr val="{bg_color}"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>
    <p:spTree>
      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
      {shapes}
    </p:spTree>
  </p:cSld>
  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
</p:sld>"#
    )
}

fn slide_header(id: u32, title: &str, theme: &DeckTheme) -> String {
    text_box(
        id,
        "Title",
        true,
        685_800,
        420_000,
        10_820_400,
        820_000,
        &[title],
        2800,
        true,
        &theme.primary,
        false,
    )
}

#[allow(clippy::too_many_arguments)]
fn text_box(
    id: u32,
    name: &str,
    is_title: bool,
    x: i64,
    y: i64,
    cx: i64,
    cy: i64,
    lines: &[&str],
    size_hundredths: u32,
    bold: bool,
    color_hex: &str,
    bullets: bool,
) -> String {
    let (ph, cnv_sp_pr) = if is_title {
        (r#"<p:ph type="title"/>"#, "<p:cNvSpPr/>")
    } else {
        ("", r#"<p:cNvSpPr txBox="1"/>"#)
    };
    let b_attr = if bold { r#" b="1""# } else { "" };
    let mut paras = String::new();
    for raw_line in lines {
        for line in raw_line.split('\n') {
            let bullet_xml = if bullets {
                r#"<a:pPr marL="285750" indent="-285750"><a:spcAft><a:spcPts val="800"/></a:spcAft><a:buChar char="•"/></a:pPr>"#
            } else {
                r#"<a:pPr><a:spcAft><a:spcPts val="600"/></a:spcAft></a:pPr>"#
            };
            paras.push_str(&format!(
                r#"<a:p>{bullet_xml}<a:r><a:rPr lang="en-US" sz="{size_hundredths}"{b_attr}><a:solidFill><a:srgbClr val="{color_hex}"/></a:solidFill><a:latin typeface="Calibri"/></a:rPr><a:t>{}</a:t></a:r></a:p>"#,
                escape_xml(line.trim_end_matches('\r'))
            ));
        }
    }
    if paras.is_empty() {
        paras.push_str("<a:p/>");
    }
    format!(
        r#"<p:sp>
  <p:nvSpPr><p:cNvPr id="{id}" name="{}"/>{cnv_sp_pr}<p:nvPr>{ph}</p:nvPr></p:nvSpPr>
  <p:spPr><a:xfrm><a:off x="{x}" y="{y}"/><a:ext cx="{cx}" cy="{cy}"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>
  <p:txBody><a:bodyPr wrap="square" lIns="91440" tIns="45720" rIns="91440" bIns="45720"/><a:lstStyle/>{paras}</p:txBody>
</p:sp>"#,
        escape_xml(name)
    )
}

fn metric_card(
    id: u32,
    x: i64,
    y: i64,
    cx: i64,
    cy: i64,
    m: &MetricItem,
    theme: &DeckTheme,
) -> String {
    let detail_p = m
        .detail
        .as_deref()
        .map(|d| {
            format!(
                r#"<a:p><a:pPr algn="ctr"/><a:r><a:rPr lang="en-US" sz="1400"><a:solidFill><a:srgbClr val="64748B"/></a:solidFill><a:latin typeface="Calibri"/></a:rPr><a:t>{}</a:t></a:r></a:p>"#,
                escape_xml(d)
            )
        })
        .unwrap_or_default();
    format!(
        r#"<p:sp>
  <p:nvSpPr><p:cNvPr id="{id}" name="Metric"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
  <p:spPr><a:xfrm><a:off x="{x}" y="{y}"/><a:ext cx="{cx}" cy="{cy}"/></a:xfrm><a:prstGeom prst="roundRect"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val="F8FAFC"/></a:solidFill><a:ln w="12700"><a:solidFill><a:srgbClr val="E2E8F0"/></a:solidFill></a:ln></p:spPr>
  <p:txBody><a:bodyPr wrap="square" anchor="ctr" lIns="140000" tIns="140000" rIns="140000" bIns="140000"/><a:lstStyle/>
    <a:p><a:pPr algn="ctr"><a:spcAft><a:spcPts val="1200"/></a:spcAft></a:pPr><a:r><a:rPr lang="en-US" sz="3600" b="1"><a:solidFill><a:srgbClr val="{}"/></a:solidFill><a:latin typeface="Calibri"/></a:rPr><a:t>{}</a:t></a:r></a:p>
    <a:p><a:pPr algn="ctr"><a:spcAft><a:spcPts val="600"/></a:spcAft></a:pPr><a:r><a:rPr lang="en-US" sz="1700" b="1"><a:solidFill><a:srgbClr val="{}"/></a:solidFill><a:latin typeface="Calibri"/></a:rPr><a:t>{}</a:t></a:r></a:p>
    {detail_p}
  </p:txBody>
</p:sp>"#,
        theme.accent,
        escape_xml(&m.value),
        theme.text,
        escape_xml(&m.label)
    )
}

fn render_ppt_table(
    id: u32,
    headers: &[String],
    rows: &[Vec<String>],
    theme: &DeckTheme,
) -> String {
    if headers.is_empty() && rows.is_empty() {
        return String::new();
    }
    let cols = headers
        .len()
        .max(rows.iter().map(Vec::len).max().unwrap_or(0))
        .max(1);
    let total_w = 10_820_400i64;
    let col_w = total_w / cols as i64;
    let mut grid = String::new();
    for _ in 0..cols {
        grid.push_str(&format!(r#"<a:gridCol w="{col_w}"/>"#));
    }

    let mut trs = String::new();
    if !headers.is_empty() {
        trs.push_str(r#"<a:tr h="450000">"#);
        for c in 0..cols {
            let txt = headers.get(c).map(String::as_str).unwrap_or("");
            trs.push_str(&ppt_table_cell(txt, &theme.primary, "FFFFFF", true));
        }
        trs.push_str("</a:tr>");
    }
    for (r_idx, row) in rows.iter().enumerate() {
        let bg = if r_idx % 2 == 1 { "F8FAFC" } else { "FFFFFF" };
        trs.push_str(r#"<a:tr h="420000">"#);
        for c in 0..cols {
            let txt = row.get(c).map(String::as_str).unwrap_or("");
            trs.push_str(&ppt_table_cell(txt, bg, &theme.text, false));
        }
        trs.push_str("</a:tr>");
    }

    let height = ((rows.len() + usize::from(!headers.is_empty())) as i64 * 450_000).min(4_500_000);
    format!(
        r#"<p:graphicFrame>
  <p:nvGraphicFramePr><p:cNvPr id="{id}" name="Table"/><p:cNvGraphicFramePr><a:graphicFrameLocks noGrp="1"/></p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr>
  <p:xfrm><a:off x="685800" y="1500000"/><a:ext cx="{total_w}" cy="{height}"/></p:xfrm>
  <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">
    <a:tbl><a:tblPr firstRow="1" bandRow="1"/><a:tblGrid>{grid}</a:tblGrid>{trs}</a:tbl>
  </a:graphicData></a:graphic>
</p:graphicFrame>"#
    )
}

fn ppt_table_cell(text: &str, fill: &str, fg: &str, bold: bool) -> String {
    let b = if bold { r#" b="1""# } else { "" };
    format!(
        r#"<a:tc><a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr lang="en-US" sz="1500"{b}><a:solidFill><a:srgbClr val="{fg}"/></a:solidFill><a:latin typeface="Calibri"/></a:rPr><a:t>{}</a:t></a:r></a:p></a:txBody><a:tcPr><a:solidFill><a:srgbClr val="{fill}"/></a:solidFill></a:tcPr></a:tc>"#,
        escape_xml(text)
    )
}

fn render_notes_xml(notes: &str) -> String {
    let mut paras = String::new();
    for line in notes.split('\n') {
        paras.push_str(&format!(
            r#"<a:p><a:r><a:rPr lang="en-US"/><a:t>{}</a:t></a:r></a:p>"#,
            escape_xml(line.trim_end_matches('\r'))
        ));
    }
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:notes xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:cSld>
    <p:spTree>
      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
      <p:sp>
        <p:nvSpPr><p:cNvPr id="2" name="Notes"/><p:cNvSpPr/><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr>
        <p:spPr/>
        <p:txBody><a:bodyPr/><a:lstStyle/>{paras}</p:txBody>
      </p:sp>
    </p:spTree>
  </p:cSld>
  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
</p:notes>"#
    )
}

fn pptx_content_types(slide_count: usize, has_notes: &[bool]) -> String {
    let mut overrides = String::new();
    for i in 1..=slide_count {
        overrides.push_str(&format!(
            r#"  <Override PartName="/ppt/slides/slide{i}.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>
"#
        ));
        if has_notes[i - 1] {
            overrides.push_str(&format!(
                r#"  <Override PartName="/ppt/notesSlides/notesSlide{i}.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"/>
"#
            ));
        }
    }
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>
  <Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>
  <Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>
  <Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>
  <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
{overrides}</Types>"#
    )
}

fn pptx_presentation_xml(slide_count: usize) -> String {
    let mut sld_ids = String::new();
    for i in 1..=slide_count {
        let id = 255 + i;
        let rid = i + 1;
        sld_ids.push_str(&format!(r#"    <p:sldId id="{id}" r:id="rId{rid}"/>"#));
        sld_ids.push('\n');
    }
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>
  <p:sldIdLst>
{sld_ids}  </p:sldIdLst>
  <p:sldSz cx="{SLIDE_CX}" cy="{SLIDE_CY}"/>
  <p:notesSz cx="6858000" cy="9144000"/>
</p:presentation>"#
    )
}

fn pptx_pres_rels(slide_count: usize) -> String {
    let mut rels = String::from(
        r#"  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster1.xml"/>
"#,
    );
    for i in 1..=slide_count {
        let rid = i + 1;
        rels.push_str(&format!(
            r#"  <Relationship Id="rId{rid}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide{i}.xml"/>
"#
        ));
    }
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
{rels}</Relationships>"#
    )
}

fn slide_rels_xml(has_notes: bool, num: usize) -> String {
    let notes_rel = if has_notes {
        format!(
            r#"  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide" Target="../notesSlides/notesSlide{num}.xml"/>
"#
        )
    } else {
        String::new()
    };
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
{notes_rel}</Relationships>"#
    )
}

fn notes_rels_xml(num: usize) -> String {
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="../slides/slide{num}.xml"/>
</Relationships>"#
    )
}

fn pptx_core_xml(title: Option<&str>, author: Option<&str>) -> String {
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <dc:title>{}</dc:title>
  <dc:creator>{}</dc:creator>
</cp:coreProperties>"#,
        escape_xml(title.unwrap_or("")),
        escape_xml(author.unwrap_or("Sail"))
    )
}

const PPTX_ROOT_RELS: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
</Relationships>"#;

const PPTX_SLIDE_MASTER_XML: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
  <p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld>
  <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
  <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>
</p:sldMaster>"#;

const PPTX_SLIDE_MASTER_RELS: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/>
</Relationships>"#;

const PPTX_SLIDE_LAYOUT_XML: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="blank">
  <p:cSld name="Blank"><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr></p:spTree></p:cSld>
  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
</p:sldLayout>"#;

const PPTX_SLIDE_LAYOUT_RELS: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/>
</Relationships>"#;

fn render_theme_xml(theme: &DeckTheme) -> String {
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Sail">
  <a:themeElements>
    <a:clrScheme name="Sail">
      <a:dk1><a:srgbClr val="{}"/></a:dk1>
      <a:lt1><a:srgbClr val="{}"/></a:lt1>
      <a:dk2><a:srgbClr val="{}"/></a:dk2>
      <a:lt2><a:srgbClr val="F8FAFC"/></a:lt2>
      <a:accent1><a:srgbClr val="{}"/></a:accent1>
      <a:accent2><a:srgbClr val="0EA5E9"/></a:accent2>
      <a:accent3><a:srgbClr val="10B981"/></a:accent3>
      <a:accent4><a:srgbClr val="F59E0B"/></a:accent4>
      <a:accent5><a:srgbClr val="8B5CF6"/></a:accent5>
      <a:accent6><a:srgbClr val="EC4899"/></a:accent6>
      <a:hlink><a:srgbClr val="{}"/></a:hlink>
      <a:folHlink><a:srgbClr val="6366F1"/></a:folHlink>
    </a:clrScheme>
    <a:fontScheme name="Sail">
      <a:majorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont>
      <a:minorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont>
    </a:fontScheme>
    <a:fmtScheme name="Sail">
      <a:fillStyleLst>
        <a:solidFill><a:schemeClr val="phClr"/></a:solidFill>
        <a:solidFill><a:schemeClr val="phClr"><a:tint val="90000"/></a:schemeClr></a:solidFill>
        <a:solidFill><a:schemeClr val="phClr"><a:shade val="85000"/></a:schemeClr></a:solidFill>
      </a:fillStyleLst>
      <a:lnStyleLst>
        <a:ln w="9525"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>
        <a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>
        <a:ln w="28575"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>
      </a:lnStyleLst>
      <a:effectStyleLst>
        <a:effectStyle><a:effectLst/></a:effectStyle>
        <a:effectStyle><a:effectLst/></a:effectStyle>
        <a:effectStyle><a:effectLst/></a:effectStyle>
      </a:effectStyleLst>
      <a:bgFillStyleLst>
        <a:solidFill><a:schemeClr val="phClr"/></a:solidFill>
        <a:solidFill><a:schemeClr val="phClr"><a:tint val="95000"/></a:schemeClr></a:solidFill>
        <a:solidFill><a:schemeClr val="phClr"><a:shade val="90000"/></a:schemeClr></a:solidFill>
      </a:bgFillStyleLst>
    </a:fmtScheme>
  </a:themeElements>
</a:theme>"#,
        theme.text, theme.background, theme.primary, theme.accent, theme.accent
    )
}
