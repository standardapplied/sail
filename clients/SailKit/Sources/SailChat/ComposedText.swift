import Foundation

/// What a person composes in a thread's composer, as the composer shows it: lines of words, each line a paragraph's, a list item's,
/// a quote's or a code block's, its words in runs that are strong, stressed, struck, code or a link. The composer edits this and
/// never Markdown; ``markdown`` is what is sent (WIRE.md section 4: a message's `text` is stored and handed on as written, and the
/// conversation reads it as Markdown), and ``init(markdown:)`` reads a kept draft back.
///
/// Written so that what is read back is what was composed: a mark a person typed as a word (`*`, `_`, a `#` starting a line) is
/// escaped, and only where Markdown would otherwise read it, so plain words reach an agent as they were typed (`file_name`, `2 * 3`
/// and `a < b` are sent as they stand). A mention standing in the words is written as its member's id (``MentionTokens``), never
/// escaped, where the composer says which words are one (``Span/mention``).
public struct ComposedText: Equatable, Sendable {
    /// What a line is.
    public enum Kind: Equatable, Sendable {
        case paragraph, bullet, numbered, quote, code
    }

    /// Words in one style. In a code line only `text` counts. A mention is a span of its own: `text` what the composer shows
    /// for it, `@` and the member's name, and `mention` the member's id, which is what is written.
    public struct Span: Equatable, Sendable {
        public var text: String
        public var strong: Bool, emphasis: Bool, struck: Bool, code: Bool
        public var link: URL?
        public var mention: String?

        public init(
            _ text: String, strong: Bool = false, emphasis: Bool = false, struck: Bool = false, code: Bool = false, link: URL? = nil, mention: String? = nil
        ) {
            self.text = text
            self.strong = strong
            self.emphasis = emphasis
            self.struck = struck
            self.code = code
            self.link = link
            self.mention = mention
        }

        /// It with the styles `keeps` leaves it, its words and what it mentions kept.
        func restyled(_ keeps: (inout Span) -> Void) -> Span {
            var span = self
            keeps(&span)
            return span
        }

        /// What is written for it where no mark stands: its words, or its mention's token.
        var written: String {
            mention.map(MentionTokens.token) ?? text
        }

        /// It as words alone, a mention as its token: what its Markdown reads back as.
        var literal: Span {
            mention == nil ? self : restyled { ($0.text, $0.mention) = (written, nil) }
        }

        /// The same style as `other`'s, whatever the words.
        func styled(as other: Span) -> Bool {
            strong == other.strong && emphasis == other.emphasis && struck == other.struck && code == other.code && link == other.link
        }

        var plain: Bool {
            !strong && !emphasis && !struck && !code && link == nil
        }
    }

    public struct Line: Equatable, Sendable {
        public var kind: Kind
        public var spans: [Span]

        public init(_ kind: Kind = .paragraph, _ spans: [Span] = []) {
            self.kind = kind
            self.spans = spans
        }

        public init(_ kind: Kind = .paragraph, _ text: String) {
            self.init(kind, text.isEmpty ? [] : [Span(text)])
        }

        /// Its words, no style.
        public var text: String {
            spans.map(\.text).joined()
        }
    }

    public var lines: [Line]

    public init(_ lines: [Line] = []) {
        self.lines = lines
    }

    /// Whether it holds words to send: blank lines go nowhere.
    public var hasWords: Bool {
        lines.contains { ComposerBox.hasWords($0.text) }
    }

    // MARK: Written as Markdown

    /// It as Markdown: each run of lines of one kind a block (a paragraph's lines kept as lines, a list's items, a quote's lines
    /// under `>`, a code block inside a fence longer than any it holds), a blank line between blocks, blank lines at its ends
    /// dropped.
    public var markdown: String {
        var blocks: [String] = [], run: [Line] = []
        func flush() {
            if let kind = run.first?.kind { blocks.append(Self.block(kind, run)) }
            run = []
        }
        for line in trimmed {
            if Self.blank(line) {
                flush()
                continue
            }
            if let kind = run.first?.kind, kind != line.kind { flush() }
            run.append(line)
        }
        flush()
        return blocks.joined(separator: "\n\n")
    }

    /// Its lines without the blank paragraphs at its ends.
    private var trimmed: ArraySlice<Line> {
        lines.drop(while: Self.blank).reversed().drop(while: Self.blank).reversed()[...]
    }

    /// A paragraph with no words: the blank line between two blocks.
    private static func blank(_ line: Line) -> Bool {
        line.kind == .paragraph && line.text.allSatisfy(\.isWhitespace)
    }

    /// One block of `kind` from its `lines`.
    private static func block(_ kind: Kind, _ lines: [Line]) -> String {
        switch kind {
        case .paragraph:
            return lines.map { startEscaped(inline($0.spans)) }.joined(separator: "\n")
        case .bullet:
            return lines.map { "- " + inline($0.spans) }.joined(separator: "\n")
        case .numbered:
            return lines.enumerated().map { "\($0.offset + 1). " + inline($0.element.spans) }.joined(separator: "\n")
        case .quote:
            return lines.map { line in line.spans.isEmpty ? ">" : "> " + startEscaped(inline(line.spans)) }.joined(separator: "\n")
        case .code:
            let text = lines.map(\.text).joined(separator: "\n")
            let fence = String(repeating: "`", count: max(3, longestRun(of: "`", in: text) + 1))
            return fence + "\n" + text + "\n" + fence
        }
    }

    /// `spans` as inline Markdown: runs of one style joined, each mark opened where a run takes it and closed where one drops it,
    /// the marks nested in one order (strong, stressed, struck, then a link inside them, where a reader keeps a link's style) so they always close inside out; a styled run's leading and
    /// trailing spaces left outside its marks, and a mark it would start or end against a word left outside too (``flanked(_:)``),
    /// where Markdown needs them; code in backticks longer than any it holds.
    ///
    /// Markdown's rules for a mark among punctuation are not ones a writer can always satisfy. So, where it can be read here, what
    /// is written is read back: a line whose styles would not come back as written is sent with fewer styles, so a person's words are never changed by their style: first what is stressed, then what is strong, then every style but code and links, then all.
    static func inline(_ spans: [Span]) -> String {
        let runs = flanked(spaced(joined(spans)))
        #if canImport(Darwin)
        let fewer: [(Span) -> Span] = [
            { $0 },
            { $0.restyled { $0.emphasis = false } },
            { $0.restyled { $0.strong = false } },
            { $0.restyled { ($0.strong, $0.emphasis, $0.struck) = (false, false, false) } },
            { $0.restyled { ($0.strong, $0.emphasis, $0.struck, $0.code, $0.link) = (false, false, false, false, nil) } },
        ]
        for drop in fewer {
            let attempt = flanked(spaced(joined(runs.map(drop)))), text = written(attempt)
            if reads(text, as: attempt) { return text }
        }
        #endif
        return written(runs)
    }

    #if canImport(Darwin)
    /// Whether `markdown` is read as `runs`: their words in their styles, a mention as its token, the line's outer spaces aside.
    static func reads(_ markdown: String, as runs: [Span]) -> Bool {
        func edges(_ spans: [Span]) -> [Span] {
            var spans = joined(spans)
            if let first = spans.first { spans[0].text = String(first.text.drop { $0.isWhitespace }) }
            if let last = spans.last { spans[spans.count - 1].text = String(last.text.reversed().drop { $0.isWhitespace }.reversed()) }
            return joined(spans)
        }
        return edges(Self.spans(markdown)) == edges(runs.map(\.literal))
    }
    #endif

    /// `runs` written in their marks, a mention as its token, which nothing escapes.
    private static func written(_ runs: [Span]) -> String {
        var out = "", open: [Mark] = []
        for (index, run) in runs.enumerated() {
            let wanted = Mark.of(run), keep = shared(open, wanted)
            for mark in open[keep...].reversed() {
                out += mark.closes
            }
            open = Array(open[..<keep])
            for mark in wanted[keep...] {
                out += mark.opens
                open.append(mark)
            }
            let next = runs[(index + 1)...].first
            let changes = next.map { Mark.of($0) != wanted || $0.code } ?? !wanted.isEmpty
            if run.code {
                out += coded(run.text)
            } else if run.mention != nil {
                out += run.written
            } else {
                out += escaped(run.text, before: out.last, after: changes ? "*" : next?.written.first)
            }
        }
        for mark in open.reversed() {
            out += mark.closes
        }
        return out
    }

    /// How many marks two runs share from the outside in.
    private static func shared(_ first: [Mark], _ second: [Mark]) -> Int {
        zip(first, second).prefix { $0 == $1 }.count
    }

    /// `runs` with every mark opening before a word and closing after one, as Markdown asks of a mark that stands against a word:
    /// where a styled run starts with a mark of punctuation right after a letter outside it (`un**(done)**`), that mark is left to
    /// the run before, and one it ends with before a letter to the run after. The words never change; a bracket at a styled
    /// word's edge loses its style, and only there. A mention is whole: nothing of it moves, and nothing moves into it.
    static func flanked(_ runs: [Span]) -> [Span] {
        var runs = runs
        for _ in 0 ..< 4 {
            var moved = false
            for index in runs.indices.dropFirst() where !runs[index].code && runs[index].mention == nil {
                let before = runs[index - 1], wanted = Mark.of(runs[index]), was = Mark.of(before)
                guard !before.code, before.mention == nil, shared(was, wanted) == was.count, wanted.count > was.count, let edge = before.text.last, !bounds(edge) else { continue }
                let lead = runs[index].text.prefix { marks($0) }
                guard !lead.isEmpty else { continue }
                runs[index - 1].text += lead
                runs[index].text.removeFirst(lead.count)
                moved = true
            }
            for index in runs.indices.dropLast() where !runs[index].code && runs[index].mention == nil {
                let after = runs[index + 1], wanted = Mark.of(runs[index]), next = Mark.of(after)
                guard !after.code, after.mention == nil, shared(next, wanted) == next.count, wanted.count > next.count, let edge = after.text.first, !bounds(edge) else { continue }
                let tail = runs[index].text.reversed().prefix { marks($0) }
                guard !tail.isEmpty else { continue }
                runs[index + 1].text = String(tail.reversed()) + runs[index + 1].text
                runs[index].text.removeLast(tail.count)
                moved = true
            }
            runs = spaced(joined(runs))
            guard moved else { break }
        }
        return runs
    }

    /// Whether Markdown may read `character` as punctuation, against which a mark opens or closes only beside a space.
    private static func marks(_ character: Character) -> Bool {
        character.isPunctuation || character.isSymbol
    }

    /// Whether a mark may open after `character` or close before it whatever it stands against: a space or punctuation.
    private static func bounds(_ character: Character) -> Bool {
        character.isWhitespace || character.isPunctuation || character.isASCII && character.isSymbol
    }

    /// A mark around runs, in the order marks nest.
    private enum Mark: Equatable {
        case strong, emphasis, struck, link(URL)

        static func of(_ span: Span) -> [Mark] {
            var marks: [Mark] = []
            if !span.code {
                if span.strong { marks.append(.strong) }
                if span.emphasis { marks.append(.emphasis) }
                if span.struck { marks.append(.struck) }
            }
            if let link = span.link { marks.append(.link(link)) }
            return marks
        }

        /// What opens it. Stress is `*`: `_` stresses only at a word's edge, and a person may stress part of a word.
        var opens: String {
            switch self {
            case .link: "["
            case .strong: "**"
            case .emphasis: "*"
            case .struck: "~~"
            }
        }

        var closes: String {
            switch self {
            case let .link(url):
                url.absoluteString.contains(where: { "() ".contains($0) })
                    ? "](<" + url.absoluteString.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E") + ">)"
                    : "](" + url.absoluteString + ")"
            case .strong: "**"
            case .emphasis: "*"
            case .struck: "~~"
            }
        }
    }

    /// `spans` with neighbours of one style joined and empty ones dropped; a mention joins nothing.
    static func joined(_ spans: [Span]) -> [Span] {
        spans.reduce(into: [Span]()) { kept, span in
            guard !span.text.isEmpty else { return }
            if let last = kept.last, last.mention == nil, span.mention == nil, last.styled(as: span) {
                kept[kept.count - 1].text += span.text
            } else {
                kept.append(span)
            }
        }
    }

    /// `spans` with each styled run's leading and trailing white space cut off into plain runs of their own (a link's kept its
    /// link), but for a space between two runs of the same styles (a link apart), which keeps them: a mark opens only against a word and closes
    /// only against one.
    private static func spaced(_ spans: [Span]) -> [Span] {
        var out: [Span] = []
        for span in spans {
            guard !span.plain, !span.code else {
                out.append(span)
                continue
            }
            let lead = String(span.text.prefix { $0.isWhitespace }), rest = span.text.dropFirst(lead.count)
            let tail = String(rest.reversed().prefix { $0.isWhitespace }.reversed()), core = String(rest.dropLast(tail.count))
            if !lead.isEmpty { out.append(Span(lead)) }
            if !core.isEmpty {
                var kept = span
                kept.text = core
                out.append(kept)
            }
            if !tail.isEmpty { out.append(Span(tail)) }
        }
        for index in out.indices.dropFirst().dropLast() where out[index].plain && out[index].text.allSatisfy(\.isWhitespace) {
            let before = out[index - 1], after = out[index + 1]
            guard !before.code, !after.code, before.strong == after.strong, before.emphasis == after.emphasis, before.struck == after.struck else { continue }
            out[index].strong = before.strong
            out[index].emphasis = before.emphasis
            out[index].struck = before.struck
        }
        return joined(out)
    }

    /// `text` as inline code: in backticks one longer than its longest run of them, a space inside each where it starts or ends
    /// with one.
    private static func coded(_ text: String) -> String {
        let ticks = String(repeating: "`", count: longestRun(of: "`", in: text) + 1)
        let pad = text.hasPrefix("`") || text.hasSuffix("`") || text.hasPrefix(" ") && text.hasSuffix(" ") && !text.allSatisfy { $0 == " " } ? " " : ""
        return ticks + pad + text + pad + ticks
    }

    private static func longestRun(of mark: Character, in text: String) -> Int {
        var longest = 0, run = 0
        for character in text {
            run = character == mark ? run + 1 : 0
            longest = max(longest, run)
        }
        return longest
    }

    /// `text`'s words with the marks Markdown would read escaped, and no others: a backtick, a `[`, a `*`, a `~` and a `_` that
    /// could open or close a style (one against a word: `2 * 3`, `a ~ b` and `file_name` stand as typed), a `<` that could start a
    /// link or a tag, and a `\` before a mark or at a line's end. `before` and `after` are what stands around it in the line, a
    /// style's own mark too.
    static func escaped(_ text: String, before: Character?, after: Character?) -> String {
        let characters = Array(text)
        var out = ""
        for (index, character) in characters.enumerated() {
            let last = index > 0 ? characters[index - 1] : before, next = index + 1 < characters.count ? characters[index + 1] : after
            let escapes: Bool = switch character {
            case "`", "[": true
            case "*": !(spaceOrEnd(last) && spaceOrEnd(next))
            case "_": !(wordly(last) && wordly(next)) && !(spaceOrEnd(last) && spaceOrEnd(next))
            case "~": !(spaceOrEnd(last) && spaceOrEnd(next))
            case "<": next.map { $0.isLetter || "/!?@".contains($0) } ?? false
            case "\\": next.map { $0.isASCII && ($0.isPunctuation || $0.isSymbol) } ?? true
            default: false
            }
            if escapes { out.append("\\") }
            out.append(character)
        }
        return out
    }

    private static func spaceOrEnd(_ character: Character?) -> Bool {
        character.map(\.isWhitespace) ?? true
    }

    private static func wordly(_ character: Character?) -> Bool {
        character.map { $0.isLetter || $0.isNumber } ?? false
    }

    /// A line of inline Markdown whose start no longer reads as a block's: a heading's `#`, a quote's `>`, a list's `-`, `+`, `*`
    /// or number, a fence, a rule or a table's row of dashes, each with its first mark escaped.
    static func startEscaped(_ line: String) -> String {
        let indent = line.prefix { $0 == " " }, rest = line.dropFirst(indent.count)
        guard let first = rest.first else { return line }
        let after = rest.dropFirst()
        func spaced(_ text: Substring) -> Bool { text.first.map { $0 == " " || $0 == "\t" } ?? true }
        let starts: Bool = switch first {
        case "#": spaced(after.drop { $0 == "#" })
        case ">": true
        case "-", "+", "*", "_": first != "_" && spaced(after) || rule(rest)
        case "=": rest.allSatisfy { $0 == "=" || $0 == " " }
        case "~": rest.hasPrefix("~~~")
        case "|": rest.contains("-") && rest.allSatisfy { "|-: ".contains($0) }
        default: false
        }
        if starts { return indent + "\\" + rest }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count <= 9, let mark = rest.dropFirst(digits.count).first, mark == "." || mark == ")", spaced(rest.dropFirst(digits.count + 1)) {
            return indent + digits + "\\" + rest.dropFirst(digits.count)
        }
        return line
    }

    /// Whether `line` is a rule: three or more of one of `-`, `_`, `*`, with only spaces between.
    private static func rule(_ line: Substring) -> Bool {
        let marks = line.filter { $0 != " " }
        return marks.count >= 3 && Set(marks).count == 1
    }

    // MARK: Read from Markdown

    #if canImport(Darwin)
    /// A kept draft read back: `markdown`'s paragraphs, list items, quotes and code blocks as lines, a blank paragraph between two
    /// blocks that would otherwise run together; a heading is a strong paragraph, a rule and a table their words, and a list or a
    /// quote inside another is flattened, none of which the composer writes.
    public init(markdown: String) {
        var lines: [Line] = []
        for block in MessageBlocks.split(markdown) {
            let read = Self.lines(block)
            if let last = lines.last, let first = read.first, last.kind == .paragraph, first.kind == .paragraph { lines.append(Line()) }
            lines += read
        }
        self.init(lines)
    }

    private static func lines(_ block: MessageBlocks.Block) -> [Line] {
        switch block {
        case let .paragraph(text):
            text.split(separator: "\n", omittingEmptySubsequences: false).map { Line(.paragraph, spans(String($0))) }
        case let .heading(_, text):
            [Line(.paragraph, spans(text).map { span in
                var span = span
                span.strong = true
                return span
            })]
        case let .code(_, text):
            text.split(separator: "\n", omittingEmptySubsequences: false).map { Line(.code, String($0)) }
        case let .list(start, items):
            items.flatMap { item in item.flatMap(lines).map { Line(start == nil ? .bullet : .numbered, $0.spans) } }
        case let .quote(blocks):
            blocks.flatMap(lines).map { Line(.quote, $0.spans) }
        case .rule:
            [Line(.paragraph, "---")]
        case let .table(table):
            ([table.header] + table.rows).map { Line(.paragraph, $0.joined(separator: " | ")) }
        }
    }

    static func spans(_ inline: String) -> [Span] {
        joined(InlineText.runs(inline).map { Span($0.text, strong: $0.strong, emphasis: $0.emphasis, struck: $0.struck, code: $0.code, link: $0.link) })
    }
    #endif
}
