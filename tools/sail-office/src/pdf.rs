use std::path::Path;

use lopdf::Document;
use pdf_writer::{Content, Finish, Name, Pdf, Rect, Ref, Str};
use serde::{Deserialize, Serialize};

use crate::docx::DocxSpecBlock;
use crate::markdown::{DocBlock, inlines_to_plain, parse_inlines, parse_markdown};
use crate::safe_io::{atomic_write, read_bounded_file};

/// Maximum decompressed content-stream size per page extraction (16 MiB).
const MAX_PDF_DECOMPRESSED_BYTES: usize = 16 * 1024 * 1024;
/// US Letter page dimensions in PDF points (8.5" x 11" at 72 pt/in).
const PAGE_W: f32 = 612.0;
const PAGE_H: f32 = 792.0;
const MARGIN_X: f32 = 54.0;
const MARGIN_TOP: f32 = 60.0;
const MARGIN_BOTTOM: f32 = 54.0;
const CONTENT_W: f32 = PAGE_W - 2.0 * MARGIN_X;

#[derive(Debug, Serialize)]
pub struct PdfPageText {
    pub page: u32,
    pub text: String,
}

#[derive(Debug, Serialize)]
pub struct PdfReadResult {
    pub page_count: usize,
    pub title: Option<String>,
    pub author: Option<String>,
    pub pages: Vec<PdfPageText>,
    pub markdown: String,
}

#[derive(Debug, Deserialize)]
pub struct PdfSpec {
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

#[derive(Debug, Serialize)]
pub struct PdfBuildResult {
    pub out: String,
    pub bytes: usize,
    pub page_count: usize,
}

pub fn read_pdf(path: &Path, page_range: Option<&str>) -> Result<PdfReadResult, String> {
    let bytes = read_bounded_file(path)?;
    read_pdf_bytes(&bytes, page_range)
}

pub fn read_pdf_bytes(bytes: &[u8], page_range: Option<&str>) -> Result<PdfReadResult, String> {
    let doc = Document::load_mem(bytes).map_err(|e| format!("failed to parse PDF: {e}"))?;
    let all_pages = doc.get_pages();
    let page_count = all_pages.len();

    let (title, author) = extract_pdf_info(&doc);
    let selected = resolve_page_selection(page_count as u32, page_range)?;

    let mut pages = Vec::with_capacity(selected.len());
    let mut md_parts = Vec::with_capacity(selected.len());

    for page_num in selected {
        let text = doc
            .extract_text_with_limit(&[page_num], MAX_PDF_DECOMPRESSED_BYTES)
            .map_err(|e| format!("failed to extract text from PDF page {page_num}: {e}"))?;
        let cleaned = text.trim().to_string();
        if !cleaned.is_empty() {
            md_parts.push(format!("## Page {page_num}\n\n{cleaned}"));
        }
        pages.push(PdfPageText {
            page: page_num,
            text: cleaned,
        });
    }

    Ok(PdfReadResult {
        page_count,
        title,
        author,
        pages,
        markdown: md_parts.join("\n\n"),
    })
}

pub fn build_pdf(spec: &PdfSpec, out_path: &Path) -> Result<PdfBuildResult, String> {
    let mut blocks: Vec<DocBlock> = Vec::new();
    if let Some(md) = &spec.markdown {
        blocks.extend(parse_markdown(md));
    }
    for b in &spec.blocks {
        blocks.push(match b {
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
        });
    }
    if blocks.is_empty() && spec.title.is_none() {
        return Err("pdf spec must contain a title, markdown, or at least one block".to_string());
    }

    let bytes = render_pdf_bytes(
        spec.title.as_deref(),
        spec.subtitle.as_deref(),
        spec.author.as_deref(),
        &blocks,
    );
    let page_count = count_rendered_pages(&bytes);
    atomic_write(out_path, &bytes)?;

    Ok(PdfBuildResult {
        out: out_path.display().to_string(),
        bytes: bytes.len(),
        page_count,
    })
}

pub fn build_pdf_from_markdown(
    markdown: &str,
    title: Option<String>,
    author: Option<String>,
    out_path: &Path,
) -> Result<PdfBuildResult, String> {
    let spec = PdfSpec {
        title,
        subtitle: None,
        author,
        markdown: Some(markdown.to_string()),
        blocks: Vec::new(),
    };
    build_pdf(&spec, out_path)
}

struct PageBuilder {
    pages: Vec<Content>,
    current: Content,
    y: f32,
}

impl PageBuilder {
    fn new() -> Self {
        Self {
            pages: Vec::new(),
            current: Content::new(),
            y: PAGE_H - MARGIN_TOP,
        }
    }

    fn ensure_space(&mut self, needed: f32) {
        if self.y - needed < MARGIN_BOTTOM {
            let finished = std::mem::replace(&mut self.current, Content::new());
            self.pages.push(finished);
            self.y = PAGE_H - MARGIN_TOP;
        }
    }

    fn draw_text_line(
        &mut self,
        font: &str,
        size: f32,
        x: f32,
        y: f32,
        text: &str,
        rgb: (f32, f32, f32),
    ) {
        let encoded = to_winansi_bytes(text);
        self.current.save_state();
        self.current.set_fill_rgb(rgb.0, rgb.1, rgb.2);
        self.current.begin_text();
        self.current.set_font(Name(font.as_bytes()), size);
        self.current.next_line(x, y);
        self.current.show(Str(&encoded));
        self.current.end_text();
        self.current.restore_state();
    }

    fn draw_rect_fill(&mut self, x: f32, y: f32, w: f32, h: f32, rgb: (f32, f32, f32)) {
        self.current.save_state();
        self.current.set_fill_rgb(rgb.0, rgb.1, rgb.2);
        self.current.rect(x, y, w, h);
        self.current.fill_nonzero();
        self.current.restore_state();
    }

    fn draw_line(&mut self, x1: f32, y1: f32, x2: f32, y2: f32, width: f32, rgb: (f32, f32, f32)) {
        self.current.save_state();
        self.current.set_stroke_rgb(rgb.0, rgb.1, rgb.2);
        self.current.set_line_width(width);
        self.current.move_to(x1, y1);
        self.current.line_to(x2, y2);
        self.current.stroke();
        self.current.restore_state();
    }

    fn finish_pages(mut self, header_title: Option<&str>) -> Vec<Content> {
        self.pages.push(self.current);
        let total = self.pages.len();
        for (idx, page) in self.pages.iter_mut().enumerate() {
            let num = idx + 1;
            if let Some(title) = header_title
                && num > 1
            {
                let clean_title = sanitize_single_line(title);
                let clipped = truncate_for_width(&clean_title, CONTENT_W - 80.0, 8.5);
                let hdr = to_winansi_bytes(&clipped);
                page.save_state();
                page.set_fill_rgb(0.45, 0.50, 0.58);
                page.begin_text();
                page.set_font(Name(b"F1"), 8.5);
                page.next_line(MARGIN_X, PAGE_H - 34.0);
                page.show(Str(&hdr));
                page.end_text();
                page.restore_state();
            }
            let footer = format!("Page {num} of {total}");
            let fbytes = to_winansi_bytes(&footer);
            page.save_state();
            page.set_fill_rgb(0.45, 0.50, 0.58);
            page.begin_text();
            page.set_font(Name(b"F1"), 8.5);
            page.next_line(PAGE_W - MARGIN_X - 58.0, 28.0);
            page.show(Str(&fbytes));
            page.end_text();
            page.restore_state();
        }
        self.pages
    }
}

fn render_pdf_bytes(
    title: Option<&str>,
    subtitle: Option<&str>,
    author: Option<&str>,
    blocks: &[DocBlock],
) -> Vec<u8> {
    let mut pb = PageBuilder::new();
    let ink = (0.12, 0.16, 0.23);
    let navy = (0.12, 0.23, 0.37);
    let muted = (0.39, 0.45, 0.55);

    if let Some(t) = title {
        for line in wrap_text(t, CONTENT_W, 20.0, true) {
            pb.ensure_space(26.0);
            pb.draw_text_line("F2", 20.0, MARGIN_X, pb.y, &line, navy);
            pb.y -= 26.0;
        }
        if let Some(sub) = subtitle {
            for line in wrap_text(sub, CONTENT_W, 11.5, false) {
                pb.ensure_space(16.0);
                pb.draw_text_line("F1", 11.5, MARGIN_X, pb.y, &line, muted);
                pb.y -= 16.0;
            }
        }
        pb.y -= 4.0;
        pb.draw_line(
            MARGIN_X,
            pb.y,
            PAGE_W - MARGIN_X,
            pb.y,
            1.0,
            (0.80, 0.84, 0.88),
        );
        pb.y -= 18.0;
    }

    for block in blocks {
        match block {
            DocBlock::Heading { level, text } => {
                let (size, gap_before, gap_after) = match level {
                    1 => (16.0, 14.0, 8.0),
                    2 => (13.5, 12.0, 6.0),
                    _ => (11.5, 10.0, 5.0),
                };
                pb.y -= gap_before;
                for line in wrap_text(text, CONTENT_W, size, true) {
                    pb.ensure_space(size + 6.0);
                    pb.draw_text_line("F2", size, MARGIN_X, pb.y, &line, navy);
                    pb.y -= size + 5.0;
                }
                pb.y -= gap_after;
            }
            DocBlock::Paragraph { runs } => {
                let text = inlines_to_plain(runs);
                for line in wrap_text(&text, CONTENT_W, 10.5, false) {
                    pb.ensure_space(15.0);
                    pb.draw_text_line("F1", 10.5, MARGIN_X, pb.y, &line, ink);
                    pb.y -= 15.0;
                }
                pb.y -= 7.0;
            }
            DocBlock::BulletList { items } => {
                for item in items {
                    let text = inlines_to_plain(item);
                    let wrapped = wrap_text(&text, CONTENT_W - 18.0, 10.5, false);
                    for (idx, line) in wrapped.iter().enumerate() {
                        pb.ensure_space(14.5);
                        if idx == 0 {
                            pb.draw_text_line("F2", 10.5, MARGIN_X + 4.0, pb.y, "-", navy);
                        }
                        pb.draw_text_line("F1", 10.5, MARGIN_X + 16.0, pb.y, line, ink);
                        pb.y -= 14.5;
                    }
                    pb.y -= 2.0;
                }
                pb.y -= 6.0;
            }
            DocBlock::NumberedList { items } => {
                for (n, item) in items.iter().enumerate() {
                    let prefix = format!("{}.", n + 1);
                    let text = inlines_to_plain(item);
                    let wrapped = wrap_text(&text, CONTENT_W - 22.0, 10.5, false);
                    for (idx, line) in wrapped.iter().enumerate() {
                        pb.ensure_space(14.5);
                        if idx == 0 {
                            pb.draw_text_line("F2", 10.5, MARGIN_X + 2.0, pb.y, &prefix, navy);
                        }
                        pb.draw_text_line("F1", 10.5, MARGIN_X + 22.0, pb.y, line, ink);
                        pb.y -= 14.5;
                    }
                    pb.y -= 2.0;
                }
                pb.y -= 6.0;
            }
            DocBlock::Callout { text } => {
                let wrapped = wrap_text(text, CONTENT_W - 24.0, 10.0, false);
                draw_paginated_box(
                    &mut pb,
                    &wrapped,
                    "F1",
                    10.0,
                    14.0,
                    12.0,
                    (0.95, 0.96, 0.98),
                    Some(navy),
                    ink,
                );
                pb.y -= 8.0;
            }
            DocBlock::CodeBlock { code, .. } => {
                let lines: Vec<String> = code
                    .lines()
                    .flat_map(|l| wrap_text(l, CONTENT_W - 18.0, 9.0, false))
                    .collect();
                let lines = if lines.is_empty() {
                    vec![String::new()]
                } else {
                    lines
                };
                draw_paginated_box(
                    &mut pb,
                    &lines,
                    "F3",
                    9.0,
                    12.5,
                    9.0,
                    (0.96, 0.97, 0.98),
                    None,
                    ink,
                );
                pb.y -= 8.0;
            }
            DocBlock::Table { headers, rows } => {
                let cols = headers
                    .len()
                    .max(rows.iter().map(Vec::len).max().unwrap_or(0))
                    .max(1);
                let col_w = CONTENT_W / cols as f32;
                let row_h = 19.0;
                if !headers.is_empty() {
                    pb.ensure_space(row_h + 4.0);
                    pb.draw_rect_fill(MARGIN_X, pb.y - row_h + 5.0, CONTENT_W, row_h, navy);
                    for (c, h) in headers.iter().take(cols).enumerate() {
                        let single = sanitize_single_line(h);
                        let clipped = truncate_for_width(&single, col_w - 8.0, 9.5);
                        pb.draw_text_line(
                            "F2",
                            9.5,
                            MARGIN_X + (c as f32) * col_w + 4.0,
                            pb.y - 8.0,
                            &clipped,
                            (1.0, 1.0, 1.0),
                        );
                    }
                    pb.y -= row_h;
                }
                for (r_idx, row) in rows.iter().enumerate() {
                    pb.ensure_space(row_h + 2.0);
                    if r_idx % 2 == 1 {
                        pb.draw_rect_fill(
                            MARGIN_X,
                            pb.y - row_h + 5.0,
                            CONTENT_W,
                            row_h,
                            (0.97, 0.98, 0.99),
                        );
                    }
                    for c in 0..cols {
                        let val =
                            sanitize_single_line(row.get(c).map(String::as_str).unwrap_or(""));
                        let clipped = truncate_for_width(&val, col_w - 8.0, 9.5);
                        pb.draw_text_line(
                            "F1",
                            9.5,
                            MARGIN_X + (c as f32) * col_w + 4.0,
                            pb.y - 8.0,
                            &clipped,
                            ink,
                        );
                    }
                    pb.draw_line(
                        MARGIN_X,
                        pb.y - row_h + 5.0,
                        PAGE_W - MARGIN_X,
                        pb.y - row_h + 5.0,
                        0.4,
                        (0.88, 0.90, 0.93),
                    );
                    pb.y -= row_h;
                }
                pb.y -= 10.0;
            }
            DocBlock::HorizontalRule => {
                pb.ensure_space(16.0);
                pb.y -= 6.0;
                pb.draw_line(
                    MARGIN_X,
                    pb.y,
                    PAGE_W - MARGIN_X,
                    pb.y,
                    0.75,
                    (0.80, 0.84, 0.88),
                );
                pb.y -= 12.0;
            }
        }
    }

    let rendered_pages = pb.finish_pages(title);
    assemble_pdf_document(&rendered_pages, title, author)
}

fn assemble_pdf_document(pages: &[Content], title: Option<&str>, author: Option<&str>) -> Vec<u8> {
    let mut pdf = Pdf::new();
    let catalog_id = Ref::new(1);
    let pages_id = Ref::new(2);
    let font_regular_id = Ref::new(3);
    let font_bold_id = Ref::new(4);
    let font_mono_id = Ref::new(5);
    let info_id = Ref::new(6);

    let mut next_id = 7i32;
    let mut page_refs = Vec::with_capacity(pages.len());
    let mut content_refs = Vec::with_capacity(pages.len());
    for _ in pages {
        page_refs.push(Ref::new(next_id));
        next_id += 1;
        content_refs.push(Ref::new(next_id));
        next_id += 1;
    }

    pdf.catalog(catalog_id).pages(pages_id);
    pdf.pages(pages_id)
        .kids(page_refs.iter().copied())
        .count(pages.len() as i32);

    pdf.type1_font(font_regular_id)
        .base_font(Name(b"Helvetica"))
        .encoding_predefined(Name(b"WinAnsiEncoding"));
    pdf.type1_font(font_bold_id)
        .base_font(Name(b"Helvetica-Bold"))
        .encoding_predefined(Name(b"WinAnsiEncoding"));
    pdf.type1_font(font_mono_id)
        .base_font(Name(b"Courier"))
        .encoding_predefined(Name(b"WinAnsiEncoding"));

    let mut info = pdf.document_info(info_id);
    if let Some(t) = title {
        info.title(pdf_writer::TextStr(t));
    }
    if let Some(a) = author {
        info.author(pdf_writer::TextStr(a));
    }
    info.producer(pdf_writer::TextStr("sail-office"));
    info.finish();

    for (idx, content) in pages.iter().enumerate() {
        let mut page = pdf.page(page_refs[idx]);
        page.parent(pages_id);
        page.media_box(Rect::new(0.0, 0.0, PAGE_W, PAGE_H));
        page.contents(content_refs[idx]);
        let mut resources = page.resources();
        let mut fonts = resources.fonts();
        fonts.pair(Name(b"F1"), font_regular_id);
        fonts.pair(Name(b"F2"), font_bold_id);
        fonts.pair(Name(b"F3"), font_mono_id);
        fonts.finish();
        resources.finish();
        page.finish();

        pdf.stream(content_refs[idx], content.as_bytes());
    }

    pdf.finish()
}

fn count_rendered_pages(pdf_bytes: &[u8]) -> usize {
    Document::load_mem(pdf_bytes)
        .map(|d| d.get_pages().len())
        .unwrap_or(1)
}

fn wrap_text(text: &str, max_width_pt: f32, font_size: f32, bold: bool) -> Vec<String> {
    let avg_char_w = font_size * if bold { 0.56 } else { 0.52 };
    let max_chars = ((max_width_pt / avg_char_w).floor() as usize).max(12);
    let mut lines = Vec::new();
    for para in text.split('\n') {
        let mut current = String::new();
        for word in para.split_whitespace() {
            if current.is_empty() {
                if word.chars().count() > max_chars {
                    for chunk in split_long_word(word, max_chars) {
                        lines.push(chunk);
                    }
                } else {
                    current.push_str(word);
                }
            } else if current.chars().count() + 1 + word.chars().count() <= max_chars {
                current.push(' ');
                current.push_str(word);
            } else {
                lines.push(std::mem::take(&mut current));
                if word.chars().count() > max_chars {
                    for chunk in split_long_word(word, max_chars) {
                        lines.push(chunk);
                    }
                } else {
                    current.push_str(word);
                }
            }
        }
        if !current.is_empty() || para.is_empty() {
            lines.push(current);
        }
    }
    if lines.is_empty() {
        lines.push(String::new());
    }
    lines
}

fn split_long_word(word: &str, max_chars: usize) -> Vec<String> {
    let chars: Vec<char> = word.chars().collect();
    chars
        .chunks(max_chars)
        .map(|c| c.iter().collect())
        .collect()
}

#[allow(clippy::too_many_arguments)]
fn draw_paginated_box(
    pb: &mut PageBuilder,
    lines: &[String],
    font: &str,
    size: f32,
    line_h: f32,
    pad_left: f32,
    bg_rgb: (f32, f32, f32),
    accent_bar: Option<(f32, f32, f32)>,
    text_rgb: (f32, f32, f32),
) {
    let mut i = 0;
    while i < lines.len() {
        // Ensure room for at least one line plus vertical padding
        pb.ensure_space(line_h + 14.0);
        let available = (pb.y - MARGIN_BOTTOM - 10.0).max(line_h);
        let max_lines = ((available / line_h).floor() as usize).max(1);
        let end = (i + max_lines).min(lines.len());
        let slice = &lines[i..end];
        let slice_h = (slice.len() as f32) * line_h + 12.0;
        let top = pb.y + 4.0;
        pb.draw_rect_fill(MARGIN_X, top - slice_h, CONTENT_W, slice_h, bg_rgb);
        if let Some(bar) = accent_bar {
            pb.draw_rect_fill(MARGIN_X, top - slice_h, 3.0, slice_h, bar);
        }
        pb.y -= 7.0;
        for line in slice {
            pb.draw_text_line(font, size, MARGIN_X + pad_left, pb.y, line, text_rgb);
            pb.y -= line_h;
        }
        pb.y -= 5.0;
        i = end;
    }
}

fn sanitize_single_line(s: &str) -> String {
    s.replace('\r', "").replace('\n', " ")
}

fn truncate_for_width(s: &str, max_width_pt: f32, font_size: f32) -> String {
    let max_chars = ((max_width_pt / (font_size * 0.55)).floor() as usize).max(2);
    let count = s.chars().count();
    if count <= max_chars {
        s.to_string()
    } else if max_chars <= 3 {
        s.chars().take(max_chars).collect()
    } else {
        let prefix: String = s.chars().take(max_chars - 3).collect();
        format!("{prefix}...")
    }
}

fn to_winansi_bytes(s: &str) -> Vec<u8> {
    let mut out = Vec::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '\u{20}'..='\u{7E}' => out.push(ch as u8),
            '\u{A0}'..='\u{FF}' => out.push(ch as u8),
            '\u{20AC}' => out.push(0x80), // €
            '\u{2122}' => out.push(0x99), // ™
            '\u{2018}' | '\u{2019}' => out.push(b'\''),
            '\u{201C}' | '\u{201D}' => out.push(b'"'),
            '\u{2013}' | '\u{2014}' => out.push(b'-'),
            '\u{2022}' => out.push(0x95),
            '\u{2026}' => out.extend_from_slice(b"..."),
            '\t' => out.extend_from_slice(b"    "),
            _ => out.push(b'?'),
        }
    }
    out
}

fn decode_pdf_text_string(bytes: &[u8]) -> String {
    if bytes.starts_with(&[0xFE, 0xFF]) {
        let units: Vec<u16> = bytes[2..]
            .as_chunks::<2>()
            .0
            .iter()
            .map(|&c| u16::from_be_bytes(c))
            .collect();
        return String::from_utf16_lossy(&units);
    }
    if let Ok(utf8) = std::str::from_utf8(bytes) {
        return utf8.to_string();
    }
    // PDFDocEncoding / ISO-8859-1 fallback
    bytes.iter().map(|&b| b as char).collect()
}

fn extract_pdf_info(doc: &Document) -> (Option<String>, Option<String>) {
    let Ok(info_ref) = doc.trailer.get(b"Info") else {
        return (None, None);
    };
    let Ok(info_id) = info_ref.as_reference() else {
        return (None, None);
    };
    let Ok(dict) = doc.get_dictionary(info_id) else {
        return (None, None);
    };
    let read_field = |key: &[u8]| -> Option<String> {
        let obj = dict.get(key).ok()?;
        let bytes = obj.as_str().ok()?;
        let s = decode_pdf_text_string(bytes).trim().to_string();
        if s.is_empty() { None } else { Some(s) }
    };
    (read_field(b"Title"), read_field(b"Author"))
}

fn resolve_page_selection(total: u32, spec: Option<&str>) -> Result<Vec<u32>, String> {
    if total == 0 {
        return Ok(Vec::new());
    }
    let Some(raw) = spec else {
        return Ok((1..=total).collect());
    };
    let mut pages = Vec::new();
    for part in raw.split(',') {
        let trimmed = part.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some((start_s, end_s)) = trimmed.split_once('-') {
            let start: u32 = start_s
                .trim()
                .parse()
                .map_err(|_| format!("invalid page range '{trimmed}'"))?;
            let end: u32 = end_s
                .trim()
                .parse()
                .map_err(|_| format!("invalid page range '{trimmed}'"))?;
            if start == 0 || end < start || end > total {
                return Err(format!(
                    "page range '{trimmed}' out of bounds (document has {total} pages)"
                ));
            }
            pages.extend(start..=end);
        } else {
            let p: u32 = trimmed
                .parse()
                .map_err(|_| format!("invalid page number '{trimmed}'"))?;
            if p == 0 || p > total {
                return Err(format!(
                    "page {p} out of bounds (document has {total} pages)"
                ));
            }
            pages.push(p);
        }
    }
    pages.sort_unstable();
    pages.dedup();
    Ok(pages)
}
