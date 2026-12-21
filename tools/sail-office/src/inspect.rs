use std::path::Path;

use serde::Serialize;
use serde_json::{Value, json};

use crate::docx::read_docx_bytes;
use crate::pdf::read_pdf_bytes;
use crate::pptx::read_pptx_bytes;
use crate::safe_io::{FileFormat, detect_format, read_bounded_file, truncate_chars};
use crate::xlsx_read::{format_sheet_as_markdown, read_spreadsheet_bytes};

#[derive(Debug, Serialize)]
pub struct InspectResult {
    pub path: String,
    pub format: String,
    pub bytes: usize,
    pub summary: Value,
    pub preview_md: String,
    pub truncated: bool,
}

pub fn inspect_file(path: &Path, max_chars: usize) -> Result<InspectResult, String> {
    let bytes = read_bounded_file(path)?;
    let fmt = detect_format(path, &bytes)?;
    let (summary, full_md) = match fmt {
        FileFormat::Xlsx | FileFormat::Xls | FileFormat::Ods | FileFormat::Csv => {
            let wb = read_spreadsheet_bytes(path, &bytes, fmt, None, None, 25)?;
            let mut md = String::new();
            for sheet in &wb.data {
                md.push_str(&format_sheet_as_markdown(sheet));
                md.push('\n');
            }
            (
                json!({
                    "sheet_count": wb.sheets.len(),
                    "sheets": wb.sheets,
                }),
                md,
            )
        }
        FileFormat::Docx => {
            let doc = read_docx_bytes(&bytes)?;
            (
                json!({
                    "title": doc.title,
                    "author": doc.author,
                    "paragraph_count": doc.paragraph_count,
                    "table_count": doc.table_count,
                    "headings": doc.headings,
                }),
                doc.markdown,
            )
        }
        FileFormat::Pptx => {
            let deck = read_pptx_bytes(&bytes)?;
            let outline: Vec<Value> = deck
                .slides
                .iter()
                .map(|s| json!({ "index": s.index, "title": s.title }))
                .collect();
            (
                json!({
                    "slide_count": deck.slide_count,
                    "outline": outline,
                }),
                deck.markdown,
            )
        }
        FileFormat::Pdf => {
            let pdf = read_pdf_bytes(&bytes, None)?;
            (
                json!({
                    "page_count": pdf.page_count,
                    "title": pdf.title,
                    "author": pdf.author,
                }),
                pdf.markdown,
            )
        }
    };

    let (preview_md, truncated) = truncate_chars(&full_md, max_chars);
    Ok(InspectResult {
        path: path.display().to_string(),
        format: fmt.as_str().to_string(),
        bytes: bytes.len(),
        summary,
        preview_md,
        truncated,
    })
}
