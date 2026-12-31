import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// A channel's Setup over a store on the recorded wire: read as it shows and let go as it goes; a skill attached and taken off and a
/// template assigned, each seen at once, one at a time; a refusal said in the server's words with what to do; and an answer out of
/// order that takes nothing back.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ChannelSetupModelTests {
    private static let ops = "00000000-0000-7000-8000-000000000197"
    private static let runbook = "00000000-0000-7000-8000-000000000208", checklist = "00000000-0000-7000-8000-000000000212"
    private static let attachLine = "PUT /v1/channels/\(ops)/skills/\(checklist)", detachLine = "DELETE /v1/channels/\(ops)/skills/\(runbook)"
    private static let setupLine = "GET /v1/channels/\(ops)/setup", assignLine = "PUT /v1/channels/\(ops)/template"

    /// What the person may do, as a test changes it.
    @MainActor
    private final class Standing {
        var now = AgentsStanding(admin: true, writes: true)
    }

    /// A store over the recorded wire, launched in #ops, and the page over it, told of every change as an app tells it.
    @MainActor
    private final class Rig {
        let desk = StreamDesk(), clock = HeldClock(), changes = WaitQueue<Int>()
        let store: SessionStore, page: ChannelSetupModel
        let standing = Standing()
        private var waiting: [StreamDesk.Asked] = []

        init() {
            let clock = clock
            store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
            page = ChannelSetupModel(store: store, channel: ChannelSetupModelTests.ops, standing: { [standing] in standing.now }, now: { Date(timeIntervalSince1970: 0) })
            store.onChange = { [weak self, changes] _ in
                self?.page.heard()
                changes.put(0)
            }
        }

        func launch() async throws {
            store.start()
            try await asked("GET /v1/me").answer(try Wire.answer("me", seq: 1) { me in
                me["channels"] = [["id": ChannelSetupModelTests.ops, "name": "ops", "agents_paused": false, "unread": false]]
            })
            let opened = try #require(await desk.opened.next())
            opened.write(Wire.hello(), Wire.live(cursor: 1))
            try await until { self.store.connection == .live }
        }

        /// The page shown with its setup, the templates (the recorded one, and the channel's own) and the company's skills read.
        func shown() async throws {
            try await launch()
            page.start()
            try await answerSetup(seq: 10)
            try await asked("GET /v1/skills").answer(try Wire.answer("skills", seq: 10) { body in
                var skill = (body["skills"] as? [[String: Any]])?.first ?? [:]
                (skill["id"], skill["name"], skill["auto_attach"]) = (ChannelSetupModelTests.checklist, "Release Checklist", false)
                body["skills"] = [skill]
            })
            try await until { self.page.page.skills.offer != nil && self.page.page.template.offer != nil }
        }

        func answerSetup(seq: Int, _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
            try await asked(ChannelSetupModelTests.setupLine).answer(try Wire.answer("channel-setup", in: "wire-next", seq: seq, change))
            try await asked("GET /v1/templates").answer(try Wire.answer("templates", in: "wire-next", seq: seq))
        }

        /// Answers the look an attach takes first with a channel that holds none.
        func answerLook() async throws {
            try await asked("GET /v1/channels/\(ChannelSetupModelTests.ops)/skills").answer(try Wire.answer("channel-skills", seq: 11) { $0["skills"] = [Any]() })
        }

        func asked(_ line: String) async throws -> StreamDesk.Asked {
            if let at = waiting.firstIndex(where: { $0.line == line }) { return waiting.remove(at: at) }
            while true {
                let next = try #require(await desk.asked.next(), "never asked: \(line)")
                if next.line == line { return next }
                waiting.append(next)
            }
        }

        func until(_ condition: () -> Bool) async throws {
            while !condition() { try #require(await changes.next() != nil) }
        }

        func pastFloor() async {
            while let length = await clock.sleeps.next(), length != SessionStore.agentsFloor {}
            clock.advance(by: SessionStore.agentsFloor)
        }

        var skills: [String] {
            page.page.skills.content?.map(\.title) ?? []
        }
    }

    @Test func thePageIsReadAsItShowsAndLetGoAsItGoes() async throws {
        let rig = Rig()
        rig.page.start()
        #expect(rig.page.page.state == .reading && rig.store.channelSetups.isEmpty, "nothing is read before the person is")
        try await rig.launch()
        try await rig.answerSetup(seq: 10)
        try await rig.until { rig.page.page.state == .shown }
        #expect(rig.page.page.template.content?.name == "ops-box" && rig.page.page.agents.content?.count == 2)
        #expect(rig.page.page.agents.content?.last?.lines.contains("When a task moves to in review in # ops") == true)
        rig.page.stop()
        #expect(rig.store.channelSetups.isEmpty)
        rig.page.heard()
        #expect(rig.store.channelSetups.isEmpty, "a page gone holds nothing again")
    }

    @Test func aSkillIsAttachedAndEveryOtherWriteWaitsMeanwhile() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.page.attach(skill: "unknown")
        #expect(rig.page.busy == nil)
        rig.page.attach(skill: Self.checklist)
        #expect(rig.page.busy == .attach(Self.checklist))
        rig.page.detach(skill: Self.runbook)
        rig.page.assign(template: "backend")
        #expect(rig.page.busy == .attach(Self.checklist) && rig.store.templateAssigns.isEmpty && rig.store.skillWrites.count == 1)
        try await rig.answerLook()
        try await rig.asked(Self.attachLine).answer(try Wire.answer("channel-skill-attached", seq: 12))
        try await rig.until { rig.page.busy == nil }
        #expect(rig.skills == ["Incident Runbook", "Release Checklist", "Company Style"] && rig.page.refusal == nil)
        #expect(rig.page.page.skillChoices.isEmpty && rig.page.page.skills.offer == nil, "with none left to attach, none is offered")
        #expect(rig.store.skillWrites.isEmpty, "the page let its write go")
    }

    @Test func aSkillIsTakenOffAndAReadTakenBeforeDoesNotBringItBack() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.page.detach(skill: "00000000-0000-7000-8000-000000000209")
        #expect(rig.page.busy == nil, "one every channel takes cannot be taken off")
        rig.page.tryAgain()
        await rig.pastFloor()
        let early = try await rig.asked(Self.setupLine)
        rig.page.detach(skill: Self.runbook)
        #expect(rig.page.busy == .detach(Self.runbook))
        try await rig.asked(Self.detachLine).answer(HTTPResponse(status: 204, headers: ["seq": "14"], body: Data()))
        try await rig.until { rig.page.busy == nil }
        #expect(rig.skills == ["Company Style"])
        early.answer(try Wire.answer("channel-setup", in: "wire-next", seq: 13))
        try await rig.asked("GET /v1/templates").answer(try Wire.answer("templates", in: "wire-next", seq: 13))
        await rig.pastFloor()
        #expect(rig.skills == ["Company Style"])
        try await rig.answerSetup(seq: 14) { $0["skills"] = [Any]() }
        try await rig.until { rig.store.channelSetups[Self.ops]?.setup.value?.skills.isEmpty == true }
        #expect(rig.skills == ["Company Style"])
    }

    @Test func aTemplateIsAssignedAndItsEnvironmentShownAtOnce() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.page.assign(template: "ops-box")
        #expect(rig.page.busy == nil, "the channel's own is not assigned again")
        rig.page.assign(template: "backend")
        #expect(rig.page.busy == .assign("backend") && ChannelSetupWords.underWay(.assign("backend")) == "Changing template")
        try await rig.asked(Self.assignLine).answer(try Wire.answer("channel-template-assigned", in: "wire-next", seq: 12))
        try await rig.until { rig.page.busy == nil }
        let template = try #require(rig.page.page.template.content)
        #expect(template.name == "Backend Services" && template.repositories.map(\.title) == ["github.com/acme/backend"])
        #expect(rig.page.refusal == nil && rig.page.page.templateChoices.map(\.chosen) == [true] && rig.page.page.template.offer == nil)
    }

    @Test func aRefusalIsSaidWithWhatToDoUntilAnotherWriteOrLetGo() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.page.assign(template: "backend")
        try await rig.asked(Self.assignLine).answer(try Wire.answer("refusal-routine-bad-budget", seq: 0))
        try await rig.until { rig.page.busy == nil }
        let refusal = try #require(rig.page.refusal)
        #expect(refusal.ask == .assign("backend") && refusal.problem.remedy == "Enter a value between 0 (unlimited) and 100000000 cents.")
        #expect(rig.page.page.template.content?.name == "ops-box" && rig.store.templateAssigns.isEmpty)
        rig.page.dismissRefusal()
        #expect(rig.page.refusal == nil)
        rig.page.detach(skill: Self.runbook)
        try await rig.asked(Self.detachLine).answer(try Wire.answer("refusal-environment-not-yours", seq: 0))
        try await rig.until { rig.page.refusal != nil }
        #expect(rig.page.refusal?.ask == .detach(Self.runbook) && rig.skills.contains("Incident Runbook"))
        rig.page.assign(template: "backend")
        #expect(rig.page.refusal == nil && rig.page.busy == .assign("backend"), "another write takes its place")
    }

    @Test func aWriteWhoseAnswerWasLostIsNotSaidRefusedOnceItIsSeenDone() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.page.assign(template: "backend")
        try await rig.asked(Self.assignLine).reply(.failure(.unreachable("cut")))
        try await rig.until { rig.page.refusal != nil }
        rig.page.tryAgain()
        await rig.pastFloor()
        try await rig.answerSetup(seq: 12) { $0["template"] = "backend" }
        try await rig.until { rig.page.refusal == nil }
        #expect(rig.page.page.template.content?.name == "Backend Services")
    }

    @Test func aWriteAskedElsewhereOnTheChannelIsWaitedForAndItsOutcomeLeftAlone() async throws {
        let rig = Rig()
        try await rig.shown()
        let key = SkillKey(.company, id: Self.checklist)
        rig.store.write(.attach(channel: Self.ops), skill: key)
        #expect(rig.page.busy == .attach(Self.checklist))
        rig.page.assign(template: "backend")
        #expect(rig.store.templateAssigns.isEmpty)
        try await rig.answerLook()
        try await rig.asked(Self.attachLine).answer(try Wire.answer("channel-skill-attached", seq: 12))
        try await rig.until { rig.page.busy == nil }
        #expect(rig.store.skillWrites[key]?.underWay == false, "whoever asked it acts on it")
        rig.store.letGo(skillWrite: key)
        rig.store.write(.change(SkillChange(name: "New name")), skill: key)
        #expect(rig.page.busy == nil && rig.page.page.skillChoices.isEmpty)
    }

    @Test func aPageThatGoesLeavesItsWriteToNobody() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.page.detach(skill: Self.runbook)
        rig.page.stop()
        try await rig.asked(Self.detachLine).answer(try Wire.answer("refusal-environment-not-yours", seq: 0))
        try await rig.until { rig.store.skillWrites.isEmpty }
        #expect(rig.page.refusal == nil && rig.page.busy == nil)
    }

    @Test(arguments: [true, false]) func aPageOpenedAgainSaysTheRefusalOfAWriteStillOnItsWay(template: Bool) async throws {
        let rig = Rig()
        try await rig.shown()
        if template { rig.page.assign(template: "backend") } else { rig.page.detach(skill: Self.runbook) }
        let write = try await rig.asked(template ? Self.assignLine : Self.detachLine)
        rig.page.stop()
        rig.page.start()
        #expect(rig.page.busy == (template ? .assign("backend") : .detach(Self.runbook)))
        try await rig.answerSetup(seq: 11)
        write.answer(try Wire.answer("refusal-environment-not-yours", seq: 0))
        try await rig.until { rig.page.page.state == .shown && rig.page.busy == nil }
        #expect(rig.page.refusal?.ask == (template ? .assign("backend") : .detach(Self.runbook)))
        #expect(rig.store.skillWrites.isEmpty && rig.store.templateAssigns.isEmpty, "nothing is left in the store")
    }

    @Test func aRefusalThatLandsWithThePageGoneIsLeftNowhere() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.page.assign(template: "backend")
        let write = try await rig.asked(Self.assignLine)
        rig.page.stop()
        write.answer(try Wire.answer("refusal-environment-not-yours", seq: 0))
        try await rig.until { rig.store.templateAssigns.isEmpty }
        rig.page.start()
        #expect(rig.page.refusal == nil && rig.page.busy == nil)
    }

    @Test func aPickNoLongerOfferedSaysSo() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.page.assign(template: "deleted")
        #expect(rig.page.refusal?.ask == .assign("deleted") && rig.page.refusal?.problem.said == "That template can no longer be chosen.")
        rig.page.attach(skill: "deleted")
        #expect(rig.page.refusal?.ask == .attach("deleted") && rig.page.refusal?.problem.said == "That skill can no longer be attached.")
        #expect(rig.page.busy == nil && rig.store.skillWrites.isEmpty && rig.store.templateAssigns.isEmpty, "nothing is sent")
        rig.page.dismissRefusal()
        rig.page.assign(template: "ops-box")
        rig.page.attach(skill: Self.runbook)
        #expect(rig.page.refusal == nil, "what the channel has already is no refusal")
    }

    @Test func whatIsOfferedFollowsWhatThePersonMayDo() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.standing.now = AgentsStanding(admin: false, writes: false)
        rig.page.heard()
        #expect(rig.page.page.template.offer == nil && rig.page.page.skills.offer == nil)
        rig.page.assign(template: "backend")
        rig.page.attach(skill: Self.checklist)
        rig.page.detach(skill: Self.runbook)
        #expect(rig.page.busy == nil && rig.store.skillWrites.isEmpty && rig.store.templateAssigns.isEmpty)
    }

    @Test func aPullReadsTheSetupTheTemplatesAndTheSkills() async throws {
        let rig = Rig()
        try await rig.shown()
        rig.clock.advance(by: SessionStore.agentsFloor)
        let pulling = Task { await rig.page.refresh() }
        try await rig.answerSetup(seq: 11) { $0["connectors"] = [Any]() }
        try await rig.asked("GET /v1/skills").answer(try Wire.answer("skills-empty", seq: 11))
        await pulling.value
        #expect(rig.page.page.connectors == .offer("Add a connector") && rig.page.page.skills.offer == nil)
    }
}
