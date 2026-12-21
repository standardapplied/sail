use std::path::Path;

use rust_xlsxwriter::{
    Chart, ChartType, Color, DocProperties, Format, FormatAlign, FormatBorder, Workbook, Worksheet,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::safe_io::{atomic_write, parse_a1_cell};

#[derive(Debug, Deserialize)]
pub struct WorkbookSpec {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub author: Option<String>,
    pub sheets: Vec<SheetSpec>,
}

#[derive(Debug, Deserialize)]
pub struct SheetSpec {
    pub name: String,
    #[serde(default)]
    pub headers: Vec<String>,
    #[serde(default)]
    pub rows: Vec<Vec<CellSpec>>,
    #[serde(default)]
    pub column_widths: Vec<f64>,
    #[serde(default)]
    pub column_formats: Vec<Option<String>>,
    #[serde(default)]
    pub freeze_rows: Option<u32>,
    #[serde(default)]
    pub freeze_cols: Option<u16>,
    #[serde(default)]
    pub autofilter: bool,
    #[serde(default = "default_true")]
    pub autofit: bool,
    #[serde(default)]
    pub charts: Vec<ChartSpec>,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Deserialize)]
#[serde(untagged)]
pub enum CellSpec {
    Detailed(DetailedCell),
    Plain(Value),
}

#[derive(Debug, Deserialize)]
pub struct DetailedCell {
    #[serde(default)]
    pub value: Option<Value>,
    #[serde(default)]
    pub formula: Option<String>,
    #[serde(default)]
    pub format: Option<String>,
    #[serde(default)]
    pub bold: bool,
    #[serde(default)]
    pub fill: Option<String>,
    #[serde(default)]
    pub font_color: Option<String>,
    #[serde(default)]
    pub align: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct ChartSpec {
    #[serde(rename = "type")]
    pub chart_type: String,
    #[serde(default)]
    pub title: Option<String>,
    pub categories: Option<String>,
    pub values: Vec<ChartSeriesSpec>,
    #[serde(default = "default_chart_anchor")]
    pub anchor: String,
    #[serde(default = "default_chart_width")]
    pub width: u32,
    #[serde(default = "default_chart_height")]
    pub height: u32,
}

fn default_chart_anchor() -> String {
    "F2".to_string()
}
fn default_chart_width() -> u32 {
    520
}
fn default_chart_height() -> u32 {
    320
}

#[derive(Debug, Deserialize)]
pub struct ChartSeriesSpec {
    #[serde(default)]
    pub name: Option<String>,
    pub range: String,
}

#[derive(Debug, Serialize)]
pub struct XlsxBuildResult {
    pub out: String,
    pub bytes: usize,
    pub sheets: Vec<String>,
    pub total_rows: usize,
    pub formula_count: usize,
}

pub fn build_xlsx(spec: &WorkbookSpec, out_path: &Path) -> Result<XlsxBuildResult, String> {
    if spec.sheets.is_empty() {
        return Err("workbook spec must contain at least one sheet".to_string());
    }

    let mut workbook = Workbook::new();
    if spec.title.is_some() || spec.author.is_some() {
        let mut props = DocProperties::new();
        if let Some(t) = &spec.title {
            props = props.set_title(t);
        }
        if let Some(a) = &spec.author {
            props = props.set_author(a);
        }
        workbook.set_properties(&props);
    }
    let header_format = Format::new()
        .set_bold()
        .set_font_color(Color::White)
        .set_background_color(Color::RGB(0x1E3A5F))
        .set_border_bottom(FormatBorder::Thin)
        .set_align(FormatAlign::Left);

    let mut sheet_names = Vec::with_capacity(spec.sheets.len());
    let mut total_rows = 0usize;
    let mut formula_count = 0usize;

    for sheet_spec in &spec.sheets {
        if sheet_spec.name.trim().is_empty() {
            return Err("sheet name must not be blank".to_string());
        }
        let ws = workbook.add_worksheet();
        ws.set_name(&sheet_spec.name)
            .map_err(|e| format!("invalid sheet name '{}': {e}", sheet_spec.name))?;
        sheet_names.push(sheet_spec.name.clone());

        let mut row_idx: u32 = 0;
        let mut max_col: u16 = 0;

        if !sheet_spec.headers.is_empty() {
            for (c, header) in sheet_spec.headers.iter().enumerate() {
                let col = u16::try_from(c).map_err(|_| "too many columns".to_string())?;
                ws.write_string_with_format(row_idx, col, header, &header_format)
                    .map_err(|e| format!("failed to write header: {e}"))?;
                max_col = max_col.max(col);
            }
            row_idx += 1;
            total_rows += 1;
        }

        for row in &sheet_spec.rows {
            for (c, cell) in row.iter().enumerate() {
                let col = u16::try_from(c).map_err(|_| "too many columns".to_string())?;
                max_col = max_col.max(col);
                let col_fmt = sheet_spec
                    .column_formats
                    .get(c)
                    .and_then(|opt| opt.as_deref());
                if write_cell(ws, row_idx, col, cell, col_fmt)? {
                    formula_count += 1;
                }
            }
            row_idx += 1;
            total_rows += 1;
        }

        if sheet_spec.autofilter && row_idx > 1 {
            ws.autofilter(0, 0, row_idx - 1, max_col)
                .map_err(|e| format!("failed to set autofilter: {e}"))?;
        }

        let freeze_r = sheet_spec
            .freeze_rows
            .unwrap_or(if sheet_spec.headers.is_empty() { 0 } else { 1 });
        let freeze_c = sheet_spec.freeze_cols.unwrap_or(0);
        if freeze_r > 0 || freeze_c > 0 {
            ws.set_freeze_panes(freeze_r, freeze_c)
                .map_err(|e| format!("failed to freeze panes: {e}"))?;
        }

        if sheet_spec.autofit {
            ws.autofit();
        }
        for (c, width) in sheet_spec.column_widths.iter().enumerate() {
            if *width > 0.0 {
                let col = u16::try_from(c).map_err(|_| "too many columns".to_string())?;
                ws.set_column_width(col, *width)
                    .map_err(|e| format!("failed to set column width: {e}"))?;
            }
        }

        for chart_spec in &sheet_spec.charts {
            add_chart(ws, &sheet_spec.name, chart_spec)?;
        }
    }

    let bytes = workbook
        .save_to_buffer()
        .map_err(|e| format!("failed to serialize xlsx workbook: {e}"))?;
    atomic_write(out_path, &bytes)?;

    Ok(XlsxBuildResult {
        out: out_path.display().to_string(),
        bytes: bytes.len(),
        sheets: sheet_names,
        total_rows,
        formula_count,
    })
}

fn write_cell(
    ws: &mut Worksheet,
    row: u32,
    col: u16,
    cell: &CellSpec,
    col_fmt: Option<&str>,
) -> Result<bool, String> {
    match cell {
        CellSpec::Plain(v) => {
            let fmt = build_format(col_fmt, false, None, None, None)?;
            write_value(ws, row, col, v, fmt.as_ref())
        }
        CellSpec::Detailed(d) => {
            let fmt_key = d.format.as_deref().or(col_fmt);
            let fmt = build_format(
                fmt_key,
                d.bold,
                d.fill.as_deref(),
                d.font_color.as_deref(),
                d.align.as_deref(),
            )?;
            if let Some(formula) = &d.formula {
                write_formula(ws, row, col, formula, fmt.as_ref())?;
                return Ok(true);
            }
            if let Some(v) = &d.value {
                return write_value(ws, row, col, v, fmt.as_ref());
            }
            Ok(false)
        }
    }
}

fn write_value(
    ws: &mut Worksheet,
    row: u32,
    col: u16,
    value: &Value,
    fmt: Option<&Format>,
) -> Result<bool, String> {
    match value {
        Value::Null => Ok(false),
        Value::Bool(b) => {
            if let Some(f) = fmt {
                ws.write_boolean_with_format(row, col, *b, f)
            } else {
                ws.write_boolean(row, col, *b)
            }
            .map_err(|e| format!("failed to write bool at ({row},{col}): {e}"))?;
            Ok(false)
        }
        Value::Number(n) => {
            let num = n
                .as_f64()
                .ok_or_else(|| format!("number at ({row},{col}) not representable as f64"))?;
            if let Some(f) = fmt {
                ws.write_number_with_format(row, col, num, f)
            } else {
                ws.write_number(row, col, num)
            }
            .map_err(|e| format!("failed to write number at ({row},{col}): {e}"))?;
            Ok(false)
        }
        Value::String(s) => {
            if s.starts_with('=') {
                write_formula(ws, row, col, s, fmt)?;
                return Ok(true);
            }
            if let Some(f) = fmt {
                ws.write_string_with_format(row, col, s, f)
            } else {
                ws.write_string(row, col, s)
            }
            .map_err(|e| format!("failed to write string at ({row},{col}): {e}"))?;
            Ok(false)
        }
        other => {
            let s = other.to_string();
            if let Some(f) = fmt {
                ws.write_string_with_format(row, col, &s, f)
            } else {
                ws.write_string(row, col, &s)
            }
            .map_err(|e| format!("failed to write cell at ({row},{col}): {e}"))?;
            Ok(false)
        }
    }
}

fn write_formula(
    ws: &mut Worksheet,
    row: u32,
    col: u16,
    formula: &str,
    fmt: Option<&Format>,
) -> Result<(), String> {
    let normalized = if formula.starts_with('=') {
        formula.to_string()
    } else {
        format!("={formula}")
    };
    if let Some(f) = fmt {
        ws.write_formula_with_format(row, col, normalized.as_str(), f)
    } else {
        ws.write_formula(row, col, normalized.as_str())
    }
    .map_err(|e| format!("failed to write formula '{normalized}' at ({row},{col}): {e}"))?;
    Ok(())
}

fn build_format(
    num_fmt: Option<&str>,
    bold: bool,
    fill: Option<&str>,
    font_color: Option<&str>,
    align: Option<&str>,
) -> Result<Option<Format>, String> {
    if num_fmt.is_none() && !bold && fill.is_none() && font_color.is_none() && align.is_none() {
        return Ok(None);
    }
    let mut fmt = Format::new();
    if bold {
        fmt = fmt.set_bold();
    }
    if let Some(code) = num_fmt {
        let resolved = match code {
            "currency" | "usd" => "$#,##0.00",
            "currency_int" => "$#,##0",
            "percent" | "pct" => "0.0%",
            "integer" | "int" => "#,##0",
            "decimal" => "#,##0.00",
            "date" => "yyyy-mm-dd",
            custom => custom,
        };
        fmt = fmt.set_num_format(resolved);
    }
    if let Some(hex) = fill {
        fmt = fmt.set_background_color(Color::RGB(parse_hex_rgb(hex)?));
    }
    if let Some(hex) = font_color {
        fmt = fmt.set_font_color(Color::RGB(parse_hex_rgb(hex)?));
    }
    if let Some(a) = align {
        fmt = match a.to_ascii_lowercase().as_str() {
            "left" => fmt.set_align(FormatAlign::Left),
            "center" => fmt.set_align(FormatAlign::Center),
            "right" => fmt.set_align(FormatAlign::Right),
            other => return Err(format!("unsupported align '{other}'")),
        };
    }
    Ok(Some(fmt))
}

fn parse_hex_rgb(hex: &str) -> Result<u32, String> {
    let trimmed = hex.trim().trim_start_matches('#');
    if trimmed.len() != 6 || !trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(format!("expected 6-digit hex color, got '{hex}'"));
    }
    u32::from_str_radix(trimmed, 16).map_err(|_| format!("invalid hex color '{hex}'"))
}

fn add_chart(ws: &mut Worksheet, sheet_name: &str, spec: &ChartSpec) -> Result<(), String> {
    let chart_type = match spec.chart_type.to_ascii_lowercase().as_str() {
        "column" => ChartType::Column,
        "bar" => ChartType::Bar,
        "line" => ChartType::Line,
        "pie" => ChartType::Pie,
        "scatter" => ChartType::Scatter,
        "area" => ChartType::Area,
        other => return Err(format!("unsupported chart type '{other}'")),
    };
    let mut chart = Chart::new(chart_type);
    if let Some(title) = &spec.title {
        chart.title().set_name(title);
    }
    if spec.values.is_empty() {
        return Err("chart spec must specify at least one values series".to_string());
    }
    for s in &spec.values {
        let series = chart.add_series();
        if let Some(name) = &s.name {
            series.set_name(name);
        }
        if let Some(cat) = &spec.categories {
            series.set_categories(qualify_range(sheet_name, cat).as_str());
        }
        series.set_values(qualify_range(sheet_name, &s.range).as_str());
    }
    chart.set_width(spec.width).set_height(spec.height);
    let (row, col) = parse_a1_cell(&spec.anchor)?;
    let col_u16 = u16::try_from(col).map_err(|_| "chart anchor column overflow".to_string())?;
    ws.insert_chart(row, col_u16, &chart)
        .map_err(|e| format!("failed to insert chart: {e}"))?;
    Ok(())
}

fn qualify_range(sheet_name: &str, range: &str) -> String {
    let trimmed = range.trim();
    if trimmed.contains('!') {
        if trimmed.starts_with('=') {
            trimmed.to_string()
        } else {
            format!("={trimmed}")
        }
    } else {
        let escaped = sheet_name.replace('\'', "''");
        format!("='{escaped}'!{trimmed}")
    }
}
