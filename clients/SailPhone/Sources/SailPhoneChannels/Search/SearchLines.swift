import Foundation
import SailAPI
import SailDesign
import SailPanels
import SailSession

/// What a search found, as its rows read, apart from how they draw: every word the server sent cleaned before it is drawn or spoken
/// (``Shown``: no control or reordering characters, one line), with where the query's words stand in it (``SearchMarks``), and the
/// age of each at `now`. A message's author is named as the channel's members held by the store name them, "You" for the person;
/// where the store holds no members of its channel the row names no one rather than ask (the server's hit carries no name). A thread
/// the store holds leads with its state's mark as Home's rows do, as it stood when found; one it does not, with the quiet ring.
struct SearchLines: Equatable {
    /// What the store holds of a thread a row names: its row's facts, and whether it is restricted.
    struct Held {
        let facts: ThreadRowFacts
        let restricted: Bool
    }

    struct Thread: Equatable, Identifiable {
        let id: String
        /// Its state's mark; nil, none drawn, for a thread the store does not hold, one in no state (nothing dot-like stands for
        /// "nothing to say") or one that needs the person, whose row says so in words (``needsYou``).
        let mark: ThreadMark?
        /// It needs the person: its row says "Needs you" in words.
        let needsYou: Bool
        /// Its state's word, as VoiceOver says it before the title; empty for the ring.
        let state: String
        let title: Marked
        /// The server's snippet where it says more than the title (a long title cut around its match); else nil.
        let snippet: Marked?
        let channel: Shown
        let restricted: Bool
        let age: String

        var said: String {
            [state, title.text, snippet?.text, "in " + channel.text, restricted ? "Restricted" : nil, age].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    struct Message: Equatable, Identifiable {
        let id: String
        let thread: String
        let snippet: Marked
        let by: Shown?
        let face: PeopleRoster.Face?
        /// The thread's title, else its channel, then its channel: where it was said.
        let place: String
        let age: String

        var said: String {
            [by.map { $0.text + ":" }, snippet.text, "in " + place, age].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    struct Person: Equatable, Identifiable {
        let id: String
        let name: Marked
        /// Their handle with its `@`; empty where none is known.
        let handle: Shown
        let you: Bool
    }

    /// A knowledge file found (WIRE.md 4zx): its kind's glyph, its name with the query marked, whose it is and its folder, the
    /// server's snippet of its words on one line with the query marked, and when it last changed; whose it is opens its page.
    struct Knowledge: Equatable, Identifiable {
        let id: String
        let scope: KnowledgeScope
        let symbol: Symbol
        let name: Marked
        /// Whose it is ("Company", "Mine", "# sales"), then its folder where it is in one.
        let place: String
        let snippet: Marked?
        let age: String

        var said: String {
            [name.text, place, snippet?.text, age].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    /// Cleaned words and the ranges of them a row marks.
    struct Marked: Equatable {
        let text: String
        let marks: [Range<String.Index>]

        /// `raw` cleaned, its words that start with the query's marked; or, for a person's name (`whole`), each place the whole
        /// query stands, as the server matches people.
        init(_ raw: String, query: String, otherwise: String = "", whole: Bool = false) {
            text = Shown(raw, otherwise: otherwise).text
            marks = whole ? SearchMarks.substrings(in: text, query: query) : SearchMarks.ranges(in: text, query: query)
        }
    }

    let threads: [Thread]
    let messages: [Message]
    let people: [Person]
    let artifacts: [ArtifactRow]
    let knowledge: [Knowledge]

    @MainActor
    init(
        _ results: SearchModel.Results, now: Date, me: (id: String, name: String)?, member: (_ id: String, _ channel: String) -> Member?, facts: (_ thread: String) -> ThreadRowFacts?,
        artifact: (Artifact) -> ArtifactRow
    ) {
        let query = results.key.query
        let age = { (date: Date?) in date.map { Ago.short(now.timeIntervalSince($0)) } ?? "" }
        threads = results.threads.map { found in
            let title = Marked(found.title, query: query, otherwise: ArtifactWords.untitled)
            let snippet = Marked(found.snippet, query: query)
            let held = facts(found.id)
            return Thread(
                id: found.id, mark: held.flatMap(Self.mark), needsYou: held.map(Self.needsYou) ?? false, state: held.map(ThreadMark.said) ?? "", title: title, snippet: snippet.text.isEmpty || snippet.text == title.text ? nil : snippet, channel: Shown(found.channelName, otherwise: "channel"),
                restricted: found.visibility == .known(.restricted), age: age(found.lastAt)
            )
        }
        messages = results.messages.map { found in
            let mine = found.author == me?.id
            let held = mine ? nil : member(found.author, found.channelID)
            let by: Shown? = mine ? Shown(SearchWords.you) : held.map { Shown($0.name, otherwise: SessionStore.someone) }
            let channel = "# " + Shown(found.channelName, otherwise: "channel").text
            let title = Shown(found.threadTitle ?? "", otherwise: "").text
            return Message(
                id: found.id, thread: found.threadID, snippet: Marked(found.snippet.isEmpty ? found.text : found.snippet, query: query), by: by,
                face: held.map(Self.face) ?? (mine ? me.map { .person(Shown($0.name, otherwise: SearchWords.you).text) } : nil), place: title.isEmpty ? channel : title + " · " + channel,
                age: age(found.at)
            )
        }
        people = results.people.map { found in
            let handle = Shown(found.handle, otherwise: "")
            return Person(
                id: found.id, name: Marked(found.name, query: query, otherwise: handle.text, whole: true), handle: Shown("@" + handle.text), you: found.id == me?.id
            )
        }
        artifacts = results.artifacts.map(artifact)
        knowledge = results.knowledge.compactMap { found in Self.knowledge(found, query: query, age: age(found.updatedAt)) }
    }

    /// A knowledge file found as its row reads it; nil for one of a scope this app does not know, which opens nowhere.
    static func knowledge(_ found: SearchKnowledge, query: String, age: String) -> Knowledge? {
        guard let scope = KnowledgeScope(of: found) else { return nil }
        let named = DiffFacts.split(found.path)
        let whose: String
        switch scope {
        case .company: whose = KnowledgeWords.company
        case .mine: whose = KnowledgeWords.mine
        case .channel: whose = "# " + Shown(found.channelName ?? "", otherwise: "channel").text
        }
        let folder = Shown(named.folder, otherwise: "").text
        let snippet = Marked(found.snippet, query: query)
        return Knowledge(
            id: found.id, scope: scope, symbol: KnowledgeKind.symbol(found.path), name: Marked(named.name, query: query, otherwise: found.path), place: folder.isEmpty ? whose : whose + " · " + folder,
            snippet: snippet.text.isEmpty ? nil : snippet, age: age
        )
    }

    /// The mark a thread's row draws from its facts: its state's, none where it is in no state or needs the person (its words say
    /// that).
    static func mark(_ facts: ThreadRowFacts) -> ThreadMark? {
        let mark = ThreadMark(facts)
        return mark == .idle || mark == .needsYou ? nil : mark
    }

    /// Whether a thread's row says it needs the person.
    static func needsYou(_ facts: ThreadRowFacts) -> Bool {
        ThreadMark(facts) == .needsYou
    }

    /// A member's face as People and agents draws it.
    static func face(_ member: Member) -> PeopleRoster.Face {
        switch member.kind {
        case .known(.companyAgent): .companyAgent(member.name)
        case .known(.agent): .agent(member.name, harness: member.harness?.rawValue ?? member.id)
        default: .person(member.name)
        }
    }
}

/// The lines of the results shown, made once for each set of them: drawing again as the person types, or as a search is read over
/// them, makes none; a page appended, or another answer shown, makes them anew.
@MainActor
final class SearchLinesCache {
    /// How many times lines were made: what a test counts.
    private(set) var made = 0
    private var held: (stamp: Stamp, lines: SearchLines)?

    private struct Stamp: Equatable {
        let key: SearchModel.Key
        let counts: [Int]
        let next: String?
    }

    func lines(for results: SearchModel.Results, make: (SearchModel.Results) -> SearchLines) -> SearchLines {
        let stamp = Stamp(key: results.key, counts: SearchModel.Scope.allCases.map(results.count), next: results.next)
        if let held, held.stamp == stamp { return held.lines }
        made += 1
        let lines = make(results)
        held = (stamp, lines)
        return lines
    }
}
