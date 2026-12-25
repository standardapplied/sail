import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import Testing

/// The search page's model alone, over a server that answers `GET /v1/search` as it was recorded and `GET /v1/artifacts?q=` in the
/// server's shape, counting what it is asked: how many requests typing, a scope, the same query, an old answer, a page and a short
/// query cost, and what is shown meanwhile.
@MainActor
@Suite struct SearchModelTests {
    /// A server answering every search from the recorded answer, its query put back as asked; it counts the searches, keeps their
    /// queries, refuses where told, and holds the answer to a query a test names until it lets it go.
    actor Server: Transport {
        var asked: [HTTPRequest] = []
        var refusing: (status: Int, body: String)?
        var holding: String?
        var held: [CheckedContinuation<Void, Never>] = []
        /// The pages a paged scope has, and the cursor of each next one.
        var pages = 3
        let recorded: Data
        let paged: Data

        init() throws {
            recorded = try Exchange("search-all", in: "wire").body
            paged = try Exchange("search-messages-paged", in: "wire").body
        }

        func hold(_ query: String?) {
            holding = query
        }

        func letGo() {
            for waiting in held { waiting.resume() }
            held = []
        }

        func refuse(_ status: Int, _ body: String) {
            refusing = (status, body)
        }

        var searches: Int {
            asked.count
        }

        func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
            asked.append(request)
            let items = URLComponents(string: "https://x" + request.path)?.queryItems ?? []
            let query = items.first { $0.name == "q" }?.value ?? ""
            if query == holding { await withCheckedContinuation { held.append($0) } }
            if let refusing { return HTTPResponse(status: refusing.status, body: Data(refusing.body.utf8)) }
            if request.path.hasPrefix("/v1/artifacts") { return HTTPResponse(status: 200, headers: ["seq": "1"], body: artifacts(cursor: items.first { $0.name == "cursor" }?.value)) }
            let scope = items.first { $0.name == "scope" }?.value
            if scope == "messages" { return HTTPResponse(status: 200, headers: ["seq": "1"], body: page(query, before: items.first { $0.name == "before" }?.value)) }
            return HTTPResponse(status: 200, headers: ["seq": "23"], body: answer(query, from: recorded))
        }

        func open(_ request: HTTPRequest) throws(SailError) -> HTTPStream {
            throw .unreachable("no stream")
        }

        private func answer(_ query: String, from body: Data) -> Data {
            var object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            object["query"] = query
            return (try? JSONSerialization.data(withJSONObject: object)) ?? body
        }

        /// The recorded page of messages, one message each, numbered by its cursor; the last of ``pages`` has no next.
        private func page(_ query: String, before: String?) -> Data {
            let number = before.flatMap { Int($0.dropFirst("p".count)) } ?? 1
            var object = (try? JSONSerialization.jsonObject(with: answer(query, from: paged))) as? [String: Any] ?? [:]
            var messages = object["messages"] as? [[String: Any]] ?? []
            if var first = messages.first {
                first["id"] = "m.\(number)"
                messages = [first]
            }
            object["messages"] = messages
            object["next"] = number < pages ? "p\(number + 1)" : nil
            return (try? JSONSerialization.data(withJSONObject: object)) ?? paged
        }

        private func artifacts(cursor: String?) -> Data {
            let id = cursor == nil ? "art_1" : "art_2"
            let artifact: [String: Any] = [
                "id": id, "title": "Northwind plan", "kind": "doc", "mime_type": "text/markdown", "filename": "plan.md", "content_hash": "ab",
                "size_bytes": 12, "scope": "channel", "channel_id": "c", "thread_id": "t", "owner_id": "fde_1", "created_by": "fde_1",
                "created_at": "2026-11-27T09:00:00.000Z", "updated_at": "2026-11-27T09:00:00.000Z",
            ]
            var object: [String: Any] = ["artifacts": [artifact], "schema_version": 1]
            if cursor == nil { object["next_cursor"] = "c2" }
            return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        }
    }

    let server: Server
    let model: SearchModel

    init() throws {
        let made = try Server()
        server = made
        let client = SailClient(transport: made, token: "tok")
        // The pause is waited out at once: what typing costs is counted by what is asked, not by a clock.
        model = SearchModel(reach: { client }, sleep: { _ in await Task.yield() })
    }

    /// Types `words` a key at a time, as quickly as a person might: no turn of the main queue between keys.
    func typing(_ words: String) {
        for end in words.indices { model.type(String(words[...end])) }
    }

    func settled() async -> Bool {
        await eventually { !model.searching && model.paging != .reading }
    }

    @Test func typingAWordQuicklyAsksOnce() async throws {
        typing("northwind")
        #expect(await settled())
        #expect(await server.searches == 1)
        let request = try #require(await server.asked.first)
        #expect(request.path == "/v1/search?q=northwind&limit=4")
        #expect(model.current)
        #expect(model.shown?.threads.count == 2 && model.shown?.messages.count == 2)
    }

    @Test func underTwoCharactersAsksNothingAndShowsNothing() async {
        model.type("n")
        model.type(" n ")
        model.submit()
        for _ in 0 ..< 5 { await Task.yield() }
        #expect(await server.searches == 0)
        #expect(!model.asks && model.shown == nil && !model.searching)
    }

    @Test func aScopeChosenAsksOnceAndBackIsAnsweredFromWhatIsKept() async throws {
        typing("northwind")
        #expect(await settled())
        model.choose(.messages)
        #expect(await settled())
        #expect(await server.searches == 2)
        #expect(await server.asked.last?.path == "/v1/search?q=northwind&scope=messages&limit=20")
        model.choose(.all)
        #expect(await settled())
        #expect(await server.searches == 2)
        #expect(model.shown?.key.scope == .all)
    }

    @Test func theSameQueryAgainAsksNothing() async {
        typing("northwind")
        #expect(await settled())
        model.submit()
        model.type("northwind ")
        model.submit()
        #expect(await settled())
        #expect(await server.searches == 1)
        model.type("north")
        #expect(await settled())
        model.type("northwind")
        #expect(await settled())
        #expect(await server.searches == 2)
        #expect(model.shown?.key.query == "northwind")
    }

    @Test func anOldAnswerLandingAfterANewQueryIsDropped() async {
        await server.hold("north")
        model.type("north")
        #expect(await eventually { await server.searches == 1 })
        model.type("northwind")
        #expect(await eventually { await server.searches == 2 })
        #expect(await settled())
        #expect(model.shown?.key.query == "northwind")
        await server.letGo()
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(model.shown?.key.query == "northwind")
        #expect(await server.searches == 2)
    }

    @Test func whatTheLastQueryFoundStaysWhileTheNextIsRead() async {
        typing("northwind")
        #expect(await settled())
        await server.hold("northwind q4")
        model.type("northwind q4")
        #expect(model.searching)
        #expect(model.shown?.key.query == "northwind")
        #expect(!model.current)
        #expect(await eventually { await server.searches == 2 })
        await server.letGo()
        #expect(await settled())
        #expect(model.shown?.key.query == "northwind q4")
    }

    @Test func returnAsksAtOnceAndTheWaitingKeyAsksNoMore() async {
        model.type("northwind")
        model.submit()
        #expect(await settled())
        #expect(await server.searches == 1)
    }

    @Test func eachPageIsOneRequestAndAppends() async throws {
        typing("northwind")
        model.choose(.messages)
        #expect(await settled())
        #expect(await server.searches == 1)
        #expect(model.shown?.next == "p2")
        model.more()
        model.more()
        #expect(await settled())
        #expect(await server.searches == 2)
        #expect(await server.asked.last?.path == "/v1/search?q=northwind&scope=messages&limit=20&before=p2")
        model.more()
        #expect(await settled())
        #expect(await server.searches == 3)
        #expect(model.shown?.messages.map(\.id) == ["m.1", "m.2", "m.3"])
        #expect(model.shown?.next == nil)
        model.more()
        #expect(await settled())
        #expect(await server.searches == 3)
    }

    @Test func allDoesNotPage() async {
        typing("northwind")
        #expect(await settled())
        model.more()
        #expect(await settled())
        #expect(await server.searches == 1)
    }

    @Test func artifactsAreAskedOfTheirOwnRouteAndPage() async throws {
        typing("northwind")
        model.choose(.artifacts)
        #expect(await settled())
        #expect(await server.searches == 1)
        #expect(await server.asked.first?.path == "/v1/artifacts?q=northwind&limit=20")
        model.more()
        #expect(await settled())
        #expect(await server.asked.last?.path == "/v1/artifacts?q=northwind&limit=20&cursor=c2")
        #expect(model.shown?.artifacts.map(\.id) == ["art_1", "art_2"])
    }

    @Test func aChannelNarrowsTheSearchAndLettingItGoAsksAgain() async throws {
        let client = SailClient(transport: server, token: "tok")
        let narrowed = SearchModel(channel: "c1", reach: { client }, sleep: { _ in await Task.yield() })
        narrowed.type("northwind")
        narrowed.submit()
        #expect(await eventually { !narrowed.searching })
        #expect(await server.asked.last?.path == "/v1/search?q=northwind&channel_id=c1&limit=4")
        narrowed.everywhere()
        #expect(await eventually { !narrowed.searching })
        #expect(await server.searches == 2)
        #expect(await server.asked.last?.path == "/v1/search?q=northwind&limit=4")
    }

    @Test func theQueryIsPercentEncodedInItsRequest() async throws {
        model.type("café & co?#")
        model.submit()
        #expect(await settled())
        let path = try #require(await server.asked.first?.path)
        #expect(path == "/v1/search?q=caf%C3%A9%20%26%20co%3F%23&limit=4")
    }

    @Test func aRefusalIsSaidInTheServersWordsAndTryAgainAsksOnce() async {
        await server.refuse(422, #"{"error":{"code":"invalid_request","message":"Search query must be between 2 and 200 characters.","schema_version":1},"schema_version":1}"#)
        model.type(String(repeating: "a", count: 201))
        model.submit()
        #expect(await settled())
        #expect(model.failure?.description == "Search query must be between 2 and 200 characters.")
        #expect(model.shown == nil)
        model.retry()
        #expect(await settled())
        #expect(await server.searches == 2)
    }

    @Test func clearingTheFieldLetsGoOfWhatWasFound() async {
        typing("northwind")
        #expect(await settled())
        model.type("")
        #expect(model.shown == nil && !model.searching)
        #expect(await server.searches == 1)
    }

    @Test func allSaysWhetherAKindIsWholeByTheFewItAsked() async throws {
        typing("northwind")
        #expect(await settled())
        let shown = try #require(model.shown)
        #expect(shown.whole(.threads) && shown.whole(.people))
    }
}

/// Whether `condition` holds within `turns` turns of the main queue, asked again after each: a wait counted in turns, never on the
/// clock, so a host that holds the process up spends none of it.
@MainActor
func eventually(turns: Int = 2000, _ condition: () async -> Bool) async -> Bool {
    for _ in 0 ..< turns {
        if await condition() { return true }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
    }
    return await condition()
}

/// The marks a row draws on what a search found.
@Suite struct SearchMarksTests {
    private func marked(_ text: String, _ query: String) -> [String] {
        SearchMarks.ranges(in: text, query: query).map { String(text[$0]) }
    }

    @Test func aWordIsMarkedWhereItStartsWithAWordOfTheQuery() {
        #expect(marked("Drafting Northwind pricing clause", "north") == ["North"])
        #expect(marked("Northwind Q4 renewal", "northwind q4") == ["Northwind", "Q4"])
        #expect(marked("renorthwind", "north") == [])
    }

    @Test func caseAndDiacriticsAreFoldedAsTheServerFoldsThem() {
        #expect(marked("Café crème", "cafe CREME") == ["Café", "crème"])
        #expect(marked("RÉSUMÉ draft", "résumé") == ["RÉSUMÉ"])
    }

    @Test func aQueryOfPatternCharactersMarksOnlyItsWords() {
        #expect(marked("a.*b (c) [d] north", ".* ( [ north") == ["north"])
        #expect(marked("anything", "\\") == [])
        #expect(marked("x", "x") == [])
    }

    @Test func theLongestWordOfTheQueryAWordStartsWithIsMarked() {
        #expect(marked("Northwind", "no northw") == ["Northw"])
    }
}
