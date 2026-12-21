use std::collections::HashMap;
use std::io::{Cursor, Read, Write};
use std::path::Path;

use ironcalc::base::{
    Model, cell::CellValue, expressions::utils::number_to_column, types::CellType,
};
use ironcalc::import::load_from_xlsx_bytes;
use quick_xml::Reader;
use quick_xml::events::Event;
use serde::Serialize;
use serde_json::{Value, json};
use zip::write::SimpleFileOptions;
use zip::{ZipArchive, ZipWriter};

use crate::docx::{attr_val, attr_val_prefixed, local_name};
use crate::safe_io::{SafeZip, atomic_write, escape_xml, read_bounded_file};

#[derive(Debug, Serialize)]
pub struct FormulaCellResult {
    pub sheet: String,
    pub cell: String,
    pub formula: String,
    pub value: Value,
    pub formatted: String,
    pub is_error: bool,
}

#[derive(Debug, Serialize)]
pub struct FormulaErrorEntry {
    pub sheet: String,
    pub cell: String,
    pub formula: Option<String>,
    pub error: String,
}

#[derive(Debug, Serialize)]
pub struct XlsxEvalReport {
    pub sheets: Vec<String>,
    pub total_cells: usize,
    pub formula_count: usize,
    pub error_count: usize,
    pub errors: Vec<FormulaErrorEntry>,
    pub formulas: Vec<FormulaCellResult>,
    pub recalculated_out: Option<String>,
}

#[derive(Debug, Clone)]
enum CachedCellVal {
    Number(f64),
    String(String),
    Boolean(bool),
    Error(String),
}

/// Evaluates all formulas in an `.xlsx` workbook via IronCalc, audits every cell for Excel error
/// values (`#REF!`, `#DIV/0!`, `#VALUE!`, `#NAME?`, `#N/A`, `#NUM!`, `#NULL!`, etc.), and
/// optionally writes a recalculated `.xlsx` by patching cached `<v>` values directly into the
/// original OOXML package so charts, drawings, autofilters, and styles are preserved intact.
pub fn eval_xlsx(path: &Path, out_path: Option<&Path>) -> Result<XlsxEvalReport, String> {
    let bytes = read_bounded_file(path)?;
    SafeZip::validate_zip_bounds(&bytes)?;
    let name = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("workbook");
    eval_xlsx_bytes(&bytes, name, out_path)
}

pub fn eval_xlsx_bytes(
    bytes: &[u8],
    name: &str,
    out_path: Option<&Path>,
) -> Result<XlsxEvalReport, String> {
    let workbook = load_from_xlsx_bytes(bytes, name, "en", "UTC")
        .map_err(|e| format!("IronCalc failed to load workbook '{name}': {e}"))?;
    let mut model = Model::from_workbook(workbook, "en")
        .map_err(|e| format!("IronCalc failed to initialize model: {e}"))?;

    model.evaluate();

    let sheet_props = model.get_worksheets_properties();
    let sheet_names: Vec<String> = sheet_props.iter().map(|s| s.name.clone()).collect();

    let mut cells = model.get_all_cells();
    cells.sort_by_key(|c| (c.index, c.row, c.column));

    let mut errors = Vec::new();
    let mut formulas = Vec::new();
    let mut cached_by_sheet: HashMap<String, HashMap<String, CachedCellVal>> = HashMap::new();
    let total_cells = cells.len();

    for c in cells {
        let sheet_name = sheet_names
            .get(c.index as usize)
            .cloned()
            .unwrap_or_else(|| format!("Sheet{}", c.index + 1));
        let col_str = number_to_column(c.column).unwrap_or_else(|| format!("C{}", c.column));
        let cell_ref = format!("{col_str}{}", c.row);

        let formula = model
            .get_cell_formula(c.index, c.row, c.column)
            .unwrap_or(None);
        let cell_type = model
            .get_cell_type(c.index, c.row, c.column)
            .unwrap_or(CellType::Text);
        let formatted = model
            .get_formatted_cell_value(c.index, c.row, c.column)
            .unwrap_or_default();
        let raw_value = model
            .get_cell_value_by_index(c.index, c.row, c.column)
            .unwrap_or(CellValue::None);

        let is_error = matches!(cell_type, CellType::ErrorValue);
        if is_error {
            errors.push(FormulaErrorEntry {
                sheet: sheet_name.clone(),
                cell: cell_ref.clone(),
                formula: formula.clone(),
                error: if formatted.is_empty() {
                    "#ERROR!".to_string()
                } else {
                    formatted.clone()
                },
            });
        }

        if let Some(expr) = formula {
            let cached = if is_error {
                CachedCellVal::Error(if formatted.is_empty() {
                    "#ERROR!".to_string()
                } else {
                    formatted.clone()
                })
            } else {
                match &raw_value {
                    CellValue::Number(n) => CachedCellVal::Number(*n),
                    CellValue::Boolean(b) => CachedCellVal::Boolean(*b),
                    CellValue::String(s) => CachedCellVal::String(s.clone()),
                    CellValue::None => CachedCellVal::String(String::new()),
                }
            };
            cached_by_sheet
                .entry(sheet_name.clone())
                .or_default()
                .insert(cell_ref.clone(), cached);

            formulas.push(FormulaCellResult {
                sheet: sheet_name,
                cell: cell_ref,
                formula: expr,
                value: cell_value_to_json(&raw_value),
                formatted,
                is_error,
            });
        }
    }

    let mut recalculated_out = None;
    if let Some(dest) = out_path {
        let patched = patch_xlsx_cached_values(bytes, &cached_by_sheet)?;
        atomic_write(dest, &patched)?;
        recalculated_out = Some(dest.display().to_string());
    }

    Ok(XlsxEvalReport {
        sheets: sheet_names,
        total_cells,
        formula_count: formulas.len(),
        error_count: errors.len(),
        errors,
        formulas,
        recalculated_out,
    })
}

/// Preserves every part of the original `.xlsx` (charts, drawings, autofilters, themes, styles,
/// relationships) byte-for-byte while patching ONLY the evaluated `<v>` cached values of formula
/// cells in their worksheet XML entries.
fn patch_xlsx_cached_values(
    original_bytes: &[u8],
    cached_by_sheet: &HashMap<String, HashMap<String, CachedCellVal>>,
) -> Result<Vec<u8>, String> {
    let sheet_paths = resolve_sheet_xml_paths(original_bytes)?;
    let mut path_to_updates: HashMap<String, &HashMap<String, CachedCellVal>> = HashMap::new();
    for (sheet_name, zip_path) in &sheet_paths {
        if let Some(updates) = cached_by_sheet.get(sheet_name)
            && !updates.is_empty()
        {
            path_to_updates.insert(zip_path.clone(), updates);
        }
    }

    let mut reader = ZipArchive::new(Cursor::new(original_bytes))
        .map_err(|e| format!("cannot reopen xlsx archive for patching: {e}"))?;
    let mut writer = ZipWriter::new(Cursor::new(Vec::with_capacity(original_bytes.len())));
    let opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);

    for i in 0..reader.len() {
        let mut entry = reader
            .by_index(i)
            .map_err(|e| format!("cannot read xlsx archive entry {i}: {e}"))?;
        let name = entry
            .name()
            .map_err(|e| format!("invalid xlsx entry name at index {i}: {e}"))?
            .into_owned();
        if entry.is_dir() {
            continue;
        }
        let mut raw = Vec::new();
        entry
            .read_to_end(&mut raw)
            .map_err(|e| format!("cannot read entry '{name}': {e}"))?;

        writer
            .start_file(&name, opts)
            .map_err(|e| format!("cannot write entry '{name}': {e}"))?;

        if let Some(updates) = path_to_updates.get(&name) {
            let xml = String::from_utf8(raw)
                .map_err(|e| format!("worksheet '{name}' is not UTF-8: {e}"))?;
            let patched_xml = patch_worksheet_xml(&xml, updates);
            writer
                .write_all(patched_xml.as_bytes())
                .map_err(|e| format!("cannot write patched worksheet '{name}': {e}"))?;
        } else {
            writer
                .write_all(&raw)
                .map_err(|e| format!("cannot copy entry '{name}': {e}"))?;
        }
    }

    let out = writer
        .finish()
        .map_err(|e| format!("failed to finalize patched xlsx: {e}"))?
        .into_inner();
    Ok(out)
}

fn resolve_sheet_xml_paths(bytes: &[u8]) -> Result<HashMap<String, String>, String> {
    let mut zip = SafeZip::open(bytes)?;
    let mut rel_targets: HashMap<String, String> = HashMap::new();
    if let Some(rels_xml) = zip.read_string("xl/_rels/workbook.xml.rels")? {
        let mut r = Reader::from_str(&rels_xml);
        loop {
            match r.read_event() {
                Ok(Event::Start(ref e)) | Ok(Event::Empty(ref e)) => {
                    if local_name(e.name().as_ref()) == "Relationship"
                        && let (Some(id), Some(target)) = (attr_val(e, "Id"), attr_val(e, "Target"))
                    {
                        let norm = target.trim_start_matches('/');
                        let full = if norm.starts_with("xl/") {
                            norm.to_string()
                        } else {
                            format!("xl/{norm}")
                        };
                        rel_targets.insert(id, full);
                    }
                }
                Ok(Event::Eof) | Err(_) => break,
                _ => {}
            }
        }
    }

    let mut out = HashMap::new();
    if let Some(wb_xml) = zip.read_string("xl/workbook.xml")? {
        let mut r = Reader::from_str(&wb_xml);
        loop {
            match r.read_event() {
                Ok(Event::Start(ref e)) | Ok(Event::Empty(ref e)) => {
                    if local_name(e.name().as_ref()) == "sheet"
                        && let (Some(name), Some(rid)) =
                            (attr_val(e, "name"), attr_val_prefixed(e, "r:id"))
                        && let Some(target) = rel_targets.get(&rid)
                    {
                        out.insert(name, target.clone());
                    }
                }
                Ok(Event::Eof) | Err(_) => break,
                _ => {}
            }
        }
    }
    Ok(out)
}

/// Updates cached `<v>` (and `t=` type attribute) inside `<c r="...">...</c>` elements whose
/// cell reference appears in `updates` and contains a formula `<f>`.
fn patch_worksheet_xml(xml: &str, updates: &HashMap<String, CachedCellVal>) -> String {
    let mut out = String::with_capacity(xml.len() + updates.len() * 24);
    let mut pos = 0;

    while let Some(rel_start) = find_cell_start(&xml[pos..]) {
        let start = pos + rel_start;
        out.push_str(&xml[pos..start]);

        let Some(open_end_rel) = xml[start..].find('>') else {
            out.push_str(&xml[start..]);
            return out;
        };
        let open_end = start + open_end_rel;
        let open_tag = &xml[start..=open_end];

        // Self-closing <c .../> cannot hold a formula
        if open_tag.ends_with("/>") {
            out.push_str(open_tag);
            pos = open_end + 1;
            continue;
        }

        let Some(close_rel) = xml[open_end + 1..].find("</c>") else {
            out.push_str(&xml[start..]);
            return out;
        };
        let close_start = open_end + 1 + close_rel;
        let close_end = close_start + 4;
        let inner = &xml[open_end + 1..close_start];

        let cell_ref = extract_r_attr(open_tag);
        if let Some(r) = cell_ref
            && let Some(cached) = updates.get(r)
            && (inner.contains("<f>") || inner.contains("<f "))
        {
            let (new_type, val_str) = match cached {
                CachedCellVal::Number(n) => (None, format_excel_number(*n)),
                CachedCellVal::Boolean(b) => (Some("b"), if *b { "1" } else { "0" }.to_string()),
                CachedCellVal::String(s) => (Some("str"), escape_xml(s)),
                CachedCellVal::Error(e) => (Some("e"), escape_xml(e)),
            };
            let patched_open = rewrite_type_attr(open_tag, new_type);
            let patched_inner = replace_or_append_v(inner, &val_str);
            out.push_str(&patched_open);
            out.push_str(&patched_inner);
            out.push_str("</c>");
        } else {
            out.push_str(&xml[start..close_end]);
        }
        pos = close_end;
    }

    out.push_str(&xml[pos..]);
    out
}

fn find_cell_start(haystack: &str) -> Option<usize> {
    let bytes = haystack.as_bytes();
    let mut i = 0;
    while i + 2 < bytes.len() {
        if bytes[i] == b'<' && bytes[i + 1] == b'c' && matches!(bytes[i + 2], b' ' | b'>' | b'/') {
            return Some(i);
        }
        i += 1;
    }
    None
}

fn extract_r_attr(open_tag: &str) -> Option<&str> {
    let needle = " r=\"";
    let idx = open_tag.find(needle)?;
    let rest = &open_tag[idx + needle.len()..];
    let end = rest.find('"')?;
    Some(&rest[..end])
}

fn rewrite_type_attr(open_tag: &str, new_type: Option<&str>) -> String {
    let stripped = if let Some(idx) = open_tag.find(" t=\"") {
        let after = &open_tag[idx + 4..];
        if let Some(end_q) = after.find('"') {
            format!("{}{}", &open_tag[..idx], &after[end_q + 1..])
        } else {
            open_tag.to_string()
        }
    } else {
        open_tag.to_string()
    };
    match new_type {
        Some(t) => {
            let trimmed = stripped.strip_suffix('>').unwrap_or(&stripped);
            format!("{trimmed} t=\"{t}\">")
        }
        None => stripped,
    }
}

fn replace_or_append_v(inner: &str, val_xml: &str) -> String {
    let v_elem = format!("<v>{val_xml}</v>");
    if let Some(v_start) = inner.find("<v>").or_else(|| inner.find("<v "))
        && let Some(v_end_rel) = inner[v_start..].find("</v>")
    {
        let v_end = v_start + v_end_rel + 4;
        return format!("{}{v_elem}{}", &inner[..v_start], &inner[v_end..]);
    }
    if let Some(v_start) = inner.find("<v/>") {
        return format!("{}{v_elem}{}", &inner[..v_start], &inner[v_start + 4..]);
    }
    if let Some(f_end) = inner.find("</f>") {
        let insert_at = f_end + 4;
        return format!("{}{v_elem}{}", &inner[..insert_at], &inner[insert_at..]);
    }
    format!("{inner}{v_elem}")
}

fn format_excel_number(n: f64) -> String {
    if !n.is_finite() {
        return "0".to_string();
    }
    if n.fract() == 0.0 && n.abs() <= 9_007_199_254_740_991.0 {
        format!("{}", n as i64)
    } else {
        format!("{n}")
    }
}

fn cell_value_to_json(v: &CellValue) -> Value {
    match v {
        CellValue::None => Value::Null,
        CellValue::String(s) => Value::String(s.clone()),
        CellValue::Number(n) => {
            if n.is_finite() {
                json!(n)
            } else {
                Value::String(n.to_string())
            }
        }
        CellValue::Boolean(b) => Value::Bool(*b),
    }
}
