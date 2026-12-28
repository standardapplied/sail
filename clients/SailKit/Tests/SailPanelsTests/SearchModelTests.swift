import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import Testing

/// The search page's model alone, over a server that answers `GET /v1/search` as it was recorded and `GET /v1/artifacts?q=` in the
/// server's shape, and a pause the test lets pass, counting what it is asked: how many requests typing, a scope, the same query, an
/// old answer, a page and a short or long query cost, and what is shown and said meanwhile.
@MainActor
@Suite struct SearchModelTests {
    /// A server answering every search from the recorded answer, its query put back as asked. It counts the searches, refuses where
    /// told, and holds the answer to a query or a page a test names until it lets it go; a request whose task was cancelled while
    /// held then fails as a cancelled connection does, and is counted.
    actor Server: Transport {
        var asked: [HTTPRequest] = []
        var refusing: (status: Int, body: String)?
        var holding: Set<String> = []
        var holdingCursor: String?
        var held: [CheckedContinuation<Void, Never>] = []
        var cancelled = 0
        /// The pages a paged scope has, and the cursor of each next one.
        var pages = 3
        var recorded: Data
        let paged: Data
        let knowing: Data

        init() throws {
            recorded = try Exchange("search-all", in: "wire").body
            paged = try Exchange("search-messages-paged", in: "wire").body
            knowing = try Exchange("search-knowledge", in: "wire").body
        }

        /// Every search of everything answered with the recorded knowledge hit beside the rest, as `scope=all` sends one (WIRE.md 4zx).
        func findKnowledge() {
            var object = (try? JSONSerialization.jsonObject(with: recorded)) as? [String: Any] ?? [:]
            let found = (try? JSONSerialization.jsonObject(with: knowing)) as? [String: Any] ?? [:]
            object["knowledge"] = found["knowledge"]
            recorded = (try? JSONSerialization.data(withJSONObject: object)) ?? recorded
        }

        /// Every search answered from the recorded one that found artifacts too.
        func findArtifacts() throws {
            recorded = try Exchange("search-all-with-artifacts", in: "wire").body
        }

        func hold(_ queries: String..., cursor: String? = nil) {
            (holding, holdingCursor) = (Set(queries), cursor)
        }

        func letGo() {
            (holding, holdingCursor) = ([], nil)
            for waiting in held { waiting.resume() }
            held = []
        }

        /// Lets the answer held longest go, and it alone.
        func letTheFirstGo() {
            guard !held.isEmpty else { return }
            held.removeFirst().resume()
        }

        func refuse(_ status: Int, _ body: String) {
            refusing = (status, body)
        }

        var searches: Int {
            asked.count
        }

        var holds: Int {
            held.count
        }

        func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
            asked.append(request)
            let items = URLComponents(string: "https://x" + request.path)?.queryItems ?? []
            let value = { (name: String) in items.first { $0.name == name }?.value }
            let query = value("q") ?? ""
            let cursor = value("before") ?? value("cursor")
            if holding.contains(query) || (cursor != nil && cursor == holdingCursor) {
                await withCheckedContinuation { held.append($0) }
                if Task.isCancelled {
                    cancelled += 1
                    throw .unreachable("cancelled")
                }
            }
            if let refusing { return HTTPResponse(status: refusing.status, body: Data(refusing.body.utf8)) }
            if request.path.hasPrefix("/v1/artifacts") { return HTTPResponse(status: 200, headers: ["seq": "1"], body: artifacts(cursor: cursor)) }
            if value("scope") == "messages" { return HTTPResponse(status: 200, headers: ["seq": "1"], body: page(query, before: cursor)) }
            if value("scope") == "knowledge" { return HTTPResponse(status: 200, headers: ["seq": "1"], body: knowledge(query, before: cursor)) }
            if value("scope") == "people" { return HTTPResponse(status: 200, headers: ["seq": "1"], body: people(query)) }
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

        /// The recorded knowledge hit, one a page, its id numbered by its cursor; the second page is the last.
        private func knowledge(_ query: String, before: String?) -> Data {
            let number = before.flatMap { Int($0.dropFirst("k".count)) } ?? 1
            var object = (try? JSONSerialization.jsonObject(with: answer(query, from: knowing))) as? [String: Any] ?? [:]
            var files = object["knowledge"] as? [[String: Any]] ?? []
            if var first = files.first {
                first["id"] = "knw_\(number)"
                files = [first]
            }
            object["knowledge"] = files
            object["next"] = number < 2 ? "k\(number + 1)" : nil
            return (try? JSONSerialization.data(withJSONObject: object)) ?? knowing
        }

        /// As many people as the server's most: the People scope's page is full.
        private func people(_ query: String) -> Data {
            var object = (try? JSONSerialization.jsonObject(with: answer(query, from: recorded))) as? [String: Any] ?? [:]
            object["people"] = (1 ... SearchModel.peopleLimit).map { ["id": "fde_\($0)", "handle": "ada\($0)", "name": "Ada \($0)"] }
            return (try? JSONSerialization.data(withJSONObject: object)) ?? recorded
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

    /// The pause typing waits out, passing only when the test lets it: each wait is held until ``letPass()``.
    actor Pause {
        var waiting: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            await withCheckedContinuation { waiting.append($0) }
        }

        func letPass() {
            for one in waiting { one.resume() }
            waiting = []
        }

        var waits: Int {
            waiting.count
        }
    }

    let server: Server
    let pause = Pause()
    let model: SearchModel

    init() throws {
        let made = try Server()
        server = made
        let client = SailClient(transport: made, token: "tok")
        let held = pause
        model = SearchModel(reach: { client }, sleep: { _ in await held.wait() })
    }

    /// Types `words` a key at a time, as quickly as a person might: no turn of the main queue between keys.
    func typing(_ words: String) {
        for end in words.indices { model.type(String(words[...end])) }
    }

    /// Types `words` and lets the pause pass.
    func typed(_ words: String) async -> Bool {
        typing(words)
        guard await eventually({ await pause.waits > 0 }) else { return false }
        await pause.letPass()
        return await settled()
    }

    func settled() async -> Bool {
        await eventually { !model.searching && model.paging != .reading }
    }

    // MARK: Typing

    @Test func typingAWordQuicklyAsksOnceAndOnlyOnceThePauseHasPassed() async throws {
        typing("northwind")
        #expect(await eventually { await pause.waits > 0 })
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(await server.searches == 0, "nothing is asked while the pause is waited out")
        await pause.letPass()
        #expect(await settled())
        #expect(await server.searches == 1)
        let request = try #require(await server.asked.first)
        #expect(request.path == "/v1/search?q=northwind&limit=4")
        #expect(model.current)
        #expect(model.shown?.threads.count == 2 && model.shown?.messages.count == 2)
    }

    /// What All finds of artifacts beside the rest is kept apart from the Artifacts scope's own (what a composer's `@` list offers), so
    /// the page's counts are as they were.
    @Test func allKeepsTheArtifactsTheSearchFoundApartFromTheArtifactsScope() async throws {
        try await server.findArtifacts()
        #expect(await typed("northwind"))
        #expect(model.shown?.artifactHits.map(\.title) == ["Northwind Q4 board model"])
        #expect(model.shown?.artifacts == [] && model.shown?.count(.all) == model.shown.map { $0.threads.count + $0.messages.count + $0.people.count })
    }

    @Test func returnAsksAtOnceWithoutWaitingOutThePauseAndThePauseThenAsksNoMore() async {
        model.type("northwind")
        #expect(await eventually { await pause.waits == 1 })
        model.submit()
        #expect(await eventually { await server.searches == 1 }, "Return asks while the pause is still held")
        #expect(await settled())
        await pause.letPass()
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(await server.searches == 1)
    }

    @Test func theBusyMarkIsForAReadInFlightNeverForThePause() async {
        await server.hold("northwind")
        model.type("northwind")
        #expect(model.pausing && !model.reading)
        #expect(await eventually { await pause.waits == 1 })
        #expect(!model.reading)
        await pause.letPass()
        #expect(await eventually { await server.holds == 1 })
        #expect(model.reading && !model.pausing)
        await server.letGo()
        #expect(await settled())
        #expect(!model.reading)
    }

    @Test func aFieldsWordsReadAsTheQueryTheyWouldAsk() {
        #expect(SearchModel.query("  north\u{0}wind \n") == "northwind")
        #expect(SearchModel.query("   ") == "")
    }

    @Test func underTwoCharactersAsksNothingAndShowsNothing() async {
        model.type("n")
        model.type(" n ")
        model.submit()
        for _ in 0 ..< 5 { await Task.yield() }
        #expect(await server.searches == 0)
        #expect(!model.asks && model.shown == nil && !model.searching)
    }

    @Test func overTwoHundredCharactersAsksNothingSaysSoAndKeepsWhatWasFound() async {
        #expect(await typed("northwind"))
        model.type(String(repeating: "a", count: SearchModel.most + 1))
        model.submit()
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(await server.searches == 1)
        #expect(model.tooLong && model.key == nil && !model.searching)
        #expect(model.shown?.key.query == "northwind")
        model.type(String(repeating: "a", count: SearchModel.most))
        model.submit()
        #expect(await settled())
        #expect(await server.searches == 2)
    }

    @Test func aNulIsTakenOutBeforeTheQueryIsAsked() async throws {
        model.type("north\u{0}wind")
        model.submit()
        #expect(await settled())
        #expect(try #require(await server.asked.first).path == "/v1/search?q=northwind&limit=4")
    }

    @Test func aScopeChosenAsksOnceAndBackIsAnsweredFromWhatIsKept() async throws {
        #expect(await typed("northwind"))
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
        #expect(await typed("northwind"))
        model.submit()
        model.type("northwind ")
        model.submit()
        #expect(await settled())
        #expect(await server.searches == 1)
        model.type("north")
        model.submit()
        #expect(await settled())
        model.type("northwind")
        #expect(await settled())
        #expect(await server.searches == 2)
        #expect(model.shown?.key.query == "northwind")
    }

    @Test func anOldAnswerLandingAfterANewQueryIsDropped() async {
        await server.hold("north", "northwind")
        model.type("north")
        model.submit()
        #expect(await eventually { await server.holds == 1 })
        model.type("northwind")
        model.submit()
        #expect(await eventually { await server.holds == 2 })
        await server.letTheFirstGo()
        #expect(await eventually { model.heard == 1 }, "the old read answered while the new one is in flight")
        #expect(model.reading && model.shown == nil && model.failure == nil)
        await server.letGo()
        #expect(await settled())
        #expect(model.heard == 2)
        #expect(model.shown?.key.query == "northwind" && model.failure == nil)
        #expect(await server.searches == 2)
    }

    @Test func whatTheLastQueryFoundStaysWhileTheNextIsRead() async {
        #expect(await typed("northwind"))
        await server.hold("northwind q4")
        model.type("northwind q4")
        model.submit()
        #expect(model.reading)
        #expect(model.shown?.key.query == "northwind")
        #expect(!model.current)
        #expect(await eventually { await server.holds == 1 })
        await server.letGo()
        #expect(await settled())
        #expect(model.shown?.key.query == "northwind q4")
    }

    // MARK: Pages

    @Test func eachPageIsOneRequestAndAppends() async throws {
        model.type("northwind")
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

    @Test func thePageBeingReadOfWhatIsShownGoesOnThroughReturnAndTheSameQuery() async {
        model.type("northwind")
        model.choose(.messages)
        #expect(await settled())
        await server.hold(cursor: "p2")
        model.more()
        #expect(await eventually { await server.holds == 1 })
        model.submit()
        model.type("northwind ")
        await server.letGo()
        #expect(await eventually { model.shown?.messages.count == 2 })
        #expect(model.paging == .idle && model.shown?.next == "p3")
        #expect(await server.cancelled == 0)
    }

    @Test func aPageReadLetGoNeverSaysItFailedNorDropsTheReadAskedAfterIt() async {
        #expect(await typed("northwind"))
        model.choose(.messages)
        #expect(await settled())
        await server.hold(cursor: "p2")
        model.more()
        #expect(await eventually { await server.holds == 1 })
        model.choose(.all)
        model.choose(.messages)
        model.more()
        #expect(await eventually { await server.holds == 2 })
        await server.letGo()
        #expect(await eventually { model.heard >= 4 && model.paging != .reading })
        #expect(await server.cancelled == 1)
        #expect(model.paging == .idle)
        #expect(model.shown?.messages.map(\.id) == ["m.1", "m.2"])
    }

    @Test func allDoesNotPage() async {
        #expect(await typed("northwind"))
        model.more()
        #expect(await settled())
        #expect(await server.searches == 1)
    }

    @Test func peopleSayTheyMayBeMoreWhereTheServerGaveItsMost() async throws {
        model.type("ada")
        model.choose(.people)
        #expect(await settled())
        let shown = try #require(model.shown)
        #expect(shown.count(.people) == SearchModel.peopleLimit)
        #expect(shown.counted(.people) == "\(SearchModel.peopleLimit)+")
    }

    @Test func artifactsAreAskedOfTheirOwnRouteAndPage() async throws {
        model.type("northwind")
        model.choose(.artifacts)
        #expect(await settled())
        #expect(await server.searches == 1)
        #expect(await server.asked.first?.path == "/v1/artifacts?q=northwind&limit=20")
        model.more()
        #expect(await settled())
        #expect(await server.asked.last?.path == "/v1/artifacts?q=northwind&limit=20&cursor=c2")
        #expect(model.shown?.artifacts.map(\.id) == ["art_1", "art_2"])
    }

    @Test func knowledgeIsAScopeOfTheSearchThatPages() async throws {
        model.type("globex")
        model.choose(.knowledge)
        #expect(await settled())
        #expect(await server.asked.first?.path == "/v1/search?q=globex&scope=knowledge&limit=20")
        #expect(model.shown?.knowledge.map(\.path) == ["leads.csv"])
        #expect(model.shown?.counted(.knowledge) == nil)
        model.more()
        #expect(await settled())
        #expect(await server.asked.last?.path == "/v1/search?q=globex&scope=knowledge&limit=20&before=k2")
        #expect(model.shown?.knowledge.map(\.id) == ["knw_1", "knw_2"])
        #expect(model.shown?.whole(.knowledge) == true && model.shown?.counted(.knowledge) == "2")
        #expect(await server.searches == 2)
    }

    /// Knowledge the search of everything found is a kind of its own beside threads, messages and people, counted as they are.
    @Test func allHoldsTheKnowledgeItFoundAsAKindOfItsOwn() async throws {
        await server.findKnowledge()
        #expect(await typed("northwind"))
        let shown = try #require(model.shown)
        #expect(shown.knowledge.map(\.path) == ["leads.csv"])
        #expect(shown.count(.knowledge) == 1 && shown.whole(.knowledge) && shown.counted(.knowledge) == "1")
        #expect(shown.count(.all) == shown.threads.count + shown.messages.count + shown.people.count + 1)
    }

    /// All's knowledge is whole as the server's `more.knowledge` says, where it says it, not from how many came.
    @Test func allsKnowledgeIsWholeAsTheServersMoreSays() {
        let key = SearchModel.Key(query: "globex", scope: .all, channel: nil)
        let hit = SearchKnowledge(id: "knw_1", scope: .known(.company), path: "a.md", sizeBytes: 1, lineCount: 1, revision: 1, updatedBy: "fde_1", updatedAt: Date(timeIntervalSince1970: 0), snippet: "Globex")
        #expect(SearchModel.Results(key: key, knowledge: [hit], more: SearchResults.More(knowledge: true)).whole(.knowledge) == false)
        #expect(SearchModel.Results(key: key, knowledge: [hit, hit, hit, hit], more: SearchResults.More(knowledge: false)).whole(.knowledge) == true)
        #expect(SearchModel.Results(key: key, knowledge: [hit]).whole(.knowledge) == true)
    }

    @Test func resultsOfKnowledgeAloneAreNotEmpty() throws {
        let key = SearchModel.Key(query: "globex", scope: .knowledge, channel: nil)
        let hit = SearchKnowledge(
            id: "knw_1", scope: .known(.company), path: "leads.csv", sizeBytes: 1, lineCount: 1, revision: 1, updatedBy: "fde_1",
            updatedAt: Date(timeIntervalSince1970: 0), snippet: "Globex"
        )
        #expect(!SearchModel.Results(key: key, knowledge: [hit]).isEmpty)
        #expect(SearchModel.Results(key: key).isEmpty)
    }

    // MARK: Channel, encoding, failure, going

    @Test func aChannelNarrowsTheSearchAndLettingItGoAsksAgain() async throws {
        let client = SailClient(transport: server, token: "tok")
        let narrowed = SearchModel(channel: "c1", reach: { client }, sleep: { _ in })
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
        await server.refuse(422, #"{"error":{"code":"invalid_request","message":"Search query cannot contain NUL characters.","schema_version":1},"schema_version":1}"#)
        model.type("northwind")
        model.submit()
        #expect(await settled())
        #expect(model.failure?.description == "Search query cannot contain NUL characters.")
        #expect(model.shown == nil)
        model.retry()
        #expect(await settled())
        #expect(await server.searches == 2)
    }

    @Test func clearingTheFieldLetsGoOfWhatWasFound() async {
        #expect(await typed("northwind"))
        model.type("")
        #expect(model.shown == nil && !model.searching)
        #expect(await server.searches == 1)
    }

    @Test func aReadInFlightIsCancelledWhenThePageGoes() async {
        let client = SailClient(transport: server, token: "tok")
        await server.hold("northwind")
        var going: SearchModel? = SearchModel(reach: { client }, sleep: { _ in })
        going?.type("northwind")
        going?.submit()
        #expect(await eventually { await server.holds == 1 })
        going = nil
        await server.letGo()
        #expect(await eventually { await server.cancelled == 1 })
        #expect(going == nil)
    }

    @Test func allSaysWhetherAKindIsWholeByTheFewItAsked() async throws {
        #expect(await typed("northwind"))
        let shown = try #require(model.shown)
        #expect(shown.whole(.threads) && shown.whole(.people))
        #expect(shown.counted(.threads) == "2")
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

    private func within(_ text: String, _ query: String) -> [String] {
        SearchMarks.substrings(in: text, query: query).map { String(text[$0]) }
    }

    @Test func aWordIsMarkedWhereItStartsWithAWordOfTheQuery() {
        #expect(marked("Drafting Northwind pricing clause", "north") == ["North"])
        #expect(marked("Northwind Q4 renewal", "northwind q4") == ["Northwind", "Q4"])
        #expect(marked("renorthwind", "north") == [])
    }

    @Test func wordsArePartedAsTheIndexPartsThemUnderscoreAmongWhatParts() {
        #expect(marked("deploy_northwind now", "northwind") == ["northwind"])
        #expect(marked("v2.1-north", "north") == ["north"])
        #expect(marked("deploy_northwind", "deploy_north") == ["deploy", "north"])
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

    @Test func aPersonIsMarkedWhereverTheWholeQueryStandsCaseAside() {
        #expect(within("Ada Lovelace", "love") == ["Love"])
        #expect(within("Grace Hopper", "ace hop") == ["ace Hop"])
        #expect(within("anna banana", "an") == ["an", "an", "an"])
        #expect(within("Ada", "x") == [])
    }
}
