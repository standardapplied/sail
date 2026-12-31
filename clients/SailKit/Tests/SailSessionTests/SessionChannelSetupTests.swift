import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// What a channel is set up with as the store holds it (WIRE.md 4zzd AE7): read once as a page first shows it, read again no closer
/// than the floor as the stream says any of it changed or comes back after a break, let go with its last page; and a write's answer
/// placed in it at its `Seq`, which no read taken before it takes back.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionChannelSetupTests {
    private let ops = "00000000-0000-7000-8000-000000000197"
    private let runbook = "00000000-0000-7000-8000-000000000208", checklist = "00000000-0000-7000-8000-000000000212"
    private let templatesLine = "GET /v1/templates"

    private var setupLine: String {
        "GET /v1/channels/\(ops)/setup"
    }

    private func answerRead(_ bench: Bench, seq: Int, _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
        try await bench.asked(setupLine).answer(try Wire.answer("channel-setup", in: "wire-next", seq: seq, change))
        try await bench.asked(templatesLine).answer(try Wire.answer("templates", in: "wire-next", seq: seq))
    }

    private func held(_ bench: Bench) -> ChannelSetup? {
        bench.store.channelSetups[ops]?.setup.value
    }

    /// The store launched and the setup of #ops shown, read at cursor 10: the bench, its stream and the page's token.
    private func shown() async throws -> (Bench, StreamDesk.Opened, Int?) {
        let bench = Bench()
        let stream = try await bench.launch()
        let token = bench.store.showChannelSetup(ops)
        #expect(bench.store.channelSetups[ops]?.setup == .reading)
        try await answerRead(bench, seq: 10)
        await bench.until { bench.store.running == 1 }
        return (bench, stream, token)
    }

    private func floorWaited(_ bench: Bench) async {
        while let length = await bench.clock.sleeps.next(), length != SessionStore.agentsFloor {}
    }

    private func pastFloor(_ bench: Bench) async {
        await floorWaited(bench)
        bench.clock.advance(by: SessionStore.agentsFloor)
    }

    @Test func aSetupIsReadOnceHoweverManyPagesShowItAndLetGoWithTheLast() async throws {
        let (bench, _, first) = try await shown()
        #expect(held(bench)?.template == "ops-box" && bench.store.channelSetups[ops]?.templates.value?.map(\.slug) == ["backend"])
        let second = bench.store.showChannelSetup(ops)
        bench.store.hideChannelSetup(ops, token: first)
        bench.store.hideChannelSetup(ops, token: first)
        #expect(held(bench) != nil && second != nil && bench.desk.asked.count == 0, "another page shows it still")
        bench.store.hideChannelSetup(ops, token: second)
        #expect(bench.store.channelSetups.isEmpty)
    }

    @Test func nothingIsHeldBeforeTheStoreAsksNorAfterItStops() async throws {
        let idle = Bench()
        #expect(idle.store.showChannelSetup(ops) == nil && idle.store.channelSetups.isEmpty)
        idle.store.assign(template: "backend", to: ops)
        #expect(idle.store.templateAssigns.isEmpty)
        let (bench, _, _) = try await shown()
        bench.store.assign(template: "backend", to: ops)
        bench.store.stop()
        #expect(bench.store.channelSetups.isEmpty && bench.store.templateAssigns.isEmpty)
    }

    /// What the stream tells of a part of a channel's setup.
    enum Told: String, CaseIterable, Sendable {
        case routine, skill, connector, template, environment, person

        func frame(_ id: Int, channel: String, me: String) throws -> [UInt8] {
            switch self {
            case .routine, .skill, .connector, .template: try Wire.frame("foundations-changed", id: id) { $0["object"] = ["kind": rawValue, "id": "one"] }
            case .environment: try Wire.frame("environment-changed", id: id) { $0["channel_id"] = channel }
            case .person: try Wire.frame("person-changed", id: id) { $0["object"] = ["person": ["id": me, "name": "Bob", "handle": "bob", "role": "member", "active": true]] }
            }
        }
    }

    @Test(arguments: Told.allCases) func eachPartToldChangedReadsItAgainOnceAfterTheFloor(_ told: Told) async throws {
        let (bench, stream, _) = try await shown()
        let me = try #require(bench.store.me?.person.id)
        for id in [20, 21] { stream.write(try told.frame(id, channel: ops, me: me)) }
        await bench.until { bench.store.cursor == Cursor(21) }
        try #require(bench.store.running == 2, "a read waits for the floor")
        await floorWaited(bench)
        #expect(bench.desk.asked.count == 0, "nothing is read before the floor")
        bench.clock.advance(by: SessionStore.agentsFloor)
        try await answerRead(bench, seq: 21) { $0["skills"] = [Any]() }
        await bench.until { bench.store.running == 1 }
        #expect(held(bench)?.skills.isEmpty == true && bench.desk.gets.filter { $0 == setupLine }.count == 2)
    }

    @Test func someoneElsesRoleReadsNothing() async throws {
        let (bench, stream, _) = try await shown()
        stream.write(try Wire.frame("person-changed", id: 20))
        await bench.until { bench.store.cursor == Cursor(20) }
        #expect(bench.store.running == 1 && bench.desk.asked.count == 0)
    }

    @Test func anotherChannelsEnvironmentReadsNothing() async throws {
        let (bench, stream, _) = try await shown()
        stream.write(try Wire.frame("environment-changed", id: 20))
        stream.write(try Wire.frame("runner-changed", id: 21))
        await bench.until { bench.store.cursor == Cursor(21) }
        #expect(bench.store.running == 1 && bench.desk.asked.count == 0)
    }

    @Test func aReadTakenBeforeAWritesAnswerIsNotHeldAndIsAskedAgain() async throws {
        let (bench, _, _) = try await shown()
        bench.store.readChannelSetupAgain(ops)
        await pastFloor(bench)
        let early = try await bench.asked(setupLine)
        let key = SkillKey(.company, id: runbook)
        bench.store.write(.detach(channel: ops), skill: key)
        try await bench.asked("DELETE /v1/channels/\(ops)/skills/\(runbook)").answer(HTTPResponse(status: 204, headers: ["seq": "14"], body: Data()))
        await bench.until { bench.store.skillWrites[key]?.underWay == false }
        #expect(held(bench)?.skills.isEmpty == true, "the answer is placed at once")
        early.answer(try Wire.answer("channel-setup", in: "wire-next", seq: 13))
        try await bench.asked(templatesLine).answer(try Wire.answer("templates", in: "wire-next", seq: 13))
        await pastFloor(bench)
        #expect(held(bench)?.skills.isEmpty == true, "a read from before the detach does not bring the skill back")
        try await answerRead(bench, seq: 14) { $0["skills"] = [Any]() }
        await bench.until { bench.store.running == 1 }
        #expect(held(bench)?.skills.isEmpty == true)
    }

    @Test func aWritesAnswerOlderThanTheReadHeldChangesNothing() async throws {
        let (bench, _, _) = try await shown()
        bench.store.assign(template: "backend", to: ops)
        bench.store.assign(template: "other", to: ops)
        #expect(bench.store.templateAssigns[ops]?.template == "backend", "one assignment of a channel's at a time")
        let asked = try await bench.asked("PUT /v1/channels/\(ops)/template")
        bench.store.readChannelSetupAgain(ops)
        await pastFloor(bench)
        try await answerRead(bench, seq: 30) { $0["template"] = "later" }
        await bench.until { held(bench)?.template == "later" }
        asked.answer(try Wire.answer("channel-template-assigned", in: "wire-next", seq: 20))
        await bench.until { bench.store.templateAssigns.isEmpty }
        #expect(held(bench)?.template == "later")
    }

    @Test func anAssignmentIsPlacedInTheSetupAndTheOpenEnvironment() async throws {
        let (bench, _, _) = try await shown()
        bench.store.open(environment: ops)
        try await bench.asked("GET /v1/channels/\(ops)/environment").answer(try Wire.answer("environment", seq: 10) { $0["channel_id"] = ops })
        await bench.until { bench.store.environment?.isRead == true }
        bench.store.assign(template: "backend", to: ops)
        try await bench.asked("PUT /v1/channels/\(ops)/template").answer(try Wire.answer("channel-template-assigned", in: "wire-next", seq: 12) { body in
            var environment = body["environment"] as? [String: Any] ?? [:]
            environment["channel_id"] = ops
            (body["channel_id"], body["environment"]) = (ops, environment)
        })
        await bench.until { bench.store.templateAssigns.isEmpty }
        #expect(held(bench)?.template == "backend" && held(bench)?.environment.repositories.map(\.path) == ["backend"])
        #expect(bench.store.environment?.environment?.repositories.map(\.path) == ["backend"])
    }

    @Test func anAssignmentRefusedIsKeptUntilItsPageLetsItGoOrGoes() async throws {
        let (bench, _, token) = try await shown()
        bench.store.assign(template: "backend", to: ops)
        try await bench.asked("PUT /v1/channels/\(ops)/template").answer(try Wire.answer("refusal-environment-not-yours", seq: 0))
        await bench.until { bench.store.templateAssigns[ops]?.failed != nil }
        #expect(held(bench)?.template == "ops-box")
        bench.store.letGo(templateAssign: ops)
        #expect(bench.store.templateAssigns.isEmpty)
        bench.store.assign(template: "backend", to: ops)
        let late = try await bench.asked("PUT /v1/channels/\(ops)/template")
        bench.store.hideChannelSetup(ops, token: token)
        bench.store.leave(templateAssign: ops)
        #expect(bench.store.templateAssigns[ops]?.underWay == true, "one on its way is not let go")
        late.answer(try Wire.answer("refusal-environment-not-yours", seq: 0))
        await bench.until { bench.store.templateAssigns.isEmpty }
    }

    @Test func anAttachIsPlacedAndOneAttachedAlreadyReadsTheSetupAgain() async throws {
        let (bench, _, _) = try await shown()
        let key = SkillKey(.company, id: checklist)
        bench.store.write(.attach(channel: ops), skill: key)
        try await bench.asked("GET /v1/channels/\(ops)/skills").answer(try Wire.answer("channel-skills", seq: 11) { $0["skills"] = [Any]() })
        try await bench.asked("PUT /v1/channels/\(ops)/skills/\(checklist)").answer(try Wire.answer("channel-skill-attached", seq: 12))
        await bench.until { bench.store.skillWrites[key]?.underWay == false }
        #expect(held(bench)?.skills.map(\.id) == [runbook, checklist])
        bench.store.letGo(skillWrite: key)
        bench.store.write(.attach(channel: ops), skill: key)
        try await bench.asked("GET /v1/channels/\(ops)/skills").answer(try Wire.answer("channel-skills", seq: 13))
        await bench.until { bench.store.skillWrites[key]?.outcome == .already }
        await pastFloor(bench)
        try await answerRead(bench, seq: 13)
    }

    @Test func aWriteWhosePageWentIsLetGoAsItLands() async throws {
        let (bench, _, _) = try await shown()
        let key = SkillKey(.company, id: runbook)
        bench.store.write(.detach(channel: ops), skill: key)
        bench.store.leave(skillWrite: key)
        #expect(bench.store.skillWrites[key]?.underWay == true)
        try await bench.asked("DELETE /v1/channels/\(ops)/skills/\(runbook)").answer(try Wire.answer("refusal-not-found", seq: 0))
        await bench.until { bench.store.skillWrites.isEmpty }
        bench.store.write(.detach(channel: ops), skill: key)
        try await bench.asked("DELETE /v1/channels/\(ops)/skills/\(runbook)").answer(try Wire.answer("refusal-not-found", seq: 0))
        await bench.until { bench.store.skillWrites[key]?.underWay == false }
        bench.store.leave(skillWrite: key)
        #expect(bench.store.skillWrites.isEmpty)
    }

    @Test func aBreakReadsTheSetupAgainAtWhateverCursorTheServerIsAt() async throws {
        let (bench, stream, _) = try await shown()
        bench.store.readChannelSetupAgain(ops)
        await pastFloor(bench)
        let early = try await bench.asked(setupLine)
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 2))
        await pastFloor(bench)
        try await answerRead(bench, seq: 2) { $0["template"] = "restored" }
        await bench.until { held(bench)?.template == "restored" }
        early.answer(try Wire.answer("channel-setup", in: "wire-next", seq: 11))
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 2))
        await bench.until { bench.store.connection == .live && bench.store.running == 1 }
        #expect(held(bench)?.template == "restored", "a read asked before the break is not held")
    }

    @Test func aFailureIsSaidOnlyWhereNothingIsHeldAndAChannelGoneAlways() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.showChannelSetup(ops)
        try await bench.asked(setupLine).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        try await bench.asked(templatesLine).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.channelSetups[ops]?.setup.failure != nil && bench.store.channelSetups[ops]?.templates.failure != nil)
        bench.store.readChannelSetupAgain(ops)
        #expect(bench.store.channelSetups[ops]?.setup == .reading)
        await pastFloor(bench)
        try await answerRead(bench, seq: 10)
        await bench.until { bench.store.running == 1 }
        bench.store.readChannelSetupAgain(ops)
        await pastFloor(bench)
        try await bench.asked(setupLine).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        try await bench.asked(templatesLine).answer(HTTPResponse(status: 502, headers: [:], body: Data()))
        await bench.until { bench.store.running == 1 }
        #expect(held(bench) != nil && bench.store.channelSetups[ops]?.templates.value != nil, "what was read stays")
        bench.store.readChannelSetupAgain(ops)
        await pastFloor(bench)
        try await bench.asked(setupLine).answer(try Wire.answer("refusal-not-found", seq: 0))
        try await bench.asked(templatesLine).answer(try Wire.answer("templates", in: "wire-next", seq: 11))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.channelSetups[ops]?.setup.failure?.isNotFound == true)
    }

    @Test func aChannelTakenAwaySaysItsSetupIsGone() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.showChannelSetup(channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/setup").answer(try Wire.answer("channel-setup", in: "wire-next", seq: 0))
        try await bench.asked(templatesLine).answer(try Wire.answer("templates", in: "wire-next", seq: 0))
        await bench.until { bench.store.running == 1 }
        stream.write(try Wire.frame("channel-removed", id: 5) { $0["channel_id"] = channelID })
        await bench.until { bench.store.channelSetups[channelID]?.setup.failure?.isNotFound == true }
    }

    @Test func aChannelAddedAgainReadsItsSetupThatWasGone() async throws {
        let bench = Bench(), line = "GET /v1/channels/\(channelID)/setup"
        let stream = try await bench.launch()
        bench.store.showChannelSetup(channelID)
        try await bench.asked(line).answer(try Wire.answer("channel-setup", in: "wire-next", seq: 0))
        try await bench.asked(templatesLine).answer(try Wire.answer("templates", in: "wire-next", seq: 0))
        await bench.until { bench.store.running == 1 }
        stream.write(try Wire.frame("channel-added", id: 4) { $0["channel_id"] = channelID })
        stream.write(try Wire.frame("channel-removed", id: 5) { $0["channel_id"] = channelID })
        await bench.until { bench.store.channelSetups[channelID]?.setup.failure?.isNotFound == true }
        #expect(bench.store.running == 1, "one told again of a channel it holds reads nothing")
        stream.write(try Wire.frame("channel-added", id: 6) { $0["channel_id"] = channelID })
        await bench.until { bench.store.cursor == Cursor(6) }
        try #require(bench.store.channelSetups[channelID]?.setup == .reading)
        await pastFloor(bench)
        try await bench.asked(line).answer(try Wire.answer("channel-setup", in: "wire-next", seq: 6))
        try await bench.asked(templatesLine).answer(try Wire.answer("templates", in: "wire-next", seq: 6))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.channelSetups[channelID]?.setup.value != nil)
    }

    @Test func aPullEndsOnceTheSetupAndTheTemplatesAreRead() async throws {
        let (bench, _, _) = try await shown()
        bench.clock.advance(by: SessionStore.agentsFloor)
        let pulling = Task { await bench.store.refreshChannelSetup(ops) }
        try await answerRead(bench, seq: 11) { $0["template"] = "pulled" }
        await pulling.value
        #expect(held(bench)?.template == "pulled" && bench.store.channelSetups[ops]?.reads.reading == false)
        await bench.store.refreshChannelSetup("elsewhere")
    }
}
