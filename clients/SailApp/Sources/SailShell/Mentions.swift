import Foundation
import SailAPI

/// The `@` mentions of a composer's text (WIRE.md section 4, "Mentions"): who was picked from the list, and which of them still stand
/// in the text. A mention is its member's name after `@` (the members list names no handle), standing where it starts a word and
/// ends one; the ids sent are those standing, in the order they first stand, each once, at most ``most``, and at most one agent.
/// Positions are the text's UTF-16 offsets, as the text view counts them.
enum Mentions {
    /// How many ids a message names at most.
    static let most = 20
    /// How far before the caret an `@` is looked for: past any member's name.
    static let reach = 100

    /// A member picked from the list: what the text says of them, `@` and their name.
    struct Pick: Equatable, Sendable {
        let id: String
        let name: String
        let agent: Bool

        init(id: String, name: String, agent: Bool = false) {
            self.id = id
            self.name = name
            self.agent = agent
        }

        var token: String {
            "@" + name
        }
    }

    /// What the `@` list shows: the members it lists, whether the message names as many as it may (`full`), the text a pick takes
    /// the place of (the `@` and what follows it to the caret), and the row the keys are on.
    struct Listing: Equatable {
        let rows: [Pick]
        let full: Bool
        let replacing: NSRange
        var highlighted: Int?
    }

    /// The list for the `@` being typed before the caret of `text` (`selected`, where nothing is selected), the keys on its first row;
    /// nil where none is: no `@` starts a word there, Escape closed its list (`dismissed`, its offset), what follows it begins with a
    /// space, or a pick stands at it with the caret past its end, so a pick made is never listed again. It offers what
    /// ``listed(_:typed:named:room:agents:)`` does of `candidates`, the room for names less one for the agent the chip `brings` where
    /// that is not named, and of the agents only the thread's own (`threadAgent`), or the one already named, while there is one.
    static func listing(
        in text: String, selected: NSRange, picks: [Pick], candidates: [Pick], brings: String?, threadAgent: String?, dismissed: Int?
    ) -> Listing? {
        guard selected.length == 0, let typing = typing(in: text, caret: selected.location), typing.at != dismissed else { return nil }
        guard typing.typed.first.map({ !$0.isWhitespace }) ?? true else { return nil }
        guard !standing(picks, in: text).contains(where: { $0.range.location == typing.at && NSMaxRange($0.range) < selected.location }) else { return nil }
        let named = named(picks, in: text)
        let room = brings.map { brings in named.contains { $0.id == brings } ? most : most - 1 } ?? most
        let agents = (threadAgent ?? named.first(where: \.agent)?.id).map { Set([$0]) }
        let listed = listed(candidates, typed: typing.typed, named: named, room: room, agents: agents)
        guard !listed.rows.isEmpty || listed.full else { return nil }
        return Listing(rows: listed.rows, full: listed.full, replacing: NSRange(location: typing.at, length: selected.location - typing.at), highlighted: listed.rows.isEmpty ? nil : 0)
    }

    /// The `@` being typed before `caret`: where it stands and what follows it to the caret; nil where none starts a word on the
    /// caret's line within ``reach``.
    static func typing(in text: String, caret: Int) -> (at: Int, typed: String)? {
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
    static func standing(_ picks: [Pick], in text: String) -> [(pick: Pick, range: NSRange)] {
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

    /// The picks standing in `text`, each once, in the order they first stand, and only the first agent.
    static func named(_ picks: [Pick], in text: String) -> [Pick] {
        standing(picks, in: text).reduce(into: [Pick]()) { kept, standing in
            guard !kept.contains(where: { $0.id == standing.pick.id }), !(standing.pick.agent && kept.contains(where: \.agent)) else { return }
            kept.append(standing.pick)
        }
    }

    /// The ids a send names: those standing in `text`, and `agent`, the one it brings into the thread, after them where it does not
    /// stand; at most ``most`` in all, the agent kept.
    static func sent(_ picks: [Pick], in text: String, bringing agent: String?) -> [String] {
        let ids = named(picks, in: text).map(\.id)
        guard let agent, !ids.contains(agent) else { return Array(ids.prefix(most)) }
        return Array(ids.filter { id in !picks.contains { $0.id == id && $0.agent } }.prefix(most - 1)) + [agent]
    }

    /// What the list offers for `typed`: the `candidates` whose name (an agent's id too) holds it, as their order has them, no agent
    /// but `agents` where it names some; and, once `named` fills `room`, only those already named, `full` saying why.
    static func listed(_ candidates: [Pick], typed: String, named: [Pick], room: Int, agents: Set<String>?) -> (rows: [Pick], full: Bool) {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let matching = candidates.filter { pick in
            guard !pick.agent || agents?.contains(pick.id) != false else { return false }
            return typed.isEmpty || pick.name.range(of: typed, options: options) != nil || pick.agent && pick.id.range(of: typed, options: options) != nil
        }
        let full = Set(named.map(\.id)).count >= room
        return (full ? matching.filter { pick in named.contains { $0.id == pick.id } } : matching, full)
    }

    /// The members a channel's list offers: its people but `me` and those who left, then its agents, as the members list orders them.
    static func candidates(_ members: [Member], me: String?) -> [Pick] {
        members.filter { !$0.left && $0.id != me }.map { Pick(id: $0.id, name: $0.name, agent: $0.kind == .known(.agent)) }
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
