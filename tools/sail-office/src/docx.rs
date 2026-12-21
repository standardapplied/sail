use std::io::{Cursor, Write};
use std::path::Path;

use quick_xml::Reader;
use quick_xml::events::Event;
use serde::{Deserialize, Serialize};
use zip::ZipWriter;
use zip::write::SimpleFileOptions;

use crate::markdown::{DocBlock, Inline, parse_inlines, parse_markdown};
use crate::safe_io::{SafeZip, atomic_write, escape_md_cell, escape_xml, read_bounded_file};

#[derive(Debug, Serialize)]
pub struct DocxReadResult {
    pub title: Option<String>,
    pub author: Option<String>,
    pub paragraph_count: usize,
    pub table_count: usize,
    pub headings: Vec<DocxHeading>,
    pub paragraphs: Vec<String>,
    pub tables: Vec<Vec<Vec<String>>>,
    pub markdown: String,
}

#[derive(Debug, Serialize)]
pub struct DocxHeading {
    pub level: u8,
    pub text: String,
}

#[derive(Debug, Deserialize)]
pub struct DocxSpec {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub subtitle: Option<String>,
    #[serde(default)]
    pub author: Option<String>,
    #[serde(default)]
    pub markdown: Option<String>,
    #[serde(default)]
    pub blocks: Vec<DocxSpecBlock>,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum DocxSpecBlock {
    Heading {
        #[serde(default = "default_h2")]
        level: u8,
        text: String,
    },
    Paragraph {
        text: String,
    },
    Bullets {
        items: Vec<String>,
    },
    Numbered {
        items: Vec<String>,
    },
    Table {
        headers: Vec<String>,
        rows: Vec<Vec<String>>,
    },
    Callout {
        text: String,
    },
    Code {
        #[serde(default)]
        language: Option<String>,
        code: String,
    },
    Divider,
}

fn default_h2() -> u8 {
    2
}

#[derive(Debug, Serialize)]
pub struct DocxBuildResult {
    pub out: String,
    pub bytes: usize,
    pub block_count: usize,
}

pub fn read_docx(path: &Path) -> Result<DocxReadResult, String> {
    let bytes = read_bounded_file(path)?;
    read_docx_bytes(&bytes)
}

pub fn read_docx_bytes(bytes: &[u8]) -> Result<DocxReadResult, String> {
    let mut zip = SafeZip::open(bytes)?;
    let (title, author) = match zip.read_string("docProps/core.xml")? {
        Some(core_xml) => parse_core_props(&core_xml),
        None => (None, None),
    };
    let doc_xml = zip
        .read_string("word/document.xml")?
        .ok_or_else(|| "DOCX archive is missing word/document.xml".to_string())?;

    let mut headings = Vec::new();
    let mut paragraphs = Vec::new();
    let mut tables: Vec<Vec<Vec<String>>> = Vec::new();
    let mut md_parts: Vec<String> = Vec::new();

    if let Some(t) = &title
        && !t.trim().is_empty()
    {
        md_parts.push(format!("# {}", t.trim()));
    }

    let mut reader = Reader::from_str(&doc_xml);
    reader.config_mut().trim_text(false);

    let mut in_table = false;
    let mut current_table: Vec<Vec<String>> = Vec::new();
    let mut current_row: Vec<String> = Vec::new();
    let mut current_cell = String::new();
    let mut in_cell = false;

    let mut in_para = false;
    let mut current_para = String::new();
    let mut para_heading_level: Option<u8> = None;
    let mut is_list_item = false;
    let mut in_text = false;

    loop {
        match reader.read_event() {
            Ok(Event::Start(ref e)) => {
                let qname = e.name();
                match local_name(qname.as_ref()) {
                    "tbl" => {
                        in_table = true;
                        current_table.clear();
                    }
                    "tr" if in_table => current_row.clear(),
                    "tc" if in_table => {
                        in_cell = true;
                        current_cell.clear();
                    }
                    "p" => {
                        in_para = true;
                        current_para.clear();
                        para_heading_level = None;
                        is_list_item = false;
                    }
                    "t" if in_para => in_text = true,
                    "pStyle" if in_para => {
                        if let Some(val) = attr_val(e, "val") {
                            para_heading_level = heading_level_from_style(&val);
                        }
                    }
                    "numPr" if in_para => is_list_item = true,
                    _ => {}
                }
            }
            Ok(Event::Empty(ref e)) => {
                let qname = e.name();
                match local_name(qname.as_ref()) {
                    "pStyle" if in_para => {
                        if let Some(val) = attr_val(e, "val") {
                            para_heading_level = heading_level_from_style(&val);
                        }
                    }
                    "tab" if in_para => current_para.push('\t'),
                    "br" if in_para => current_para.push('\n'),
                    _ => {}
                }
            }
            Ok(Event::Text(ref e)) if in_text => {
                current_para.push_str(&e.xml10_content());
            }
            Ok(Event::GeneralRef(ref e)) if in_text => {
                if let Ok(Some(ch)) = e.resolve_char_ref() {
                    current_para.push(ch);
                } else {
                    match e.as_ref() {
                        "amp" => current_para.push('&'),
                        "lt" => current_para.push('<'),
                        "gt" => current_para.push('>'),
                        "quot" => current_para.push('"'),
                        "apos" => current_para.push('\''),
                        _ => {}
                    }
                }
            }
            Ok(Event::End(ref e)) => {
                let qname = e.name();
                match local_name(qname.as_ref()) {
                    "t" => in_text = false,
                    "p" => {
                        let text = current_para.trim().to_string();
                        if in_cell {
                            if !text.is_empty() {
                                if !current_cell.is_empty() {
                                    current_cell.push(' ');
                                }
                                current_cell.push_str(&text);
                            }
                        } else if !text.is_empty() {
                            if let Some(lvl) = para_heading_level {
                                headings.push(DocxHeading {
                                    level: lvl,
                                    text: text.clone(),
                                });
                                let hashes = "#".repeat(lvl.clamp(1, 6) as usize);
                                md_parts.push(format!("{hashes} {text}"));
                            } else if is_list_item {
                                md_parts.push(format!("- {text}"));
                            } else {
                                md_parts.push(text.clone());
                            }
                            paragraphs.push(text);
                        }
                        in_para = false;
                        current_para.clear();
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
                            md_parts.push(render_md_table(&current_table));
                            tables.push(std::mem::take(&mut current_table));
                        }
                        in_table = false;
                    }
                    _ => {}
                }
            }
            Ok(Event::Eof) => break,
            Err(e) => return Err(format!("XML parse error in word/document.xml: {e}")),
            _ => {}
        }
    }

    Ok(DocxReadResult {
        title,
        author,
        paragraph_count: paragraphs.len(),
        table_count: tables.len(),
        headings,
        paragraphs,
        tables,
        markdown: md_parts.join("\n\n"),
    })
}

pub fn build_docx(spec: &DocxSpec, out_path: &Path) -> Result<DocxBuildResult, String> {
    let mut blocks: Vec<DocBlock> = Vec::new();
    if let Some(md) = &spec.markdown {
        blocks.extend(parse_markdown(md));
    }
    for b in &spec.blocks {
        blocks.push(spec_block_to_doc_block(b));
    }
    if blocks.is_empty() && spec.title.is_none() {
        return Err("docx spec must contain a title, markdown, or at least one block".to_string());
    }

    let (doc_xml, numbered_list_count) =
        render_document_xml(spec.title.as_deref(), spec.subtitle.as_deref(), &blocks);
    let styles_xml = render_styles_xml();
    let numbering_xml = render_numbering_xml(numbered_list_count);
    let core_xml = render_core_xml(spec.title.as_deref(), spec.author.as_deref());

    let cursor = Cursor::new(Vec::new());
    let mut zip = ZipWriter::new(cursor);
    let opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);

    write_zip_entry(&mut zip, "[Content_Types].xml", CONTENT_TYPES_XML, opts)?;
    write_zip_entry(&mut zip, "_rels/.rels", ROOT_RELS_XML, opts)?;
    write_zip_entry(&mut zip, "word/_rels/document.xml.rels", DOC_RELS_XML, opts)?;
    write_zip_entry(&mut zip, "word/document.xml", &doc_xml, opts)?;
    write_zip_entry(&mut zip, "word/styles.xml", styles_xml, opts)?;
    write_zip_entry(&mut zip, "word/numbering.xml", &numbering_xml, opts)?;
    write_zip_entry(&mut zip, "docProps/core.xml", &core_xml, opts)?;

    let bytes = zip
        .finish()
        .map_err(|e| format!("failed to finalize docx zip: {e}"))?
        .into_inner();
    atomic_write(out_path, &bytes)?;

    Ok(DocxBuildResult {
        out: out_path.display().to_string(),
        bytes: bytes.len(),
        block_count: blocks.len(),
    })
}

pub fn build_docx_from_markdown(
    markdown: &str,
    title: Option<String>,
    author: Option<String>,
    out_path: &Path,
) -> Result<DocxBuildResult, String> {
    let spec = DocxSpec {
        title,
        subtitle: None,
        author,
        markdown: Some(markdown.to_string()),
        blocks: Vec::new(),
    };
    build_docx(&spec, out_path)
}

fn spec_block_to_doc_block(b: &DocxSpecBlock) -> DocBlock {
    match b {
        DocxSpecBlock::Heading { level, text } => DocBlock::Heading {
            level: (*level).clamp(1, 6),
            text: text.clone(),
        },
        DocxSpecBlock::Paragraph { text } => DocBlock::Paragraph {
            runs: parse_inlines(text),
        },
        DocxSpecBlock::Bullets { items } => DocBlock::BulletList {
            items: items.iter().map(|i| parse_inlines(i)).collect(),
        },
        DocxSpecBlock::Numbered { items } => DocBlock::NumberedList {
            items: items.iter().map(|i| parse_inlines(i)).collect(),
        },
        DocxSpecBlock::Table { headers, rows } => DocBlock::Table {
            headers: headers.clone(),
            rows: rows.clone(),
        },
        DocxSpecBlock::Callout { text } => DocBlock::Callout { text: text.clone() },
        DocxSpecBlock::Code { language, code } => DocBlock::CodeBlock {
            language: language.clone(),
            code: code.clone(),
        },
        DocxSpecBlock::Divider => DocBlock::HorizontalRule,
    }
}

fn render_document_xml(
    title: Option<&str>,
    subtitle: Option<&str>,
    blocks: &[DocBlock],
) -> (String, usize) {
    let mut body = String::new();
    let mut numbered_list_count = 0usize;
    if let Some(t) = title {
        body.push_str(&format!(
            r#"<w:p><w:pPr><w:pStyle w:val="Title"/><w:spacing w:after="120"/></w:pPr><w:r><w:t xml:space="preserve">{}</w:t></w:r></w:p>"#,
            escape_xml(t)
        ));
    }
    if let Some(sub) = subtitle {
        body.push_str(&format!(
            r#"<w:p><w:pPr><w:spacing w:after="240"/></w:pPr><w:r><w:rPr><w:color w:val="596773"/><w:sz w:val="24"/></w:rPr><w:t xml:space="preserve">{}</w:t></w:r></w:p>"#,
            escape_xml(sub)
        ));
    }

    for block in blocks {
        match block {
            DocBlock::Heading { level, text } => {
                let style = format!("Heading{}", (*level).clamp(1, 3));
                body.push_str(&format!(
                    r#"<w:p><w:pPr><w:pStyle w:val="{style}"/></w:pPr><w:r><w:t xml:space="preserve">{}</w:t></w:r></w:p>"#,
                    escape_xml(text)
                ));
            }
            DocBlock::Paragraph { runs } => {
                body.push_str(r#"<w:p><w:pPr><w:spacing w:after="140"/></w:pPr>"#);
                body.push_str(&render_inline_runs(runs));
                body.push_str("</w:p>");
            }
            DocBlock::BulletList { items } => {
                for item in items {
                    body.push_str(
                        r#"<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr><w:spacing w:after="60"/></w:pPr>"#,
                    );
                    body.push_str(&render_inline_runs(item));
                    body.push_str("</w:p>");
                }
            }
            DocBlock::NumberedList { items } => {
                numbered_list_count += 1;
                let num_id = 1 + numbered_list_count;
                for item in items {
                    body.push_str(&format!(
                        r#"<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="{num_id}"/></w:numPr><w:spacing w:after="60"/></w:pPr>"#,
                    ));
                    body.push_str(&render_inline_runs(item));
                    body.push_str("</w:p>");
                }
            }
            DocBlock::Table { headers, rows } => {
                body.push_str(&render_docx_table(headers, rows));
            }
            DocBlock::Callout { text } => {
                body.push_str(
                    r#"<w:p><w:pPr><w:pBdr><w:left w:val="single" w:sz="18" w:space="12" w:color="1E3A5F"/></w:pBdr><w:shd w:val="clear" w:color="auto" w:fill="F2F5F9"/><w:spacing w:before="120" w:after="140"/><w:ind w:left="240" w:right="240"/></w:pPr>"#,
                );
                for (idx, line) in text.split('\n').enumerate() {
                    if idx > 0 {
                        body.push_str("<w:r><w:br/></w:r>");
                    }
                    body.push_str(&format!(
                        r#"<w:r><w:rPr><w:color w:val="1E293B"/></w:rPr><w:t xml:space="preserve">{}</w:t></w:r>"#,
                        escape_xml(line.trim_end_matches('\r'))
                    ));
                }
                body.push_str("</w:p>");
            }
            DocBlock::CodeBlock { code, .. } => {
                let code_lines: Vec<&str> = if code.is_empty() {
                    vec![""]
                } else {
                    code.lines().collect()
                };
                for line in code_lines {
                    body.push_str(&format!(
                        r#"<w:p><w:pPr><w:shd w:val="clear" w:color="auto" w:fill="F6F8FA"/><w:spacing w:after="20"/><w:ind w:left="180" w:right="180"/></w:pPr><w:r><w:rPr><w:rFonts w:ascii="Courier New" w:hAnsi="Courier New"/><w:sz w:val="19"/></w:rPr><w:t xml:space="preserve">{}</w:t></w:r></w:p>"#,
                        escape_xml(line)
                    ));
                }
            }
            DocBlock::HorizontalRule => {
                body.push_str(
                    r#"<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="CBD5E1"/></w:pBdr><w:spacing w:before="120" w:after="160"/></w:pPr></w:p>"#,
                );
            }
        }
    }

    let xml = format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    {body}
    <w:sectPr>
      <w:pgSz w:w="12240" w:h="15840"/>
      <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>
    </w:sectPr>
  </w:body>
</w:document>"#
    );
    (xml, numbered_list_count)
}

fn render_inline_runs(runs: &[Inline]) -> String {
    let mut out = String::new();
    for run in runs {
        match run {
            Inline::Plain(s) => out.push_str(&format!(
                r#"<w:r><w:t xml:space="preserve">{}</w:t></w:r>"#,
                escape_xml(s)
            )),
            Inline::Bold(s) => out.push_str(&format!(
                r#"<w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">{}</w:t></w:r>"#,
                escape_xml(s)
            )),
            Inline::Italic(s) => out.push_str(&format!(
                r#"<w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve">{}</w:t></w:r>"#,
                escape_xml(s)
            )),
            Inline::Code(s) => out.push_str(&format!(
                r#"<w:r><w:rPr><w:rFonts w:ascii="Courier New" w:hAnsi="Courier New"/><w:shd w:val="clear" w:color="auto" w:fill="EEF2F6"/><w:sz w:val="20"/></w:rPr><w:t xml:space="preserve">{}</w:t></w:r>"#,
                escape_xml(s)
            )),
        }
    }
    out
}

fn render_docx_table(headers: &[String], rows: &[Vec<String>]) -> String {
    let cols = headers
        .len()
        .max(rows.iter().map(Vec::len).max().unwrap_or(0))
        .max(1);
    let col_w = 9360 / cols;
    let mut grid = String::from("<w:tblGrid>");
    for _ in 0..cols {
        grid.push_str(&format!(r#"<w:gridCol w:w="{col_w}"/>"#));
    }
    grid.push_str("</w:tblGrid>");
    let mut xml = format!(
        r#"<w:tbl><w:tblPr><w:tblW w:w="9360" w:type="dxa"/><w:tblBorders><w:top w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/><w:bottom w:val="single" w:sz="4" w:space="0" w:color="CBD5E1"/><w:left w:val="none"/><w:right w:val="none"/><w:insideH w:val="single" w:sz="4" w:space="0" w:color="E2E8F0"/><w:insideV w:val="none"/></w:tblBorders></w:tblPr>{grid}"#
    );
    if !headers.is_empty() {
        xml.push_str("<w:tr>");
        for c in 0..cols {
            let text = headers.get(c).map(String::as_str).unwrap_or("");
            xml.push_str(&format!(
                r#"<w:tc><w:tcPr><w:tcW w:w="{col_w}" w:type="dxa"/><w:shd w:val="clear" w:color="auto" w:fill="1E3A5F"/></w:tcPr><w:p><w:pPr><w:spacing w:before="60" w:after="60"/></w:pPr><w:r><w:rPr><w:b/><w:color w:val="FFFFFF"/></w:rPr><w:t xml:space="preserve">{}</w:t></w:r></w:p></w:tc>"#,
                escape_xml(text)
            ));
        }
        xml.push_str("</w:tr>");
    }
    for (r_idx, row) in rows.iter().enumerate() {
        let fill = if r_idx % 2 == 1 { "F8FAFC" } else { "FFFFFF" };
        xml.push_str("<w:tr>");
        for c in 0..cols {
            let text = row.get(c).map(String::as_str).unwrap_or("");
            xml.push_str(&format!(
                r#"<w:tc><w:tcPr><w:tcW w:w="{col_w}" w:type="dxa"/><w:shd w:val="clear" w:color="auto" w:fill="{fill}"/></w:tcPr><w:p><w:pPr><w:spacing w:before="50" w:after="50"/></w:pPr><w:r><w:t xml:space="preserve">{}</w:t></w:r></w:p></w:tc>"#,
                escape_xml(text)
            ));
        }
        xml.push_str("</w:tr>");
    }
    xml.push_str("</w:tbl><w:p/>");
    xml
}

fn render_core_xml(title: Option<&str>, author: Option<&str>) -> String {
    let t = escape_xml(title.unwrap_or(""));
    let a = escape_xml(author.unwrap_or("Sail"));
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <dc:title>{t}</dc:title>
  <dc:creator>{a}</dc:creator>
</cp:coreProperties>"#
    )
}

fn parse_core_props(xml: &str) -> (Option<String>, Option<String>) {
    let mut reader = Reader::from_str(xml);
    let mut current: Option<&str> = None;
    let mut title = String::new();
    let mut author = String::new();
    loop {
        match reader.read_event() {
            Ok(Event::Start(ref e)) => {
                current = match local_name(e.name().as_ref()) {
                    "title" => Some("title"),
                    "creator" => Some("creator"),
                    _ => None,
                };
            }
            Ok(Event::Text(ref e)) => {
                if let Some(field) = current {
                    let text = e.xml10_content();
                    if field == "title" {
                        title.push_str(&text);
                    } else if field == "creator" {
                        author.push_str(&text);
                    }
                }
            }
            Ok(Event::GeneralRef(ref e)) => {
                if let Some(field) = current {
                    let resolved = resolve_xml_entity(e);
                    if let Some(s) = resolved {
                        if field == "title" {
                            title.push_str(&s);
                        } else if field == "creator" {
                            author.push_str(&s);
                        }
                    }
                }
            }
            Ok(Event::End(_)) => current = None,
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    let title = if title.trim().is_empty() {
        None
    } else {
        Some(title.trim().to_string())
    };
    let author = if author.trim().is_empty() {
        None
    } else {
        Some(author.trim().to_string())
    };
    (title, author)
}

fn heading_level_from_style(style: &str) -> Option<u8> {
    let lower = style.to_ascii_lowercase();
    if lower == "title" {
        return Some(1);
    }
    if let Some(rest) = lower.strip_prefix("heading") {
        let digits: String = rest.chars().filter(|c| c.is_ascii_digit()).collect();
        if let Ok(n) = digits.parse::<u8>() {
            return Some(n.clamp(1, 6));
        }
    }
    None
}

fn render_md_table(rows: &[Vec<String>]) -> String {
    if rows.is_empty() {
        return String::new();
    }
    let width = rows.iter().map(Vec::len).max().unwrap_or(0);
    if width == 0 {
        return String::new();
    }
    let mut out = String::new();
    let header: Vec<String> = (0..width)
        .map(|i| escape_md_cell(rows[0].get(i).map(String::as_str).unwrap_or("")))
        .collect();
    out.push_str("| ");
    out.push_str(&header.join(" | "));
    out.push_str(" |\n|");
    for _ in 0..width {
        out.push_str(" --- |");
    }
    out.push('\n');
    for row in rows.iter().skip(1) {
        let cells: Vec<String> = (0..width)
            .map(|i| escape_md_cell(row.get(i).map(String::as_str).unwrap_or("")))
            .collect();
        out.push_str("| ");
        out.push_str(&cells.join(" | "));
        out.push_str(" |\n");
    }
    out
}

pub(crate) fn local_name(full: &str) -> &str {
    match full.rsplit_once(':') {
        Some((_, local)) => local,
        None => full,
    }
}

pub(crate) fn attr_val(e: &quick_xml::events::BytesStart<'_>, needle: &str) -> Option<String> {
    for attr in e.attributes().flatten() {
        if local_name(attr.key.as_ref()) == needle
            && let Ok(v) = attr.normalized_value(quick_xml::XmlVersion::default())
        {
            return Some(v.into_owned());
        }
    }
    None
}

pub(crate) fn attr_val_prefixed(
    e: &quick_xml::events::BytesStart<'_>,
    qualified: &str,
) -> Option<String> {
    for attr in e.attributes().flatten() {
        if attr.key.as_ref() == qualified
            && let Ok(v) = attr.normalized_value(quick_xml::XmlVersion::default())
        {
            return Some(v.into_owned());
        }
    }
    None
}

pub(crate) fn resolve_xml_entity(e: &quick_xml::events::BytesRef<'_>) -> Option<String> {
    if let Ok(Some(ch)) = e.resolve_char_ref() {
        return Some(ch.to_string());
    }
    match e.as_ref() {
        "amp" => Some("&".to_string()),
        "lt" => Some("<".to_string()),
        "gt" => Some(">".to_string()),
        "quot" => Some("\"".to_string()),
        "apos" => Some("'".to_string()),
        _ => None,
    }
}

pub(crate) fn write_zip_entry(
    zip: &mut ZipWriter<Cursor<Vec<u8>>>,
    name: &str,
    content: &str,
    opts: SimpleFileOptions,
) -> Result<(), String> {
    zip.start_file(name, opts)
        .map_err(|e| format!("failed to add zip entry '{name}': {e}"))?;
    zip.write_all(content.as_bytes())
        .map_err(|e| format!("failed to write zip entry '{name}': {e}"))
}

const CONTENT_TYPES_XML: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
  <Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>
  <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
</Types>"#;

const ROOT_RELS_XML: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
</Relationships>"#;

const DOC_RELS_XML: &str = r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>
</Relationships>"#;

fn render_styles_xml() -> &'static str {
    r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:docDefaults>
    <w:rPrDefault>
      <w:rPr>
        <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/>
        <w:color w:val="1E293B"/>
        <w:sz w:val="22"/>
      </w:rPr>
    </w:rPrDefault>
  </w:docDefaults>
  <w:style w:type="paragraph" w:styleId="Title">
    <w:name w:val="Title"/>
    <w:rPr><w:b/><w:color w:val="0F172A"/><w:sz w:val="44"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Heading1">
    <w:name w:val="heading 1"/>
    <w:pPr><w:spacing w:before="280" w:after="100"/></w:pPr>
    <w:rPr><w:b/><w:color w:val="1E3A5F"/><w:sz w:val="34"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Heading2">
    <w:name w:val="heading 2"/>
    <w:pPr><w:spacing w:before="220" w:after="80"/></w:pPr>
    <w:rPr><w:b/><w:color w:val="1E3A5F"/><w:sz w:val="28"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Heading3">
    <w:name w:val="heading 3"/>
    <w:pPr><w:spacing w:before="160" w:after="60"/></w:pPr>
    <w:rPr><w:b/><w:color w:val="334155"/><w:sz w:val="24"/></w:rPr>
  </w:style>
</w:styles>"#
}

fn render_numbering_xml(numbered_list_count: usize) -> String {
    let mut nums = String::from(r#"  <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>"#);
    nums.push('\n');
    let count = numbered_list_count.max(1);
    for idx in 1..=count {
        let num_id = 1 + idx;
        nums.push_str(&format!(
            r#"  <w:num w:numId="{num_id}"><w:abstractNumId w:val="1"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="1"/></w:lvlOverride></w:num>"#
        ));
        nums.push('\n');
    }
    format!(
        r#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:abstractNum w:abstractNumId="0">
    <w:lvl w:ilvl="0">
      <w:start w:val="1"/>
      <w:numFmt w:val="bullet"/>
      <w:lvlText w:val="•"/>
      <w:lvlJc w:val="left"/>
      <w:pPr><w:ind w:left="540" w:hanging="270"/></w:pPr>
    </w:lvl>
  </w:abstractNum>
  <w:abstractNum w:abstractNumId="1">
    <w:lvl w:ilvl="0">
      <w:start w:val="1"/>
      <w:numFmt w:val="decimal"/>
      <w:lvlText w:val="%1."/>
      <w:lvlJc w:val="left"/>
      <w:pPr><w:ind w:left="540" w:hanging="270"/></w:pPr>
    </w:lvl>
  </w:abstractNum>
{nums}</w:numbering>"#
    )
}
