import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneChannels
import SailSession
import Testing

/// What a search's rows read, from what the server found: its words cleaned before they are drawn, the query's words marked in them,
/// a message's writer named only as the store's members name them, and the age of each.
@MainActor
@Suite struct SearchLinesTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let me = "fde_me"

    private func lines(_ results: SearchResults, query: String, scope: SearchModel.Scope = .all, members: [String: Member] = [:]) -> SearchLines {
        let found = SearchModel.Results(
            key: SearchModel.Key(query: query, scope: scope, channel: nil), threads: results.threads, messages: results.messages, people: results.people, artifacts: [],
            next: nil
        )
        return SearchLines(
            found, now: Self.now, me: (Self.me, "Uday"), member: { id, _ in members[id] }, facts: { _ in nil },
            artifact: { _ in ArtifactRow(id: "", kind: .file, title: Shown(""), detail: "") }
        )
    }

    private func marked(_ marked: SearchLines.Marked) -> [String] {
        marked.marks.map { String(marked.text[$0]) }
    }

    @Test func theRecordedThreadsReadWithTheirMatchesMarkedAndNoSnippetThatOnlySaysTheTitle() throws {
        let recorded = try Endpoint<SearchResults>.search("Northwind").decode(try Support.goldens.exchange("search-all", in: "wire").response)
        let read = lines(recorded, query: "north")
        let first = try #require(read.threads.first)
        #expect(first.title.text == "Northwind Q4 renewal")
        #expect(marked(first.title) == ["North"])
        #expect(first.snippet == nil)
        #expect(first.channel.text == "acme")
        #expect(read.messages.first.map { marked($0.snippet) } == ["North"])
        #expect(read.messages.first?.place == "Northwind Q4 renewal · # acme")
    }

    @Test func wordsThatReorderOrHideThemselvesAreTakenOutBeforeTheyAreMarked() {
        let thread = SearchThread(id: "t", channelID: "c", channelName: "a\u{202E}pp", title: "North\u{200B}wind \u{202E}lacitirc\u{202C}\nplan", snippet: "North\u{200B}wind \u{202E}lacitirc\u{202C}\nplan")
        let read = lines(SearchResults(query: "northwind", threads: [thread]), query: "northwind")
        #expect(read.threads.first?.title.text == "Northwind lacitirc plan")
        #expect(read.threads.first.map { marked($0.title) } == ["Northwind"])
        #expect(read.threads.first?.channel.text == "app")
    }

    @Test func aWriterIsNamedOnlyAsTheMembersHeldNameThem() throws {
        let at = Self.now.addingTimeInterval(-120)
        func said(by author: String) -> SearchMessage {
            SearchMessage(id: "t.\(author)", threadID: "t", channelID: "c", channelName: "app", threadTitle: nil, seq: 1, author: author, text: "Ship it", snippet: "Ship it", at: at)
        }
        let ada = Member(channelID: "c", kind: .known(.person), id: "fde_ada", name: "Ada Lovelace", left: false)
        let read = lines(SearchResults(query: "ship", messages: [said(by: "fde_ada"), said(by: Self.me), said(by: "fde_unknown")]), query: "ship", members: ["fde_ada": ada])
        #expect(read.messages.map { $0.by?.text } == ["Ada Lovelace", "You", nil])
        #expect(read.messages.map(\.place) == ["# app", "# app", "# app"])
        #expect(read.messages.first?.age == "2 min")
    }

    @Test func thePersonIsSaidToBeThemselvesAndANameLeftEmptyIsTheirHandle() {
        let read = lines(SearchResults(query: "ad", people: [SearchPerson(id: Self.me, handle: "uday", name: "Uday"), SearchPerson(id: "p", handle: "ada", name: "\u{200B}")]), query: "ad")
        #expect(read.people.map(\.you) == [true, false])
        #expect(read.people.map(\.name.text) == ["Uday", "ada"])
        #expect(read.people.map(\.handle.text) == ["@uday", "@ada"])
    }

    @Test func aPersonIsMarkedWhereverTheQueryStandsAndAHandleIsCleaned() {
        let read = lines(SearchResults(query: "love", people: [SearchPerson(id: "p", handle: "a\u{202E}da", name: "")]), query: "da")
        #expect(read.people.first?.name.text == "ada" && read.people.first?.handle.text == "@ada")
        let ada = lines(SearchResults(query: "love", people: [SearchPerson(id: "p", handle: "ada", name: "Ada Lovelace")]), query: "love")
        #expect(ada.people.first.map { marked($0.name) } == ["Love"])
    }

    @Test func aMessageByThePersonIsTheirsAndAThreadNotHeldLeadsWithTheRing() {
        let said = SearchMessage(id: "t.1", threadID: "t", channelID: "c", channelName: "app", threadTitle: nil, seq: 1, author: Self.me, text: "Ship it", snippet: "Ship it", at: Self.now)
        let thread = SearchThread(id: "t", channelID: "c", channelName: "app", title: "Ship", snippet: "Ship")
        let read = lines(SearchResults(query: "ship", messages: [said], threads: [thread]), query: "ship")
        #expect(read.messages.first?.face == .person("Uday"))
        #expect(read.threads.first?.mark == .idle && read.threads.first?.state == "")
    }

    @Test func linesAreMadeOncePerSetOfResultsNotOnEveryKeystrokeOrRead() {
        let cache = SearchLinesCache()
        let key = SearchModel.Key(query: "ship", scope: .messages, channel: nil)
        let message = SearchMessage(id: "t.1", threadID: "t", channelID: "c", channelName: "app", threadTitle: nil, seq: 1, author: "a", text: "Ship it", snippet: "Ship it", at: Self.now)
        let first = SearchModel.Results(key: key, messages: [message], next: "p2")
        let make = { (results: SearchModel.Results) in self.lines(SearchResults(query: results.key.query, messages: results.messages), query: results.key.query, scope: .messages) }
        for _ in 0 ..< 9 { _ = cache.lines(for: first, make: make) }
        #expect(cache.made == 1)
        let paged = SearchModel.Results(key: key, messages: [message, message], next: "p3")
        _ = cache.lines(for: paged, make: make)
        _ = cache.lines(for: paged, make: make)
        #expect(cache.made == 2)
    }
}
