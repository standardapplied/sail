import Foundation
import SailAPI
import SailDesign
import SailPanels
import SailPhoneShell
import SailSession

/// The words of a field that carries a filter's chip (``SearchFootField``), apart from how it draws. The software keyboard tells a
/// field nothing of a backspace with no words left, so while a chip stands the field holds one unseen mark (a zero-width space)
/// before the words: that backspace takes the mark, and the mark's going lets the chip go. The mark is never part of the words
/// asked, kept or shown elsewhere.
enum SearchChipText {
    static let mark = "\u{200B}"

    /// What the field reads back: the words, and whether the chip is to go (it stood and its mark is gone).
    struct Read: Equatable {
        let text: String
        let letsGo: Bool
    }

    /// What the field holds for `text`, with or without a `chip`.
    static func shown(_ text: String, chip: Bool) -> String {
        chip ? mark + text : text
    }

    /// The field's words `shown` read back, with or without a `chip` standing.
    static func read(_ shown: String, chip: Bool) -> Read {
        let text = shown.replacingOccurrences(of: mark, with: "")
        return Read(text: text, letsGo: chip && !shown.contains(mark))
    }
}

/// What a filter shows before words are typed, so a tile is of use at once: only what the app already holds or reads cheaply, once,
/// as the filter is chosen. Threads are the person's recent threads (the drawer's Recents, kept on the device); People, the
/// company's people as the store holds them (the members of the channels it has listed); Artifacts, the company's list's first page,
/// held while the filter shows (``list(_:)``). Messages show nothing before words, and Knowledge nothing either: its list is ordered
/// by path, never by when a file changed (WIRE.md 4zu, 4zw), so it cannot say which are newest. A kind with none shows nothing.
@MainActor
enum SearchLatest {
    /// The person's recent threads, newest first as the device keeps them, each as a thread a search found reads, its state's mark
    /// where the store holds the thread (`facts`).
    static func threads(_ recents: [Recent], facts: (_ thread: String) -> ThreadRowFacts?) -> [SearchLines.Thread] {
        recents.filter { $0.kind == .thread }.map { recent in
            let held = facts(recent.place)
            return SearchLines.Thread(
                id: recent.place, mark: held.map(ThreadMark.init) ?? .idle, state: held.map(ThreadMark.said) ?? "",
                title: SearchLines.Marked(recent.title, query: "", otherwise: ArtifactWords.untitled), snippet: nil,
                channel: Shown(channel(of: recent), otherwise: "channel"), restricted: false, age: ""
            )
        }
    }

    /// A recent thread's channel by name: its line under the title says it with its sign (`# app`), which a search's row draws itself.
    private static func channel(of recent: Recent) -> String {
        let signed = ChannelRow.sign + " "
        return recent.subtitle.hasPrefix(signed) ? String(recent.subtitle.dropFirst(signed.count)) : recent.subtitle
    }

    /// The company's people among `members` (each channel's, as the store holds them): people only, not those who left, once each,
    /// by name; `me` said to be the person.
    static func people(_ members: [String: [Member]], me: String?) -> [SearchLines.Person] {
        var seen = Set<String>()
        var people: [Member] = []
        for channel in members.keys.sorted() {
            for member in members[channel] ?? [] where member.kind == .known(.person) && !member.left && seen.insert(member.id).inserted {
                people.append(member)
            }
        }
        let named = people.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return named.map { member in
            let handle = Shown(member.handle ?? "", otherwise: "").text
            return SearchLines.Person(
                id: member.id, name: SearchLines.Marked(member.name, query: "", otherwise: handle, whole: true), handle: Shown(handle.isEmpty ? "" : "@" + handle, otherwise: ""),
                you: member.id == me
            )
        }
    }

    /// The store's list a filter holds while it shows, by its key: the company's artifacts for Artifacts; none for the rest.
    static func list(_ filter: SearchModel.Scope) -> String? {
        filter == .artifacts ? SessionStore.everyArtifact : nil
    }
}
