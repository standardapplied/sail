import AppKit
import Foundation
import SailAPI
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

    /// Created: while it is on its way it is not left; then the sheet goes and its sandbox's terminal opens in Terminals, a new session
    /// asked of its thread, its header saying where it is before it is listed.
    @Test func createdItsTerminalOpensInTerminals() async throws {
        let bench = try await Self.launched(), view = bench.view
        let sheet = try await Self.asked(bench)
        sheet.form.title = "  Billing "
        sheet.form.create()
        #expect(sheet.form.busy)
        sheet.leave()
        #expect(view.newWorkspace === sheet && sheet.question == nil)
        try await bench.asked(Self.create).answer(try Wire.answer("thread-created", seq: 6))
        let ticket = try await bench.asked("POST /v1/threads/\(Wire.thread)/terminal:ticket")
        #expect(view.newWorkspace == nil && view.terminalsChosen && view.terminals.cloud?.thread == Wire.thread)
        #expect(String(decoding: ticket.request.body ?? Data(), as: UTF8.self) == #"{"open":true}"#)
    }

    /// Refused, the sheet stays with why, and what was typed.
    @Test func refusedItStaysAndSaysWhy() async throws {
        let bench = try await Self.launched(), sheet = try await Self.asked(bench)
        sheet.form.title = "Billing"
        let creating = sheet.form.create()
        let error: [String: Any] = ["code": "conflict", "message": "You have 4 sandboxes running.", "field_errors": [] as [Any]]
        try await bench.asked(Self.create).answer(HTTPResponse(status: 409, body: try JSONSerialization.data(withJSONObject: ["schema_version": 1, "error": error])))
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
