import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// The company's named templates as the store holds them: read as a list while a screen shows them and again as the stream says,
/// written one a template at a time with none waiting on another's, and, for a template no channel uses, read again after each
/// write and as a screen asks, since nothing tells of it (BACKEND-GAPS AQ1).
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionNamedTemplateTests {
    private static let list = "GET /v1/templates", people = "GET /v1/people"
    private static let building = TemplateWire.standing("building"), missing = TemplateWire.standing("missing")

    private static func one(_ slug: String) -> String {
        "GET /v1/templates/\(slug)"
    }

    private struct Shown {
        let bench: Bench
        let stream: StreamDesk.Opened
        let token: Int?

        @MainActor var held: HeldTemplates {
            bench.store.namedTemplates
        }
    }

    /// The store launched and the templates shown, read at cursor 10 as `templates`.
    private func shown(_ templates: [[String: Any]]? = nil) async throws -> Shown {
        let bench = Bench()
        let stream = try await bench.launch()
        let token = bench.store.showTemplates()
        #expect(bench.store.namedTemplates.list == .reading)
        let asked = try await bench.asked(together: [Self.list, Self.people])
        let read = try templates ?? [TemplateWire.object("backend", standing: Self.missing), TemplateWire.object("web", channels: [channelID])]
        asked[Self.list]?.answer(try TemplateWire.list(read, seq: 10))
        asked[Self.people]?.answer(try Wire.answer("people", seq: 10))
        await bench.until { bench.store.namedTemplates.list.value != nil && !bench.store.namedTemplates.names.isEmpty && bench.store.running == 1 }
        return Shown(bench: bench, stream: stream, token: token)
    }

    private func pastFloor(_ bench: Bench) async {
        while let length = await bench.clock.sleeps.next(), length != SessionStore.agentsFloor {}
        bench.clock.advance(by: SessionStore.agentsFloor)
    }

    @Test func theListAndPeopleAreReadOnceHoweverManyScreensShowThemAndLetGoWithTheLast() async throws {
        let shown = try await shown()
        #expect(shown.held.list.value?.map(\.slug) == ["backend", "web"] && shown.held.names[TemplateWire.ada] == "Ada Lovelace")
        let second = shown.bench.store.showTemplates()
        shown.bench.store.hideTemplates(shown.token)
        shown.bench.store.hideTemplates(shown.token)
        #expect(shown.held.list.value != nil && shown.bench.desk.asked.count == 0)
        shown.bench.store.hideTemplates(second)
        #expect(shown.held == HeldTemplates())
        let idle = Bench()
        #expect(idle.store.showTemplates() == nil && !idle.store.write(template: "web", .delete, asker: .list) && idle.store.namedTemplateWrites.isEmpty)
    }

    @Test func theDefaultStandsFirstAndAListThatFailedSaysSoUntilReadAgain() async throws {
        let shown = try await shown([try TemplateWire.object("backend"), try TemplateWire.object("web", isDefault: true)])
        #expect(shown.held.list.value?.map(\.slug) == ["web", "backend"])
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.showTemplates()
        let asked = try await bench.asked(together: [Self.list, Self.people])
        asked[Self.list]?.reply(.failure(.unreachable("gone")))
        asked[Self.people]?.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.namedTemplates.list.failure != nil && bench.store.running == 1 }
        bench.store.readTemplatesAgain()
        #expect(bench.store.namedTemplates.list == .reading)
        await pastFloor(bench)
        try await bench.asked(Self.list).answer(try TemplateWire.list([], seq: 3))
        await bench.until { bench.store.namedTemplates.list == .read([]) }
    }

    @Test func aTemplateToldChangedReadsTheListAgainAfterTheFloor() async throws {
        let shown = try await shown()
        for id in [20, 21] { shown.stream.write(try Wire.frame("foundations-changed", id: id) { $0["object"] = ["kind": "template", "id": "web"] }) }
        await shown.bench.until { shown.bench.store.cursor == Cursor(21) }
        await pastFloor(shown.bench)
        try await shown.bench.asked(Self.list).answer(try TemplateWire.list([try TemplateWire.object("web")], seq: 21))
        await shown.bench.until { shown.held.list.value?.map(\.slug) == ["web"] }
    }

    /// A build's and an edit's progress is told only to the channels a template is assigned to.
    @Test func anEnvironmentThatMovedReadsTheTemplateItsChannelUses() async throws {
        let shown = try await shown()
        shown.stream.write(try Wire.frame("environment-changed", id: 20) { $0["channel_id"] = "another" })
        shown.stream.write(try Wire.frame("environment-changed", id: 21) { $0["channel_id"] = channelID })
        try await shown.bench.asked(Self.one("web")).answer(
            try TemplateWire.answer(try TemplateWire.object("web", standing: Self.building, channels: [channelID]), seq: 21)
        )
        await shown.bench.until { shown.held.template("web")?.template?.state == .known(.building) }
        #expect(shown.bench.desk.asked.count == 0)
    }

    @Test func writesOfTwoTemplatesGoBesideEachOtherAndOneTemplatesSecondWaits() async throws {
        let shown = try await shown(), store = shown.bench.store
        #expect(store.write(template: "backend", .ask(.build), asker: .page))
        #expect(store.write(template: "web", .delete, asker: .list))
        #expect(!store.write(template: "backend", .delete, asker: .list), "a template's second write waits")
        #expect(store.namedTemplateWrites["backend"]?.act == .ask(.build))
        let asked = try await shown.bench.asked(together: ["POST /v1/templates/backend:build", "DELETE /v1/templates/web"])
        asked["DELETE /v1/templates/web"]?.answer(
            try TemplateWire.refused(409, "conflict", "Template 'web' is assigned to 1 channel; reassign or detach those channels first.")
        )
        await shown.bench.until { store.namedTemplateWrites["web"]?.underWay == false }
        #expect(store.namedTemplateWrites["backend"]?.underWay == true && shown.held.template("web") != nil)
        guard case .refused? = store.namedTemplateWrites["web"]?.outcome else { return #expect(Bool(false), "refused") }
        try await shown.bench.asked(Self.one("web")).answer(try TemplateWire.answer(try TemplateWire.object("web", channels: [channelID]), seq: 11))
        asked["POST /v1/templates/backend:build"]?.answer(
            try TemplateWire.answer(try TemplateWire.object("backend", standing: Self.building), seq: 12, status: 202)
        )
        await shown.bench.until { store.namedTemplateWrites["backend"]?.outcome == .taken }
        #expect(shown.held.template("backend")?.template?.state == .known(.building))
        store.letGo(templateWrite: "backend")
        store.letGo(templateWrite: "web")
        #expect(store.namedTemplateWrites.isEmpty)
    }

    /// With no channel to tell it, the write reads the template again, and so does a screen that asks; an answer asked before the
    /// write's is not placed over it, though no event moved the cursor between.
    @Test func aTemplateNoChannelUsesIsReadAgainAfterAWriteAndAsAsked() async throws {
        let shown = try await shown(), store = shown.bench.store
        store.readTemplate("backend")
        let early = try await shown.bench.asked(Self.one("backend"))
        store.write(template: "backend", .ask(.build), asker: .page)
        try await shown.bench.asked("POST /v1/templates/backend:build").answer(
            try TemplateWire.answer(try TemplateWire.object("backend", standing: Self.building), seq: 10, status: 202)
        )
        await shown.bench.until { store.namedTemplateWrites["backend"]?.outcome == .taken }
        early.answer(try TemplateWire.answer(try TemplateWire.object("backend", standing: Self.missing), seq: 10))
        await pastFloor(shown.bench)
        let after = try await shown.bench.asked(Self.one("backend"))
        #expect(shown.held.template("backend")?.template?.state == .known(.building), "the read asked before the write took nothing back")
        after.answer(try TemplateWire.answer(try TemplateWire.object("backend", standing: TemplateWire.standing("ready", version: "v1")), seq: 10))
        await shown.bench.until { shown.held.template("backend")?.template?.version == "v1" && store.running == 1 }
        let pull = Task { await store.refreshTemplate("backend") }
        await pastFloor(shown.bench)
        try await shown.bench.asked(Self.one("backend")).answer(try TemplateWire.answer(try TemplateWire.object("backend"), seq: 10))
        await pull.awaited
        #expect(shown.held.template("backend")?.template?.state == .known(.unavailable))
    }

    @Test func aLostAnswerIsNotConfirmedAndTheTemplateIsReadToSeeWhatStands() async throws {
        let shown = try await shown(), store = shown.bench.store
        store.write(template: "backend", .ask(.edit), asker: .page)
        try await shown.bench.asked("POST /v1/templates/backend:edit").reply(.failure(.unreachable("cut")))
        try await shown.bench.asked(Self.one("backend")).answer(
            try TemplateWire.answer(try TemplateWire.object("backend", standing: TemplateWire.standing("ready", version: "v1", editing: TemplateWire.bob)), seq: 11)
        )
        await shown.bench.until { shown.held.template("backend")?.template?.editing != nil }
        #expect(store.namedTemplateWrites["backend"]?.outcome == .unconfirmed(.unreachable("cut")))
    }

    @Test func aChangeFoundStaleCarriesTheirs() async throws {
        let shown = try await shown(), store = shown.bench.store
        store.write(template: "backend", .change(TemplateChange(repositories: []), tag: "old"), asker: .page)
        let put = try await shown.bench.asked("PUT /v1/templates/backend")
        #expect(put.request.headers["If-Match"] == "old")
        put.answer(try TemplateWire.refused(412, "precondition_failed", "The Environment changed since you read it."))
        try await shown.bench.asked(Self.one("backend")).answer(try TemplateWire.answer(try TemplateWire.object("backend") { $0["tag"] = "new" }, seq: 11))
        await shown.bench.until { store.namedTemplateWrites["backend"]?.underWay == false }
        guard case let .stale(theirs)? = store.namedTemplateWrites["backend"]?.outcome else { return #expect(Bool(false), "stale") }
        #expect(theirs.tag == "new" && shown.held.template("backend")?.tag == "new")
    }

    @Test func aDeleteTakesItAwayAndAListReadBeforeItDoesNotBringItBack() async throws {
        let shown = try await shown(), store = shown.bench.store
        store.readTemplatesAgain()
        await pastFloor(shown.bench)
        let early = try await shown.bench.asked(Self.list)
        store.write(template: "backend", .delete, asker: .list)
        try await shown.bench.asked("DELETE /v1/templates/backend").answer(try TemplateWire.deleted("backend", seq: 12))
        await shown.bench.until { shown.held.template("backend") == nil }
        early.answer(try TemplateWire.list([try TemplateWire.object("backend"), try TemplateWire.object("web")], seq: 11))
        await pastFloor(shown.bench)
        let again = try await shown.bench.asked(Self.list)
        #expect(shown.held.list.value?.map(\.slug) == ["web"] && shown.held.missing == ["backend"])
        again.answer(try TemplateWire.list([try TemplateWire.object("web")], seq: 12))
        await shown.bench.until { store.running == 1 }
    }

    @Test func aTemplateReadAndNotFoundIsGone() async throws {
        let shown = try await shown()
        shown.bench.store.readTemplate("backend")
        try await shown.bench.asked(Self.one("backend")).answer(try TemplateWire.refused(404, "not_found", "Template 'backend' was not found."))
        await shown.bench.until { shown.held.missing.contains("backend") }
        #expect(shown.held.template("backend") == nil)
    }

    @Test func makingOneTheDefaultUnmakesTheOther() async throws {
        let shown = try await shown([try TemplateWire.object("backend", isDefault: true), try TemplateWire.object("web")]), store = shown.bench.store
        store.write(template: "web", .makeDefault, asker: .list)
        let put = try await shown.bench.asked("PUT /v1/templates/web")
        #expect(put.request.body.map { String(decoding: $0, as: UTF8.self) } == #"{"is_default":true}"#)
        put.answer(try TemplateWire.answer(try TemplateWire.object("web", isDefault: true), seq: 12))
        await shown.bench.until { store.namedTemplateWrites["web"]?.outcome == .taken }
        #expect(shown.held.list.value?.map(\.slug) == ["web", "backend"] && shown.held.template("backend")?.isDefault == false)
        await pastFloor(shown.bench)
        _ = try await shown.bench.asked(Self.list)
    }

    @Test func aWriteItsScreenLeftIsLetGoAsItLandsUnlessClaimedAndNoneOutlivesTheStore() async throws {
        let shown = try await shown(), store = shown.bench.store
        store.write(template: "backend", .delete, asker: .page)
        store.leave(templateWrite: "backend")
        #expect(store.claim(templateWrite: "backend") && !store.claim(templateWrite: "backend"))
        store.leave(templateWrite: "backend")
        try await shown.bench.asked("DELETE /v1/templates/backend").answer(try TemplateWire.deleted("backend", seq: 12))
        await shown.bench.until { store.namedTemplateWrites.isEmpty }
        store.write(template: "web", .delete, asker: .page)
        store.stop()
        #expect(store.namedTemplateWrites.isEmpty && store.namedTemplates == HeldTemplates())
    }

    /// A read asked for screens since gone is never taken for the next screens', though both are the first of their holding.
    @Test func anAnswerForScreensSinceGoneIsNotHeldByTheNext() async throws {
        let shown = try await shown(), store = shown.bench.store
        shown.bench.desk.deaf.withLock { $0 = true }
        store.readTemplate("backend")
        let old = try await shown.bench.asked(Self.one("backend"))
        store.hideTemplates(shown.token)
        store.showTemplates()
        let asked = try await shown.bench.asked(together: [Self.list, Self.people])
        store.readTemplate("backend")
        let new = try await shown.bench.asked(Self.one("backend"))
        old.answer(try TemplateWire.answer(try TemplateWire.object("backend") { $0["name"] = "Old" }, seq: 30))
        new.answer(try TemplateWire.answer(try TemplateWire.object("backend") { $0["name"] = "New" }, seq: 20))
        await shown.bench.until { store.namedTemplates.template("backend") != nil }
        #expect(store.namedTemplates.template("backend")?.name == "New")
        asked[Self.list]?.reply(.failure(.unreachable("done")))
        asked[Self.people]?.reply(.failure(.unreachable("done")))
    }

    /// The stream back after a break may count from anew: the list is read again and held at whatever cursor the server is at.
    @Test func afterABreakTheListIsReadAgainAtWhateverCursorTheServerIsAt() async throws {
        let shown = try await shown()
        shown.stream.writer.finish()
        await pastReconnect(shown.bench)
        try await shown.bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 1))
        await pastFloor(shown.bench)
        var asked: [String: StreamDesk.Asked] = [:]
        while asked[Self.list] == nil {
            let next = try #require(await shown.bench.desk.asked.next())
            asked[next.line] = next
            if next.line != Self.list, next.line != Self.people { next.reply(.failure(.unreachable("not this test's"))) }
        }
        asked[Self.list]?.answer(try TemplateWire.list([try TemplateWire.object("fresh")], seq: 1))
        await shown.bench.until { shown.held.list.value?.map(\.slug) == ["fresh"] }
    }

    private func pastReconnect(_ bench: Bench) async {
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
    }


    /// Theirs could not be read after a stale save: the next save reads it before it sends, and sends nothing over a tag that
    /// moved.
    @Test func aStaleChangeWhoseReadFailedReadsBeforeItIsSentAgain() async throws {
        let shown = try await shown(), store = shown.bench.store, change = TemplateChange(repositories: [])
        store.write(template: "backend", .change(change, tag: "old"), asker: .page)
        try await shown.bench.asked("PUT /v1/templates/backend").answer(try TemplateWire.refused(412, "precondition_failed", "Moved."))
        try await shown.bench.asked(Self.one("backend")).reply(.failure(.unreachable("cut")))
        await shown.bench.until { store.namedTemplateWrites["backend"]?.underWay == false }
        try await shown.bench.asked(Self.one("backend")).reply(.failure(.unreachable("cut")))
        store.write(template: "backend", .change(change, tag: "old"), asker: .page)
        try await shown.bench.asked(Self.one("backend")).reply(.failure(.unreachable("still")))
        await shown.bench.until { store.namedTemplateWrites["backend"]?.underWay == false }
        #expect(store.namedTemplateWrites["backend"]?.outcome == .refused(.unreachable("still")), "nothing was sent")
        await pastFloor(shown.bench)
        try await shown.bench.asked(Self.one("backend")).reply(.failure(.unreachable("cut")))
        store.write(template: "backend", .change(change, tag: "old"), asker: .page)
        try await shown.bench.asked(Self.one("backend")).answer(try TemplateWire.answer(try TemplateWire.object("backend") { $0["tag"] = "new" }, seq: 11))
        await shown.bench.until { store.namedTemplateWrites["backend"]?.underWay == false }
        guard case let .stale(theirs)? = store.namedTemplateWrites["backend"]?.outcome else { return #expect(Bool(false), "stale") }
        #expect(theirs.tag == "new" && !shown.bench.desk.requests.withLock { $0.dropFirst(1).filter { $0.hasPrefix("PUT") }.count > 1 })
    }

    @Test func aReadAskedBeforeMakingADefaultDoesNotMakeTheOldOneDefaultAgain() async throws {
        let shown = try await shown([try TemplateWire.object("backend", isDefault: true), try TemplateWire.object("web")]), store = shown.bench.store
        store.readTemplate("backend")
        let early = try await shown.bench.asked(Self.one("backend"))
        store.write(template: "web", .makeDefault, asker: .list)
        try await shown.bench.asked("PUT /v1/templates/web").answer(try TemplateWire.answer(try TemplateWire.object("web", isDefault: true), seq: 10))
        await shown.bench.until { store.namedTemplateWrites["web"]?.outcome == .taken }
        early.answer(try TemplateWire.answer(try TemplateWire.object("backend", isDefault: true), seq: 10))
        await shown.bench.until { store.running == 2 }
        #expect(shown.held.template("backend")?.isDefault == false && shown.held.template("web")?.isDefault == true)
        await pastFloor(shown.bench)
        _ = try await shown.bench.asked(Self.list)
    }

    /// A write answered after the stream broke and came back is taken, and what it answered is not placed by its old cursor: the
    /// read after it says what stands.
    @Test func aWriteThatStraddlesAReconnectIsTakenAndReadAgain() async throws {
        let shown = try await shown(), store = shown.bench.store
        store.write(template: "backend", .ask(.build), asker: .page)
        let build = try await shown.bench.asked("POST /v1/templates/backend:build")
        shown.bench.clock.advance(by: SessionStore.agentsFloor)
        shown.stream.writer.finish()
        await pastReconnect(shown.bench)
        try await shown.bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 1))
        try await next(Self.list, shown.bench).answer(try TemplateWire.list([try TemplateWire.object("backend", standing: Self.missing)], seq: 1))
        await shown.bench.until { shown.held.template("backend")?.template?.state == .known(.missing) }
        build.answer(try TemplateWire.answer(try TemplateWire.object("backend", standing: Self.building), seq: 90, status: 202))
        await shown.bench.until { store.namedTemplateWrites["backend"]?.outcome == .taken }
        #expect(shown.held.template("backend")?.template?.state == .known(.missing), "a cursor from before the break places nothing")
        try await next(Self.one("backend"), shown.bench).answer(
            try TemplateWire.answer(try TemplateWire.object("backend", standing: Self.building), seq: 2)
        )
        await shown.bench.until { shown.held.template("backend")?.template?.state == .known(.building) }
    }

    /// Someone else's change of role moves no template; the person's own, and a channel joined, change what the list says.
    @Test func thePersonsOwnRoleAndAChannelJoinedReadTheListAgainAndAnotherPersonsReadsOnlyNames() async throws {
        let shown = try await shown(), me = try #require(shown.bench.store.me?.person.id)
        shown.bench.clock.advance(by: SessionStore.agentsFloor)
        shown.stream.write(try Wire.frame("person-changed", id: 20))
        try await next(Self.people, shown.bench).answer(try Wire.answer("people", seq: 20))
        await shown.bench.until { shown.bench.store.running == 1 }
        #expect(shown.bench.gets.filter { $0 == Self.list }.count == 1)
        shown.bench.clock.advance(by: SessionStore.agentsFloor)
        shown.stream.write(try Wire.frame("person-changed", id: 21) { $0["object"] = ["person": ["id": me, "name": "Bob", "handle": "bob", "role": "member", "active": true]] })
        try await next(Self.list, shown.bench).answer(try TemplateWire.list([try TemplateWire.object("web")], seq: 21))
        await shown.bench.until { shown.held.list.value?.map(\.slug) == ["web"] }
        shown.bench.clock.advance(by: SessionStore.agentsFloor)
        shown.stream.write(try Wire.frame("channel-added", id: 22))
        try await next(Self.list, shown.bench).answer(try TemplateWire.list([try TemplateWire.object("ops")], seq: 22))
        await shown.bench.until { shown.held.list.value?.map(\.slug) == ["ops"] }
        #expect(shown.bench.gets.filter { $0 == Self.list }.count == 3)
    }

    /// The next request for `line`, whatever else is asked before it failed as not this test's.
    private func next(_ line: String, _ bench: Bench) async throws -> StreamDesk.Asked {
        while true {
            let asked = try #require(await bench.desk.asked.next(), "never asked: \(line)")
            if asked.line == line { return asked }
            asked.reply(.failure(.unreachable("not this test's")))
        }
    }
}
