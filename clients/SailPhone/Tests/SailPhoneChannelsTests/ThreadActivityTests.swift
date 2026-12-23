import Foundation
import SailAPI
import SailChat
import SailDesign
import SailSession
import SailTouchChat
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

struct ActivityLineTests {
    private static let names = ["claude-code": "Claude Code", "codex": "Codex", "antigravity": "Antigravity"]

    private func line(
        turn: String? = nil, doing: String? = nil, queued: [String] = [], running: Int = 0, parent: ThreadActivity.Parent? = nil, more: Bool = false, asks: Bool = false,
        desk: ThreadActivity.Desk? = nil
    ) -> ActivityLine? {
        ThreadActivity.line(of: ThreadActivity.Facts(turn: turn, doing: doing, queued: queued, running: running, parent: parent, more: more, asks: asks, desk: desk) { Self.names[$0] ?? $0 })
    }

    @Test func anOpenTurnSaysWhoIsWorkingInTheStrongInk() throws {
        let working = try #require(line(turn: "claude-code"))
        #expect(working == ActivityLine(mark: .working, strong: "Claude Code", trail: " is working"))
        #expect(working.said == "Claude Code is working")
        #expect(working.opens && !working.steered)
    }

    @Test func anOpenTurnSaysWhoIsNextBehindItOrHowMany() {
        #expect(line(turn: "claude-code", queued: ["codex"])?.said == "Claude Code is working · Codex is next")
        #expect(line(turn: "claude-code", queued: ["codex", "antigravity"])?.said == "Claude Code is working · 2 next")
        #expect(line(turn: "claude-code", queued: ["codex", "antigravity", "x"])?.said == "Claude Code is working · 3 next")
    }

    @Test func anOpenTurnSaysTheStepItIsOnAfterTheAgentsNameInThePlainInk() throws {
        let doing = try #require(line(turn: "claude-code", doing: "Running the test suite"))
        #expect(doing == ActivityLine(mark: .working, strong: "Claude Code", trail: " · Running the test suite"))
        #expect(line(turn: "claude-code", doing: "Running the test suite", queued: ["codex"])?.said == "Claude Code · Running the test suite · Codex is next")
    }

    @Test func aStepWithNoWordsSaysTheAgentIsWorking() {
        #expect(line(turn: "claude-code", doing: "")?.said == "Claude Code is working")
        #expect(line(turn: "claude-code", doing: "  ")?.said == "Claude Code is working")
    }

    @Test func aRoutinesDeskAtRestSaysItIsIdleAndWhenItNextChecksAndOpensTheSheet() throws {
        let idle = try #require(line(desk: .init(said: "Idle · next check at 14:00")))
        #expect(idle == ActivityLine(mark: .idle, lead: "Idle · next check at 14:00"))
        #expect(idle.opens && !idle.steered)
        #expect(line(desk: .init(said: "Idle"))?.said == "Idle")
    }

    /// The desk's line says what its channel's pinned row says of a last run that failed, hit the day's spend or waits on approval;
    /// at rest, that it is idle and when it next checks.
    @Test func aRoutinesDeskSaysWhatItsPinnedRowSaysUnlessItIsAtRest() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .gmt
        calendar.locale = Locale(identifier: "en_GB")
        let now = Date(timeIntervalSince1970: 1_796_212_800)
        let checked = now.addingTimeInterval(-3.5 * 3600), next = now.addingTimeInterval(2 * 3600)
        func said(_ status: ChannelThread.Desk.Run.Status) -> String? {
            let routine = ChannelThread.Desk(id: "r", slug: "s", name: "Chief of Staff", lastRun: .init(status: .known(status), at: checked), nextRunAt: next)
            return line(desk: ThreadActivity.Desk(of: routine, now: now, calendar: calendar))?.said
        }
        #expect(said(.failed) == "Last check failed at 08:30")
        #expect(said(.budgetExceeded) == "Stopped at 08:30, daily spend reached")
        #expect(said(.waitingApproval) == "Waiting on approval")
        #expect(said(.noop) == "Idle · next check at 14:00")
        #expect(said(.completed) == "Idle · next check at 14:00")
    }

    @Test func aRoutinesDeskIsIdleOnlyWhileNothingIsUnderWayOrAskedInIt() {
        let desk = ThreadActivity.Desk(said: "Idle · next check at 14:00")
        #expect(line(turn: "claude-code", desk: desk)?.said == "Claude Code is working")
        #expect(line(queued: ["codex"], desk: desk)?.said == "Codex is next")
        #expect(line(running: 2, desk: desk)?.said == "2 sub-threads working")
        #expect(line(asks: true, desk: desk) == nil, "an open ask says itself in the conversation")
        #expect(line(asks: true) == nil)
    }

    @Test func aQueueWithNoTurnSaysWhoIsNext() {
        #expect(line(queued: ["codex", "antigravity"]) == ActivityLine(mark: .waiting, strong: "Codex", trail: " is next"))
    }

    @Test func subThreadsWorkingAreCountedOnlyWhileNoTurnIsOpenHere() {
        #expect(line(running: 2) == ActivityLine(mark: .working, lead: "2 sub-threads working"))
        #expect(line(running: 1)?.said == "1 sub-thread working")
        #expect(line(turn: "codex", running: 2)?.said == "Codex is working")
        #expect(line(queued: ["codex"], running: 2)?.said == "Codex is next")
    }

    @Test func aThreadWhereNothingIsHappeningHasNoLine() {
        #expect(line() == nil)
    }

    @Test func anAgentTheChannelDoesNotNameIsSaidByItsProgramOrAsAnAgent() {
        #expect(ThreadActivity.agentName("codex", member: "Codex CLI") == "Codex CLI")
        #expect(ThreadActivity.agentName("codex", member: nil) == ProgramMark.of(agent: "codex")?.said)
        #expect(ThreadActivity.agentName("rtn_0001", member: nil) == "An agent")
    }

    @Test func aSubThreadSaysWhatItWasSteeredFromAndOpensTheSheetOnlyForMoreThanItsTurn() {
        let working = line(turn: "claude-code", queued: ["codex"], running: 1, parent: .init(title: "Ship terminal header"))
        #expect(working == ActivityLine(mark: .working, lead: "Steered from ", strong: "Ship terminal header", steered: true, opens: false))
        #expect(line(parent: .init(title: "Ship terminal header"), more: true)?.mark == .steered)
        #expect(line(parent: .init(title: "Ship terminal header"), more: true)?.opens == true)
        #expect(line(parent: .init(title: nil))?.said == "Steered from its parent thread")
    }
}

struct ActivitySheetTests {
    private static let since = Date(timeIntervalSince1970: 1_000_000)

    private func thread(turn: String? = nil, queued: [String] = [], computer: ChannelThread.Computer = .init(kind: .known(.none), state: .known(.none))) -> ChannelThread {
        let agents = ["claude-code", "codex"].map { ChannelThread.Agent(id: $0, forPerson: "me", direct: .known(.owner), directEffective: .known(.owner)) }
        return ChannelThread(
            id: "t", channelID: "c", title: "T", visibility: .known(.channel), owner: "me", participants: ["me"], last: .init(seq: 1, author: "me", text: "x", at: Self.since),
            lastReadSeq: 1, computer: computer, createdAt: Self.since, agent: agents.first, agents: agents,
            turn: turn.map { .init(turnID: "t.turn", agent: $0, since: Self.since, words: nil, nextIndex: nil) },
            queue: queued.isEmpty ? nil : queued.map { .init(agent: $0, message: "t.2", author: "me", textPreview: "review <@x> change", at: Self.since) }
        )
    }

    private func child(_ id: String, agent: String, working: Bool, artifact: String? = nil) -> ChannelThread {
        let agents = [ChannelThread.Agent(id: agent, forPerson: "me", direct: .known(.owner), directEffective: .known(.owner))]
        return ChannelThread(
            id: id, channelID: "c", title: id, visibility: .known(.channel), owner: "me", participants: ["me"], last: .init(seq: 1, author: "me", text: "x", at: Self.since),
            lastReadSeq: 1, computer: .init(kind: .known(.none), state: .known(.none)), createdAt: Self.since, agent: agents.first, agents: agents,
            turn: working ? .init(turnID: "\(id).turn", agent: agent, since: Self.since, words: nil, nextIndex: nil) : nil, parentThreadID: "t", latestArtifact: artifact
        )
    }

    private func sheet(_ facts: ThreadActivity.SheetFacts) -> ActivitySheetFacts {
        var facts = facts
        facts.name = { ["claude-code": "Claude Code", "codex": "Codex"][$0] ?? $0 }
        return ThreadActivity.sheet(of: facts)
    }

    @Test func aQuietThreadsSheetHasNoSections() {
        #expect(sheet(.init(thread: thread())).sections.isEmpty)
    }

    @Test func eachSectionIsDrawnOnlyWhereItHasSomething() {
        let row = ThreadQueueRow(agent: "codex", words: "Codex is next", offers: [.runNow, .remove])
        let working = sheet(.init(thread: thread(turn: "claude-code", queued: ["codex"]), stops: true, queue: [row]))
        #expect(working.sections == [.now, .next])
        let running = sheet(.init(thread: thread(), children: [(child("a", agent: "codex", working: true), Status(.working, said: "Working"))]))
        #expect(running.sections == [.children])
        let failed = sheet(.init(thread: thread(), childrenFailed: .unreachable("the network is down")))
        #expect(failed.sections == [.children] && failed.childrenFailed == SailError.unreachable("the network is down").description)
        let computer = sheet(.init(thread: thread(computer: .init(kind: .known(.workspace), state: .known(.running)))))
        #expect(computer.sections == [.computer] && computer.computer == .init(title: "Cloud computer", state: "Running"))
    }

    @Test func theOpenTurnSaysWhoAndSinceWhenAndStopIsOfferedOnlyToWhoMayDirectIt() throws {
        let directs = try #require(sheet(.init(thread: thread(turn: "claude-code"), stops: true)).now)
        #expect(directs == .init(agent: "Claude Code", mark: ProgramMark.of(agent: "claude-code"), since: Self.since, stops: true))
        #expect(sheet(.init(thread: thread(turn: "claude-code"), stops: false)).now?.stops == false)
        #expect(ActivitySheetWords.working(for: 6 * 60 + 5) == "Working · 6 min")
    }

    @Test func aRefusedStopIsSaidInTheServersWords() {
        let refusal = SailError.refused(Refusal(code: .known(.forbidden), message: "Only this thread's owner directs its agent. Ask them to stop it, or start a thread of your own."))
        let facts = sheet(.init(thread: thread(turn: "claude-code"), stops: true, refused: refusal))
        #expect(facts.now?.refused == "Only this thread's owner directs its agent. Ask them to stop it, or start a thread of your own.")
    }

    @Test func eachQueuedAgentIsInRunOrderWithItsWordsAndWhatThePersonMayDoWithIt() {
        let rows = [
            ThreadQueueRow(agent: "codex", words: "Codex is next", offers: [.runNow, .remove], underWay: .runNow, free: true, failed: nil),
            ThreadQueueRow(agent: "claude-code", words: "Then Claude Code", offers: [], free: false, failed: "Refused"),
        ]
        let facts = sheet(.init(thread: thread(queued: ["codex", "claude-code"]), queue: rows, preview: { $0.replacingOccurrences(of: "<@x>", with: "@Ada") }))
        #expect(facts.next == [
            .init(id: "codex", name: "Codex", mark: ProgramMark.of(agent: "codex"), words: "review @Ada change", offers: [.runNow, .remove], underWay: .runNow),
            .init(id: "claude-code", name: "Claude Code", mark: ProgramMark.of(agent: "claude-code"), words: "review @Ada change", free: false, failed: "Refused"),
        ])
        #expect(facts.next[0].quoted == "“review @Ada change”")
    }

    @Test func aSubThreadSaysItsAgentAndHowLongItHasWorkedOrItsState() {
        let facts = sheet(.init(thread: thread(), children: [
            (child("a", agent: "claude-code", working: true), Status(.working, said: "Working")),
            (child("b", agent: "codex", working: false), Status(.done, said: "Done")),
            (child("c", agent: "codex", working: false), nil),
        ]))
        #expect(facts.children.map(\.glyph) == [.working, .done, nil])
        #expect(facts.children[0].detail(now: Self.since.addingTimeInterval(6 * 60)) == "Claude Code · working for 6 min")
        #expect(facts.children[1].detail(now: Self.since) == "Codex · done")
        #expect(facts.children[2].detail(now: Self.since) == "Codex")
    }

    @Test func aSubThreadNamesTheNewestFileItMadeAfterItsState() {
        let made = child("b", agent: "codex", working: false, artifact: "spec.md")
        let facts = sheet(.init(thread: thread(), children: [
            (made, Status(.done, said: "Done")), (child("a", agent: "claude-code", working: true, artifact: "notes.md"), Status(.working, said: "Working")),
        ]))
        #expect(facts.children.map(\.deliverable) == ["spec.md", "notes.md"])
        #expect(facts.children[0].detail(now: Self.since) == "Codex · done · spec.md")
        #expect(facts.children[1].detail(now: Self.since.addingTimeInterval(6 * 60)) == "Claude Code · working for 6 min · notes.md")
    }

    @Test func aComputerSaysHowManyFilesChangedAfterItsState() {
        let three = ThreadActivity.computer(of: .init(kind: .known(.workspace), state: .known(.running), changedFiles: 3))
        #expect(three == .init(title: "Cloud computer", state: "Running", changed: 3))
        #expect(three?.detail == "Running · 3 files changed")
        #expect(ThreadActivity.computer(of: .init(kind: .known(.workspace), state: .known(.stopped), changedFiles: 1))?.detail == "Stopped · 1 file changed")
        #expect(ThreadActivity.computer(of: .init(kind: .known(.workspace), state: .known(.running)))?.detail == "Running")
    }

    @Test func aComputerIsSaidInPlainWordsAndNoneOrAnUnknownKindIsNotSaid() {
        #expect(ThreadActivity.computer(of: .init(kind: .known(.none), state: .known(.none))) == nil)
        #expect(ThreadActivity.computer(of: .init(kind: .unknown("pod"), state: .known(.running))) == nil)
        #expect(ThreadActivity.computer(of: .init(kind: .known(.workspace), state: .known(.starting)))?.state == "Starting")
        #expect(ThreadActivity.computer(of: .init(kind: .known(.workspace), state: .known(.failed)))?.state == ThreadWords.couldNotStart)
        #expect(ThreadActivity.computer(of: .init(kind: .known(.mac), state: .known(.stopped))) == .init(title: "Personal Mac", state: "Stopped"))
    }
}

struct SubThreadComposerTests {
    private func channel() -> Channel {
        Channel(id: "c", name: "sail", agentsPaused: false, defaultAgent: nil, unread: false)
    }

    private func thread(parent: String?) -> ChannelThread {
        let agents = [ChannelThread.Agent(id: "claude-code", forPerson: "me", direct: .known(.owner), directEffective: .known(.owner))]
        return ChannelThread(
            id: "t", channelID: "c", title: "T", visibility: .known(.channel), owner: "me", participants: ["me"], last: .init(seq: 1, author: "me", text: "x", at: Date()),
            lastReadSeq: 1, computer: .init(kind: .known(.none), state: .known(.none)), createdAt: Date(), agent: agents.first, agents: agents, parentThreadID: parent
        )
    }

    private let members = [Member(channelID: "c", kind: .known(.agent), id: "claude-code", name: "Claude Code", left: false, asksFirst: false)]

    /// Writing in a sub-thread takes nothing over (WIRE.md: a reply from someone who directs its agent waits behind the open turn,
    /// or starts one), so its box says what any thread's does: the plain word, and to VoiceOver whom the message goes to.
    @Test func aSubThreadsBoxSaysWhatAnyThreadsDoes() {
        for parent in ["p", nil] {
            let said = ThreadComposerSpec.placeholder(thread: thread(parent: parent), channel: channel(), members: members, me: "me", commentsOnly: false)
            let facts = ComposerFacts(ThreadComposerSpec(placeholder: said, canPost: true, sendOrQueue: false, canInterrupt: false, notice: nil))
            #expect(facts.placeholder == ThreadWords.compactMessage && facts.label == ThreadWords.message(agent: "Claude Code"))
        }
    }
}

@MainActor
struct ThreadActivityModelTests {
    private func opened(_ id: String = Support.ship, server: DemoServer? = nil) async -> (PhoneSession, ThreadModel) {
        let (session, _) = await Support.session(flaky: server.map(Flaky.init))
        let model = ThreadModel(session: session, id: id)
        model.open()
        _ = await Support.eventually { model.screen() != nil }
        model.openChannel()
        _ = await Support.eventually { !model.members.isEmpty }
        return (session, model)
    }

    @Test func theWorkingThreadsLineAndSheetAreWhatTheStoreHolds() async throws {
        let (session, model) = await opened()
        let screen = try #require(model.screen())
        #expect(model.activity(for: screen)?.said == "Claude Code · Running the terminal suites · Codex is next")
        #expect(model.subtitle == "# app")
        let sheet = try #require(model.sheet(for: screen))
        #expect(sheet.now?.agent == "Claude Code" && sheet.now?.stops == true)
        #expect(sheet.next.map(\.name) == ["Codex"] && sheet.next[0].words == "review the change")
        #expect(sheet.computer?.detail == "Running · 3 files changed")
        #expect(await Support.eventually { model.screen().flatMap { model.sheet(for: $0) }?.children.count == 2 })
        let children = try #require(model.screen().flatMap { model.sheet(for: $0) }?.children)
        #expect(children.first { $0.id == DemoThreads.Known.designSpec }?.deliverable == "spec.md")
        #expect(children.first { $0.id == DemoThreads.Known.driveSteps }?.deliverable == nil)
        var asked: EditFirst?
        let chat = model.chat(for: screen, editFirst: { asked = $0 }) { _ in }
        #expect(chat.activity == model.activity(for: screen))
        chat.actions.editFirst(EditFirst(key: .message("m"), question: "Post in # sales?", draft: "Friday."))
        #expect(asked?.draft == "Friday.", "Edit first is the screen's sheet, not the card's")
        #expect(model.people == screen.members, "who is in it, read without laying out the screen")
        session.stop()
    }

    @Test func aRoutinesDeskWithItsAskOpenHasNoLine() async throws {
        let (session, model) = await opened(DemoThreads.Known.chiefOfStaff)
        #expect(model.held?.routine != nil && model.held?.ask != nil)
        #expect(model.activity(for: try #require(model.screen())) == nil)
        session.stop()
    }

    @Test func aRoutinesDeskAtRestSaysItIsIdleAndWhenItNextChecks() async throws {
        let (session, model) = await opened(DemoThreads.Known.chiefOfStaff, server: DemoServer(goldens: Support.goldens, deskAtRest: true))
        let next = try #require(model.held?.routine?.nextRunAt)
        let screen = try #require(model.screen())
        let line = try #require(model.activity(for: screen))
        #expect(line == ActivityLine(mark: .idle, lead: RoutineWords.idle(next: next, now: Date(), calendar: .current)))
        #expect(line.said.hasPrefix("Idle · next check ") && line.said.hasSuffix(next.formatted(Date.FormatStyle().hour().minute())))
        session.stop()
    }

    /// Quiet checks folded before the desk's wake stand over its divider; those since its newest loud run at the conversation's tail,
    /// while its line stays idle (WIRE.md 4zh, O1).
    @Test func aRoutinesDeskSaysTheQuietChecksItFolded() async throws {
        let (session, model) = await opened(DemoThreads.Known.chiefOfStaff, server: DemoServer(goldens: Support.goldens, deskAtRest: true, quietFolds: true))
        let screen = try #require(model.screen())
        let chat = model.chat(for: screen) { _ in }
        let wake = try #require(chat.lines.first { $0.divider != nil })
        #expect(wake.divider?.quiet?.hasPrefix("6 quiet checks since ") == true)
        #expect(chat.quiet?.hasPrefix("2 quiet checks since ") == true)
        #expect(model.activity(for: screen)?.said.hasPrefix("Idle") == true)
        session.stop()
    }

    @Test func aThreadWithAnAskButNothingUnderWayHasNoLine() async throws {
        let (session, model) = await opened(Support.release)
        #expect(model.activity(for: try #require(model.screen())) == nil)
        session.stop()
    }

    @Test func aSubThreadNamesItsParentUnderItsTitleAndOnItsLine() async throws {
        let (session, model) = await opened(DemoThreads.Known.driveSteps)
        #expect(await Support.eventually { model.subtitle == "Ship terminal header" })
        let screen = try #require(model.screen())
        #expect(model.activity(for: screen) == ActivityLine(mark: .working, lead: "Steered from ", strong: "Ship terminal header", steered: true, opens: false))
        let box = ComposerFacts(model.composerSpec(for: screen))
        #expect(box.placeholder == ThreadWords.compactMessage && box.label == ThreadWords.message(agent: "Claude Code"))
        session.stop()
    }

    @Test func runNowAndRemoveAreEachAskedOnceUnderOneClientIdUntilTheServerAnswers() async throws {
        let server = DemoServer(goldens: Support.goldens)
        let (session, model) = await opened(server: server)
        let actions = model.sheetActions { _ in }
        actions.queue("codex", .runNow)
        actions.queue("codex", .runNow)
        actions.queue("codex", .remove)
        #expect(await Support.eventually { model.screen()?.queue.first?.failed != nil })
        actions.queue("codex", .runNow)
        #expect(await Support.eventually { session.store.queueWrites.values.first?.failed != nil })
        let asked = await server.asked.filter { $0.path.contains("/queue/") }
        #expect(asked.map(\.method) == [.post, .post])
        #expect(asked.allSatisfy { $0.path == "/v1/threads/\(Support.ship)/queue/codex:run-now" })
        let ids = asked.map { request in request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["client_id"] as? String }
        #expect(ids[0] != nil && ids[0] == ids[1])
        session.stop()
    }

    @Test func removeFromQueueAsksTheServersRemoval() async throws {
        let server = DemoServer(goldens: Support.goldens)
        let (session, model) = await opened(server: server)
        model.sheetActions { _ in }.queue("codex", .remove)
        #expect(await Support.eventually { model.screen()?.queue.first?.failed != nil })
        let asked = await server.asked.filter { $0.path.contains("/queue/") }
        #expect(asked.count == 1 && asked[0].method == .delete && asked[0].path.hasPrefix("/v1/threads/\(Support.ship)/queue/codex"))
        session.stop()
    }

    /// The sheet lists the thread's sub-threads by the ids that open them: each one opened is a sub-thread of this thread, which it
    /// names as its parent.
    @Test func eachSubThreadInTheSheetOpensASubThreadOfThisOne() async throws {
        let (session, model) = await opened()
        #expect(await Support.eventually { model.screen().flatMap { model.sheet(for: $0) }?.children.count == 2 })
        let ids = try #require(model.screen().flatMap { model.sheet(for: $0) }).children.map(\.id)
        #expect(Set(ids) == [DemoThreads.Known.driveSteps, DemoThreads.Known.designSpec])
        let child = ThreadModel(session: session, id: ids[0])
        child.open()
        #expect(await Support.eventually { child.subtitle == "Ship terminal header" })
        session.stop()
    }
}
