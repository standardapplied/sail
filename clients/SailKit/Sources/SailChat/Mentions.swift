import Foundation
import SailAPI

/// The `@` mentions of a composer's text (WIRE.md section 4, "Mentions"): who was picked from the list, and which of them still stand
/// in the text. A mention is its member's name after `@` (the members list names no handle), standing where it starts a word and
/// ends one; the ids sent are those standing, people and agents alike, in the order they first stand, each once, at most ``most``.
/// Positions are the text's UTF-16 offsets, as the text view counts them.
public enum Mentions {
    /// How many ids a message names at most.
    public static let most = 20
    /// How far before the caret an `@` is looked for: past any member's name.
    public static let reach = 100

    /// A member picked from the list: what the text says of them, `@` and their name.
    public struct Pick: Equatable, Sendable {
        public let id: String
        public let name: String
        public let agent: Bool

        public init(id: String, name: String, agent: Bool = false) {
            self.id = id
            self.name = name
            self.agent = agent
        }

        public var token: String {
            "@" + name
        }
    }

    /// What a composer holds that was not sent, as it is kept and shown again (the one place its shape is decided): its words as
    /// Markdown, a mention as the composer shows it, `@` and the name it was picked under; and the picks, each a member's id and
    /// that name. Shown again, a pick stands wherever its name does, as while it was written, and is sent as its member's id; the
    /// Markdown never holds an id, so nothing read back from it is taken for a mention that the person did not pick.
    public struct Draft: Equatable {
        public var markdown = ""
        public var picks: [Pick] = []

        public init(markdown: String = "", picks: [Pick] = []) {
            self.markdown = markdown
            self.picks = picks
        }

        /// A message as it was sent, `sent`, naming `picks`, to be written again: each id it carries as its pick's name.
        public init(sent: String, picks: [Pick]) {
            self.init(markdown: MentionTokens.composed(sent) { id in picks.first { $0.id == id }?.name }, picks: picks)
        }
    }

    /// What the `@` list shows: the members it lists, whether the message names as many as it may (`full`), the text a pick takes
    /// the place of (the `@` and what follows it to the caret), and the row the keys are on.
    public struct Listing: Equatable {
        public let rows: [Pick]
        public let full: Bool
        public let replacing: NSRange
        public var highlighted: Int?

        public init(rows: [Pick], full: Bool, replacing: NSRange, highlighted: Int?) {
            self.rows = rows
            self.full = full
            self.replacing = replacing
            self.highlighted = highlighted
        }
    }

    /// The list for the `@` being typed before the caret of `text` (`selected`, where nothing is selected), the keys on its first row;
    /// nil where none is: no `@` starts a word there, Escape closed its list (`dismissed`, its offset), what follows it begins with a
    /// space, or a pick stands at it with the caret past its end, so a pick made is never listed again. It offers what
    /// ``listed(_:typed:named:agents:)`` does of `candidates`: of the agents only `agents`, every one where it is nil.
    public static func listing(in text: String, selected: NSRange, picks: [Pick], candidates: [Pick], agents: Set<String>?, dismissed: Int?) -> Listing? {
        guard selected.length == 0, let typing = typing(in: text, caret: selected.location), typing.at != dismissed else { return nil }
        guard typing.typed.first.map({ !$0.isWhitespace }) ?? true else { return nil }
        guard !standing(picks, in: text).contains(where: { $0.range.location == typing.at && NSMaxRange($0.range) < selected.location }) else { return nil }
        let listed = listed(candidates, typed: typing.typed, named: named(picks, in: text), agents: agents)
        guard !listed.rows.isEmpty || listed.full else { return nil }
        return Listing(rows: listed.rows, full: listed.full, replacing: NSRange(location: typing.at, length: selected.location - typing.at), highlighted: listed.rows.isEmpty ? nil : 0)
    }

    /// The `@` being typed before `caret`: where it stands and what follows it to the caret; nil where none starts a word on the
    /// caret's line within ``reach``.
    public static func typing(in text: String, caret: Int) -> (at: Int, typed: String)? {
        let units = text as NSString
        guard caret > 0, caret <= units.length else { return nil }
        var index = caret - 1
        while index >= max(0, caret - reach) {
            let unit = units.character(at: index)
            if isNewline(unit) { return nil }
            if unit == at {
                guard startsWord(units, at: index) else { return nil }
                return (index, units.substring(with: NSRange(location: index + 1, length: caret - index - 1)))
            }
            index -= 1
        }
        return nil
    }

    /// Each pick standing in `text` and where, in the order they stand; a longer name standing where a shorter one would is the
    /// longer's alone, and two members of one name stand together.
    public static func standing(_ picks: [Pick], in text: String) -> [(pick: Pick, range: NSRange)] {
        let units = text as NSString
        var claimed: [NSRange] = [], found: [(pick: Pick, range: NSRange)] = []
        let tokens = picks.map(\.token).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        for token in tokens.sorted(by: { ($0 as NSString).length > ($1 as NSString).length }) {
            var from = 0
            while from < units.length {
                let range = units.range(of: token, options: .literal, range: NSRange(location: from, length: units.length - from))
                guard range.location != NSNotFound else { break }
                from = range.location + 1
                guard startsWord(units, at: range.location), endsWord(units, after: NSMaxRange(range)), !claimed.contains(where: { NSIntersectionRange($0, range).length > 0 }) else { continue }
                claimed.append(range)
                found += picks.filter { $0.token == token }.map { ($0, range) }
            }
        }
        return found.enumerated().sorted { first, second in
            first.element.range.location != second.element.range.location ? first.element.range.location < second.element.range.location : first.offset < second.offset
        }.map(\.element)
    }

    /// The picks standing in `text`, each once, in the order they first stand.
    public static func named(_ picks: [Pick], in text: String) -> [Pick] {
        standing(picks, in: text).reduce(into: [Pick]()) { kept, standing in
            if !kept.contains(where: { $0.id == standing.pick.id }) { kept.append(standing.pick) }
        }
    }

    /// The ids a send names: those standing in `text` and no other, at most ``most``.
    public static func sent(_ picks: [Pick], in text: String) -> [String] {
        Array(named(picks, in: text).map(\.id).prefix(most))
    }

    /// What a send writes as a member's id in place of their name (WIRE.md section 4s, K1h): each mention standing in `text`
    /// that the send names, where it stands and whose it is, in the order they stand. A name two picked members share stays
    /// words, as nothing in the text says which of them it is: both are named by the send, as before.
    public static func written(_ picks: [Pick], in text: String) -> [(range: NSRange, id: String)] {
        let standing = standing(picks, in: text), sent = Set(sent(picks, in: text))
        return standing.filter { stand in sent.contains(stand.pick.id) && standing.filter { $0.range == stand.range }.count == 1 }.map { ($0.range, $0.pick.id) }
    }

    /// What the list offers for `typed`: the `candidates` whose name (an agent's id too) holds it, as their order has them, no agent
    /// but `agents` where it names some; and, once `named` are as many as a message names, only those already named, `full` saying
    /// why.
    public static func listed(_ candidates: [Pick], typed: String, named: [Pick], agents: Set<String>?) -> (rows: [Pick], full: Bool) {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let matching = candidates.filter { pick in
            guard !pick.agent || agents?.contains(pick.id) != false else { return false }
            return typed.isEmpty || pick.name.range(of: typed, options: options) != nil || pick.agent && pick.id.range(of: typed, options: options) != nil
        }
        let full = named.count >= most
        return (full ? matching.filter { pick in named.contains { $0.id == pick.id } } : matching, full)
    }

    /// The members a channel's list offers: its people but `me` and those who left, then its agents, as the members list orders them;
    /// not a company agent the server paused, which it lists among the members but refuses to be mentioned (WIRE.md 4zh, O2).
    public static func candidates(_ members: [Member], me: String?) -> [Pick] {
        members.filter { !$0.left && $0.id != me && $0.status != .known(.paused) }.map { Pick(id: $0.id, name: $0.name, agent: $0.kind == .known(.agent)) }
    }

    private static let at = unichar(("@" as UnicodeScalar).value)

    private static func isNewline(_ unit: unichar) -> Bool {
        UnicodeScalar(unit).map(CharacterSet.newlines.contains) ?? false
    }

    /// Whether what stands at `index` starts a word: the text's start, or after a space or a mark that is not `@`, an emoji's too,
    /// read by the whole character before it.
    private static func startsWord(_ units: NSString, at index: Int) -> Bool {
        guard index > 0 else { return true }
        return bounds(units.substring(with: units.rangeOfComposedCharacterSequence(at: index - 1)).unicodeScalars.last)
    }

    /// Whether a word ends before `index`: the text's end, or a space or a mark that is not `@`, an emoji's too, read by the whole
    /// character there.
    private static func endsWord(_ units: NSString, after index: Int) -> Bool {
        index >= units.length || bounds(units.substring(with: units.rangeOfComposedCharacterSequence(at: index)).unicodeScalars.first)
    }

    private static func bounds(_ scalar: Unicode.Scalar?) -> Bool {
        guard let scalar, scalar != "@", scalar != "_", scalar != "-" else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar)
            || scalar.properties.isVariationSelector
    }
}
