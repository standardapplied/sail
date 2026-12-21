/// Shared lightweight Markdown block & inline parser used by both `docx` and `pdf` builders.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Inline {
    Plain(String),
    Bold(String),
    Italic(String),
    Code(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DocBlock {
    Heading {
        level: u8,
        text: String,
    },
    Paragraph {
        runs: Vec<Inline>,
    },
    BulletList {
        items: Vec<Vec<Inline>>,
    },
    NumberedList {
        items: Vec<Vec<Inline>>,
    },
    Table {
        headers: Vec<String>,
        rows: Vec<Vec<String>>,
    },
    Callout {
        text: String,
    },
    CodeBlock {
        language: Option<String>,
        code: String,
    },
    HorizontalRule,
}

/// Parses Markdown text into structured document blocks.
pub fn parse_markdown(input: &str) -> Vec<DocBlock> {
    let lines: Vec<&str> = input.lines().collect();
    let mut blocks = Vec::new();
    let mut i = 0;

    while i < lines.len() {
        let trimmed = lines[i].trim();
        if trimmed.is_empty() {
            i += 1;
            continue;
        }

        // Fenced code block
        if let Some(rest) = trimmed.strip_prefix("```") {
            let lang = rest.trim();
            let language = if lang.is_empty() {
                None
            } else {
                Some(lang.to_string())
            };
            i += 1;
            let mut code_lines = Vec::new();
            while i < lines.len() && lines[i].trim() != "```" {
                code_lines.push(lines[i]);
                i += 1;
            }
            if i < lines.len() {
                i += 1;
            }
            blocks.push(DocBlock::CodeBlock {
                language,
                code: code_lines.join("\n"),
            });
            continue;
        }

        // Horizontal rule
        if is_horizontal_rule(trimmed) {
            blocks.push(DocBlock::HorizontalRule);
            i += 1;
            continue;
        }

        // ATX Heading
        if let Some((level, text)) = parse_heading(trimmed) {
            blocks.push(DocBlock::Heading { level, text });
            i += 1;
            continue;
        }

        // Blockquote / Callout
        if trimmed.starts_with('>') {
            let mut quote_lines = Vec::new();
            while i < lines.len() {
                let t = lines[i].trim();
                if let Some(rest) = t.strip_prefix('>') {
                    quote_lines.push(rest.trim_start());
                    i += 1;
                } else {
                    break;
                }
            }
            blocks.push(DocBlock::Callout {
                text: quote_lines.join("\n"),
            });
            continue;
        }

        // Markdown pipe table (header + separator row)
        if trimmed.contains('|') && i + 1 < lines.len() && is_table_separator(lines[i + 1].trim()) {
            let headers = split_table_row(trimmed);
            i += 2;
            let mut rows = Vec::new();
            while i < lines.len() {
                let row_trimmed = lines[i].trim();
                if row_trimmed.is_empty() || !row_trimmed.contains('|') {
                    break;
                }
                rows.push(split_table_row(row_trimmed));
                i += 1;
            }
            blocks.push(DocBlock::Table { headers, rows });
            continue;
        }

        // Bullet list
        if let Some(first_item) = strip_bullet(trimmed) {
            let mut items = vec![parse_inlines(first_item)];
            i += 1;
            while i < lines.len() {
                if let Some(item) = strip_bullet(lines[i].trim()) {
                    items.push(parse_inlines(item));
                    i += 1;
                } else {
                    break;
                }
            }
            blocks.push(DocBlock::BulletList { items });
            continue;
        }

        // Numbered list
        if let Some(first_item) = strip_numbered(trimmed) {
            let mut items = vec![parse_inlines(first_item)];
            i += 1;
            while i < lines.len() {
                if let Some(item) = strip_numbered(lines[i].trim()) {
                    items.push(parse_inlines(item));
                    i += 1;
                } else {
                    break;
                }
            }
            blocks.push(DocBlock::NumberedList { items });
            continue;
        }

        // Paragraph (accumulate consecutive plain lines)
        let mut para_lines = vec![trimmed];
        i += 1;
        while i < lines.len() {
            let next = lines[i].trim();
            if next.is_empty()
                || next.starts_with("```")
                || next.starts_with('>')
                || is_horizontal_rule(next)
                || parse_heading(next).is_some()
                || strip_bullet(next).is_some()
                || strip_numbered(next).is_some()
                || (next.contains('|')
                    && i + 1 < lines.len()
                    && is_table_separator(lines[i + 1].trim()))
            {
                break;
            }
            para_lines.push(next);
            i += 1;
        }
        blocks.push(DocBlock::Paragraph {
            runs: parse_inlines(&para_lines.join(" ")),
        });
    }

    blocks
}

/// Parses inline `**bold**`, `*italic*`, and `` `code` `` spans.
pub fn parse_inlines(text: &str) -> Vec<Inline> {
    let mut runs = Vec::new();
    let mut plain = String::new();
    let chars: Vec<char> = text.chars().collect();
    let n = chars.len();
    let mut i = 0;

    let flush_plain = |plain: &mut String, runs: &mut Vec<Inline>| {
        if !plain.is_empty() {
            runs.push(Inline::Plain(std::mem::take(plain)));
        }
    };

    while i < n {
        // Inline code: `...`
        if chars[i] == '`'
            && let Some(end) = find_char(&chars, i + 1, '`')
            && end > i + 1
        {
            flush_plain(&mut plain, &mut runs);
            let span: String = chars[i + 1..end].iter().collect();
            runs.push(Inline::Code(span));
            i = end + 1;
            continue;
        }
        // Bold: **...**
        if i + 1 < n
            && chars[i] == '*'
            && chars[i + 1] == '*'
            && let Some(end) = find_double(&chars, i + 2, '*')
            && end > i + 2
        {
            flush_plain(&mut plain, &mut runs);
            let span: String = chars[i + 2..end].iter().collect();
            runs.push(Inline::Bold(span));
            i = end + 2;
            continue;
        }
        // Italic: *...*
        if chars[i] == '*'
            && let Some(end) = find_char(&chars, i + 1, '*')
            && end > i + 1
        {
            flush_plain(&mut plain, &mut runs);
            let span: String = chars[i + 1..end].iter().collect();
            runs.push(Inline::Italic(span));
            i = end + 1;
            continue;
        }
        plain.push(chars[i]);
        i += 1;
    }
    flush_plain(&mut plain, &mut runs);
    if runs.is_empty() {
        runs.push(Inline::Plain(String::new()));
    }
    runs
}

pub fn inlines_to_plain(runs: &[Inline]) -> String {
    let mut out = String::new();
    for run in runs {
        match run {
            Inline::Plain(s) | Inline::Bold(s) | Inline::Italic(s) | Inline::Code(s) => {
                out.push_str(s);
            }
        }
    }
    out
}

fn find_char(chars: &[char], start: usize, needle: char) -> Option<usize> {
    (start..chars.len()).find(|&idx| chars[idx] == needle)
}

fn find_double(chars: &[char], start: usize, needle: char) -> Option<usize> {
    let mut idx = start;
    while idx + 1 < chars.len() {
        if chars[idx] == needle && chars[idx + 1] == needle {
            return Some(idx);
        }
        idx += 1;
    }
    None
}

fn parse_heading(line: &str) -> Option<(u8, String)> {
    let hashes = line.bytes().take_while(|&b| b == b'#').count();
    if (1..=6).contains(&hashes) {
        let rest = &line[hashes..];
        if rest.starts_with(' ') || rest.is_empty() {
            return Some((hashes as u8, rest.trim().to_string()));
        }
    }
    None
}

fn is_horizontal_rule(line: &str) -> bool {
    let compact: String = line.chars().filter(|c| !c.is_whitespace()).collect();
    compact.len() >= 3
        && (compact.chars().all(|c| c == '-')
            || compact.chars().all(|c| c == '*')
            || compact.chars().all(|c| c == '_'))
}

fn is_table_separator(line: &str) -> bool {
    if !line.contains('-') || !line.contains('|') {
        return false;
    }
    line.chars()
        .all(|c| matches!(c, '|' | '-' | ':' | ' ' | '\t'))
}

fn split_table_row(line: &str) -> Vec<String> {
    let trimmed = line.trim().trim_start_matches('|').trim_end_matches('|');
    let mut cells = Vec::new();
    let mut current = String::new();
    let mut escaped = false;
    for ch in trimmed.chars() {
        if escaped {
            current.push(ch);
            escaped = false;
        } else if ch == '\\' {
            escaped = true;
        } else if ch == '|' {
            cells.push(current.trim().to_string());
            current.clear();
        } else {
            current.push(ch);
        }
    }
    if escaped {
        current.push('\\');
    }
    cells.push(current.trim().to_string());
    cells
}

fn strip_bullet(line: &str) -> Option<&str> {
    line.strip_prefix("- ")
        .or_else(|| line.strip_prefix("* "))
        .or_else(|| line.strip_prefix("+ "))
}

fn strip_numbered(line: &str) -> Option<&str> {
    let digits = line.bytes().take_while(|b| b.is_ascii_digit()).count();
    if digits == 0 || digits > 6 {
        return None;
    }
    let rest = &line[digits..];
    rest.strip_prefix(". ").or_else(|| rest.strip_prefix(") "))
}
