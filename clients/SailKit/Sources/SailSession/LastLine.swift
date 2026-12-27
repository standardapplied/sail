import Foundation
import SailAPI
import SailChat

/// A thread's newest message as its row on a channel's page says it: who wrote it (by id, as the channel names them, of what kind,
/// and whether it is the person) and its first line of words with its Markdown marks taken out, empty where it has none (its author
/// still leads the row). Made from what the thread's row already holds (`thread.last`) and the channel's members, read once per
/// message (``SessionStore/lastLine(of:members:)``), so a list of threads costs no read per row and no parse per draw.
public struct LastLine: Equatable, Sendable {
    /// What wrote it, as its mark draws them: a person's disc, an agent's square (with its harness where it has one), one of the
    /// company's own agents; or someone the channel's members, as held, do not name yet, drawn neutral until they do.
    public enum Kind: Equatable, Sendable {
        case person
        case agent(harness: String?)
        case companyAgent
        case unknown
    }

    public let author: String
    /// What the channel calls the author; empty while its members do not name them.
    public let name: String
    public let kind: Kind
    /// The person wrote it.
    public let you: Bool
    /// Its first line of words; empty where it has none.
    public let words: String

    public init(author: String, name: String, kind: Kind, you: Bool, words: String) {
        self.author = author
        self.name = name
        self.kind = kind
        self.you = you
        self.words = words
    }

    /// The first line of `markdown` that has words, as a row says it: a heading's, a quote's and a list item's marks taken out (each
    /// only with the space CommonMark asks after it), a code fence's own lines passed over and the lines inside it said as they are,
    /// a thematic break or a table's row passed over, and its inline marks read away; empty where no line has words.
    public static func firstLine(_ markdown: String) -> String {
        var fenced = false
        for raw in markdown.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                fenced.toggle()
                continue
            }
            if fenced {
                if !line.isEmpty { return line }
                continue
            }
            if Self.passedOver(line) { continue }
            let plain = inline(unmarked(line)).trimmingCharacters(in: .whitespaces)
            if !plain.isEmpty { return plain }
        }
        return ""
    }

    /// A line that is no words to preview: a thematic break (three or more of one of `-`, `*`, `_`, spaces between) or a table's row.
    private static func passedOver(_ line: String) -> Bool {
        if line.hasPrefix("|") { return true }
        let marks = line.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    /// `line`'s words without its inline marks: read by Foundation's own parser where there is one (``InlineText/runs(_:name:)``,
    /// Apple's platforms), elsewhere by ``plainInline(_:)``, which says the same of the lines a preview meets.
    private static func inline(_ line: String) -> String {
        #if canImport(Darwin)
        InlineText.runs(line).map(\.text).joined()
        #else
        plainInline(line)
        #endif
    }

    /// `line` without the marks a block of Markdown starts with: `#`s and `>`s followed by a space (or alone), a bullet, a task's box,
    /// an ordered item's number. "#stead is live", "#3 done" and ">_<" are words and stay whole.
    private static func unmarked(_ line: String) -> String {
        var rest = Substring(line)
        while let first = rest.first, first == "#" || first == ">" {
            let run = first == "#" ? rest.prefix { $0 == "#" } : rest.prefix(1)
            let after = rest.dropFirst(run.count)
            guard run.count <= 6, after.isEmpty || after.first == " " else { break }
            rest = after.drop { $0 == " " }
        }
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " { rest = rest.dropFirst(2) }
        let digits = rest.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count < 10, rest.dropFirst(digits.count).hasPrefix(". ") || rest.dropFirst(digits.count).hasPrefix(") ") {
            rest = rest.dropFirst(digits.count + 2)
        }
        for box in ["[ ] ", "[x] ", "[X] "] where rest.hasPrefix(box) {
            rest = rest.dropFirst(box.count)
        }
        return String(rest)
    }

    /// `line`'s words without its inline Markdown, read as CommonMark reads them, where Foundation's parser is not there (Linux): an
    /// escape says its character; a code span says what is in it as it is; a link or an image says its words; `*`, `_` and `~~` marks
    /// go where they open and close a span (a `_` inside a word, a mark with spaces on both sides, one never closed, stay); the
    /// entities a message uses say their characters. Anything else (HTML, a mention's token) stays as written.
    static func plainInline(_ line: String) -> String {
        InlineReader(Array(line)).read(0 ..< line.count)
    }
}

/// The reader behind ``LastLine/plainInline(_:)``: a scan over the line's characters, a span read again inside its marks.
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

/// A row's last line as it was read, by the message and the words it was read from: read again only once either changes.
struct LastLineRead {
    let seq: Int
    let text: String
    let words: String
}

extension SessionStore {
    /// `thread`'s newest message as its row says it, its author looked up in `members` (the channel's, by id, made once a pass); nil
    /// where it holds no message. Its words are read once per message and the names its mentions take (``lastLines``), so a draw of
    /// a channel whose one thread changed parses that one thread's line alone.
    func lastLine(of thread: ChannelThread, members: [String: Member]) -> LastLine? {
        guard thread.last.seq > 0 else { return nil }
        let author = thread.last.author
        let text = MentionTokens.named(thread.last.text) { members[$0]?.name }
        let words: String
        if let held = lastLines[thread.id], held.seq == thread.last.seq, held.text == text {
            words = held.words
        } else {
            words = LastLine.firstLine(text)
            lastLines[thread.id] = LastLineRead(seq: thread.last.seq, text: text, words: words)
            lastLinesRead += 1
        }
        let member = author == Self.sail.id ? nil : members[author]
        let kind: LastLine.Kind
        switch member?.kind {
        case .known(.person)?: kind = .person
        case .known(.agent)?: kind = .agent(harness: member?.harness?.rawValue ?? author)
        case .known(.companyAgent)?: kind = .companyAgent
        case .unknown?, nil: kind = author == Self.sail.id || Self.harness(author) != nil ? .agent(harness: author) : .unknown
        }
        let name = author == Self.sail.id ? Self.sail.name : member?.name ?? Self.harness(author) ?? ""
        return LastLine(author: author, name: name, kind: kind, you: author == me?.person.id, words: words)
    }
}
