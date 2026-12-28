import Foundation
import SailAPI
import SailDesign
import SailPanels
import SailPhoneShell
import SailSession

/// What a filter shows before words are typed, so a tile is of use at once: only what the app already holds or reads cheaply, once,
/// as the filter is chosen. Threads are the person's recent threads (the drawer's Recents, kept on the device); People, the
/// company's people as the store holds them (the members of the channels it has listed); Artifacts, the company's list's first page,
/// held while the filter shows (``list(_:)``). Messages show nothing before words, and Knowledge nothing either: its list is ordered
/// by path, never by when a file changed (WIRE.md 4zu, 4zw), so it cannot say which are newest. A kind with none shows nothing.
@MainActor
enum SearchLatest {
    /// The person's recent threads, newest first as the device keeps them, each as a thread a search found reads: where the store
    /// holds the thread (`held`), its state's mark and whether it is restricted, as a found thread's row says them; where it does not,
    /// no mark at all.
    static func threads(_ recents: [Recent], held: (_ thread: String) -> SearchLines.Held?) -> [SearchLines.Thread] {
        recents.filter { $0.kind == .thread }.map { recent in
            let known = held(recent.place)
            return SearchLines.Thread(
                id: recent.place, mark: known.flatMap { SearchLines.mark($0.facts) }, needsYou: known.map { SearchLines.needsYou($0.facts) } ?? false, state: known.map { ThreadMark.said($0.facts) } ?? "",
                title: SearchLines.Marked(recent.title, query: "", otherwise: ArtifactWords.untitled), snippet: nil,
                channel: Shown(channel(of: recent), otherwise: "channel"), restricted: known?.restricted ?? false, age: ""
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
