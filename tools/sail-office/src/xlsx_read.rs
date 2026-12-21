use std::io::Cursor;
use std::path::Path;

use calamine::{Data, Reader, open_workbook_auto_from_rs};
use serde::Serialize;
use serde_json::{Value, json};

use crate::safe_io::{
    FileFormat, SafeZip, col_to_letters, detect_format, escape_md_cell, parse_a1_range,
    read_bounded_file,
};

/// Hard ceiling on total cells materialized into memory per read call (OOM defense).
pub const MAX_READ_CELLS: usize = 100_000;

#[derive(Debug, Serialize)]
pub struct SheetSummary {
    pub name: String,
    pub rows: usize,
    pub cols: usize,
}

#[derive(Debug, Serialize)]
pub struct SheetData {
    pub sheet: String,
    pub total_rows: usize,
    pub total_cols: usize,
    pub truncated: bool,
    pub range: Option<String>,
    pub rows: Vec<Vec<Value>>,
}

#[derive(Debug, Serialize)]
pub struct WorkbookReadResult {
    pub format: String,
    pub sheets: Vec<SheetSummary>,
    pub data: Vec<SheetData>,
}

pub fn read_spreadsheet(
    path: &Path,
    sheet_selector: Option<&str>,
    range_filter: Option<&str>,
    max_rows: usize,
) -> Result<WorkbookReadResult, String> {
    let bytes = read_bounded_file(path)?;
    let fmt = detect_format(path, &bytes)?;
    read_spreadsheet_bytes(path, &bytes, fmt, sheet_selector, range_filter, max_rows)
}

pub fn read_spreadsheet_bytes(
    path: &Path,
    bytes: &[u8],
    fmt: FileFormat,
    sheet_selector: Option<&str>,
    range_filter: Option<&str>,
    max_rows: usize,
) -> Result<WorkbookReadResult, String> {
    let bounds = match range_filter {
        Some(r) => Some(parse_a1_range(r)?),
        None => None,
    };
    let effective_max = max_rows.max(1);

    if fmt == FileFormat::Csv {
        return read_csv(path, bytes, bounds, effective_max, range_filter);
    }

    if matches!(fmt, FileFormat::Xlsx | FileFormat::Ods) {
        SafeZip::validate_zip_bounds(bytes)?;
    }

    let mut workbook = open_workbook_auto_from_rs(Cursor::new(bytes))
        .map_err(|e| format!("cannot open spreadsheet '{}': {e}", path.display()))?;
    let sheet_names = workbook.sheet_names();

    let selected_indices: Vec<usize> = match sheet_selector {
        None => (0..sheet_names.len()).collect(),
        Some(sel) => {
            if let Some(pos) = sheet_names.iter().position(|n| n == sel) {
                vec![pos]
            } else if let Ok(idx) = sel.parse::<usize>() {
                if idx < sheet_names.len() {
                    vec![idx]
                } else {
                    return Err(format!(
                        "sheet index {idx} out of bounds (workbook has {} sheets)",
                        sheet_names.len()
                    ));
                }
            } else {
                return Err(format!(
                    "sheet '{sel}' not found; available sheets: {}",
                    sheet_names.join(", ")
                ));
            }
        }
    };

    let mut summaries = Vec::with_capacity(sheet_names.len());
    let mut data_out = Vec::with_capacity(selected_indices.len());
    let mut remaining_cells = MAX_READ_CELLS;

    for (idx, name) in sheet_names.iter().enumerate() {
        let range = workbook
            .worksheet_range(name)
            .map_err(|e| format!("cannot read sheet '{name}': {e}"))?;
        let (total_rows, total_cols) = range.get_size();
        summaries.push(SheetSummary {
            name: name.clone(),
            rows: total_rows,
            cols: total_cols,
        });

        if !selected_indices.contains(&idx) {
            continue;
        }

        let (rows, truncated, used_cells) =
            extract_range_rows(&range, bounds, effective_max, remaining_cells);
        remaining_cells = remaining_cells.saturating_sub(used_cells);
        data_out.push(SheetData {
            sheet: name.clone(),
            total_rows,
            total_cols,
            truncated,
            range: range_filter.map(str::to_string),
            rows,
        });
    }

    Ok(WorkbookReadResult {
        format: fmt.as_str().to_string(),
        sheets: summaries,
        data: data_out,
    })
}

fn read_csv(
    path: &Path,
    bytes: &[u8],
    bounds: Option<(u32, u32, u32, u32)>,
    max_rows: usize,
    range_filter: Option<&str>,
) -> Result<WorkbookReadResult, String> {
    let delimiter = if path
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("tsv"))
    {
        b'\t'
    } else {
        b','
    };
    let mut reader = csv::ReaderBuilder::new()
        .has_headers(false)
        .flexible(true)
        .delimiter(delimiter)
        .from_reader(Cursor::new(bytes));

    let mut all_rows: Vec<Vec<Value>> = Vec::new();
    let mut max_cols = 0usize;
    let mut total_rows = 0usize;
    let mut truncated = false;
    let mut cell_count = 0usize;

    for rec in reader.records() {
        let record = rec.map_err(|e| format!("CSV parse error in '{}': {e}", path.display()))?;
        let row_idx = total_rows as u32;
        total_rows += 1;
        max_cols = max_cols.max(record.len());

        if let Some((r1, c1, r2, c2)) = bounds {
            if row_idx < r1 || row_idx > r2 {
                continue;
            }
            if all_rows.len() >= max_rows || cell_count >= MAX_READ_CELLS {
                truncated = true;
                continue;
            }
            let c1_usize = c1 as usize;
            if c1_usize >= record.len() {
                all_rows.push(Vec::new());
                continue;
            }
            let clipped_end = (c2 as usize).min(record.len().saturating_sub(1));
            let width = clipped_end.saturating_sub(c1_usize) + 1;
            if cell_count.saturating_add(width) > MAX_READ_CELLS {
                truncated = true;
                continue;
            }
            let mut row_vals = Vec::with_capacity(width);
            for c in c1_usize..=clipped_end {
                let cell = record.get(c).unwrap_or("");
                row_vals.push(parse_csv_scalar(cell));
            }
            cell_count += row_vals.len();
            all_rows.push(row_vals);
        } else {
            if all_rows.len() >= max_rows
                || cell_count.saturating_add(record.len()) > MAX_READ_CELLS
            {
                truncated = true;
                continue;
            }
            let row_vals: Vec<Value> = record.iter().map(parse_csv_scalar).collect();
            cell_count += row_vals.len();
            all_rows.push(row_vals);
        }
    }

    let sheet_name = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Sheet1")
        .to_string();

    Ok(WorkbookReadResult {
        format: FileFormat::Csv.as_str().to_string(),
        sheets: vec![SheetSummary {
            name: sheet_name.clone(),
            rows: total_rows,
            cols: max_cols,
        }],
        data: vec![SheetData {
            sheet: sheet_name,
            total_rows,
            total_cols: max_cols,
            truncated,
            range: range_filter.map(str::to_string),
            rows: all_rows,
        }],
    })
}

fn parse_csv_scalar(raw: &str) -> Value {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Value::Null;
    }
    if trimmed.eq_ignore_ascii_case("true") {
        return Value::Bool(true);
    }
    if trimmed.eq_ignore_ascii_case("false") {
        return Value::Bool(false);
    }
    // Preserve leading-zero identifiers like ZIP codes ("02138") as strings
    let has_leading_zero =
        trimmed.len() > 1 && trimmed.starts_with('0') && !trimmed.starts_with("0.");
    if !has_leading_zero {
        if let Ok(i) = trimmed.parse::<i64>() {
            return json!(i);
        }
        if let Ok(f) = trimmed.parse::<f64>()
            && f.is_finite()
        {
            return json!(f);
        }
    }
    Value::String(raw.to_string())
}

fn extract_range_rows(
    range: &calamine::Range<Data>,
    bounds: Option<(u32, u32, u32, u32)>,
    max_rows: usize,
    cell_budget: usize,
) -> (Vec<Vec<Value>>, bool, usize) {
    let Some((start_r, start_c)) = range.start() else {
        return (Vec::new(), false, 0);
    };
    let Some((end_r, end_c)) = range.end() else {
        return (Vec::new(), false, 0);
    };

    let (r1, c1, r2, c2) = match bounds {
        Some((br1, bc1, br2, bc2)) => {
            if br1 > end_r || bc1 > end_c || br2 < start_r || bc2 < start_c {
                return (Vec::new(), false, 0);
            }
            (
                br1.max(start_r),
                bc1.max(start_c),
                br2.min(end_r),
                bc2.min(end_c),
            )
        }
        None => (start_r, start_c, end_r, end_c),
    };

    let width = (c2.saturating_sub(c1) + 1) as usize;
    let mut out = Vec::new();
    let mut truncated = false;
    let mut used_cells = 0usize;

    for r in r1..=r2 {
        if out.len() >= max_rows || used_cells.saturating_add(width) > cell_budget {
            truncated = true;
            break;
        }
        let mut row = Vec::with_capacity(width);
        for c in c1..=c2 {
            let val = range
                .get_value((r, c))
                .map(calamine_cell_to_json)
                .unwrap_or(Value::Null);
            row.push(val);
        }
        used_cells += row.len();
        out.push(row);
    }
    (out, truncated, used_cells)
}

fn calamine_cell_to_json(cell: &Data) -> Value {
    match cell {
        Data::Empty => Value::Null,
        Data::String(s) => Value::String(s.clone()),
        Data::Int(i) => json!(i),
        Data::Float(f) => {
            if f.is_finite() {
                if f.fract() == 0.0 && f.abs() <= 9_007_199_254_740_991.0 {
                    json!(*f as i64)
                } else {
                    json!(f)
                }
            } else {
                Value::String(f.to_string())
            }
        }
        Data::Bool(b) => Value::Bool(*b),
        Data::DateTime(dt) => {
            if let Some(naive) = dt.as_datetime() {
                Value::String(naive.format("%Y-%m-%dT%H:%M:%S").to_string())
            } else {
                json!(dt.as_f64())
            }
        }
        Data::DateTimeIso(s) | Data::DurationIso(s) => Value::String(s.clone()),
        Data::Error(e) => Value::String(format!("{e}")),
    }
}

pub fn format_sheet_as_markdown(data: &SheetData) -> String {
    let mut out = String::new();
    out.push_str(&format!(
        "## {} ({}x{})\n\n",
        data.sheet, data.total_rows, data.total_cols
    ));
    if data.rows.is_empty() {
        out.push_str("_(empty)_\n");
        return out;
    }
    let width = data.rows.iter().map(Vec::len).max().unwrap_or(0);
    if width == 0 {
        out.push_str("_(empty)_\n");
        return out;
    }
    let header_cells: Vec<String> = (0..width)
        .map(|i| {
            let val = data.rows[0]
                .get(i)
                .map(value_to_display)
                .unwrap_or_default();
            if val.is_empty() {
                col_to_letters(i as u32)
            } else {
                escape_md_cell(&val)
            }
        })
        .collect();
    out.push_str("| ");
    out.push_str(&header_cells.join(" | "));
    out.push_str(" |\n|");
    for _ in 0..width {
        out.push_str(" --- |");
    }
    out.push('\n');

    for row in data.rows.iter().skip(1) {
        out.push_str("| ");
        let cells: Vec<String> = (0..width)
            .map(|i| escape_md_cell(&row.get(i).map(value_to_display).unwrap_or_default()))
            .collect();
        out.push_str(&cells.join(" | "));
        out.push_str(" |\n");
    }
    if data.truncated {
        out.push_str("\n_(truncated)_\n");
    }
    out
}

pub fn format_sheet_as_csv(data: &SheetData) -> Result<String, String> {
    let mut wtr = csv::Writer::from_writer(Vec::new());
    for row in &data.rows {
        let cells: Vec<String> = row.iter().map(value_to_display).collect();
        wtr.write_record(&cells)
            .map_err(|e| format!("CSV serialization error: {e}"))?;
    }
    let bytes = wtr
        .into_inner()
        .map_err(|e| format!("CSV flush error: {e}"))?;
    String::from_utf8(bytes).map_err(|e| format!("CSV UTF-8 error: {e}"))
}

pub fn value_to_display(v: &Value) -> String {
    match v {
        Value::Null => String::new(),
        Value::Bool(b) => b.to_string(),
        Value::Number(n) => n.to_string(),
        Value::String(s) => s.clone(),
        other => other.to_string(),
    }
}
