import AppKit
import Foundation
import SailAPI
import SailControls
import SailChat
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// Chats as tabs of the workbench: started from New session, bound by their first message, marked
/// in the strip, ended by ⌘W, and read only as whoever is signed in.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct WorkbenchChatTests {
    /// The workbench with its chats on `desk`, signed in as uday, in the person's front window, its
    /// This Mac tab beside whatever a test opens.
    static func bench(_ desk: ChatDesk, who: Who = Who("uday")) async throws -> (WorkbenchView, KeyWindow, FakeRunnerDoor, FakeRunnerDoor) {
        let (local, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        let bench = try await ReattachTests.workbench(local: local, runner: runner, who: who)
        let calls = ChatPaneTests.client(desk)
        bench.chatClient = { who.handle == nil ? nil : calls }
        bench.chatReader = { who.handle == nil ? nil : calls }
        bench.standingChanged()
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = bench
        window.orderFront(nil)
        return (bench, window, local, runner)
    }

    /// What `desk` was asked of a chat: every request but the sweep's listings of projects,
    /// workspaces and their sessions, and the workspace's agents with its sign-ins, which a chat pane
    /// reads for its harness's sign-in.
    static func chatCalls(_ desk: ChatDesk) -> [HTTPRequest] {
        desk.requests.filter { request in
            let parts = request.path.split(separator: "/")
            let swept = request.method == .get && parts.starts(with: ["v1", "projects"]) && (parts.count == 2 || parts.count == 4 && parts[3] == "workspaces" || parts.count == 6 && parts[5] == "sessions")
            return !swept && !request.path.hasSuffix("/agents?sign_ins=true")
        }
    }

    static func chat(_ bench: WorkbenchView) -> ChatPane? {
        bench.model.focusedPane.flatMap { bench.chats[$0.id] }
    }

    static func button(_ bench: WorkbenchView, _ tab: TabID) -> TabButton? {
        bench.strip.tabs.first { $0.id == tab }
    }

    static func holds(_ bench: WorkbenchView, _ tab: TabID) -> Bool {
        bench.model.tabs.contains { $0.id == tab }
    }

    /// Scenario 1: a chat started from New session opens a new chat tab, its field holding the
    /// keys; the first message opens the chat, binds the pane, and the tab takes the chat's title.
    @Test func aChatFromNewSessionIsANewChatTabUntilItsFirstMessage() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        let tab = try #require(bench.model.selectedTab)
        #expect(bench.model.focusedPane?.form == .newChat && bench.model.title(of: tab.id) == "New chat")
        #expect(chat.holdsKeys, "the new chat's field does not hold the keys")
        #expect(Self.chatCalls(desk).isEmpty, "a new chat called the server before its first message")
        chat.composer.text = "Which tests cover the berths?"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        let session = try #require(bench.model.focusedPane?.session)
        #expect(desk.chats == [session])
        #expect(await RunnerTabTests.until { Self.button(bench, tab.id)?.label.stringValue == "Which tests cover the berths?" })
        #expect(bench.model.focusedPane?.draft == "", "the sent message stayed in the draft")
        let button = try #require(Self.button(bench, tab.id))
        #expect(button.chat && button.label.lineBreakMode == .byTruncatingTail)
    }

    /// Invariant 7: the tab shows its chat's state at its trailing end and its form by its icon in
    /// the close button's place; the menus list the same; an unseen turn and needs-you set the
    /// title semibold.
    /// A chat under the strip ends above it, so its box, Send and its mode menu are whole and take
    /// their clicks, and its transcript's end is clear, until the strip goes and it is whole again.
    @Test func aChatEndsAboveTheStripSoItsBoxAndSendAreNeverCovered() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench)), tab = try #require(bench.model.selectedTab), view = try #require(bench.tabViews[tab.id])
        bench.layoutSubtreeIfNeeded()
        let whole = chat.frame
        let (strip, foot) = try await FilesDropTests.failedDrop(in: bench)
        #expect(Double(chat.frame.maxY) == foot && chat.frame.minY == whole.minY && Double(whole.maxY) == foot + StatusStrip.height, "the chat stands at \(chat.frame) of \(whole) under a strip at \(foot)")
        chat.layoutSubtreeIfNeeded()
        let controls = ([chat.composer.send, chat.composer.mode.button, chat.composer.box] as [NSView]).filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(controls.contains(chat.composer.send))
        for control in controls {
            let box = bench.convert(control.bounds, from: control)
            #expect(box.maxY <= strip.minY && box.height > 0, "\(type(of: control)) at \(box) is under the strip at \(strip)")
            #expect(view.hitTest(NSPoint(x: box.midX, y: box.midY))?.isDescendant(of: control) == true, "a click on \(type(of: control)) reaches \(String(describing: view.hitTest(NSPoint(x: box.midX, y: box.midY))))")
        }
        bench.dropClosed()
        bench.layoutSubtreeIfNeeded()
        #expect(bench.status.isHidden && chat.frame == whole, "the chat stayed short: \(chat.frame)")
    }

    @Test func theTabSaysItsFormAndItsMark() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let id = try #require(bench.model.focusedPane?.id), new = try #require(bench.chats[id])
        new.stopFollowing()
        new.removeFromSuperview()
        bench.chats[id] = nil
        bench.model.bind(id, to: ChatPaneTests.five)
        let bound = try #require(bench.model.panes[id])
        _ = try #require(bench.makeChat(bound))
        bench.apply()
        desk.turnOpen(ChatPaneTests.five, true)
        try desk.append("text", to: ChatPaneTests.five)
        #expect(await RunnerTabTests.until { bench.strip.tabs.last?.mark == .working })
        let tab = try #require(bench.strip.tabs.last)
        #expect(!tab.glyph.isHidden && tab.glyph.mark == .working && !tab.icon.isHidden && tab.close.isHidden)
        let chat = try #require(bench.chats[id])
        #expect(await RunnerTabTests.until { bench.bar.state.stringValue == "Working" }, "the bar says \(bench.bar.state.stringValue)")
        #expect(!chat.barWords.place.isEmpty && bench.bar.place.stringValue == chat.barWords.place && !bench.bar.glyph.isHidden, "the bar says \(bench.bar.place.stringValue), the chat \(chat.barWords.place)")
        #expect(tab.zoomMark.isHidden)
        tab.setFrameSize(NSSize(width: TabRow.widest, height: TabStrip.tall(in: ShellApp.titleRow)))
        tab.layoutSubtreeIfNeeded()
        let title = tab.label.alignmentRect(forFrame: tab.label.frame), gap = Double(title.minX - tab.icon.frame.maxX)
        #expect(gap >= Look.Space.s - 0.5 && abs(title.midX - tab.bounds.midX) <= 0.5, "the chat's title \(title) is \(gap) pt from its glyph (a step at least), centred in \(tab.bounds)")
        try desk.append("permission", to: ChatPaneTests.five)
        #expect(await RunnerTabTests.until { bench.strip.tabs.last?.mark == .needsYou })
        #expect(tab.label.font == NSFont.interface(.labelStrong))
        let listed = try #require(bench.tabItems().last)
        #expect(listed.image?.isTemplate == false, "a chat's menu image is a template, so its mark has no colour")
        let bitmap = try #require(listed.image?.representations.first as? NSBitmapImageRep, "a chat's menu image is left to be drawn later")
        let mark = try #require(bitmap.colorAt(x: Int(TabIcon.slot), y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        let accent = try #require(NSColor(Tint(Look.light.accent)).usingColorSpace(.sRGB))
        #expect(abs(mark.redComponent - accent.redComponent) < 0.04 && abs(mark.greenComponent - accent.greenComponent) < 0.04 && abs(mark.blueComponent - accent.blueComponent) < 0.04, "the needs-you mark is \(mark), not the accent")
    }

    /// A turn that ends while the window is not key is unseen, though its tab is in front; the
    /// window taking key status again sees it.
    @Test func aTurnEndedOutOfAKeyWindowIsUnseenUntilTheWindowIsKey() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench)), tab = try #require(bench.model.selectedTab).id
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        let session = try #require(bench.model.focusedPane?.session)
        try desk.append("text", to: session)
        #expect(await RunnerTabTests.until { bench.model.mark(of: tab) == .working })
        window.key = false
        try desk.append("turn_ended", to: session)
        #expect(await RunnerTabTests.until { bench.model.mark(of: tab) == .unseenTurn }, "a turn ended out of sight is not unseen")
        let listed = try #require(bench.tabItems().first { $0.title.hasSuffix("*") }, "no tab is listed with its sign")
        #expect(listed.attributedTitle == WorkbenchView.listed(String(listed.title.dropLast()), sign: "*", font: NSFont.menuFont(ofSize: 0)), "the menu signs \(listed.title) by a rule of its own")
        window.key = true
        #expect(await RunnerTabTests.until { bench.model.mark(of: tab) == .none }, "the window key again did not see the turn")
    }

    /// Invariant 8: ⌘W on a chat between turns ends it at once, posting `:end`; mid-turn it asks,
    /// and Cancel keeps it; Close then ends it and the tab goes.
    @Test func commandWEndsAChatAskingOnlyMidTurn() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench)), tab = try #require(bench.model.selectedTab).id
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        let session = try #require(bench.model.focusedPane?.session)
        try desk.append("text", to: session)
        #expect(await RunnerTabTests.until { Self.chat(bench)?.conversation.model.turnOpen == true })
        bench.closePane(nil)
        let sheet = try #require(window.attachedSheet, "⌘W on a working chat asked nothing")
        let content = try #require(sheet.contentView)
        let words = WorkspacesViewTests.found(NSTextField.self, in: content).map(\.stringValue)
        #expect(words.contains("Close this chat?") && words.contains { $0.hasPrefix("Claude Code’s turn stops") || $0.hasPrefix("Claude Code's turn stops") })
        window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        #expect(!desk.requests.contains { $0.path.hasSuffix(":end") } && Self.holds(bench, tab))
        try desk.append("turn_ended", to: session)
        #expect(await RunnerTabTests.until { Self.chat(bench)?.conversation.model.turnOpen == false })
        bench.closePane(nil)
        #expect(window.attachedSheet == nil, "⌘W between turns asked")
        #expect(await RunnerTabTests.until { !Self.holds(bench, tab) })
        #expect(desk.requests.filter { $0.path.hasSuffix(":end") }.count == 1)
    }

    /// Close answered after the look changed under the question (the chat's pane painted again)
    /// still ends the chat and the tab goes.
    @Test func closeAnsweredAfterTheLookChangedStillEndsTheChat() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench)), tab = try #require(bench.model.selectedTab).id
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        let session = try #require(bench.model.focusedPane?.session)
        try desk.append("text", to: session)
        #expect(await RunnerTabTests.until { Self.chat(bench)?.conversation.model.turnOpen == true })
        bench.closePane(nil)
        let sheet = try #require(window.attachedSheet, "⌘W on a working chat asked nothing")
        bench.look = .dark
        #expect(Self.chat(bench) === chat && chat.look == .dark, "the change of look did not paint the chat's pane")
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        #expect(await RunnerTabTests.until { !Self.holds(bench, tab) }, "the chat's tab stayed")
        #expect(desk.requests.filter { $0.path.hasSuffix(":end") }.count == 1)
    }

    /// A turn that ends while its chat's tab is behind another is unseen: the tab is told of every
    /// read, though the pane out of sight draws nothing until it shows.
    @Test func aTurnEndedBehindAnotherTabIsUnseen() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench)), tab = try #require(bench.model.selectedTab).id
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        let session = try #require(bench.model.focusedPane?.session)
        try desk.append("text", to: session)
        #expect(await RunnerTabTests.until { bench.model.mark(of: tab) == .working })
        bench.newTab(nil)
        #expect(await RunnerTabTests.until { bench.model.selectedTab?.id != tab && chat.isHiddenOrHasHiddenAncestor })
        try desk.append("turn_ended", to: session)
        #expect(await RunnerTabTests.until { bench.model.mark(of: tab) == .unseenTurn }, "a turn ended behind another tab is not unseen")
        #expect(chat.drawPending, "the pane out of sight drew")
    }

    /// Invariant 8: an end the server does not confirm keeps the tab, saying so with End Again and
    /// Close Anyway, through a change of look; End Again asks again and the tab goes once it is
    /// confirmed; Close Anyway closes the tab asking nothing of the server.
    @Test func anUnconfirmedEndKeepsTheTabThroughAChangeOfLook() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        func opened() async throws -> (ChatPane, TabID) {
            bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
            let chat = try #require(Self.chat(bench)), tab = try #require(bench.model.selectedTab).id
            chat.composer.text = "Fix the berths"
            chat.composer.sendPressed()
            try #require(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat }, "the first message opened no chat")
            return (chat, tab)
        }
        let (chat, tab) = try await opened()
        desk.refuse(.end, as: "refusal-workspace-stopped")
        bench.closePane(nil)
        #expect(await RunnerTabTests.until { !chat.banner.isHidden }, "an unconfirmed end said nothing")
        #expect(Self.holds(bench, tab) && posts(desk, ending: ":end") == 1)
        bench.look = .dark
        #expect(Self.chat(bench) === chat && chat.banner.offers == ["End Again", "Close Anyway"], "a change of look lost the banner")
        #expect(chat.banner.press("End Again"))
        #expect(await RunnerTabTests.until { !Self.holds(bench, tab) }, "End Again confirmed kept the tab")
        #expect(posts(desk, ending: ":end") == 2)
        let (other, second) = try await opened()
        desk.refuse(.end, as: "refusal-workspace-stopped")
        bench.closePane(nil)
        #expect(await RunnerTabTests.until { !other.banner.isHidden })
        #expect(other.banner.press("Close Anyway"))
        #expect(!Self.holds(bench, second) && posts(desk, ending: ":end") == 3, "Close Anyway asked the server again")
    }

    /// Words a refused first message gives back come back to the chat in sight, though the look
    /// changed while the server answered.
    @Test func wordsGivenBackAfterAChangeOfLookComeBackToTheChatInSight() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        desk.refuse(.open, as: "refusal-workspace-stopped")
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        bench.look = .dark
        #expect(await RunnerTabTests.until { Self.chat(bench)?.composer.text == "Fix the berths" }, "the words went back to a pane no longer in sight")
    }

    /// The person's selection in a reply keeps the keys as the window loses them and takes them
    /// back: ⌘C after ⌘-Tab copies what they selected.
    @Test func aSelectionInAReplyKeepsTheKeysAcrossAChangeOfApp() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { chat.rows.live.values.contains { $0 is SaidRow } })
        chat.layoutSubtreeIfNeeded()
        let texts = chat.rows.live.values.compactMap { ($0 as? SaidRow)?.text }
        let text = try #require(texts.first)
        window.makeFirstResponder(text)
        window.key = false
        window.key = true
        #expect(window.firstResponder === text, "the keys went back to the composer: \(String(describing: window.firstResponder))")
    }

    /// Close Other Tabs over a working chat and a terminal that may end a program asks once,
    /// saying both, and Close ends both without asking again.
    @Test func closeOtherTabsAsksOnceForChatsAndTerminals() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench)), tab = try #require(bench.model.selectedTab).id
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        let session = try #require(bench.model.focusedPane?.session)
        try desk.append("text", to: session)
        #expect(await RunnerTabTests.until { chat.conversation.model.turnOpen })
        let running = bench.panes.values.contains { $0.mayEndAProgram }
        try #require(running, "no terminal that may end a program")
        bench.newTab(nil)
        bench.closeOtherTabs(nil)
        let sheet = try #require(window.attachedSheet, "Close Other Tabs asked nothing")
        let words = WorkspacesViewTests.found(NSTextField.self, in: try #require(sheet.contentView)).map(\.stringValue).joined(separator: " ")
        #expect(words.contains("turn stops") && words.contains("will end") && words.contains("every chat and terminal running"), "asked \(words)")
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        #expect(window.attachedSheet == nil, "Close Other Tabs asked a second time")
        #expect(await RunnerTabTests.until { !Self.holds(bench, tab) && posts(desk, ending: ":end") == 1 })
    }

    /// A new chat's tab closes with no call.
    @Test func aNewChatClosesWithNoCall() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let tab = try #require(bench.model.selectedTab).id
        bench.closePane(nil)
        #expect(await RunnerTabTests.until { !Self.holds(bench, tab) })
        #expect(Self.chatCalls(desk).isEmpty)
    }

    /// Invariant 9 and K3's seam: signing out cancels every chat's reader (the desk holds no read)
    /// and takes the chat tabs aside with what they read; the same person's sign-in brings them back
    /// reading on from their last seq.
    @Test func signingOutLeavesNoReaderAndTheSamePersonReadsOnFromItsSeq() async throws {
        let desk = try ChatDesk(), who = Who("uday")
        let (bench, window, local, runner) = try await Self.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { Self.chat(bench)?.conversation.model.last == 1 })
        await desk.holding(1)
        who.handle = nil
        bench.standingChanged()
        #expect(await RunnerTabTests.until { desk.held == 0 }, "a reader still follows after the sign-out")
        #expect(bench.chats.isEmpty && bench.model.panes.values.allSatisfy { $0.form == .terminal })
        let session = try #require(desk.chats.first)
        try desk.append("text", to: session)
        let asked = desk.requests.count
        who.handle = "uday"
        bench.standingChanged()
        #expect(await RunnerTabTests.until { bench.chats.values.first?.conversation.model.last == 2 })
        let after = desk.requests.dropFirst(asked).compactMap { $0.path.split(separator: "?after=").dropFirst().first }.first
        #expect(after == "1", "the reader asked after \(String(describing: after)), not its last seq")
        #expect(bench.chats.values.first?.conversation.model.rows.first?.kind == .said("Fix the berths", attachments: []))
    }

    /// A message queued behind one being sent when the person signs out is never sent: the same
    /// person's sign-in brings the chat back saying it unsent, not queued.
    @Test func aMessageQueuedAtASignOutComesBackUnsent() async throws {
        let desk = try ChatDesk(), who = Who("uday"), gate = HoldingDesk(desk, holding: "/messages")
        let (bench, window, local, runner) = try await Self.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let calls = ChatPaneTests.client(gate)
        bench.chatClient = { who.handle == nil ? nil : calls }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        await gate.holding()
        #expect(await RunnerTabTests.until { chat.composer.sendAllowed }, "the composer offers no send while the first is posted")
        chat.composer.text = "And the piers"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { chat.conversation.model.sending.count == 2 }, "the second message was not queued")
        who.handle = nil
        bench.standingChanged()
        gate.release()
        #expect(await RunnerTabTests.until { posts(desk, ending: "/messages") == 1 })
        who.handle = "uday"
        bench.standingChanged()
        let back = try #require(bench.chats.values.first, "the chat did not come back")
        #expect(back.conversation.model.unsent.map(\.text) == ["And the piers"] && !back.conversation.model.sending.contains { $0.text == "And the piers" }, "the queued message came back \(back.conversation.model.sending.map(\.text)), unsent \(back.conversation.model.unsent.map(\.text))")
        #expect(posts(desk, ending: "/messages") == 1, "a message queued at the sign-out was sent")
        #expect(back.conversation.notices == [.refused(ChatWords.signInEnded)] && back.composer.text == "And the piers", "the chat that came back says \(back.conversation.notices)")
    }

    /// A message being posted as the sign-in ends and refused after: the same person's sign-in
    /// brings the chat back with its words in the field and nothing left sending.
    @Test func aMessagePostedAsTheSignInEndsComesBackWithItsWords() async throws {
        let desk = try ChatDesk(), who = Who("uday"), gate = HoldingDesk(desk, holding: "/messages")
        let (bench, window, local, runner) = try await Self.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let calls = ChatPaneTests.client(gate)
        bench.chatClient = { who.handle == nil ? nil : calls }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        await gate.holding()
        who.handle = nil
        bench.standingChanged()
        desk.refuse(.send, as: "refusal-authentication-failed")
        gate.release()
        #expect(await RunnerTabTests.until { chat.conversation.model.sending.isEmpty && posts(desk, ending: "/messages") == 1 })
        who.handle = "uday"
        bench.standingChanged()
        let back = try #require(bench.chats.values.first, "the chat did not come back")
        #expect(back.composer.text == "Fix the berths" && back.conversation.model.sending.isEmpty, "the chat came back holding \(back.composer.text), sending \(back.conversation.model.sending.map(\.text))")
    }

    /// A new chat's first message opening its chat as the sign-in ends: nothing is sent, the chat
    /// opened for the pane gone is ended, and the same person's sign-in brings the new chat back
    /// with the words in its field.
    @Test func aFirstMessageOpeningAsTheSignInEndsComesBackWithItsWords() async throws {
        let desk = try ChatDesk(), who = Who("uday"), gate = HoldingDesk(desk, holding: "/chats")
        let (bench, window, local, runner) = try await Self.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let calls = ChatPaneTests.client(gate)
        bench.chatClient = { who.handle == nil ? nil : calls }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        await gate.holding()
        who.handle = nil
        bench.standingChanged()
        gate.release()
        #expect(await RunnerTabTests.until { posts(desk, ending: ":end") == 1 && !chat.conversation.opening })
        who.handle = "uday"
        bench.standingChanged()
        let back = try #require(bench.chats.values.first, "the chat did not come back")
        #expect(back.composer.text == "Fix the berths" && posts(desk, ending: "/messages") == 0, "the chat came back holding \(back.composer.text)")
        #expect(back.conversation.notices == [.refused(ChatWords.signInEnded)], "the chat that came back says \(back.conversation.notices)")
    }

    /// Send pressed as the sign-in ends loses nothing: nothing is posted, and the same person's
    /// sign-in brings the chat back with the words in its field.
    @Test func aSendPressedAsTheSignInEndsLosesNothing() async throws {
        let desk = try ChatDesk(), who = Who("uday")
        let (bench, window, local, runner) = try await Self.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        chat.composer.text = "Which tests cover the berths?"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat && posts(desk, ending: "/messages") == 1 && chat.conversation.model.sending.isEmpty })
        #expect(await RunnerTabTests.until { chat.composer.sendAllowed }, "the composer, drawn at the next frame, offers no send for the open chat")
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        who.handle = nil
        bench.standingChanged()
        #expect(await RunnerTabTests.until { chat.conversation.model.unsent.map(\.text) == ["Fix the berths"] }, "the words pressed as the sign-in ended were not kept")
        who.handle = "uday"
        bench.standingChanged()
        let back = try #require(bench.chats.values.first, "the chat did not come back")
        #expect(back.composer.text == "Fix the berths" && posts(desk, ending: "/messages") == 1, "the chat came back holding \(back.composer.text)")
        #expect(back.conversation.notices == [.refused(ChatWords.signInEnded)])
    }

    /// The draft is the tab's: kept in the model as typed, and with the arrangement.
    @Test func theDraftIsTheTabs() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        chat.composer.field.insertText("Half a thought", replacementRange: NSRange(location: 0, length: 0))
        #expect(bench.model.focusedPane?.draft == "Half a thought")
        bench.newTab(nil)
        #expect(bench.model.panes[chat.id]?.draft == "Half a thought")
    }

    /// F2: a chat with its files open keeps its column centred in the room the panel leaves, the
    /// composer inside it.
    @Test func aChatWithItsFilesOpenStaysCentredBesideThem() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        window.setContentSize(NSSize(width: 1276, height: 760))
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        bench.pressFiles()
        bench.layoutSubtreeIfNeeded()
        let room = 1276 - FilesPanel.width.standard, pane = chat.convert(chat.bounds, to: bench), composer = chat.convert(chat.composer.frame, to: bench)
        #expect(bench.filesPanelShown && FilesPanelTests.panel(bench)?.floating == false, "the files are not beside the chat")
        #expect(abs(Double(pane.minX)) < 0.5 && abs(Double(pane.width) - room) < 0.5, "the chat has \(pane), not the \(room) pt the panel leaves")
        #expect(abs(Double(composer.midX) - room / 2) < 0.5 && composer.minX >= 0 && Double(composer.maxX) <= room, "the composer \(composer) is not centred in the \(room) pt room")
        #expect(chat.holdsKeys, "Files took the keys from the composer")
    }

    /// A name half typed in the files beside a chat, the look changed from the user menu, and the
    /// workbench drawn again meanwhile, as any news of a session draws it: that gives the chat the
    /// keys, so the menu hands none back to the box as it closes. A click in the box puts the caret
    /// there and typing goes on.
    @Test func aNameBeingTypedBesideAChatSurvivesAChangeOfLook() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        bench.toggleFiles(NSMenuItem())
        let panel = try #require(FilesPanelTests.panel(bench))
        panel.newFolder(nil)
        try FilesChangeTests.keys("pi", in: panel)
        let menu = try FilesChangeTests.menu(from: bench, look: bench.look)
        bench.look = .dark
        menu.look = .dark
        bench.apply()
        bench.layoutSubtreeIfNeeded()
        menu.close()
        #expect(panel.naming != nil && panel.nameRow?.text == "pi" && panel.nameRow?.holdsKeys == false, "the look took the name being typed, or the box kept the keys: \(panel.nameRow?.text ?? "no box")")
        try FilesChangeTests.click(try #require(panel.nameRow).field.field)
        try FilesChangeTests.keys("er", in: panel)
        #expect(panel.nameRow?.text == "pier" && panel.nameRow?.holdsKeys == true, "the box holds \(panel.nameRow?.text ?? "nothing") after a click and two keys")
    }

    /// At the least window the files float over the chat, its Send under them; Files, View ▸ Hide
    /// Files and Escape in the tree each put them away, the composer holding the keys again.
    @Test func filesOverAChatAtTheLeastWindowGoAwayEveryWay() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        window.setContentSize(ShellApp.leastFrame)
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        let panel = { FilesPanelTests.panel(bench) }
        bench.pressFiles()
        #expect(panel()?.floating == true && panel()?.isHidden == false, "the files do not float over the chat at the least window")
        bench.pressFiles()
        #expect(panel()?.isHidden == true && chat.holdsKeys, "Files did not put the floating files away")
        bench.toggleFiles(NSMenuItem())
        #expect(panel()?.isHidden == false && (window.firstResponder as? NSView).map { view in panel().map { view.isDescendant(of: $0) } ?? false } == true, "View ▸ Show Files did not give the tree the keys")
        bench.toggleFiles(NSMenuItem())
        #expect(panel()?.isHidden == true && chat.holdsKeys, "View ▸ Hide Files did not put them away, the keys back in the composer")
        bench.toggleFiles(NSMenuItem())
        window.sendEvent(try NewSessionPanelTests.escape())
        #expect(panel()?.isHidden == true && !bench.filesPanelShown && chat.holdsKeys, "Escape in the tree did not put the floating files away")
    }
}

/// How many times `desk` was posted to at a path ending in `suffix`.
private func posts(_ desk: ChatDesk, ending suffix: String) -> Int {
    desk.requests.filter { $0.method == .post && $0.path.hasSuffix(suffix) }.count
}
