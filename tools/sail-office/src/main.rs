use std::path::PathBuf;
use std::process::ExitCode;

use clap::{Parser, Subcommand, ValueEnum};
use serde::Serialize;
use serde_json::json;

use sail_office::docx::{DocxSpec, build_docx, build_docx_from_markdown, read_docx};
use sail_office::inspect::inspect_file;
use sail_office::pdf::{PdfSpec, build_pdf, build_pdf_from_markdown, read_pdf};
use sail_office::pptx::{DeckSpec, build_pptx, read_pptx};
use sail_office::safe_io::read_spec_input;
use sail_office::xlsx_build::{WorkbookSpec, build_xlsx};
use sail_office::xlsx_eval::eval_xlsx;
use sail_office::xlsx_read::{format_sheet_as_csv, format_sheet_as_markdown, read_spreadsheet};

const APP_VERSION: &str = match option_env!("SAIL_OFFICE_VERSION") {
    Some(v) if !v.is_empty() => v,
    _ => env!("CARGO_PKG_VERSION"),
};

#[derive(Parser)]
#[command(
    name = "sail-office",
    version = APP_VERSION,
    about = "Fast static Rust CLI for reading, building, recalculating, and inspecting Office & PDF artifacts."
)]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Print CLI version and supported formats as JSON.
    Version,
    /// Auto-detect and summarize any .xlsx, .xls, .ods, .csv, .docx, .pptx, or .pdf file.
    Inspect {
        file: PathBuf,
        #[arg(long, default_value_t = 12_000)]
        max_chars: usize,
    },
    /// Spreadsheet operations (.xlsx, .xls, .ods, .csv).
    Xlsx {
        #[command(subcommand)]
        action: XlsxCmd,
    },
    /// Word document operations (.docx).
    Docx {
        #[command(subcommand)]
        action: DocxCmd,
    },
    /// Presentation operations (.pptx).
    Pptx {
        #[command(subcommand)]
        action: PptxCmd,
    },
    /// PDF operations (.pdf).
    Pdf {
        #[command(subcommand)]
        action: PdfCmd,
    },
}

#[derive(Clone, Copy, ValueEnum)]
enum SheetFormat {
    Json,
    Md,
    Csv,
}

#[derive(Clone, Copy, ValueEnum)]
enum DocFormat {
    Json,
    Md,
}

#[derive(Subcommand)]
enum XlsxCmd {
    /// Read typed cells from a spreadsheet (.xlsx, .xls, .ods, .csv).
    Read {
        file: PathBuf,
        #[arg(long)]
        sheet: Option<String>,
        #[arg(long)]
        range: Option<String>,
        #[arg(long, value_enum, default_value_t = SheetFormat::Json)]
        format: SheetFormat,
        #[arg(long, default_value_t = 500)]
        max_rows: usize,
    },
    /// Recalculate formulas with IronCalc and audit for #REF!/#DIV/0!/#VALUE!/#NAME?/#N/A errors.
    Eval {
        file: PathBuf,
        #[arg(long)]
        out: Option<PathBuf>,
        /// Exit 0 even when formula errors are detected (default exits 2 on formula errors).
        #[arg(long)]
        allow_errors: bool,
    },
    /// Build a styled .xlsx workbook from a JSON spec (path or '-' for stdin).
    Build {
        #[arg(long)]
        spec: String,
        #[arg(long)]
        out: PathBuf,
        /// Run IronCalc formula evaluation and audit immediately after building.
        #[arg(long)]
        eval: bool,
    },
}

#[derive(Subcommand)]
enum DocxCmd {
    /// Extract headings, paragraphs, tables, and Markdown from a .docx file.
    Read {
        file: PathBuf,
        #[arg(long, value_enum, default_value_t = DocFormat::Json)]
        format: DocFormat,
    },
    /// Build a styled .docx file from a JSON spec (--spec) or Markdown (--markdown).
    Build {
        #[arg(long, conflicts_with = "markdown")]
        spec: Option<String>,
        #[arg(long, conflicts_with = "spec")]
        markdown: Option<String>,
        #[arg(long)]
        title: Option<String>,
        #[arg(long)]
        author: Option<String>,
        #[arg(long)]
        out: PathBuf,
    },
}

#[derive(Subcommand)]
enum PptxCmd {
    /// Extract slide text, tables, and speaker notes from a .pptx file.
    Read {
        file: PathBuf,
        #[arg(long, value_enum, default_value_t = DocFormat::Json)]
        format: DocFormat,
    },
    /// Build a themed 16:9 .pptx deck from a JSON spec (path or '-' for stdin).
    Build {
        #[arg(long)]
        spec: String,
        #[arg(long)]
        out: PathBuf,
    },
}

#[derive(Subcommand)]
enum PdfCmd {
    /// Extract metadata and per-page text from a .pdf file.
    Read {
        file: PathBuf,
        #[arg(long)]
        pages: Option<String>,
        #[arg(long, value_enum, default_value_t = DocFormat::Json)]
        format: DocFormat,
    },
    /// Build a clean multi-page .pdf from a JSON spec (--spec) or Markdown (--markdown).
    Build {
        #[arg(long, conflicts_with = "markdown")]
        spec: Option<String>,
        #[arg(long, conflicts_with = "spec")]
        markdown: Option<String>,
        #[arg(long)]
        title: Option<String>,
        #[arg(long)]
        author: Option<String>,
        #[arg(long)]
        out: PathBuf,
    },
}

#[derive(Serialize)]
struct OkEnvelope<T: Serialize> {
    ok: bool,
    data: T,
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    match run(cli) {
        Ok(code) => code,
        Err(msg) => {
            eprintln!("{}", json!({ "ok": false, "error": msg }));
            ExitCode::from(1)
        }
    }
}

fn print_ok<T: Serialize>(data: T) -> Result<ExitCode, String> {
    let out = serde_json::to_string(&OkEnvelope { ok: true, data })
        .map_err(|e| format!("JSON serialization error: {e}"))?;
    println!("{out}");
    Ok(ExitCode::SUCCESS)
}

fn run(cli: Cli) -> Result<ExitCode, String> {
    match cli.command {
        Commands::Version => print_ok(json!({
            "name": env!("CARGO_PKG_NAME"),
            "version": APP_VERSION,
            "formats": ["xlsx", "xls", "ods", "csv", "docx", "pptx", "pdf"],
        })),
        Commands::Inspect { file, max_chars } => {
            let result = inspect_file(&file, max_chars)?;
            print_ok(result)
        }
        Commands::Xlsx { action } => match action {
            XlsxCmd::Read {
                file,
                sheet,
                range,
                format,
                max_rows,
            } => {
                let wb = read_spreadsheet(&file, sheet.as_deref(), range.as_deref(), max_rows)?;
                match format {
                    SheetFormat::Json => print_ok(wb),
                    SheetFormat::Md => {
                        for s in &wb.data {
                            print!("{}", format_sheet_as_markdown(s));
                        }
                        Ok(ExitCode::SUCCESS)
                    }
                    SheetFormat::Csv => {
                        let first = wb
                            .data
                            .first()
                            .ok_or_else(|| "workbook contains no sheets".to_string())?;
                        print!("{}", format_sheet_as_csv(first)?);
                        Ok(ExitCode::SUCCESS)
                    }
                }
            }
            XlsxCmd::Eval {
                file,
                out,
                allow_errors,
            } => {
                let report = eval_xlsx(&file, out.as_deref())?;
                let has_errors = report.error_count > 0;
                let json_out = serde_json::to_string(&json!({
                    "ok": !has_errors,
                    "data": report,
                }))
                .map_err(|e| format!("JSON serialization error: {e}"))?;
                println!("{json_out}");
                if has_errors && !allow_errors {
                    Ok(ExitCode::from(2))
                } else {
                    Ok(ExitCode::SUCCESS)
                }
            }
            XlsxCmd::Build { spec, out, eval } => {
                let raw = read_spec_input(&spec)?;
                let parsed: WorkbookSpec = serde_json::from_str(&raw)
                    .map_err(|e| format!("invalid xlsx spec JSON: {e}"))?;
                let built = build_xlsx(&parsed, &out)?;
                if eval {
                    let report = eval_xlsx(&out, Some(&out))?;
                    let has_errors = report.error_count > 0;
                    let json_out = serde_json::to_string(&json!({
                        "ok": !has_errors,
                        "data": { "build": built, "eval": report },
                    }))
                    .map_err(|e| format!("JSON serialization error: {e}"))?;
                    println!("{json_out}");
                    if has_errors {
                        return Ok(ExitCode::from(2));
                    }
                    return Ok(ExitCode::SUCCESS);
                }
                print_ok(built)
            }
        },
        Commands::Docx { action } => match action {
            DocxCmd::Read { file, format } => {
                let doc = read_docx(&file)?;
                match format {
                    DocFormat::Json => print_ok(doc),
                    DocFormat::Md => {
                        println!("{}", doc.markdown);
                        Ok(ExitCode::SUCCESS)
                    }
                }
            }
            DocxCmd::Build {
                spec,
                markdown,
                title,
                author,
                out,
            } => {
                let res = if let Some(spec_path) = spec {
                    let raw = read_spec_input(&spec_path)?;
                    let parsed: DocxSpec = serde_json::from_str(&raw)
                        .map_err(|e| format!("invalid docx spec JSON: {e}"))?;
                    build_docx(&parsed, &out)?
                } else if let Some(md_path) = markdown {
                    let md = read_spec_input(&md_path)?;
                    build_docx_from_markdown(&md, title, author, &out)?
                } else {
                    return Err("either --spec or --markdown is required".to_string());
                };
                print_ok(res)
            }
        },
        Commands::Pptx { action } => match action {
            PptxCmd::Read { file, format } => {
                let deck = read_pptx(&file)?;
                match format {
                    DocFormat::Json => print_ok(deck),
                    DocFormat::Md => {
                        println!("{}", deck.markdown);
                        Ok(ExitCode::SUCCESS)
                    }
                }
            }
            PptxCmd::Build { spec, out } => {
                let raw = read_spec_input(&spec)?;
                let parsed: DeckSpec = serde_json::from_str(&raw)
                    .map_err(|e| format!("invalid pptx spec JSON: {e}"))?;
                let res = build_pptx(&parsed, &out)?;
                print_ok(res)
            }
        },
        Commands::Pdf { action } => match action {
            PdfCmd::Read {
                file,
                pages,
                format,
            } => {
                let doc = read_pdf(&file, pages.as_deref())?;
                match format {
                    DocFormat::Json => print_ok(doc),
                    DocFormat::Md => {
                        println!("{}", doc.markdown);
                        Ok(ExitCode::SUCCESS)
                    }
                }
            }
            PdfCmd::Build {
                spec,
                markdown,
                title,
                author,
                out,
            } => {
                let res = if let Some(spec_path) = spec {
                    let raw = read_spec_input(&spec_path)?;
                    let parsed: PdfSpec = serde_json::from_str(&raw)
                        .map_err(|e| format!("invalid pdf spec JSON: {e}"))?;
                    build_pdf(&parsed, &out)?
                } else if let Some(md_path) = markdown {
                    let md = read_spec_input(&md_path)?;
                    build_pdf_from_markdown(&md, title, author, &out)?
                } else {
                    return Err("either --spec or --markdown is required".to_string());
                };
                print_ok(res)
            }
        },
    }
}
