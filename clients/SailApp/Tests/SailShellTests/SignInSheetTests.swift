import AppKit
import Foundation
import SailAPI
import SailChat
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// A chat signs its person in where they are: the sheet over the window, opened with the chat
/// where its workspace holds no sign-in, runs the harness's own sign-in in a small terminal, opens the first link it prints once, closes once the workspace
/// holds a sign-in and the message waiting is sent; a signed-out turn is one quiet line with Sign
/// In; Cancel, a failed sign-in, a change of look, a sign-out and a closed tab each leave the
/// window as the person expects.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SignInSheetTests {
    private static let asked = "Which tests cover the berths?"
    /// A sign-in link as long as Claude Code's, printed as it prints it: an OSC 8 link around the
    /// same text.
    private static let link = URL(string: "https://claude.com/cai/oauth/authorize?code=true&client_id=9d1c250a-e61b-44d9-88ed-5944d1962f5e&response_type=code&redirect_uri=https%3A%2F%2Fplatform.claude.com%2Foauth%2Fcode%2Fcallback&scope=org%3Acreate_api_key+user%3Aprofile+user%3Ainference+user%3Asessions%3Aclaude_code+user%3Amcp_servers+user%3Afile_upload+user%3Aplugins+user%3Aprivacy_consents%3Awrite&code_challenge=Qm9hdHNJbkJlcnRoNEF0UGllcjRUaWRlVGFibGU&code_challenge_method=S256&state=VGlkZXNBdDVtaW51dGVzUGllcjRCZXJ0aHM")!
    private static let dock = SignInFlow.Workspace(place: .workspace(project: "harbor", name: "dock"), harness: "claude-code")
    /// Claude Code chatting on the person's account, which signs in inside the workspace: a chat on
    /// a key never asks for a sign-in.
    private static let account = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", inside: true, form: .chat, chatModes: ChatPaneTests.modes)

    /// A new chat in dock, its workspace's sign-in read, every page it opens kept in `opened`.
    private static func chat(_ bench: WorkbenchView, opened: Box) async throws -> ChatPane {
        bench.openSignInPage = { opened.links.append($0) }
        bench.startSession(Self.account, project: "harbor", name: "dock")
        let chat = try #require(WorkbenchChatTests.chat(bench))
        try #require(await RunnerTabTests.until { bench.signIns.word(of: Self.dock) != nil })
        return chat
    }

    @MainActor final class Box {
        var links: [URL] = []
    }

    private static func printed(_ link: URL) -> String {
        "Opening browser to sign in…\r\nIf the browser didn't open, visit: \u{1B}]8;;\(link.absoluteString)\u{07}\u{1B}[94m\(link.absoluteString)\u{1B}[39m\u{1B}]8;;\u{07}\r\nPaste code here if prompted > "
    }

    private static func send(_ chat: ChatPane, _ text: String) {
        chat.composer.text = text
        chat.composer.sendPressed()
    }

    private static func said(_ desk: ChatDesk) -> [String] {
        desk.requests.filter { $0.path.hasSuffix("/messages") }.compactMap { request in
            request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["text"] as? String
        }
    }

    private static func signInReads(_ desk: ChatDesk) -> Int {
        desk.requests.filter { $0.path.hasSuffix("/agents?sign_ins=true") }.count
    }

    private static func signedOutRow(_ chat: ChatPane) -> SignedOutRow? {
        chat.rows.live.values.compactMap { $0 as? SignedOutRow }.first
    }

    /// Frames A and C: a chat opened in a workspace that holds no sign-in opens the sheet over the
    /// window at once, nothing typed; the terminal runs the harness's own sign-in at the design's
    /// 12 pt in its 232 pt well and holds the keyboard, Open Sign-In Page off until it prints a
    /// link on the harness's own host, which opens once by itself and again when pressed, a link
    /// the workspace's profile printed before it never; its end with the workspace signed in closes
    /// the sheet, nothing sent, the composer holding the keys, and the first message goes at once.
    @Test func aChatOpenedSignedOutAsksForTheSignInAtOnce() async throws {
        let desk = try ChatDesk(), opened = Box()
        desk.agents(as: "workspace-agents-dock-signed-out")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let chat = try await Self.chat(bench, opened: opened)
        #expect(await RunnerTabTests.until { bench.signInSheet != nil }, "a chat opened signed out showed no sheet")
        #expect(chat.composer.text.isEmpty)
        let sheet = try #require(bench.signInSheet)
        #expect(window.attachedSheet === sheet)
        #expect(Array(sheet.words.prefix(4)) == ["Sign in to Claude Code", "Sign in in your browser, then paste the code here.", "Cancel", "Open Sign-In Page"])
        #expect(!sheet.primary.isEnabled && sheet.primary.keyEquivalent.isEmpty && sheet.cancel.frame.minX < sheet.primary.frame.minX)
        #expect(SignInSheet.points == 12 && SignInSheet.terminalHeight == 232)
        #expect(await RunnerTabTests.until { runner.signIns.count == 1 })
        let session = try #require(runner.signIns.first)
        #expect(await RunnerTabTests.until { runner.attached(session) })
        #expect(sheet.firstResponder === sheet.terminal.terminal, "the sign-in's terminal does not hold the keyboard")
        #expect(await RunnerTabTests.until { sheet.terminal.terminal.grid?.columns == SignInSheet.columns }, "the sign-in's terminal is \(String(describing: sheet.terminal.terminal.grid)), not 80 columns")
        #expect(SignInSheet.columns == 80)
        #expect(desk.chats.isEmpty && Self.said(desk).isEmpty, "a message went to a workspace that holds no sign-in")
        runner.print(session, "Welcome back! https://evil.example/login\r\n")
        runner.print(session, Self.printed(Self.link))
        #expect(await RunnerTabTests.until { opened.links == [Self.link] && sheet.primary.isEnabled })
        runner.print(session, "\r\nhttps://example.com/another\r\n")
        sheet.primary.sendAction(sheet.primary.action, to: sheet.primary.target)
        #expect(opened.links == [Self.link, Self.link], "the page opened by itself again, or not when asked")
        desk.agents(as: "workspace-agents-dock-signed-in")
        runner.exit(session, saying: "exited(0)")
        #expect(await RunnerTabTests.until { bench.signInSheet == nil && window.attachedSheet == nil })
        #expect(desk.chats.isEmpty && Self.said(desk).isEmpty, "a sign-in at open sent something")
        #expect(chat.holdsKeys, "the composer lost the keys to the sheet")
        Self.send(chat, Self.asked)
        #expect(await RunnerTabTests.until { Self.said(desk) == [Self.asked] && chat.composer.text.isEmpty })
        #expect(desk.chats.count == 1 && bench.signInSheet == nil)
    }

    /// The sheet a chat opened with, cancelled: the chat stays, its composer holding the keys; its
    /// first Send finds the workspace still signed out and opens the sheet again, the message
    /// waiting in the composer; the chat's tab closed then puts the sheet away, its session ended
    /// at once, nothing sent.
    @Test func aSignInCancelledAtOpenIsAskedAgainAtTheFirstSend() async throws {
        let desk = try ChatDesk(), opened = Box()
        desk.agents(as: "workspace-agents-dock-signed-out")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let chat = try await Self.chat(bench, opened: opened)
        #expect(await RunnerTabTests.until { bench.signInSheet != nil && runner.signIns.count == 1 })
        let first = try #require(runner.signIns.first), cancel = try #require(bench.signInSheet?.cancel)
        #expect(await RunnerTabTests.until { runner.attached(first) })
        cancel.sendAction(cancel.action, to: cancel.target)
        #expect(await RunnerTabTests.until { bench.signInSheet == nil && window.attachedSheet == nil && runner.kills.contains(first) })
        #expect(chat.holdsKeys, "the composer lost the keys to a cancelled sheet")
        Self.send(chat, Self.asked)
        #expect(await RunnerTabTests.until { bench.signInSheet != nil && chat.composer.text == Self.asked && runner.signIns.count == 1 && runner.signIns.first != first })
        #expect(desk.chats.isEmpty && Self.said(desk).isEmpty, "a message went to a workspace that holds no sign-in")
        let second = try #require(runner.signIns.first)
        #expect(await RunnerTabTests.until { runner.attached(second) })
        bench.removeChat(chat)
        #expect(await RunnerTabTests.until { bench.signInSheet == nil && runner.kills.contains(second) }, "a closed tab left the sign-in to its bound")
        #expect(Self.said(desk).isEmpty)
    }

    /// Frames B, D1, D2 and C2: a turn that comes back signed out is one quiet line with Sign In,
    /// the chat needing its person, and opens the sheet by itself; Cancel ends the sign-in's
    /// session and leaves the line asking; its Sign In opens the sheet again; a sign-in that ended
    /// unsigned offers Try Again, though the workspace then gives no answer, which runs a new one; a
    /// change of look repaints the sheet; one that ended signed in (exit 0) sends the message again
    /// below the line, which asks no more, though the workspace still gives no answer.
    @Test func aSignedOutTurnIsALineWhoseSignInSendsTheMessageAgain() async throws {
        let desk = try ChatDesk(), opened = Box()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let chat = try await Self.chat(bench, opened: opened)
        Self.send(chat, Self.asked)
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        let session = try #require(bench.model.focusedPane?.session)
        #expect(await RunnerTabTests.until { desk.messages(in: session) == [Self.asked] })
        desk.agents(as: "workspace-agents-dock-signed-out")
        try desk.append("signed_out", to: session)
        try desk.append("turn_ended", to: session)
        #expect(await RunnerTabTests.until { bench.signInSheet != nil })
        #expect(await RunnerTabTests.until { Self.signedOutRow(chat) != nil && conversationState(chat) == "Needs you" })
        let row = try #require(Self.signedOutRow(chat))
        #expect(row.words.stringValue == "Not signed in to Claude Code" && !row.signIn.isHidden && row.signIn.title == "Sign In")
        #expect(chat.rows.live.values.compactMap { $0 as? LineRow }.allSatisfy { $0.text.string != "Not logged in · Please run /login" })
        #expect(await RunnerTabTests.until { runner.signIns.count == 1 })
        let first = try #require(runner.signIns.first)
        bench.signInSheet?.cancel.sendAction(bench.signInSheet?.cancel.action, to: bench.signInSheet?.cancel.target)
        #expect(await RunnerTabTests.until { bench.signInSheet == nil && runner.kills.contains(first) })
        #expect(!row.signIn.isHidden, "the line stopped asking after a cancel")
        #expect(bench.pressSignInOnTheLine())
        #expect(await RunnerTabTests.until { runner.signIns.last.map { $0 != first } == true })
        let second = try #require(runner.signIns.last), sheet = try #require(bench.signInSheet)
        #expect(await RunnerTabTests.until { runner.attached(second) })
        desk.agents(as: "workspace-agents-dock-unanswered")
        runner.exit(second, saying: "exited(1)")
        #expect(await RunnerTabTests.until { sheet.primary.title == "Try Again" && sheet.primary.isEnabled })
        #expect(sheet.terminal.status.says == nil, "the sign-in's terminal offers its own way on over the sheet's Try Again")
        bench.look = .dark
        #expect(sheet.look == .dark && sheet.primary.look == .dark && sheet.terminal.look == .dark)
        sheet.primary.sendAction(sheet.primary.action, to: sheet.primary.target)
        #expect(await RunnerTabTests.until { runner.signIns.last.map { $0 != second && $0 != first } == true })
        #expect(sheet.primary.title == "Open Sign-In Page" && bench.signInSheet === sheet)
        let third = try #require(runner.signIns.last)
        #expect(await RunnerTabTests.until { runner.attached(third) })
        runner.exit(third, saying: "exited(0)")
        #expect(await RunnerTabTests.until { bench.signInSheet == nil && Self.said(desk) == [Self.asked, Self.asked] })
        #expect(await RunnerTabTests.until { row.signIn.isHidden || Self.signedOutRow(chat)?.signIn.isHidden == true })
    }

    private func conversationState(_ chat: ChatPane) -> String? {
        chat.conversation.stateWord
    }

    /// The sheet goes when no chat waits on it any more: Sail signed out, or the chat's tab closed;
    /// the chat that comes back with the sign-in still asks on its line, and opens no sheet though
    /// its workspace is signed out still. The harness's word opens
    /// the sheet and is never sent.
    @Test func aSignOutOrAClosedTabPutsTheSheetAway() async throws {
        let desk = try ChatDesk(), opened = Box(), who = Who("uday")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let chat = try await Self.chat(bench, opened: opened)
        Self.send(chat, Self.asked)
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        let session = try #require(bench.model.focusedPane?.session)
        #expect(await RunnerTabTests.until { desk.messages(in: session) == [Self.asked] })
        try desk.append("signed_out", to: session)
        try desk.append("turn_ended", to: session)
        #expect(await RunnerTabTests.until { bench.signInSheet != nil })
        #expect(await RunnerTabTests.until { runner.signIns.count == 1 })
        let first = try #require(runner.signIns.first)
        #expect(await RunnerTabTests.until { runner.attached(first) })
        who.handle = nil
        bench.standingChanged()
        #expect(await RunnerTabTests.until { bench.signInSheet == nil && window.attachedSheet == nil })
        #expect(await RunnerTabTests.until { runner.kills.contains(first) }, "a sign-out left the sign-in to its bound")
        desk.agents(as: "workspace-agents-dock-signed-out")
        let reads = Self.signInReads(desk)
        who.handle = "uday"
        bench.standingChanged()
        let back = try #require(bench.chats.values.first, "the chat did not come back with its person's sign-in")
        bench.focus(back.id)
        #expect(await RunnerTabTests.until { Self.signedOutRow(back)?.signIn.isHidden == false && Self.signInReads(desk) > reads })
        #expect(bench.signInSheet == nil, "the sheet opened again for a chat taken back after the sign-in")
        #expect(await RunnerTabTests.until { back.composer.sendAllowed })
        Self.send(back, "/login")
        #expect(await RunnerTabTests.until { bench.signInSheet != nil })
        #expect(back.composer.text.isEmpty && Self.said(desk) == [Self.asked])
        #expect(await RunnerTabTests.until { runner.signIns.count == 1 && runner.signIns.first != first })
        let second = try #require(runner.signIns.first)
        #expect(await RunnerTabTests.until { runner.attached(second) })
        bench.removeChat(back)
        #expect(await RunnerTabTests.until { bench.signInSheet == nil })
        #expect(await RunnerTabTests.until { runner.kills.contains(second) }, "a closed tab left the sign-in to its bound")
    }

    /// The window closed, which keeps Sail, or Sail quit: the sign-in up ends at once, never left
    /// to its bound, and a quit waits for its end before it answers.
    @Test(arguments: [false, true]) func aClosedWindowOrAQuitEndsTheSignInAtOnce(_ quit: Bool) async throws {
        let desk = try ChatDesk(), runner = try FakeRunnerDoor(person: "uday")
        defer { runner.stop() }
        desk.agents(as: "workspace-agents-dock-signed-out")
        let shell = try WorkbenchLookTests.shell(.light), bench = shell.thisMac, tickets = DoorTickets(runner), calls = ChatPaneTests.client(desk)
        bench.signedIn = { ("uday", tickets) }
        bench.chatClient = { calls }
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let conversation = ChatConversation(chat: nil, place: Self.dock.place, agent: Self.account) { calls }
        conversation.signIn = bench.signIns
        _ = await conversation.send("/login", following: ChatReaders())
        #expect(await RunnerTabTests.until { runner.signIns.count == 1 && bench.signInSheet != nil })
        let session = try #require(runner.signIns.first)
        #expect(await RunnerTabTests.until { runner.attached(session) })
        var replies: [Bool] = []
        shell.answerTerminate = { replies.append($0) }
        if quit {
            #expect(shell.applicationShouldTerminate(NSApp) == .terminateLater)
        } else {
            #expect(!shell.windowShouldClose(shell.window))
        }
        #expect(await RunnerTabTests.until { runner.kills.contains(session) && bench.signInSheet == nil }, "the sign-in was left to its bound")
        #expect(await RunnerTabTests.until { replies == (quit ? [true] : []) })
        #expect(shell.applicationShouldTerminate(NSApp) == .terminateNow, "a quit with no sign-in up waited")
    }

    /// Where the harness declares no sign-in word (a runner with no terminal door, or a server from
    /// before) nothing opens: the word and the message are sent, and a failed turn is drawn as
    /// before.
    @Test func whereNoSignInIsDeclaredNothingOpens() async throws {
        let desk = try ChatDesk(), opened = Box()
        desk.agents(as: "workspace-agents-dock-no-terminal-door")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.openSignInPage = { opened.links.append($0) }
        bench.startSession(Self.account, project: "harbor", name: "dock")
        let chat = try #require(WorkbenchChatTests.chat(bench))
        Self.send(chat, "/login")
        #expect(await RunnerTabTests.until { Self.said(desk) == ["/login"] })
        #expect(bench.signInSheet == nil && runner.signIns.isEmpty)
    }
}
