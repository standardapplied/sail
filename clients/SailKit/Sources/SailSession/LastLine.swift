import Foundation
import SailAPI
import SailChat

/// A thread's newest message as its row on a channel's page says it: who wrote it (by id, as the channel names them, of what kind,
/// and whether it is the person) and its first line of words with its Markdown marks taken out. Made from what the thread's row
/// already holds (`thread.last`) and the channel's members, so a list of threads costs no read per row.
public struct LastLine: Equatable, Sendable {
    /// What wrote it, as its mark draws them: a person's disc, an agent's square (with its harness where it has one), or one of
    /// the company's own agents.
    public enum Kind: Equatable, Sendable {
        case person
        case agent(harness: String?)
        case companyAgent
    }

    public let author: String
    public let name: String
    public let kind: Kind
    /// The person wrote it.
    public let you: Bool
    public let words: String

    public init(author: String, name: String, kind: Kind, you: Bool, words: String) {
        self.author = author
        self.name = name
        self.kind = kind
        self.you = you
        self.words = words
    }

    /// The first line of `markdown` that has words, as a row says it: a heading's, a quote's and a list item's marks taken out, a
    /// code fence passed over, and its inline marks read away (``InlineText/runs(_:name:)``); empty where no line has words.
    public static func firstLine(_ markdown: String) -> String {
        for raw in markdown.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { continue }
            line = unmarked(line)
            let plain = inline(line).trimmingCharacters(in: .whitespaces)
            if !plain.isEmpty { return plain }
        }
        return ""
    }

    /// `line`'s words without its inline marks: read by Foundation's own parser where there is one (``InlineText/runs(_:name:)``,
    /// Apple's platforms); elsewhere its emphasis, code and strike marks taken out and a link said by its words.
    private static func inline(_ line: String) -> String {
        #if canImport(Darwin)
        return InlineText.runs(line).map(\.text).joined()
        #else
        var words = "", rest = Substring(line)
        while let first = rest.first {
            if first == "[", let close = rest.firstIndex(of: "]"), rest[close...].dropFirst().first == "(",
               let end = rest[close...].firstIndex(of: ")") {
                words += rest[rest.index(after: rest.startIndex) ..< close]
                rest = rest[rest.index(after: end)...]
            } else {
                if !"*`~".contains(first) { words.append(first) }
                rest = rest.dropFirst()
            }
        }
        return words
        #endif
    }

    /// `line` without the marks a block of Markdown starts with: `#`s, `>`s, a bullet, a task's box, an ordered item's number.
    private static func unmarked(_ line: String) -> String {
        var rest = Substring(line)
        while let first = rest.first, first == "#" || first == ">" {
            rest = rest.drop { $0 == first }.drop { $0 == " " }
        }
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " { rest = rest.dropFirst(2) }
        let digits = rest.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count < 4, rest.dropFirst(digits.count).hasPrefix(". ") || rest.dropFirst(digits.count).hasPrefix(") ") {
            rest = rest.dropFirst(digits.count + 2)
        }
        for box in ["[ ] ", "[x] ", "[X] "] where rest.hasPrefix(box) {
            rest = rest.dropFirst(box.count)
        }
        return String(rest)
    }
}

extension SessionStore {
    /// `thread`'s newest message as its row says it; nil where it holds none, or none with words.
    func lastLine(of thread: ChannelThread) -> LastLine? {
        guard thread.last.seq > 0 else { return nil }
        let words = LastLine.firstLine(preview(thread.last.text, in: thread.channelID))
        guard !words.isEmpty else { return nil }
        let author = thread.last.author
        let member = members[thread.channelID]?.first { $0.id == author }
        let kind: LastLine.Kind
        switch member?.kind {
        case .known(.person)?: kind = .person
        case .known(.agent)?: kind = .agent(harness: member?.harness?.rawValue ?? author)
        case .known(.companyAgent)?: kind = .companyAgent
        case .unknown?, nil: kind = author == Self.sail.id || Self.harness(author) != nil ? .agent(harness: author) : .person
        }
        let name = name(of: author, in: thread.channelID) ?? Self.harness(author) ?? Self.someone
        return LastLine(author: author, name: name, kind: kind, you: author == me?.person.id, words: words)
    }
}
