import Foundation
import SailAPI
import SailDesign
import SailPanels
import SailSession

/// What a search found, as its rows read, apart from how they draw: every word the server sent cleaned before it is drawn or spoken
/// (``Shown``: no control or reordering characters, one line), with where the query's words stand in it (``SearchMarks``), and the
/// age of each at `now`. A message's author is named as the channel's members held by the store name them, "You" for the person;
/// where the store holds no members of its channel the row names no one rather than ask (the server's hit carries no name).
struct SearchLines: Equatable {
    struct Thread: Equatable, Identifiable {
        let id: String
        let title: Marked
        /// The server's snippet where it says more than the title (a long title cut around its match); else nil.
        let snippet: Marked?
        let channel: Shown
        let restricted: Bool
        let age: String

        var said: String {
            [title.text, snippet?.text, "in " + channel.text, restricted ? "Restricted" : nil, age].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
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
        let handle: Shown
        let you: Bool
    }

    /// Cleaned words and the ranges of them a row marks.
    struct Marked: Equatable {
        let text: String
        let marks: [Range<String.Index>]

        init(_ raw: String, query: String, otherwise: String = "") {
            text = Shown(raw, otherwise: otherwise).text
            marks = SearchMarks.ranges(in: text, query: query)
        }
    }

    let threads: [Thread]
    let messages: [Message]
    let people: [Person]
    let artifacts: [ArtifactRow]

    @MainActor
    init(_ results: SearchModel.Results, now: Date, me: String?, member: (_ id: String, _ channel: String) -> Member?, artifact: (Artifact) -> ArtifactRow) {
        let query = results.key.query
        let age = { (date: Date?) in date.map { Ago.short(now.timeIntervalSince($0)) } ?? "" }
        threads = results.threads.map { found in
            let title = Marked(found.title, query: query, otherwise: ArtifactWords.untitled)
            let snippet = Marked(found.snippet, query: query)
            return Thread(
                id: found.id, title: title, snippet: snippet.text.isEmpty || snippet.text == title.text ? nil : snippet, channel: Shown(found.channelName, otherwise: "channel"),
                restricted: found.visibility == .known(.restricted), age: age(found.lastAt)
            )
        }
        messages = results.messages.map { found in
            let held = found.author == me ? nil : member(found.author, found.channelID)
            let by: Shown? = found.author == me ? Shown("You") : held.map { Shown($0.name, otherwise: SessionStore.someone) }
            let channel = "# " + Shown(found.channelName, otherwise: "channel").text
            let title = Shown(found.threadTitle ?? "", otherwise: "").text
            return Message(
                id: found.id, thread: found.threadID, snippet: Marked(found.snippet.isEmpty ? found.text : found.snippet, query: query), by: by,
                face: held.map(Self.face) ?? (found.author == me ? by.map { .person($0.text) } : nil), place: title.isEmpty ? channel : title + " · " + channel,
                age: age(found.at)
            )
        }
        people = results.people.map { found in
            Person(id: found.id, name: Marked(found.name, query: query, otherwise: found.handle), handle: Shown("@" + found.handle), you: found.id == me)
        }
        artifacts = results.artifacts.map(artifact)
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
