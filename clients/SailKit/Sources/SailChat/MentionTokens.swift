import Foundation

/// A mention as a message's text carries it (WIRE.md section 4s, K1h): `<@id>`, the member's id and never their name, so the
/// message names them still after they are renamed. The composer writes one for each mention standing in its words
/// (``ComposedText/Span/mention``); a reader shows it as `@` and the member's name as it is now. Read from the text as it is
/// stored, as the server reads it: a token is `<@`, an id with no space and no angle bracket in it, and `>`. One a backslash
/// escapes is the person's own words (what the composer writes for a `<@` they typed), and one whose id names no member is shown
/// as typed.
public enum MentionTokens {
    /// A piece of a text: words as they stand, or a member named.
    public enum Part: Equatable, Sendable {
        case words(String)
        case mention(id: String, name: String)
    }

    /// The longest id a token carries: past any id the server makes.
    static let longest = 128

    /// What the text carries for the member `id`.
    public static func token(_ id: String) -> String {
        "<@" + id + ">"
    }

    /// A mention as a reader shows it: `@` and the member's name.
    public static func shown(_ name: String) -> String {
        "@" + name
    }

    /// `text` in pieces, in order: each token whose id `name` names a member named, and the words between them. A text with no
    /// such token is one piece of words.
    public static func parts(_ text: String, name: (String) -> String?) -> [Part] {
        var parts: [Part] = [], from = text.startIndex
        for found in tokens(in: text) {
            guard let named = name(found.id) else { continue }
            if from < found.range.lowerBound { parts.append(.words(String(text[from ..< found.range.lowerBound]))) }
            parts.append(.mention(id: found.id, name: named))
            from = found.range.upperBound
        }
        if from < text.endIndex || parts.isEmpty { parts.append(.words(String(text[from...]))) }
        return parts
    }

    /// `text` with each token whose id `name` names as `@` and that name: what a preview of a message says, where nothing is
    /// drawn in a weight of its own.
    public static func named(_ text: String, by name: (String) -> String?) -> String {
        guard text.contains("<@") else { return text }
        return parts(text, name: name).map { part in
            switch part {
            case let .words(words): words
            case let .mention(_, name): shown(name)
            }
        }.joined()
    }

    /// `sent`, a message's Markdown as it was sent, as a composer shows it to be written again: each token whose id `name`
    /// names as `@` and that name, written as the composer writes those words, so a mark in a name is read as the name's.
    public static func composed(_ sent: String, name: (String) -> String?) -> String {
        guard sent.contains("<@") else { return sent }
        let parts = parts(sent, name: name)
        var out = ""
        for (index, part) in parts.enumerated() {
            switch part {
            case let .words(words): out += words
            case let .mention(_, name):
                let after: Character? = if case let .words(next)? = parts[(index + 1)...].first { next.first } else { parts.indices.contains(index + 1) ? "@" : nil }
                out += ComposedText.escaped(shown(name), before: out.last, after: after)
            }
        }
        return out
    }

    /// The ids of `text`'s tokens, each once, in the order they first stand.
    public static func ids(in text: String) -> [String] {
        tokens(in: text).reduce(into: [String]()) { ids, found in
            if !ids.contains(found.id) { ids.append(found.id) }
        }
    }

    /// Every token of `text` and where it stands; none overlaps another.
    private static func tokens(in text: String) -> [(id: String, range: Range<String.Index>)] {
        var found: [(id: String, range: Range<String.Index>)] = [], at = text.startIndex
        while let open = text.range(of: "<@", range: at ..< text.endIndex) {
            at = open.upperBound
            guard !escaped(text, at: open.lowerBound) else { continue }
            let rest = text[open.upperBound...]
            guard let end = rest.firstIndex(where: { $0 == ">" || $0 == "<" || $0.isWhitespace }), rest[end] == ">" else { continue }
            let id = rest[..<end]
            guard !id.isEmpty, id.count <= longest else { continue }
            at = text.index(after: end)
            found.append((String(id), open.lowerBound ..< at))
        }
        return found
    }

    /// Whether a backslash escapes what stands at `index`: an odd number of them stand right before it.
    private static func escaped(_ text: String, at index: String.Index) -> Bool {
        text[..<index].reversed().prefix { $0 == "\\" }.count % 2 == 1
    }
}
