import AppKit
import Foundation
import SailAPI
import SailControls
import SailChat
import SailFiles
import SailKitTestSupport
import SailLook
import SailTerminalWire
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

    /// A new chat lists the models the person's starts remember for its harness and opens on
    /// their choice; the models its own chat then lists are kept among those starts.
    @Test func aNewChatOpensOnTheModelThePersonsStartsRemember() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        var starts = ModeMemory(), models = ModelMemory(listed: [ChatItem.Model(name: "deep", label: "deep")])
        models.choose("deep")
        starts.remember(models, of: ChatPaneTests.claude.harness)
        bench.memory = { starts }
        bench.keepModels = { starts.remember($0, of: $1) }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        chat.layoutSubtreeIfNeeded()
        #expect(chat.composer.model.button.title == "deep" && !chat.composer.model.button.isHidden, "a new chat does not say the model remembered: \(chat.composer.model.button.title)")
        chat.composer.text = "Which tests cover the berths?"
        chat.composer.sendPressed()
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        let opened = try #require(desk.requests.first { $0.method == .post && $0.path.hasSuffix("/chats") }?.body)
        #expect((try JSONSerialization.jsonObject(with: opened) as? [String: Any])?["model"] as? String == "deep")
        let session = try #require(bench.model.focusedPane?.session)
        try desk.append("models", to: session)
        #expect(await RunnerTabTests.until { starts.models(of: ChatPaneTests.claude.harness).listed.map(\.name) == ["swift", "deep"] }, "the models the chat listed were not kept: \(starts.models(of: ChatPaneTests.claude.harness))")
        #expect(starts.models(of: ChatPaneTests.claude.harness).choice == "deep")
    }

    /// Invariant 7: the tab shows its chat's state at its trailing end and its form by its icon in
    /// the close button's place; the menus list the same; an unseen turn and needs-you set the
    /// title semibold.
    /// Over a chat the strip stands above the chat's box, over the conversation's foot, so the
    /// box, Send and the mode menu are whole and take their clicks; the chat keeps its frame and
    /// is not laid out as the strip comes and goes; the strip follows the box as it grows. Beside
    /// a terminal the strip stands above the chat's box across the tab; over a terminal alone at
    /// the tab's foot, with the chat over it or put away by a zoom, it stands at the foot.
    @Test func overAChatTheStripStandsAboveItsBoxAndMovesNothing() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench)), tab = try #require(bench.model.selectedTab), view = try #require(bench.tabViews[tab.id])
        bench.layoutSubtreeIfNeeded()
        let whole = chat.frame, rows = chat.rows.frame, passes = LayoutPasses.ran
        let (strip, foot) = try await FilesDropTests.failedDrop(in: bench)
        #expect(chat.frame == whole && chat.rows.frame == rows && chat.boxHeld > 0, "the strip moved the chat: \(chat.frame) of \(whole)")
        #expect(foot + StatusStrip.height == Double(whole.maxY) - chat.boxHeld && strip.width == bench.bounds.width, "the strip at \(foot) does not end where the box's \(chat.boxHeld) begin under \(whole)")
        #expect(FilesDropTests.laidOut(since: passes).isDisjoint(with: ["ChatPane", "ComposerView"]), "the strip coming laid the chat out: \(FilesDropTests.laidOut(since: passes))")
        let controls = ([chat.composer.send, chat.composer.mode.button, chat.composer.box] as [NSView]).filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(controls.contains(chat.composer.send))
        for control in controls {
            let box = bench.convert(control.bounds, from: control)
            #expect(box.minY >= strip.maxY && box.height > 0, "\(type(of: control)) at \(box) is under the strip at \(strip)")
            #expect(view.hitTest(NSPoint(x: box.midX, y: box.midY))?.isDescendant(of: control) == true, "a click on \(type(of: control)) reaches \(String(describing: view.hitTest(NSPoint(x: box.midX, y: box.midY))))")
        }
        chat.composer.text = "one\ntwo\nthree\nfour"
        bench.layoutSubtreeIfNeeded()
        let grown = Double(view.convert(bench.status.frame, from: bench).maxY)
        #expect(grown == Double(whole.maxY) - chat.boxHeld && grown < foot + StatusStrip.height && chat.frame == whole, "the strip at \(grown) did not follow the box's \(chat.boxHeld)")
        func stripFoot() -> Double {
            bench.layoutSubtreeIfNeeded()
            return Double(view.convert(bench.status.frame, from: bench).maxY)
        }
        bench.splitRight(nil)
        let terminal = try #require(bench.focused)
        #expect(!chat.isHidden && terminal.frame.maxY == chat.frame.maxY && stripFoot() == Double(view.bounds.maxY) - chat.boxHeld, "beside a terminal the strip stands at \(stripFoot())")
        bench.zoomSplit(nil)
        #expect(chat.isHidden && stripFoot() == Double(view.bounds.maxY), "over a zoomed terminal the strip stands at \(stripFoot())")
        bench.zoomSplit(nil)
        bench.model.close(terminal.id)
        bench.apply()
        bench.splitDown(nil)
        #expect(!chat.isHidden && chat.frame.maxY < view.bounds.maxY && stripFoot() == Double(view.bounds.maxY), "with a terminal under the chat the strip stands at \(stripFoot())")
        bench.dropClosed()
        bench.status.settle()
        bench.layoutSubtreeIfNeeded()
        #expect(bench.status.line == nil && bench.status.isHidden)
    }

    /// The owner, 4 December: "They never should redraw other panels that create this jerky
    /// movement." As a failed drop's line and a download's line come and go beside the files'
    /// tree, the chat, its conversation and its box stand where they stood and none of them is
    /// laid out, which is the one place the chat and its box ask to be drawn again; the line
    /// closed, the chat drew nothing of its conversation.
    @Test func aLineComingAndGoingNeitherMovesNorDrawsAChat() async throws {
        let desk = try ChatDesk(), waits = HeldWaits()
        let (bench, window, local, runner) = try await Self.bench(desk)
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-down-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { window.orderOut(nil); local.stop(); runner.stop(); try? FileManager.default.removeItem(at: folder) }
        let said = FilesDropTests.said
        bench.dropWait = { length in
            if length == said { await waits.sleep(length) } else { try await Task.sleep(for: length) }
        }
        bench.downloadsFolder = folder.path
        bench.showInFinder = { _ in }
        let notes = FilesPanelTests.root + "/notes.md"
        runner.setFolder(FilesPanelTests.root, [FileEntry(name: "notes.md", kind: .known(.file), target: .known(.none), size: 5, mtimeNanos: 0, mode: 0o100644)])
        runner.setFile(notes, Array("notes".utf8))
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench)), tab = try #require(bench.model.selectedTab)
        bench.pressFiles()
        let parts: [NSView] = [chat, chat.rows, chat.composer], kinds = Set(parts.map { "\(type(of: $0))" })
        func stands() -> [NSRect] {
            bench.layoutSubtreeIfNeeded()
            return parts.map(\.frame) + [chat.composer.box.frame]
        }
        let before = stands(), passes = LayoutPasses.ran
        func still(_ when: String) {
            #expect(stands() == before, "\(when), the chat stands at \(stands()), not \(before)")
            #expect(FilesDropTests.laidOut(since: passes).isDisjoint(with: kinds), "\(when), laid out: \(FilesDropTests.laidOut(since: passes).intersection(kinds))")
        }
        _ = try await FilesDropTests.failedDrop(in: bench)
        still("a failed drop's line come")
        let draws = chat.draws
        bench.dropClosed()
        bench.status.settle()
        #expect(bench.status.isHidden && chat.draws == draws, "the line closed, the chat drew \(chat.draws - draws) times")
        still("a failed drop's line gone")
        bench.drops(of: tab.id).download(DownloadRequest(project: "harbor", workspace: "dock", paths: [FileName(notes)], folder: folder.path))
        try #require(await RunnerTabTests.until(10) { bench.status.line?.action == FilesPanel.showInFinder }, "said: \(bench.status.line?.words ?? "nothing")")
        still("a download's line come")
        await waits.end(said)
        try #require(await RunnerTabTests.until(10) { bench.status.line == nil }, "the line stayed: \(bench.status.line?.words ?? "")")
        bench.status.settle()
        #expect(bench.status.isHidden)
        still("a download's line gone")
    }

    /// An open file that covers a chat has the strip at the tab's foot, lifted by no box behind
    /// the file; the chat shown again in the file's place, the strip stands above its box.
    @Test func overAFileThatCoversAChatTheStripStandsAtTheFoot() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let file = FilesPanelTests.root + "/tide.ts"
        runner.setFolder(FilesPanelTests.root, [FileEntry(name: "tide.ts", kind: .known(.file), target: .known(.none), size: 4, mtimeNanos: 0, mode: 0o100644)])
        runner.setFile(file, Array("one\n".utf8))
        window.setContentSize(NSSize(width: 700, height: 760))
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench)), view = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id] })
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        try #require(await RunnerTabTests.until(10) { panel.list.numberOfRows == 1 }, "the tree never listed its root")
        #expect(panel.openFile(FileName(file)))
        let pane = try #require(view.filePane)
        view.fileSlide?.finish()
        bench.layoutSubtreeIfNeeded()
        try #require(!pane.isHidden && pane.covering, "the file at \(pane.frame) does not cover the chat at \(chat.frame)")
        _ = try await FilesDropTests.failedDrop(in: bench)
        func stripFoot() -> Double {
            bench.layoutSubtreeIfNeeded()
            return Double(view.convert(bench.status.frame, from: bench).maxY)
        }
        #expect(chat.boxHeld > 0 && stripFoot() == Double(view.bounds.maxY), "over a file that covers the chat the strip stands at \(stripFoot())")
        pane.onShowTerminal()
        #expect(pane.isHidden && stripFoot() == Double(view.bounds.maxY) - chat.boxHeld, "over the chat shown again the strip stands at \(stripFoot()), the file hidden \(pane.isHidden)")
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

    /// The files' tree holding the keys beside a chat, as after a row chosen there or a file
    /// downloaded, dropped or deleted from it: a press where a person aims at the chat's empty box
    /// lands on the words that say what to ask, a label over the field that takes no keys, and
    /// the chat is the focused pane already. The press reaches the chat, whose field takes the
    /// keys all the same, and what is typed next is in the box. The drive's `chatBoxTakes` makes
    /// the click for real.
    @Test func aPressOnTheChatsBoxTakesTheKeysFromTheTree() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await Self.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(Self.chat(bench))
        bench.toggleFiles(NSMenuItem())
        bench.layoutSubtreeIfNeeded()
        try #require(bench.filesHoldTheKeys && !chat.holdsKeys, "the tree does not hold the keys before the press")
        let words = chat.composer.placeholder, point = words.convert(NSPoint(x: words.bounds.midX, y: words.bounds.midY), to: nil)
        let hit = try #require(window.contentView?.superview?.hitTest(point), "the press lands on nothing")
        #expect(hit === words && bench.model.focusedPane?.id == chat.id, "the press lands on \(type(of: hit))")
        chat.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: chat.convert(point, from: nil), in: chat))
        #expect(chat.holdsKeys, "a press on the chat left the keys with \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing")")
        try ChatCardsTests.typed("hi", in: window)
        #expect(chat.composer.text == "hi", "typed after the press, the box holds “\(chat.composer.text)”")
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
