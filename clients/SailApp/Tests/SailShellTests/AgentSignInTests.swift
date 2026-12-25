import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailPanels
import SailRenderer
@testable import SailSession
@testable import SailShell
import Testing

/// The Mac's sign-in to an agent from the note that the person's sign-in of it ended (WIRE.md 4u, K2c; 4zk): Sign in under the note
/// only in the person's own thread while the agents' list says they are signed out, a line where the server cannot drive the
/// sign-in, and the sheet each state of the one model draws (``GuidedSheetFace``), one ink primary at most. Over the store and the
/// recorded answers, in a window never ordered in and never key, the app said not to be in front unless a test says it is: nothing
/// here asks the test's process to be the active app. The flow's page, codes and id are credentials: no assertion prints one.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct AgentSignInTests {
    typealias Bench = ChannelsViewTests.Bench
    static let me = ThreadPaneTests.bob
    static let noteID = "\(Wire.thread).3"
    static let claudeFlow = "sflow_00000000000000000000000000000001", codexFlow = "sflow_00000000000000000000000000000003"

    /// The recorded note that the owner's sign-in of Claude Code ended, as message 3 of the recorded thread.
    static func note() throws -> [String: Any] {
        let frame = try Goldens.object("wire-next/stream-message-added-signed-out.json")
        var object = try #require((frame["data"] as? [String: Any])?["object"] as? [String: Any])
        (object["thread_id"], object["id"], object["seq"], object["client_id"]) = (Wire.thread, noteID, 3, nil)
        return object
    }

    /// The recorded thread, owned by `owner`, open with the note after its messages; the agents' list the screen holds answered,
    /// Claude Code said `signedIn` for the person and signed in by `flow` (none where nil). The pane reaches the server as the
    /// person through the bench's desk.
    static func opened(owner: String = me, signedIn: Any = false, flow: String? = "paste_code") async throws -> Bench {
        try await session(owner: owner, signedIn: signedIn, flow: flow).bench
    }

    /// A thread of the channel beside the recorded one, with no note: what the person opens after the note's thread.
    static let other = "00000000-0000-7000-8000-000000000099"

    /// As ``opened(owner:signedIn:flow:)``, the channel listing ``other`` too, and the stream it is live on.
    static func session(owner: String = me, signedIn: Any = false, flow: String? = "paste_code") async throws -> (bench: Bench, stream: StreamDesk.Opened) {
        let bench = try Bench()
        bench.view.pane.signIns.isActive = { false }
        let client = SailClient(transport: bench.desk, token: "tok")
        bench.view.pane.machine = ThreadMachine(
            signedIn: { (ThreadPaneTests.bob, client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        let stream = try await ThreadPaneTests.launch(bench) { page in
            var threads = page["threads"] as? [[String: Any]] ?? []
            if var second = threads.first {
                (second["id"], second["title"]) = (other, "Another thread")
                threads.append(second)
            }
            page["threads"] = threads
        }
        let signedOut = try note()
        bench.view.channelsPanel.choose(Wire.thread)
        try await bench.asked("GET /v1/threads/\(Wire.thread)").answer(try Wire.answer("thread", seq: 7) { $0["owner"] = owner })
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 7) { page in
            page["messages"] = [signedOut] + (page["messages"] as? [[String: Any]] ?? [])
        })
        await bench.until { bench.store.thread?.id == Wire.thread && bench.store.messages.count == 3 }
        guard owner == me else { return (bench, stream) }
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents-signed-in", in: "wire-next", seq: 7) { body in
            body["agents"] = (body["agents"] as? [[String: Any]] ?? []).map { agent in
                var agent = agent
                if agent["harness"] as? String == "claude-code" { (agent["signed_in"], agent["auth_source"], agent["sign_in_flow"]) = (signedIn, nil, flow) }
                return agent
            }
        })
        await bench.until { bench.store.companyAgents?.list != nil }
        bench.view.layoutSubtreeIfNeeded()
        return (bench, stream)
    }

    /// The recorded flow, ending long after the test: the sheet's clock reads nothing while it runs.
    static func later(_ body: inout [String: Any]) {
        body["expires_at"] = "2099-01-01T00:00:00.000Z"
    }

    /// The person signed in to Claude Code since (`agent_auth.changed`): the list read again, saying so.
    static func signedInSince(_ bench: Bench, _ stream: StreamDesk.Opened, id: Int) async throws {
        stream.write(try Wire.frame("agent-auth-changed", in: "wire-next", id: id) { $0["object"] = ["harness": "claude-code", "signed_in": true, "auth_source": "subscription"] })
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents-signed-in", in: "wire-next", seq: id))
    }

    static func row(_ bench: Bench) throws -> MessageRow {
        try ThreadPaneTests.view(bench, .message(noteID))
    }

    // MARK: Where it is offered

    @Test func inTheirOwnThreadWhileSignedOutTheNoteOffersSignInAndPressedItOpensTheSheet() async throws {
        let bench = try await Self.opened()
        let row = try Self.row(bench)
        let button = try #require(row.offered, "the person's own thread, signed out: Sign in")
        #expect(button.title == "Sign in" && button.accessibilityLabel() == "Sign in to Claude Code")
        #expect(row.offeredLine == nil)

        row.onOffer()
        let panel = try #require(bench.view.pane.signIns.panel, "the sheet stands over the window")
        #expect(bench.window.attachedSheet === panel && panel.title == "Sign in to Claude Code")
        try await bench.asked("POST /v1/agents/claude-code/sign-in").answer(try Wire.answer("agent-sign-in-start-claude", seq: 8, Self.later))
        let signIns = bench.view.pane.signIns.guided
        #expect(await Support.until { signIns.flow(of: "claude-code")?.url != nil })

        panel.cancelOperation(nil)
        try await bench.asked("DELETE /v1/agents/claude-code/sign-in/\(Self.claudeFlow)").answer(HTTPResponse(status: 204, headers: ["seq": "9"], body: Data()))
        #expect(await Support.until { bench.window.attachedSheet == nil && bench.view.pane.signIns.panel == nil }, "Escape put it away")
        #expect(signIns.flows.isEmpty)
    }

    @Test func signedInSinceOrInSomeoneElsesThreadTheNoteOffersNothing() async throws {
        let signedIn = try await Self.opened(signedIn: true)
        #expect(try Self.row(signedIn).offered == nil && Self.row(signedIn).offeredLine == nil, "signed in: nothing to mend")
        let theirs = try await Self.opened(owner: ThreadPaneTests.ada)
        #expect(try Self.row(theirs).offered == nil && Self.row(theirs).offeredLine == nil, "only the thread's owner signs its turns in")
        #expect(theirs.desk.asked.count == 0, "no agents' list read for a thread that cannot offer one")
    }

    @Test func anAgentTheServerCannotSignInHereIsSaidToSignInFromATerminal() async throws {
        for flow in ["terminal", "qr_code", nil] {
            let bench = try await Self.opened(flow: flow)
            let row = try Self.row(bench)
            #expect(row.offered == nil, "\(flow ?? "none"): no button")
            #expect(row.offer == NoteOffer.line("Claude Code signs in from a terminal."), "\(flow ?? "none")")
        }
    }

    @Test func theOfferFollowsTheServersFlowAlone() {
        #expect(AgentSignInSheets.offer("codex", flow: .known(.deviceCode)) == .button("Sign in", spoken: "Sign in to Codex"))
        #expect(AgentSignInSheets.offer("antigravity", flow: .known(.pasteCode)) == .button("Sign in", spoken: "Sign in to Antigravity"))
        #expect(AgentSignInSheets.offer("future", flow: .unknown("qr_code")) == .line("future signs in from a terminal."))
        #expect(!AgentSignInSheets.guides(.known(.terminal)) && !AgentSignInSheets.guides(nil))
    }

    /// The stream says the person signed in (`agent_auth.changed`): the store reads the list again, the pane hears it through its
    /// change of the store, and the sheet goes by itself; the note loses Sign in.
    @Test func theAgentsListSayingSignedInClosesTheSheet() async throws {
        let (bench, stream) = try await Self.session()
        try Self.row(bench).onOffer()
        try await bench.asked("POST /v1/agents/claude-code/sign-in").answer(try Wire.answer("agent-sign-in-start-claude", seq: 8, Self.later))
        #expect(await Support.until { bench.view.pane.signIns.guided.flow(of: "claude-code")?.url != nil })
        try await Self.signedInSince(bench, stream, id: 9)
        #expect(await Support.until { bench.window.attachedSheet == nil }, "signed in: the sheet goes by itself")
        #expect(bench.view.pane.signIns.guided.flows.isEmpty)
        #expect(await Support.until { (try? Self.row(bench).offered) == nil }, "the note no longer offers it")
    }

    /// The note's thread holds the agents' list once, whatever the store tells while it is asked for it, and another thread opened
    /// lets it go: the store holds it for no one, and the stream's word that the agents changed reads nothing.
    @Test func theNotesThreadHoldsTheListOnceAndAnotherThreadLetsItGo() async throws {
        let (bench, stream) = try await Self.session()
        #expect(bench.store.agentHolders.count == 1, "one hold, though the store told its change from inside the watch")
        bench.view.channelsPanel.choose(Self.other)
        try await bench.asked("GET /v1/threads/\(Self.other)").answer(try Wire.answer("thread", seq: 8) { thread in (thread["id"], thread["owner"]) = (Self.other, Self.me) })
        try await bench.asked("GET /v1/threads/\(Self.other)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 8) { page in
            page["messages"] = (page["messages"] as? [[String: Any]] ?? []).map { message in
                var message = message
                (message["thread_id"], message["id"]) = (Self.other, "\(Self.other).\(message["seq"] as? Int ?? 0)")
                return message
            }
        })
        await bench.until { bench.store.thread?.id == Self.other && bench.store.messages.count == 2 }
        #expect(bench.store.companyAgents == nil && bench.store.agentHolders.isEmpty, "let go: held for no one")
        stream.write(try Wire.frame("agent-auth-changed", in: "wire-next", id: 9))
        #expect(await Support.until { bench.store.cursor == Cursor(9) })
        #expect(bench.desk.asked.count == 0, "no read of a list no one holds")
    }

    // MARK: The app around the sheet

    /// A moment before the recorded flows end (`expires_at` in the goldens), so the sheet's clock asks nothing of them in a test.
    private static let beforeTheRecordedEnd = Date(timeIntervalSince1970: 1_795_000_000)

    /// The sheets over a window of their own, reaching `server` as the person, Codex signed in by a code entered on its page, told of
    /// the app by `center` and copying to `pasteboard`.
    private func sheets(_ server: GuidedServer, center: NotificationCenter, pasteboard: NSPasteboard, active: Bool = true) throws -> (AgentSignInSheets, NSWindow) {
        let client = SailClient(transport: server, token: "t")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        let codex = CompanyAgent(id: "codex", name: "Codex", harness: "codex", asksFirst: false, channels: [], signedIn: false, signInFlow: .known(.deviceCode))
        let made = AgentSignInSheets(
            client: { client }, listed: { $0 == "codex" ? codex : nil }, window: { window }, look: .light, mono: .system, serif: .system, center: center,
            now: { Self.beforeTheRecordedEnd }
        )
        made.pasteboard = pasteboard
        made.open = { _ in }
        made.isActive = { active }
        return (made, window)
    }

    /// The app leaving the front stops the reads of a code entered on its page; coming back reads it at once.
    @Test func theFlowIsAskedAboutOnlyWhileTheAppIsInFront() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.get, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-status"))
        try await server.answer(.delete, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-cancelled"))
        let center = NotificationCenter()
        let (sheets, window) = try sheets(server, center: center, pasteboard: NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)")))
        sheets.signIn(to: "codex", thread: nil)
        #expect(window.attachedSheet === sheets.panel)
        await sheets.guided.settle()
        #expect(sheets.guided.polls)
        center.post(name: NSApplication.didResignActiveNotification, object: nil)
        #expect(!sheets.guided.polls, "in the background: never asked")
        sheets.guided.tick()
        await sheets.guided.settle()
        #expect(await server.reads == 0)
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await sheets.guided.settle()
        #expect(await server.reads == 1, "back in front: read at once")
        #expect(sheets.guided.polls)
        sheets.guided.leave("codex")
        await sheets.guided.settle()
    }

    /// Signed in to while the app is not in front (the person went to the browser at once): the start goes, the page is given, nothing
    /// is read until the app comes back, and then once. The sheet out of sight (the app hidden, the window in the Dock) leaves the flow
    /// as it is; the window under it closing puts it away and cancels it at the server.
    @Test func aSignInOutOfTheFrontStartsAndOutOfSightIsKeptAndItsWindowClosingPutsItAway() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.get, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-status"))
        try await server.answer(.delete, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-cancelled"))
        let center = NotificationCenter()
        let (sheets, window) = try sheets(server, center: center, pasteboard: NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)")), active: false)
        sheets.signIn(to: "codex", thread: nil)
        await sheets.guided.settle()
        #expect(sheets.guided.flow(of: "codex")?.url != nil, "started though the app is not in front")
        #expect(!sheets.guided.polls && sheets.guided.shown?.harness == "codex")
        let panel = try #require(sheets.panel)
        panel.orderOut(nil)
        window.orderOut(nil)
        let lost = await Support.until(0.2) { sheets.guided.flows.isEmpty }
        #expect(!lost, "out of sight, the flow stays")
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await sheets.guided.settle()
        #expect(await server.reads == 1, "back in front: read once")
        center.post(name: NSWindow.willCloseNotification, object: window)
        #expect(sheets.guided.flows.isEmpty && sheets.guided.shown == nil, "its window closing puts it away")
        await sheets.guided.settle()
        #expect(await server.sent.last == "DELETE /v1/agents/codex/sign-in/\(Self.codexFlow)")
        #expect(await Support.until { sheets.panel == nil })
    }

    /// Copy puts the code on the pasteboard concealed and transient; the app quitting with the sheet up takes it off, where it is still
    /// there, and cancels the flow at the server.
    @Test func aCodeCopiedIsConcealedAndTheAppQuittingTakesItOffAndCancelsTheFlow() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.delete, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-cancelled"))
        let center = NotificationCenter(), pasteboard = NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let (sheets, _) = try sheets(server, center: center, pasteboard: pasteboard)
        sheets.signIn(to: "codex", thread: nil)
        await sheets.guided.settle()
        sheets.copy("KELM-Y7DXM")
        let types = pasteboard.pasteboardItems?.first?.types ?? []
        #expect(types.contains(AgentSignInSheets.concealed) && types.contains(AgentSignInSheets.transient) && types.contains(.string))
        #expect(pasteboard.string(forType: .string) == "KELM-Y7DXM")
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(pasteboard.string(forType: .string) == nil, "quit: the code comes off the pasteboard")
        #expect(sheets.guided.flows.isEmpty)
        await sheets.guided.settle()
        #expect(await server.sent.last == "DELETE /v1/agents/codex/sign-in/\(Self.codexFlow)", "and the flow is cancelled at the server")
    }

    // MARK: The sheet's states

    private func model(_ server: GuidedServer) -> GuidedSignIns {
        let client = SailClient(transport: server, token: "t")
        return GuidedSignIns(client: { client }, now: { Date(timeIntervalSince1970: 0) })
    }

    private func face(_ signIns: GuidedSignIns, _ harness: String = "claude-code") throws -> GuidedSheetFace {
        try #require(GuidedSheetFace.of(signIns, harness), "no sheet for \(harness)")
    }

    private func presses(_ controls: [GuidedSheetFace.Control]) -> [GuidedSheetFace.Press] {
        controls.map(\.press)
    }

    /// At most one ink primary, and at most one button Return presses.
    private func oneLead(_ face: GuidedSheetFace) -> Bool {
        let all = [face.browser, face.leading].compactMap(\.self) + face.trailing
        return all.filter { $0.kind == .inkPrimary }.count <= 1 && all.filter(\.returns).count <= 1
    }

    @Test func aCodeToPasteIsAskedForThenSubmittedOnceThePageWasOpened() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .golden("refusal-agent-sign-in-code-malformed"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .status(503))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        let starting = try face(signIns)
        #expect(starting.head == "Sign in to Claude Code" && starting.body == .starting && presses(starting.trailing) == [.cancel] && starting.browser == nil)
        await signIns.settle()

        let asked = try face(signIns)
        #expect(asked.browser == GuidedSheetFace.Control(press: .continueInBrowser, title: "Continue in browser", kind: .inkPrimary, returns: true))
        #expect(asked.leading == nil && presses(asked.trailing) == [.cancel, .submit])
        #expect(asked.trailing.last?.kind == .secondary && asked.trailing.last?.enabled == false, "nothing typed, nothing to send")
        guard case let .paste(_, _, codeHint, error, checking, takesKeys) = asked.body else {
            Issue.record("no code asked for")
            return
        }
        #expect(codeHint == "Paste the code from Claude, including the # in the middle." && error == nil && !checking && takesKeys)

        signIns.openedPage(of: "claude-code")
        signIns.type("missing-hash", in: "claude-code")
        let opened = try face(signIns)
        #expect(opened.browser == nil && opened.leading == GuidedSheetFace.Control(press: .openAgain, title: "Open the page again", kind: .quiet))
        #expect(opened.trailing.last == GuidedSheetFace.Control(press: .submit, title: "Submit", kind: .inkPrimary, returns: true), "opened: Submit leads")

        signIns.submit("claude-code")
        let sending = try face(signIns)
        #expect(sending.trailing.map(\.enabled) == [false, false] && sending.trailing.last?.busy == true && sending.trailing.last?.title == "Submitting")
        #expect(!sending.cancels, "no Cancel while a code is on its way")
        await signIns.settle()
        guard case let .paste(_, _, _, refused, _, _) = try face(signIns).body else {
            Issue.record("not asked again")
            return
        }
        #expect(refused == "That doesn't look like the full code. Copy all of it, including the # in the middle.", "the server's words under the field")
        #expect(signIns.flow(of: "claude-code")?.code == "missing-hash", "the field keeps what was typed")

        signIns.type("validcode#validstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        let unconfirmed = try face(signIns)
        #expect(unconfirmed.trailing.last?.press == .tryAgain && unconfirmed.trailing.last?.enabled == true)
        guard case let .paste(_, _, _, said, _, _) = unconfirmed.body else {
            Issue.record("not asked again")
            return
        }
        #expect(said == GuidedSignInWords.unconfirmed)
        for each in [starting, asked, opened, sending, unconfirmed] { #expect(oneLead(each)) }
    }

    @Test func aCodeToEnterOnThePageWaitsOnTheBrowserOnceItWasOpened() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        let signIns = model(server)
        signIns.start("codex", named: "Codex", thread: nil, host: .app)
        await signIns.settle()
        let shown = try face(signIns, "codex")
        #expect(shown.body == .device(instruction: GuidedSignInWords.device, hint: "First turn it on in ChatGPT's security settings.", userCode: "KELM-Y7DXM", waiting: false))
        #expect(shown.browser?.press == .continueInBrowser && presses(shown.trailing) == [.cancel])
        signIns.openedPage(of: "codex")
        let waiting = try face(signIns, "codex")
        guard case let .device(_, _, _, waits) = waiting.body else {
            Issue.record("no code shown")
            return
        }
        #expect(waits && waiting.browser == nil && waiting.leading?.press == .openAgain && presses(waiting.trailing) == [.cancel])
        #expect(oneLead(shown) && oneLead(waiting) && waiting.cancels)
        signIns.leave("codex")
    }

    @Test func aSignInThatEndedSaysTheServersWordsAndOffersStartAgain() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.get, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)", .over("expired", "This sign-in expired after 15 minutes. Start a new sign-in."))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.front(false)
        signIns.front(true)
        await signIns.settle()
        let ended = try face(signIns)
        #expect(ended.body == .ended("This sign-in expired after 15 minutes. Start a new sign-in."))
        #expect(ended.trailing.last == GuidedSheetFace.Control(press: .startAgain, title: "Start again", kind: .inkPrimary, returns: true) && oneLead(ended))
        signIns.leave("claude-code")
        #expect(GuidedSheetFace.of(signIns, "claude-code") == nil)
    }
}
