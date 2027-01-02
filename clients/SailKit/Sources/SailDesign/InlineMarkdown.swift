/// A line's words without its inline Markdown, read as CommonMark reads them, the same on every platform: an escape says its
/// character; a code span says what is in it as it is; a link or an image says its words; `*`, `_` and `~~` marks go where they open
/// and close a span (a `_` inside a word, a mark with spaces on both sides, one never closed, stay); the entities a message uses say
/// their characters. Anything else (HTML, a mention's token) stays as written.
public enum InlineMarkdown {
    /// The characters one of its marks starts with: a line with none is its own words.
    private static let marks: Set<Character> = ["*", "_", "~", "`", "[", "\\", "&"]

    public static func plain(_ line: String) -> String {
        guard line.contains(where: marks.contains) else { return line }
        return InlineReader(Array(line)).read(0 ..< line.count)
    }
}

/// The reader behind ``InlineMarkdown/plain(_:)``: a scan over the line's characters, a span read again inside its marks.
private struct InlineReader {
    let chars: [Character]

    init(_ chars: [Character]) {
        self.chars = chars
    }

    static let entities: [String: Character] = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "]

    func read(_ range: Range<Int>) -> String {
        var out = "", at = range.lowerBound
        while at < range.upperBound {
            let char = chars[at]
            if char == "\\", at + 1 < range.upperBound, chars[at + 1].isPunctuation || chars[at + 1].isSymbol {
                out.append(chars[at + 1])
                at += 2
            } else if char == "`", let (inner, next) = code(at, range) {
                out += inner
                at = next
            } else if char == "!" || char == "[", let (inner, next) = link(at, range) {
                out += inner
                at = next
            } else if char == "&", let (entity, next) = entity(at, range) {
                out.append(entity)
                at = next
            } else if "*_~".contains(char), let (inner, next) = emphasis(at, range) {
                out += inner
                at = next
            } else {
                out.append(char)
                at += 1
            }
        }
        return out
    }

    /// The run of `char` that starts at `at`, its length.
    private func run(_ at: Int, _ range: Range<Int>) -> Int {
        var end = at
        while end < range.upperBound, chars[end] == chars[at] { end += 1 }
        return end - at
    }

    private func code(_ at: Int, _ range: Range<Int>) -> (String, Int)? {
        let open = run(at, range)
        var scan = at + open
        while scan < range.upperBound {
            if chars[scan] == "`" {
                let close = run(scan, range)
                if close == open {
                    var inner = String(chars[(at + open) ..< scan])
                    if inner.count > 1, inner.first == " ", inner.last == " " { inner = String(inner.dropFirst().dropLast()) }
                    return (inner, scan + close)
                }
                scan += close
            } else {
                scan += 1
            }
        }
        return nil
    }

    private func link(_ at: Int, _ range: Range<Int>) -> (String, Int)? {
        let start = chars[at] == "!" ? at + 1 : at
        guard start < range.upperBound, chars[start] == "[" else { return nil }
        var depth = 0, scan = start
        while scan < range.upperBound {
            if chars[scan] == "[" { depth += 1 }
            if chars[scan] == "]" {
                depth -= 1
                if depth == 0 { break }
            }
            scan += 1
        }
        guard scan + 1 < range.upperBound, chars[scan + 1] == "(" else { return nil }
        guard let end = chars[(scan + 1) ..< range.upperBound].firstIndex(of: ")") else { return nil }
        return (read((start + 1) ..< scan), end + 1)
    }

    private func entity(_ at: Int, _ range: Range<Int>) -> (Character, Int)? {
        guard let end = chars[at ..< min(range.upperBound, at + 8)].firstIndex(of: ";") else { return nil }
        return Self.entities[String(chars[at ... end])].map { ($0, end + 1) }
    }

    /// Whether the character at `at` is a space, or the line's edge where `at` is outside it.
    private func space(_ at: Int, _ range: Range<Int>) -> Bool {
        at < range.lowerBound || at >= range.upperBound || chars[at].isWhitespace
    }

    private func punctuation(_ at: Int, _ range: Range<Int>) -> Bool {
        at >= range.lowerBound && at < range.upperBound && (chars[at].isPunctuation || chars[at].isSymbol)
    }

    /// Whether the run at `at`, `count` long, may open a span, and may close one (CommonMark's flanking rules).
    private func flanks(_ at: Int, _ count: Int, _ range: Range<Int>) -> (opens: Bool, closes: Bool) {
        let before = at - 1, after = at + count
        let left = !space(after, range) && (!punctuation(after, range) || space(before, range) || punctuation(before, range))
        let right = !space(before, range) && (!punctuation(before, range) || space(after, range) || punctuation(after, range))
        guard chars[at] == "_" else { return (left, right) }
        return (left && (!right || punctuation(before, range)), right && (!left || punctuation(after, range)))
    }

    private func emphasis(_ at: Int, _ range: Range<Int>) -> (String, Int)? {
        let count = run(at, range)
        if chars[at] == "~", count != 2 { return nil }
        guard flanks(at, count, range).opens else { return nil }
        var scan = at + count
        while scan < range.upperBound {
            if chars[scan] == "\\" {
                scan += 2
                continue
            }
            if chars[scan] == chars[at] {
                let close = run(scan, range)
                if close == count, flanks(scan, close, range).closes { return (read((at + count) ..< scan), scan + close) }
                scan += close
            } else {
                scan += 1
            }
        }
        return nil
    }
}
