import Foundation
import SailAPI
import SailChat
import SailDesign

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
    /// Apple's platforms), elsewhere by ``SailDesign/InlineMarkdown/plain(_:)``, which says the same of the lines a preview meets.
    private static func inline(_ line: String) -> String {
        #if canImport(Darwin)
        InlineText.runs(line).map(\.text).joined()
        #else
        InlineMarkdown.plain(line)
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
