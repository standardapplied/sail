import AppKit
import Foundation
import SailAPI
@testable import SailControls
import SailDesign
import SailKitTestSupport
import SailPanels
import SailRenderer
import SailSession
import SailTerminal
@testable import SailShell
import Testing

/// New workspace on its sheet over the section's window, never ordered in: who is offered it, its form held only while it shows, what
/// leaving it asks, and its workspace created, whose sandbox's terminal then opens in Terminals.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct NewWorkspaceSheetTests {
    static let create = "POST /v1/channels/\(Wire.channel)/threads"
    static let reads: Set<String> = ["GET /v1/runners", "GET /v1/channels/\(Wire.channel)/setup"]

    /// The section launched for someone who may write, their channel shown.
    static func launched(writes: Bool = true) async throws -> ChannelsViewTests.Bench {
        let bench = try ChannelsViewTests.Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let client = SailClient(transport: bench.desk, token: "tok")
        bench.view.terminals.machine = ThreadMachine(
            signedIn: { ("ada", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        bench.view.terminalsPanel.standing = AgentsStanding(admin: false, writes: writes)
        return bench
    }

    /// The form asked from the Cloud's `+`, its reads on their way.
    static func asked(_ bench: ChannelsViewTests.Bench) async throws -> NewWorkspaceSheet {
        bench.view.terminalsPanel.onNewWorkspace()
        _ = try await bench.asked(together: reads)
        return try #require(bench.view.newWorkspace)
    }

    /// The Cloud's `+` is on while the server is reached and the person has a channel.
    @Test func itIsOfferedWhileTheServerIsReachedAndThereIsAChannel() async throws {
        let bench = try await Self.launched(), panel = bench.view.terminalsPanel
        #expect(panel.offersWorkspaces && panel.newWorkspaceOff == nil)
        bench.view.store = nil
        #expect(panel.newWorkspaceOff == PanelWords.notReached)
        bench.view.askForNewWorkspace()
        #expect(bench.view.newWorkspace == nil && bench.view.terminalsChosen)
    }

    /// The form opens in the channel chosen; empty, Cancel puts it away with nothing asked and what it held is let go; with a title,
    /// leaving asks first: kept, it stands; discarded, it goes.
    @Test func leavingItAsksOnlyWhereSomethingWouldBeLost() async throws {
        let bench = try await Self.launched()
        let empty = try await Self.asked(bench)
        #expect(empty.form.channel == Wire.channel && !bench.store.channelSetups.isEmpty)
        bench.view.terminalsPanel.onNewWorkspace()
        #expect(bench.view.newWorkspace === empty, "asked twice, one sheet")
        empty.leave()
        #expect(empty.question == nil && bench.view.newWorkspace == nil && bench.store.channelSetups.isEmpty)
        bench.view.terminalsPanel.onNewWorkspace()
        let typed = try #require(bench.view.newWorkspace)
        typed.form.title = "Billing"
        typed.leave()
        let question = try #require(typed.question)
        #expect(question.confirm.title == "Discard" && question.cancel.title == "Keep editing")
        typed.leave()
        #expect(typed.question === question, "Escape again asks nothing more")
        question.withdraw()
        #expect(typed.question == nil && bench.view.newWorkspace === typed && typed.form.title == "Billing")
        typed.leave()
        let discard = try #require(typed.question).confirm
        #expect(discard.sendAction(discard.action, to: discard.target))
        #expect(bench.view.newWorkspace == nil)
    }

    static let ticket = "POST /v1/threads/\(Wire.thread)/terminal:ticket", computer = "GET /v1/threads/\(Wire.thread)/computer"
    static let start = "POST /v1/threads/\(Wire.thread)/computer:start"

    /// A workspace created from the form, its sandbox told starting as the stream says it: the thread's terminal, waiting.
    static func created(_ bench: ChannelsViewTests.Bench, _ opened: StreamDesk.Opened) async throws -> ThreadTerminal {
        let sheet = try await asked(bench)
        sheet.form.title = "  Billing "
        sheet.form.create()
        #expect(sheet.form.busy)
        sheet.leave()
        #expect(bench.view.newWorkspace === sheet && sheet.question == nil)
        try await bench.asked(create).answer(try Wire.answer("thread-created", seq: 6))
        await bench.until { bench.view.newWorkspace == nil }
        #expect(bench.view.terminalsChosen && bench.view.terminals.cloud?.thread == Wire.thread)
        let terminal = try #require(bench.view.terminals.cloudTerminal)
        opened.write(try told("starting", id: 7, at: "09:00"))
        await bench.until { terminal.watch.told?.state == .known(.starting) }
        #expect(terminal.waiting != nil && terminal.said == nil && terminal.saidTitle == ThreadWords.startingSandbox)
        return terminal
    }

    /// The stream's word that the workspace's sandbox is `state` since `clock`.
    static func told(_ state: String, id: Int, at clock: String) throws -> [UInt8] {
        try Wire.frame("computer-changed-running", id: id) { data in
            (data["thread_id"], data["channel_id"]) = (Wire.thread, Wire.channel)
            var object = data["object"] as? [String: Any] ?? [:]
            (object["state"], object["since"]) = (state, "2026-11-27T\(clock):00.000Z")
            data["object"] = object
        }
    }

    static func tickets(_ bench: ChannelsViewTests.Bench) -> Int {
        bench.desk.requests.withLock { $0.filter { $0 == ticket }.count }
    }

    /// Created: while it is on its way it is not left; then the sheet goes and its thread's terminal waits in Terminals. No ticket is
    /// asked while its sandbox starts, as the server refuses one, and one, for a new session, once it is told running, told twice or not.
    @Test func createdItsTerminalOpensOnceItsSandboxRuns() async throws {
        let bench = try await Self.launched(), opened = try #require(bench.stream)
        let terminal = try await Self.created(bench, opened)
        #expect(Self.tickets(bench) == 0)
        opened.write(try Self.told("running", id: 8, at: "09:01"), try Self.told("running", id: 9, at: "09:01"))
        let asked = try await bench.asked(Self.ticket)
        #expect(String(decoding: asked.request.body ?? Data(), as: UTF8.self) == #"{"open":true}"#)
        opened.write(try Self.told("running", id: 10, at: "09:02"))
        let last = ISO8601DateFormatter().date(from: "2026-11-27T09:02:00Z")
        await bench.until { bench.store.threads[Wire.channel]?.first { $0.id == Wire.thread }?.computer.since == last }
        #expect(terminal.asking != nil && Self.tickets(bench) == 1)
    }

    /// Its sandbox does not start: the server's reason stands in the terminal's place, with Try again, which starts it again; it opens
    /// once it runs.
    @Test func aSandboxThatDoesNotStartSaysWhyAndIsStartedAgain() async throws {
        let bench = try await Self.launched(), opened = try #require(bench.stream)
        let terminal = try await Self.created(bench, opened)
        opened.write(try Self.told("failed", id: 8, at: "09:01"))
        try await bench.asked(Self.computer).answer(try Wire.answer("thread-computer-failed", seq: 8) { $0["since"] = "2026-11-27T09:01:00.000Z" })
        await terminal.asking?.value
        #expect(terminal.saidTitle == ThreadWords.couldNotStart && terminal.said?.body == "Incus could not clone the channel's template: the storage pool is full.")
        #expect(Self.tickets(bench) == 0 && terminal.awaited == nil)
        let again = try #require(terminal.said?.action)
        #expect(again.title == Said.tryAgain)
        again.press()
        try await bench.asked(Self.start).answer(try Wire.answer("thread-computer-start", seq: 9) { body in
            body["computer"] = ["kind": "workspace", "state": "starting", "since": "2026-11-27T09:02:00.000Z"]
        })
        await terminal.asking?.value
        #expect(terminal.said == nil && terminal.waiting != nil && Self.tickets(bench) == 0)
        opened.write(try Self.told("running", id: 10, at: "09:03"))
        _ = try await bench.asked(Self.ticket)
    }

    /// Its sandbox goes while it starts (deleted from another device), or its start again is refused: said, never waited on for good.
    @Test func aSandboxThatGoesOrIsNotStartedAgainIsSaid() async throws {
        let bench = try await Self.launched(), opened = try #require(bench.stream)
        let terminal = try await Self.created(bench, opened)
        opened.write(try Wire.frame("computer-changed-none", id: 8) { ($0["thread_id"], $0["channel_id"]) = (Wire.thread, Wire.channel) })
        try await bench.asked(Self.computer).answer(try Self.refused("This thread has no computer yet: Start computer creates one."))
        await terminal.asking?.value
        #expect(terminal.saidTitle == ThreadWords.noSandbox && terminal.awaited == nil)
        try #require(terminal.said?.action).press()
        try await bench.asked(Self.start).answer(try Self.refused("You have 4 sandboxes running."))
        await terminal.asking?.value
        #expect(terminal.saidTitle == ThreadWords.couldNotStart && terminal.said?.body == "You have 4 sandboxes running.")
        #expect(Self.tickets(bench) == 0)
    }

    /// The sandbox of a thread the store does not hold is read; a read that fails is said, with Try again, and does not end the wait.
    @Test func aSandboxThatCannotBeReadIsSaidAndStillWaitedOn() async throws {
        let bench = try await Self.launched(), opened = try #require(bench.stream)
        let terminal = try await Self.created(bench, opened)
        terminal.unread(.unreachable("cut"))
        #expect(terminal.said?.action?.title == Said.tryAgain && terminal.awaited == .new)
        opened.write(try Self.told("running", id: 8, at: "09:01"))
        _ = try await bench.asked(Self.ticket)
        #expect(terminal.said == nil)
    }

    /// The channel it opens in is the one it was created in, though the person's channels changed while it was on its way.
    @Test func itOpensInTheChannelItWasCreatedIn() async throws {
        let bench = try await Self.launched(), opened = try #require(bench.stream), sheet = try await Self.asked(bench)
        sheet.form.title = "Billing"
        sheet.form.create()
        let creating = try await bench.asked(Self.create)
        opened.write(try Wire.frame("channel-removed", id: 5) { $0["channel_id"] = Wire.channel })
        await bench.until { bench.store.me?.channels.contains { $0.id == Wire.channel } == false }
        #expect(sheet.form.channel == nil)
        creating.answer(try Wire.answer("thread-created", seq: 6))
        await bench.until { bench.view.newWorkspace == nil }
        #expect(bench.view.terminals.cloud == CloudSession(thread: Wire.thread, channel: Wire.channel, session: ""))
    }

    /// The machines' menu says which is offline.
    @Test func aMachineThatIsOfflineSaysSoInTheMenu() async throws {
        let bench = try await Self.launched()
        bench.view.terminalsPanel.onNewWorkspace()
        let reads = try await bench.asked(together: Self.reads), form = try #require(bench.view.newWorkspace).form
        reads["GET /v1/runners"]?.answer(try Wire.answer("runners-with-local", seq: 6) { body in
            let away: [String: Any] = [
                "id": "run_2", "name": "hetzner-2", "kind": "cloud_incus", "status": "offline", "active_computers": 0, "max_computers": 8, "os": "linux", "arch": "amd64",
            ]
            body["runners"] = (body["runners"] as? [[String: Any]] ?? []) + [away]
        })
        await bench.until { !form.hosts.isEmpty }
        let select = NewWorkspaceView(form: form) {}.hosts
        #expect(Kit.Select.items(select.values, chosen: nil, detail: select.detail).map { $0.choice?.detail } == [nil, nil, "Offline"])
    }

    /// Each control of the sheet is found by its own identifier, as VoiceOver finds it and the drive presses it: its fields, Cancel and
    /// Create workspace, and the refusal over them; and the sheet by its own. Create workspace, pressed so, creates.
    @Test func everyControlOfTheSheetIsFoundByItsOwnIdentifier() async throws {
        let bench = try await Self.launched(), sheet = try await Self.asked(bench)
        NSApplication.shared.accessibilitySetValue(true, forAttribute: ShellIDs.assistive)
        defer { NSApplication.shared.accessibilitySetValue(false, forAttribute: ShellIDs.assistive) }
        sheet.form.title = "Billing"
        let found = { (id: String) in await Turns.until { ShellIDs.element(id, in: sheet.panel) != nil } }
        for id in [NewWorkspaceIDs.sheet, NewWorkspaceIDs.title, NewWorkspaceIDs.channel, FormIDs.cancel, FormIDs.primary] {
            #expect(await found(id), "\(id) is not found")
        }
        var create: AnyObject?
        let on = await Turns.until {
            create = ShellIDs.element(FormIDs.primary, in: sheet.panel)
            return create?.isAccessibilityEnabled?() == true
        }
        try #require(on, "Create workspace is off with a title typed")
        try #require(create?.accessibilityPerformPress?() == true)
        try await bench.asked(Self.create).answer(try Self.refused("You have 4 sandboxes running."))
        for id in [FormIDs.refusal, FormIDs.cancel, FormIDs.primary] {
            #expect(await found(id), "\(id) is not found once it was refused")
        }
    }

    static func refused(_ message: String) throws -> HTTPResponse {
        let error: [String: Any] = ["code": "conflict", "message": message, "field_errors": [] as [Any]]
        return HTTPResponse(status: 409, body: try JSONSerialization.data(withJSONObject: ["schema_version": 1, "error": error]))
    }

    /// Refused, the sheet stays with why, and what was typed.
    @Test func refusedItStaysAndSaysWhy() async throws {
        let bench = try await Self.launched(), sheet = try await Self.asked(bench)
        sheet.form.title = "Billing"
        let creating = sheet.form.create()
        try await bench.asked(Self.create).answer(try Self.refused("You have 4 sandboxes running."))
        await creating?.value
        #expect(bench.view.newWorkspace === sheet && sheet.form.refusal == FieldProblem("You have 4 sandboxes running.") && sheet.form.title == "Billing")
    }

    /// The person signed out, or another store in this one's place: the sheet goes with nothing asked.
    @Test func anotherStoreWithdrawsIt() async throws {
        let bench = try await Self.launched(), sheet = try await Self.asked(bench)
        sheet.form.title = "Billing"
        sheet.leave()
        bench.view.store = nil
        #expect(bench.view.newWorkspace == nil && sheet.question == nil)
    }
}
