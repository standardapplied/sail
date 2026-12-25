import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailPanels
import SailRenderer
import SailSession
@testable import SailShell
import Testing

/// The Mac's sign-in to an agent from the note that the person's sign-in of it ended (WIRE.md 4u, K2c; 4zk): Sign in under the note
/// only in the person's own thread while the agents' list says they are signed out, a line where the server cannot drive the
/// sign-in, and the sheet each state of the one model draws (``GuidedSheetFace``), one ink primary at most. Over the store and the
/// recorded answers, in a window never ordered in. The flow's page, codes and id are credentials: no assertion prints one.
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
        let bench = try Bench()
        let client = SailClient(transport: bench.desk, token: "tok")
        bench.view.pane.machine = ThreadMachine(
            signedIn: { (ThreadPaneTests.bob, client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: LookTests.fonts), reconnectWait: Support.unending
        )
        try await ThreadPaneTests.launch(bench)
        let signedOut = try note()
        bench.view.channelsPanel.choose(Wire.thread)
        try await bench.asked("GET /v1/threads/\(Wire.thread)").answer(try Wire.answer("thread", seq: 7) { $0["owner"] = owner })
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 7) { page in
            page["messages"] = [signedOut] + (page["messages"] as? [[String: Any]] ?? [])
        })
        await bench.until { bench.store.thread?.id == Wire.thread && bench.store.messages.count == 3 }
        guard owner == me else { return bench }
        try await bench.asked("GET /v1/company/agents").answer(try Wire.answer("company-agents-signed-in", in: "wire-next", seq: 7) { body in
            body["agents"] = (body["agents"] as? [[String: Any]] ?? []).map { agent in
                var agent = agent
                if agent["harness"] as? String == "claude-code" { (agent["signed_in"], agent["auth_source"], agent["sign_in_flow"]) = (signedIn, nil, flow) }
                return agent
            }
        })
        await bench.until { bench.store.companyAgents?.list != nil }
        bench.view.layoutSubtreeIfNeeded()
        return bench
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
        try await bench.asked("POST /v1/agents/claude-code/sign-in").answer(try Wire.answer("agent-sign-in-start-claude", seq: 8))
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

    @Test func theAgentsListSayingSignedInClosesTheSheet() async throws {
        let bench = try await Self.opened()
        try Self.row(bench).onOffer()
        try await bench.asked("POST /v1/agents/claude-code/sign-in").answer(try Wire.answer("agent-sign-in-start-claude", seq: 8))
        #expect(await Support.until { bench.view.pane.signIns.guided.flow(of: "claude-code")?.url != nil })
        let agents = try Endpoint<CompanyAgents>.companyAgents.decode(HTTPResponse(status: 200, body: try Exchange("company-agents-signed-in", in: "wire-next").body))
        bench.view.pane.signIns.heard(agents)
        #expect(await Support.until { bench.window.attachedSheet == nil }, "signed in: the sheet goes by itself")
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
