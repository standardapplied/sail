/// An agent's message read as Markdown's blocks: the first of CommonMark's two phases, the one that
/// decides a message's layout. Each block keeps its inline Markdown as written, for the view to
/// style; a code block's text and a table cell's are what the view copies.
///
/// Read: ATX headings, fenced code, bullet and ordered lists nested by indent, block quotes,
/// thematic breaks and GFM pipe tables, one of which may end a paragraph. Read as paragraph text in
/// this first build: indented code, setext headings (a `---` under text is a rule), HTML, link
/// reference definitions, and a lazy line (one that goes on with a list item or a quote without its
/// indent or its `>`).
///
/// The text is the agent's, so untrusted: HTML stays text and nothing is fetched; lists and quotes
/// nest at most ``depth`` deep, where deeper markers are text; a table has at most ``columns``
/// columns; and the work is linear in the text.
///
/// As text streams in, ``settled`` only grows: a block settles once a finished line after it starts
/// another, since until its line ends, a line that starts a block (`#`) can still turn into text of
/// the block before it (`#x`), and a table's header is a table's only once its delimiter row's line
/// has ended. The rest is ``open``: the last block, and the one before it while the last is decided
/// on the unfinished line. An append reads only from where the open block goes on: a fence, a
/// paragraph or a table from its last finished line, a list from its last finished item's first
/// line; a quote, and a list's last item, from their first line.
public struct MessageBlocks: Sendable {
    public enum Block: Equatable, Sendable {
        case paragraph(String)
        case heading(level: Int, text: String)
        /// `language` is the first word of the fence's info string, or empty; `text` is its lines
        /// as written, without the fences, to the end of the message while no fence closes it.
        case code(language: String, text: String)
        /// `start` is an ordered list's first number, nil for bullets; each item is its blocks.
        case list(start: Int?, items: [[Block]])
        case quote([Block])
        case rule
        case table(Table)
    }

    /// Every row has as many cells as the header.
    public struct Table: Equatable, Sendable {
        public enum Alignment: Equatable, Sendable { case none, left, center, right }

        public let alignments: [Alignment]
        public let header: [String]
        public let rows: [[String]]

        public init(alignments: [Alignment], header: [String], rows: [[String]]) {
            self.alignments = alignments
            self.header = header
            self.rows = rows
        }
    }

    public static let depth = 8
    public static let columns = 32

    public private(set) var settled: [Block] = []
    public private(set) var open: [Block] = []
    private var tail = ""
    private var growth: Growth?
    /// The UTF-8 bytes all appends have read, for the tests that hold it linear in the text.
    private(set) var scanned = 0

    public init(_ text: String = "") {
        append(text)
    }

    /// A copy of every block: a view streaming a message draws the settled blocks it has not drawn
    /// yet and ``open``, never this.
    public var blocks: [Block] { settled + open }

    public static func split(_ text: String) -> [Block] {
        Reader.blocks(Reader.lines(text), depth: 0)
    }

    public mutating func append(_ text: String) {
        tail += text
        scanned += tail.utf8.count
        let lines = Reader.lines(tail)
        let unfinished = tail.utf8.last.map { $0 == UInt8(ascii: "\n") ? lines.count : lines.count - 1 } ?? 0
        var reader = Reader(lines: lines, depth: 0, finished: unfinished)
        let read = reader.all(resuming: growth)
        let kept = read.count > 1 && read[read.count - 1].decided >= unfinished ? 2 : min(read.count, 1)
        settled += read.dropLast(kept).map(\.block)
        open = read.suffix(kept).map(\.block)
        let first = read.count - kept
        var from = unfinished
        if kept == 0 {
            growth = nil
        } else if let mark = read[first].mark {
            (growth, from) = (mark.growth, mark.line)
        } else if read[first].line >= 0 {
            (growth, from) = (nil, read[first].line)
        } else {
            from = 0
        }
        tail = from < lines.count ? String(Substring(tail.unicodeScalars[lines[from].startIndex...])) : ""
    }
}

private typealias Block = MessageBlocks.Block

/// What the open block has read so far, from which it goes on at a finished line: a fence's lines,
/// a paragraph's lines before its last finished one (which a delimiter row under it can still make
/// a table's header), a table's rows, or a list's items before the one that line starts.
private enum Growth: Sendable {
    case code(Fence, String?)
    case paragraph(String)
    case table(MessageBlocks.Table)
    case list(start: Int?, items: [[Block]])
}

private struct Mark: Sendable {
    let line: Int
    let growth: Growth
}

private struct Reader {
    /// A block, the line it starts on (-1 for one going on from before), the line that decides what
    /// it is, and where it goes on from.
    typealias Read = (line: Int, decided: Int, block: Block, mark: Mark?)

    let lines: [Substring]
    let depth: Int
    var finished: Int?
    var at = 0
    var mark: Mark?

    init(lines: [Substring], depth: Int, finished: Int? = nil) {
        self.lines = lines
        self.depth = depth
        self.finished = finished
    }

    /// The lines, ended by a line feed, a carriage return and line feed, or a carriage return alone.
    static func lines(_ text: String) -> [Substring] {
        let bytes = text.utf8
        var lines: [Substring] = [], start = bytes.startIndex, at = start
        while at < bytes.endIndex {
            let byte = bytes[at]
            guard byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") else {
                at = bytes.index(after: at)
                continue
            }
            lines.append(Substring(text.unicodeScalars[start ..< at]))
            at = bytes.index(after: at)
            if byte == UInt8(ascii: "\r"), at < bytes.endIndex, bytes[at] == UInt8(ascii: "\n") { at = bytes.index(after: at) }
            start = at
        }
        if start < bytes.endIndex { lines.append(Substring(text.unicodeScalars[start...])) }
        return lines
    }

    static func blocks(_ lines: [Substring], depth: Int) -> [Block] {
        var reader = Reader(lines: lines, depth: depth)
        return reader.all().map(\.block)
    }

    mutating func all(resuming growth: Growth? = nil) -> [Read] {
        var read: [Read] = []
        if let growth { read.append((-1, -1, resume(growth), mark)) }
        while at < lines.count {
            if lines[at].isBlank {
                at += 1
            } else {
                let line = at
                mark = nil
                let block = next()
                if case .table = block { read.append((line, line + 1, block, mark)) } else { read.append((line, line, block, mark)) }
            }
        }
        return read
    }

    mutating func resume(_ growth: Growth) -> Block {
        switch growth {
        case let .code(fence, prior): return code(fence, prior)
        case let .paragraph(prior): return paragraph(prior)
        case let .table(table): return rows(table)
        case let .list(start, items):
            guard at < lines.count, let marker = Marker(lines[at]) else { return .list(start: start, items: items) }
            return list(marker, start: start, items: items)
        }
    }

    mutating func next() -> Block {
        let line = lines[at]
        if let fence = Fence(line) {
            at += 1
            return code(fence, nil)
        }
        if let heading = line.heading {
            at += 1
            return heading
        }
        if line.isRule {
            at += 1
            return .rule
        }
        if depth < MessageBlocks.depth, line.quoted != nil { return quote() }
        if depth < MessageBlocks.depth, let marker = Marker(line) { return list(marker, start: marker.start, items: []) }
        if let start = tableStart(at) {
            at += 2
            return rows(MessageBlocks.Table(alignments: start.alignments, header: start.header, rows: []))
        }
        return paragraph(nil)
    }

    func interrupts(_ line: Substring) -> Bool {
        if Fence(line) != nil || line.heading != nil || line.isRule { return true }
        guard depth < MessageBlocks.depth else { return false }
        if line.quoted != nil { return true }
        guard let marker = Marker(line), !marker.first.isBlank else { return false }
        return marker.start == nil || marker.start == 1
    }

    /// The header and alignments of the table whose header row is line `at`.
    func tableStart(_ at: Int) -> (header: [String], alignments: [MessageBlocks.Table.Alignment])? {
        guard at + 1 < lines.count, lines[at].utf8.contains(UInt8(ascii: "|")), lines[at + 1].utf8.contains(UInt8(ascii: "|")) else { return nil }
        let header = lines[at].cells(upTo: MessageBlocks.columns + 1)
        guard header.count <= MessageBlocks.columns, let alignments = lines[at + 1].alignments(header.count) else { return nil }
        return (header, alignments)
    }

    mutating func paragraph(_ prior: String?) -> Block {
        let start = at
        var text = prior.map { [Substring($0)] } ?? []
        if prior == nil {
            text.append(lines[at].trimmed)
            at += 1
        }
        while at < lines.count, !lines[at].isBlank, !interrupts(lines[at]), tableStart(at) == nil {
            text.append(lines[at].trimmed)
            at += 1
        }
        if let finished, at >= finished, finished - 1 >= start + (prior == nil ? 1 : 0) {
            mark = Mark(line: finished - 1, growth: .paragraph(text[..<(text.count - (at - finished + 1))].joined(separator: "\n")))
        }
        return .paragraph(text.joined(separator: "\n"))
    }

    mutating func code(_ fence: Fence, _ prior: String?) -> Block {
        let start = at
        var text = prior.map { [Substring($0)] } ?? []
        while at < lines.count, !fence.closes(lines[at]) {
            text.append(lines[at].dropping(columns: fence.indent))
            at += 1
        }
        if at == lines.count, let finished, start <= finished {
            let before = text.count - (at - finished)
            mark = Mark(line: finished, growth: .code(fence, before > 0 ? text[..<before].joined(separator: "\n") : nil))
        }
        at = min(at + 1, lines.count)
        return .code(language: fence.language, text: text.joined(separator: "\n"))
    }

    mutating func rows(_ table: MessageBlocks.Table) -> Block {
        let start = at
        var rows = table.rows
        while at < lines.count, !lines[at].isBlank, !interrupts(lines[at]) {
            let cells = lines[at].cells(upTo: table.header.count)
            rows.append(cells + Array(repeating: "", count: table.header.count - cells.count))
            at += 1
        }
        if let finished, at >= finished, start <= finished {
            mark = Mark(line: finished, growth: .table(MessageBlocks.Table(alignments: table.alignments, header: table.header, rows: Array(rows[..<(rows.count - (at - finished))]))))
        }
        return .table(MessageBlocks.Table(alignments: table.alignments, header: table.header, rows: rows))
    }

    mutating func quote() -> Block {
        var inner: [Substring] = []
        while at < lines.count, let content = lines[at].quoted {
            inner.append(content)
            at += 1
        }
        return .quote(Self.blocks(inner, depth: depth + 1))
    }

    mutating func list(_ first: Marker, start: Int?, items prior: [[Block]]) -> Block {
        var items = prior, marker = first
        while true {
            if let finished, at < finished { mark = Mark(line: at, growth: .list(start: start, items: items)) }
            items.append(Self.blocks(item(marker), depth: depth + 1))
            guard let sibling = sibling(of: marker) else { break }
            marker = sibling
        }
        return .list(start: start, items: items)
    }

    /// The lines of the item `marker` starts, to their content's column: blank lines belong to it
    /// only when a line indented to it follows them.
    mutating func item(_ marker: Marker) -> [Substring] {
        var body = [marker.first]
        at += 1
        while at < lines.count {
            var after = at
            while after < lines.count, lines[after].isBlank { after += 1 }
            guard after < lines.count, lines[after].indent.columns >= marker.content else { break }
            body += Array(repeating: "", count: after - at)
            body.append(lines[after].dropping(columns: marker.content))
            at = after + 1
        }
        return body
    }

    mutating func sibling(of marker: Marker) -> Marker? {
        var next = at
        while next < lines.count, lines[next].isBlank { next += 1 }
        guard next < lines.count, !lines[next].isRule, let sibling = Marker(lines[next]),
              (sibling.start == nil) == (marker.start == nil), sibling.delimiter == marker.delimiter
        else { return nil }
        at = next
        return sibling
    }
}

private struct Fence {
    let indent: Int
    let mark: UInt8
    let length: Int
    let language: String

    init?(_ line: Substring) {
        let (indent, text) = line.indent
        guard indent < 4, text < line.utf8.endIndex, line.utf8[text] == UInt8(ascii: "`") || line.utf8[text] == UInt8(ascii: "~") else { return nil }
        let (mark, after) = (line.utf8[text], line.run(from: text))
        let info = Substring(line.unicodeScalars[after...]).trimmed
        guard line.utf8.distance(from: text, to: after) >= 3, mark == UInt8(ascii: "~") || !info.utf8.contains(UInt8(ascii: "`")) else { return nil }
        self.indent = indent
        self.mark = mark
        length = line.utf8.distance(from: text, to: after)
        language = String(info.unicodeScalars.prefix { $0 != " " && $0 != "\t" })
    }

    func closes(_ line: Substring) -> Bool {
        let (indent, text) = line.indent
        guard indent < 4, text < line.utf8.endIndex, line.utf8[text] == mark else { return false }
        let after = line.run(from: text)
        return line.utf8.distance(from: text, to: after) >= length && Substring(line.unicodeScalars[after...]).isBlank
    }
}

private struct Marker {
    let start: Int?
    let delimiter: UInt8
    let content: Int
    let first: Substring

    init?(_ line: Substring) {
        let bytes = line.utf8
        let (indent, text) = line.indent
        guard indent < 4, text < bytes.endIndex else { return nil }
        var at = text, digits = 0, value = 0
        while at < bytes.endIndex, digits < 10, let digit = bytes[at].digit {
            (value, digits, at) = (value * 10 + digit, digits + 1, bytes.index(after: at))
        }
        guard at < bytes.endIndex, digits <= 9 else { return nil }
        let bullet = digits == 0 && [UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "+")].contains(bytes[at])
        guard bullet || digits > 0 && (bytes[at] == UInt8(ascii: ".") || bytes[at] == UInt8(ascii: ")")) else { return nil }
        let rest = Substring(line.unicodeScalars[bytes.index(after: at)...])
        guard rest.isBlank || rest.utf8.first == UInt8(ascii: " ") || rest.utf8.first == UInt8(ascii: "\t") else { return nil }
        let width = indent + digits + 1, (spaces, content) = rest.indent
        start = bullet ? nil : value
        delimiter = bytes[at]
        self.content = rest.isBlank || spaces > 4 ? width + 1 : width + spaces
        first = rest.isBlank ? "" : spaces > 4 ? Substring(rest.unicodeScalars.dropFirst()) : Substring(rest.unicodeScalars[content...])
    }
}

private extension UInt8 {
    var digit: Int? { (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(self) ? Int(self - UInt8(ascii: "0")) : nil }
    var isSpace: Bool { self == UInt8(ascii: " ") || self == UInt8(ascii: "\t") }
}

private extension Substring {
    /// The columns of the line's leading spaces and tabs, tabs to the next multiple of 4, and
    /// where its text starts.
    var indent: (columns: Int, text: Index) {
        var columns = 0, at = utf8.startIndex
        while at < utf8.endIndex, utf8[at].isSpace {
            columns += utf8[at] == UInt8(ascii: " ") ? 1 : 4 - columns % 4
            at = utf8.index(after: at)
        }
        return (columns, at)
    }

    var isBlank: Bool { indent.text == utf8.endIndex }

    var trimmed: Substring {
        let start = indent.text
        var end = utf8.endIndex
        while end > start, utf8[utf8.index(before: end)].isSpace { end = utf8.index(before: end) }
        return Substring(unicodeScalars[start ..< end])
    }

    func dropping(columns: Int) -> Substring {
        var dropped = 0, at = utf8.startIndex
        while at < utf8.endIndex, dropped < columns, utf8[at].isSpace {
            dropped += utf8[at] == UInt8(ascii: " ") ? 1 : 4 - dropped % 4
            at = utf8.index(after: at)
        }
        return Substring(unicodeScalars[at...])
    }

    /// Where the run of the byte at `start` ends.
    func run(from start: Index) -> Index {
        var at = start
        while at < utf8.endIndex, utf8[at] == utf8[start] { at = utf8.index(after: at) }
        return at
    }

    var heading: Block? {
        let (indent, text) = self.indent
        guard indent < 4, text < utf8.endIndex, utf8[text] == UInt8(ascii: "#") else { return nil }
        let after = run(from: text), level = utf8.distance(from: text, to: after)
        guard level <= 6, after == utf8.endIndex || utf8[after].isSpace else { return nil }
        return .heading(level: level, text: String(Substring(unicodeScalars[after...]).trimmed.closed))
    }

    /// The heading's text without its closing sequence of `#`.
    var closed: Substring {
        var end = utf8.endIndex
        while end > utf8.startIndex, utf8[utf8.index(before: end)] == UInt8(ascii: "#") { end = utf8.index(before: end) }
        guard end > utf8.startIndex else { return "" }
        return end < utf8.endIndex && utf8[utf8.index(before: end)].isSpace ? Substring(unicodeScalars[..<end]).trimmed : self
    }

    var isRule: Bool {
        let (indent, text) = self.indent
        guard indent < 4, text < utf8.endIndex, [UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "_")].contains(utf8[text]) else { return false }
        let mark = utf8[text]
        var marks = 0
        for byte in utf8[text...] {
            if byte == mark { marks += 1 } else if !byte.isSpace { return false }
        }
        return marks >= 3
    }

    var quoted: Substring? {
        let (indent, text) = self.indent
        guard indent < 4, text < utf8.endIndex, utf8[text] == UInt8(ascii: ">") else { return nil }
        let marker = utf8.index(after: text)
        let content = marker < utf8.endIndex && utf8[marker].isSpace ? utf8.index(after: marker) : marker
        return Substring(unicodeScalars[content...])
    }

    /// The row's cells, at most `limit` of them, each trimmed and with its escaped pipes as pipes.
    func cells(upTo limit: Int) -> [String] {
        var row = trimmed
        if row.utf8.first == UInt8(ascii: "|") { row = Substring(row.unicodeScalars.dropFirst()) }
        if row.utf8.last == UInt8(ascii: "|"), row.utf8.dropLast().reversed().prefix(while: { $0 == UInt8(ascii: "\\") }).count % 2 == 0 {
            row = Substring(row.unicodeScalars.dropLast())
        }
        var cells: [String] = [], start = row.utf8.startIndex, escaped = false
        for at in row.utf8.indices where cells.count < limit {
            if row.utf8[at] == UInt8(ascii: "|"), !escaped {
                cells.append(row.cell(start ..< at))
                start = row.utf8.index(after: at)
            }
            escaped = !escaped && row.utf8[at] == UInt8(ascii: "\\")
        }
        if cells.count < limit { cells.append(row.cell(start ..< row.utf8.endIndex)) }
        return cells
    }

    func cell(_ range: Range<Index>) -> String {
        String(Substring(unicodeScalars[range]).trimmed).replacing("\\|", with: "|")
    }

    /// A delimiter row's alignments, when it is one of `count` cells.
    func alignments(_ count: Int) -> [MessageBlocks.Table.Alignment]? {
        let cells = self.cells(upTo: count + 1)
        guard cells.count == count else { return nil }
        var alignments: [MessageBlocks.Table.Alignment] = []
        for cell in cells {
            let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
            let dashes = cell.dropFirst(left ? 1 : 0).dropLast(right && cell.count > 1 ? 1 : 0)
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            alignments.append(left && right ? .center : left ? .left : right ? .right : .none)
        }
        return alignments
    }
}
