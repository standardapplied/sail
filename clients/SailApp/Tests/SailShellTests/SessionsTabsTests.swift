import AppKit
import Foundation
import SailAPI
import SailChat
import SailControls
import SailKitTestSupport
import SailLook
import SailRenderer
@testable import SailShell
import SailTerminal
import SailTerminalWire
import SailVT
import SailWorkbench
import Synchronization
import Testing

/// Every live session of the person's as a tab: ⌘T like the tab in front, the strip's + New
/// session, a listing's sessions adopted (the newest sweep's alone), and where a person with
/// nothing open lands.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SessionsTabsTests {
    static let dock = Place.workspace(project: "harbor", name: "dock")
    static let pier = Place.workspace(project: "harbor", name: "pier")
    static let start = Date(timeIntervalSince1970: 1_794_960_000)

    init() {
        ExitWatch.install()
    }

    static func listing(_ chat: String, opener: String = "uday") -> RunnerSessions {
        let agent = RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "default", login: "inside")
        return RunnerSessions(sessions: [], chats: [ChatRow(name: chat, live: true, state: .known(.idle), opener: opener, agent: agent, createdAt: start)])
    }

    /// Scenario 1: ⌘T on a chat in dock opens a new chat in dock, its field holding the keys.
    @Test func commandTOnAChatOpensANewChatInItsWorkspace() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let first = try #require(bench.model.focusedPane?.id)
        let tabs = bench.model.tabs.count
        #expect(NSApp.sendAction(#selector(WorkbenchView.newTab(_:)), to: bench, from: nil))
        let front = try #require(bench.model.focusedPane)
        #expect(bench.model.tabs.count == tabs + 1 && front.id != first)
        #expect(front.form == .newChat && front.place == Self.dock && front.agent?.harness == "claude-code")
        #expect(bench.chats[front.id]?.holdsKeys == true, "the new chat's field does not hold the keys")
    }

    /// Scenario 3: + with a chat in front asks New session for that chat's workspace, from the +.
    @Test func plusWithAChatInFrontAsksNewSessionForItsWorkspace() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        var asked: [(Place, NSView)] = []
        bench.onNewSession = { asked.append(($0, $1)) }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let tabs = bench.model.tabs.count
        bench.strip.add.performClick(nil)
        #expect(asked.map(\.0) == [Self.dock] && asked.first?.1 === bench.strip.add)
        #expect(bench.model.tabs.count == tabs, "+ opened a tab of its own")
    }

    /// The strip's New session opens only while the page holding the + shows: hidden before the
    /// agents answer, nothing hangs from a + no one sees. The ask's preferences read, awaited beside
    /// its agents, is held: the answer lands in the turn that reads the preference it brings.
    @Test func thePlusOpensNewSessionOnlyWhileItsPageShows() async throws {
        let server = RecordedServer([try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("workspace-agents-dock")])
        let transport = Held(server, holding: "preferences", then: try NewSessionChatTests.preferring("terminal"))
        let (view, window) = try WorkspacesViewTests.view(transport)
        defer { window.orderOut(nil) }
        view.shown()
        try #require(await RunnerTabTests.until { view.text.contains("dock") })
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400)), plus = NSView(frame: NSRect(x: 560, y: 360, width: 24, height: 24))
        page.addSubview(plus)
        view.addSubview(page)
        var landed = 0
        view.onPreference = { _ in landed += 1 }
        view.newSession(in: Self.dock, from: plus, page: page)
        await transport.arrived(during: nil)
        page.isHidden = true
        transport.release()
        #expect(await RunnerTabTests.until { landed == 1 }, "the ask's answer never landed")
        #expect(!view.newSession.isOpen, "New session opened from a hidden +")
        page.isHidden = false
        view.newSession(in: Self.dock, from: plus, page: page)
        #expect(await RunnerTabTests.until { view.newSession.isOpen }, "New session never opened from the + in sight")
    }

    /// Invariant 2: signed out, + opens a shell of this Mac's for a Terminal person, Workspaces for
    /// a Chat person.
    @Test func plusSignedOutOpensAShellOrWorkspacesByHowThePersonWorks() async throws {
        let desk = try ChatDesk()
        let who = Who(nil)
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        var workspaces = 0
        bench.onWorkspaces = { workspaces += 1 }
        bench.onNewSession = { _, _ in Issue.record("New session asked with no one signed in") }
        let tabs = bench.model.tabs.count
        bench.sweep.answered(Self.dock)
        bench.preference = .chat
        bench.strip.add.performClick(nil)
        #expect(workspaces == 1 && bench.model.tabs.count == tabs)
        bench.preference = .terminal
        bench.strip.add.performClick(nil)
        #expect(bench.model.tabs.count == tabs + 1 && bench.model.focusedPane?.place.onRunner == false)
    }

    /// Scenarios 4 and 5: a chat opened elsewhere arrives as one last tab and reads its items; a
    /// listing naming it again adds nothing; an answer of a sweep that is no longer the newest is dropped.
    @Test func aListedChatIsAdoptedOnceAndOnlyFromTheNewestSweep() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let chat = try #require(desk.chats.first)
        let stale = bench.sweep.start(at: Self.start), newest = bench.sweep.start(at: Self.start)
        let tabs = bench.model.tabs.count
        bench.adopt(Self.listing(chat), in: Self.dock, sweep: stale, for: "uday")
        #expect(bench.model.tabs.count == tabs, "a stale sweep's answer was adopted")
        bench.adopt(Self.listing(chat, opener: "mara"), in: Self.dock, sweep: newest, for: "uday")
        #expect(bench.model.tabs.count == tabs, "another person's chat was adopted")
        bench.adopt(Self.listing(chat), in: Self.dock, sweep: newest, for: "uday")
        let last = try #require(bench.model.tabs.last).focused
        #expect(bench.model.tabs.count == tabs + 1 && bench.model.panes[last]?.session == chat && bench.model.panes[last]?.form == .chat)
        let pane = try #require(bench.chats[last])
        #expect(await RunnerTabTests.until { !pane.conversation.model.rows.isEmpty }, "the adopted chat read nothing")
        bench.adopt(Self.listing(chat), in: Self.dock, sweep: newest, for: "uday")
        #expect(bench.model.tabs.count == tabs + 1, "a chat a tab holds was adopted again")
    }

    /// A bench never shown, signed in as uday (or no one) working by `preference`, `desk` listing
    /// `workspaces` (nothing where nil): its showing is a launch's first Sessions, with no tab but
    /// what `kept` keeps.
    static func unshown(
        _ desk: ChatDesk, _ preference: FormPreference?, listing workspaces: [String]?, host: LocalHost? = nil, kept: Arrangement? = nil, signedIn: Bool = true
    ) throws -> (WorkbenchView, KeyWindow, FakeRunnerDoor, FakeRunnerDoor) {
        let (local, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        let defaults = ReattachTests.defaults()
        if let kept { defaults.set(try JSONEncoder().encode(kept), forKey: WorkbenchView.arrangementKey) }
        let bench = try WorkbenchView(fonts: LookTests.fonts, host: host ?? ThisMacEndingTests.host(at: local), look: .light, defaults: defaults)
        let tickets = DoorTickets(runner), who = Who(signedIn ? "uday" : nil), calls = ChatPaneTests.client(desk)
        bench.signedIn = { who.handle.map { ($0, tickets) } }
        bench.chatClient = { calls }
        bench.chatReader = { calls }
        bench.preference = preference
        bench.standingChanged()
        if let workspaces { desk.lists(workspaces) }
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = bench
        window.orderFront(nil)
        return (bench, window, local, runner)
    }

    /// What answers at this Mac's socket in the owner's state (1 Dec) and its kin: a host of another
    /// version, greeting with its own magic, or one that takes each connection and says nothing.
    enum UnusableHost: CaseIterable {
        case anotherVersion, silent

        var said: String {
            switch self {
            case .anotherVersion: LocalHost.otherVersion(pid: getpid())
            case .silent: LocalHost.notAnswering(pid: getpid())
            }
        }

        /// It serving at a socket of its own, played by this test, and this Mac's host there.
        func serving() throws -> (host: LocalHost, stop: () -> Void) {
            let socket = FileManager.default.temporaryDirectory.appending(path: "sail-old-\(UUID().uuidString.prefix(8)).sock").path
            let listener = try HeldListener.unix(socket)
            let held = Mutex<[Int32]>([])
            let kind = self
            Thread {
                while true {
                    switch listener.next() {
                    case let .connection(client):
                        var one: Int32 = 1
                        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                        guard kind == .anotherVersion else {
                            held.withLock { $0.append(client) }
                            continue
                        }
                        var theirs = [UInt8](repeating: 0, count: 8)
                        if theirs.withUnsafeMutableBytes({ recv(client, $0.baseAddress, $0.count, MSG_WAITALL) }) == 8 {
                            _ = Array("SAILPTY3".utf8).withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
                        }
                        close(client)
                    case .nothing: continue
                    case .failed, .closed: return
                    }
                }
            }.start()
            let host = LocalHost(binary: nil, address: .unix(path: socket), log: socket + ".log", copies: URL(filePath: socket + ".copies"))
            return (host, {
                listener.close()
                held.withLock { $0.forEach { close($0) } }
                unlink(socket)
            })
        }
    }

    /// The owner's state (1 Dec), and a host that never answers: only this Mac's shells are
    /// unlisted. A Chat person's Sessions shows their chat as a tab, or lands in a new chat with
    /// none, and says nothing of the host; Home's page says why, with the command that ends it.
    @Test(arguments: UnusableHost.allCases, [true, false])
    func aHostThisAppCannotUseHidesNoOtherTab(_ unusable: UnusableHost, chatting: Bool) async throws {
        let (host, stop) = try unusable.serving()
        defer { stop() }
        let desk = try chatting ? ChatDesk("chat-items") : ChatDesk()
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"], host: host)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.shown()
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: bench.locals.home).why != nil }, "\(bench.terminals(in: bench.locals.home))")
        #expect(bench.terminals(in: bench.locals.home) == .unlisted(.init(words: unusable.said, command: LocalHost.ending(getpid()))))
        #expect(await RunnerTabTests.until(10) { bench.model.focusedPane != nil }, "no tab: the empty card says \(bench.emptySaid)")
        let front = try #require(bench.model.focusedPane)
        if chatting {
            #expect(front.form == .chat && front.session == desk.chats.first && bench.chats[front.id] != nil, "\(front)")
        } else {
            #expect(front.form == .newChat && front.place == Self.dock && bench.chats[front.id]?.holdsKeys == true, "\(front)")
        }
        #expect(bench.model.tabs.count == 1 && bench.panes.isEmpty && bench.emptyCard == nil && bench.bannerSays == nil, "Sessions said \(bench.bannerSays ?? "nothing") over \(bench.model.tabs.count) tabs, \(bench.panes.count) of them shells")
    }

    /// A Terminal person's landing, this Mac's shells unlisted, opens no shell by itself: Sessions
    /// is the empty card, nothing attached to the host; New Terminal asked for opens one once the
    /// host is asked again, which says why with Try Again when the host is another version's (one
    /// that never answers is said when the session's own wait ends).
    @Test(arguments: UnusableHost.allCases)
    func aHostThisAppCannotUseGetsNoShellUnasked(_ unusable: UnusableHost) async throws {
        let (host, stop) = try unusable.serving()
        defer { stop() }
        let (bench, window, local, runner) = try Self.unshown(try ChatDesk(), .terminal, listing: ["dock"], host: host)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.shown()
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: bench.locals.home).why != nil }, "\(bench.terminals(in: bench.locals.home))")
        let card = try #require(bench.emptyCard, "no empty card over \(bench.model.tabs.count) tabs")
        #expect(bench.model.tabs.isEmpty && bench.panes.isEmpty && card.words == WorkbenchView.EmptyCard.noTerminal.words, "the landing opened \(bench.panes.count) shells; the card says \(card.words)")
        try NewSessionPanelTests.press(card.button)
        try #require(await RunnerTabTests.until(10) { bench.model.focusedPane.flatMap { bench.panes[$0.id] } != nil }, "New Terminal opened no shell")
        let shell = try #require(bench.model.focusedPane.flatMap { bench.panes[$0.id] })
        guard unusable == .anotherVersion else { return }
        #expect(await RunnerTabTests.until(10) { shell.status.says == unusable.said && shell.status.offers == ["Try Again"] }, "the shell says \(shell.status)")
    }

    /// What uday quit with: shells of this Mac's either side of a chat in dock, `front` in front.
    static func quit(chat: String, front: String) -> Arrangement {
        var quit = Workbench()
        var tabs: [String: TabID] = [:]
        _ = quit.newTab(session: "mac-a", place: .thisMac(folder: "/"))
        tabs["mac-a"] = quit.selected
        _ = quit.bind(quit.newChat(in: Self.dock, agent: ChatPaneTests.claude), to: chat)
        tabs[chat] = quit.selected
        _ = quit.newTab(session: "mac-b", place: .thisMac(folder: "/"))
        if let tab = tabs[front] { quit.select(tab) }
        return quit.arrangement(runner: "uday", holding: [])
    }

    static func sessions(_ bench: WorkbenchView) -> [String] {
        bench.model.tabs.compactMap { bench.model.panes[$0.focused]?.session }
    }

    /// This Mac's host slow to list never holds up another tab: its listing held, the kept chat is in
    /// its tab before the host answers, Sessions saying nothing of the host and Home's page listing;
    /// answered, this Mac's kept shells arrive at their kept places, the kept front shell coming to
    /// the front only when the person chose no other tab meanwhile.
    @Test(arguments: [false, true])
    func aSlowHostHoldsUpNoOtherTab(choosing: Bool) async throws {
        let desk = try ChatDesk("chat-items"), chat = try #require(desk.chats.first)
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"], kept: Self.quit(chat: chat, front: "mac-b"))
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        local.hold("mac-a")
        local.hold("mac-b")
        local.holdSessionListings()
        bench.shown()
        try #require(await RunnerTabTests.until(10) { Self.sessions(bench) == [chat] && bench.chats.count == 1 }, "the tabs are \(Self.sessions(bench))")
        #expect(!bench.restored && bench.terminals(in: bench.locals.home) == .listing && bench.bannerSays == nil, "Sessions said \(bench.bannerSays ?? "nothing")")
        if choosing { bench.openTab(in: Self.dock) }
        let chosen = try #require(bench.model.focusedPane)
        local.releaseSessionListings()
        try #require(await RunnerTabTests.until(10) { bench.restored && Self.sessions(bench).count == (choosing ? 4 : 3) }, "the tabs are \(Self.sessions(bench))")
        #expect(Array(Self.sessions(bench).prefix(3)) == ["mac-a", chat, "mac-b"], "the tabs are \(Self.sessions(bench))")
        #expect(bench.model.focusedPane?.session == (choosing ? chosen.session : "mac-b"), "in front: \(String(describing: bench.model.focusedPane))")
    }

    /// A Chat person with nothing kept lands in a new chat while this Mac's host is still listing.
    @Test func aChatPersonLandsWhileThisMacsHostIsListing() async throws {
        let (bench, window, local, runner) = try Self.unshown(try ChatDesk(), .chat, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        local.holdSessionListings()
        bench.shown()
        #expect(await RunnerTabTests.until(10) { bench.model.focusedPane?.form == .newChat }, "no landing: the empty card says \(bench.emptySaid)")
        #expect(!bench.restored && bench.bannerSays == nil)
        local.releaseSessionListings()
        #expect(await RunnerTabTests.until(10) { bench.thisMacListed })
    }

    /// Home's Try Again with a chat open: this Mac's kept shell comes back at its kept place behind
    /// the chat, which stays in front, held once and kept once.
    @Test func tryAgainBringsThisMacsKeptShellBackBehindTheChat() async throws {
        let desk = try ChatDesk("chat-items"), chat = try #require(desk.chats.first)
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"], kept: Self.quit(chat: chat, front: chat))
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        local.hold("mac-a")
        local.refuseListing(with: HostRefusal(message: "The host is restarting.", remedy: []))
        bench.shown()
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: bench.locals.home).why != nil && Self.sessions(bench) == [chat] }, "the tabs are \(Self.sessions(bench))")
        local.refuseListing(with: nil)
        bench.listAgain()
        try #require(await RunnerTabTests.until(10) { bench.thisMacListed && Self.sessions(bench).count == 2 }, "the tabs are \(Self.sessions(bench))")
        #expect(Self.sessions(bench) == ["mac-a", chat] && bench.model.focusedPane?.session == chat, "the tabs are \(Self.sessions(bench)), in front \(String(describing: bench.model.focusedPane))")
        bench.detachAll()
        let written = try JSONDecoder().decode(Arrangement.self, from: try #require(bench.defaults.data(forKey: WorkbenchView.arrangementKey)))
        #expect(written.tabs.flatMap(\.layout.sessions) == ["mac-a", chat], "kept \(written.tabs.flatMap(\.layout.sessions))")
    }

    /// Signed out there is no Home page: a shell asked for with ⌘T, this Mac's host another
    /// version's, says why in its own tab with Try Again, and Sessions says nothing of the host.
    @Test func aSignedOutPersonIsToldWhyInTheShellTheyAskFor() async throws {
        let (host, stop) = try UnusableHost.anotherVersion.serving()
        defer { stop() }
        let (bench, window, local, runner) = try Self.unshown(try ChatDesk(), .terminal, listing: nil, host: host, signedIn: false)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.shown()
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: bench.locals.home).why != nil }, "\(bench.terminals(in: bench.locals.home))")
        bench.newTab(nil)
        try #require(await RunnerTabTests.until(10) { bench.model.focusedPane.flatMap { bench.panes[$0.id] } != nil }, "⌘T opened no shell")
        let shell = try #require(bench.model.focusedPane.flatMap { bench.panes[$0.id] })
        #expect(await RunnerTabTests.until(10) { shell.status.says == UnusableHost.anotherVersion.said && shell.status.offers == ["Try Again"] }, "the shell says \(shell.status)")
        #expect(bench.bannerSays == nil, "Sessions said \(bench.bannerSays ?? "nothing")")
    }

    /// A shell of this Mac asked for while its shells are unlisted lists them again first, as
    /// Try Again does: the host answering, they are listed and the shell opens, attached.
    @Test func aShellAskedForWhileUnlistedListsThisMacAgainFirst() async throws {
        let (bench, window, local, runner) = try Self.unshown(try ChatDesk(), .terminal, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        local.refuseListing(with: HostRefusal(message: "The host is restarting.", remedy: []))
        bench.shown()
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: bench.locals.home).why != nil }, "\(bench.terminals(in: bench.locals.home))")
        #expect(bench.panes.isEmpty, "the landing opened a shell")
        local.refuseListing(with: nil)
        bench.newTab(nil)
        #expect(bench.panes.isEmpty, "a shell opened before this Mac's shells were listed again")
        try #require(await RunnerTabTests.until(10) { bench.thisMacListed && !bench.panes.isEmpty }, "listed \(bench.thisMacListed), \(bench.panes.count) shells")
        let shell = try #require(bench.panes.values.first)
        #expect(await RunnerTabTests.until(10) { shell.attachedOnce }, "the shell never attached: \(shell.status)")
    }

    /// A shell of this Mac asked for while its host is another version's says why in its own tab,
    /// in the words this Mac's pages use, with Try Again; never the session's bare end.
    @Test func aShellAskedForWhileTheHostIsAnotherVersionsSaysWhyWithTryAgain() async throws {
        let (host, stop) = try UnusableHost.anotherVersion.serving()
        defer { stop() }
        var model = Workbench()
        let place = Place.thisMac(folder: "/")
        let id = model.newTab(session: place.newSessionName, place: place)
        let pane = try TerminalPane(
            try #require(model.panes[id]), start: .open, host: host, runner: nil, person: "",
            fonts: TerminalFonts(directory: LookTests.fonts), points: 15, look: .light
        )
        pane.begin()
        let said = UnusableHost.anotherVersion.said
        #expect(await RunnerTabTests.until(10) { pane.status.says == said }, "the tab says \(pane.status.says ?? "nothing")")
        #expect(pane.status.offers == ["Try Again"])
        #expect(pane.press("Try Again"))
        #expect(await RunnerTabTests.until(10) { pane.status.says == said && pane.status.offers == ["Try Again"] }, "after Try Again: \(pane.status)")
    }

    /// This Mac's host gone while the app runs touches only this Mac's shells: a shell asked for then
    /// says so in its own tab, the chat stays in its tab, and Sessions says nothing of the host.
    @Test func aHostGoneMidRunHidesNoOtherTab() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.shown()
        try #require(await RunnerTabTests.until(10) { bench.thisMacListed && bench.model.focusedPane?.form == .chat }, "\(String(describing: bench.model.focusedPane))")
        let chat = try #require(bench.model.focusedPane)
        local.stop()
        bench.openTab(in: .thisMac(folder: bench.locals.home))
        let shell = try #require(bench.model.focusedPane.flatMap { bench.panes[$0.id] })
        #expect(await RunnerTabTests.until(10) { shell.status.says?.contains("this Mac's terminal host") == true }, "the shell says \(shell.status)")
        #expect(bench.model.tabs.count == 2 && bench.chats[chat.id] != nil && bench.bannerSays == nil, "Sessions said \(bench.bannerSays ?? "nothing") over \(bench.model.tabs.count) tabs")
    }

    /// Scenario 7 at launch: a Chat person's first Sessions, its sessions still being listed, says
    /// so and never "You have no workspace yet"; ⌘T meanwhile joins the landing; once dock answers,
    /// one new chat opens there holding the keys.
    @Test func aChatPersonsFirstSessionsSaysItIsListingThenLandsInOneNewChat() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        desk.holdListings()
        bench.shown()
        #expect(await RunnerTabTests.until { bench.restored && desk.listingsInFlight.now == 1 })
        #expect(bench.model.tabs.isEmpty && bench.emptySaid == .listing, "said \(bench.emptySaid) while dock was listed")
        #expect(NSApp.sendAction(#selector(WorkbenchView.newTab(_:)), to: bench, from: nil))
        desk.answerListings()
        #expect(await RunnerTabTests.until { bench.model.focusedPane != nil }, "no chat opened")
        let front = try #require(bench.model.focusedPane)
        #expect(front.form == .newChat && front.place == Self.dock && bench.chats[front.id]?.holdsKeys == true)
        await bench.sweeping?.value
        #expect(bench.model.tabs.count == 1, "the landing and ⌘T opened \(bench.model.tabs.count) tabs")
    }

    /// The owner's ruling (1 Dec): with no last workspace, a Chat person lands in the first running
    /// workspace by name once every project's workspaces are listed and its sessions are, without
    /// waiting for the others': dock while pier's listing is still out.
    @Test func aLandingWaitsForTheFirstWorkspaceNotEveryOne() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["pier", "dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        desk.holdListings(of: ["pier"])
        bench.shown()
        #expect(await RunnerTabTests.until { bench.model.focusedPane != nil }, "the landing waited for pier: \(bench.emptySaid)")
        #expect(bench.model.focusedPane?.place == Self.dock && desk.listingsInFlight.now == 1)
        desk.answerListings()
    }

    /// A project whose workspaces listing never answers holds a Chat person's landing no longer
    /// than ``SessionsSweep/landingWait``: then, no workspace known, the card still says it is
    /// listing and offers New Chat, which joins the landing as ⌘T does; the sweep goes on, and once
    /// harbor answers, one new chat opens in dock.
    @Test func aListingThatNeverAnswersHoldsTheLandingNoLongerThanItsWait() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        var clock = Self.start
        bench.now = { clock }
        desk.holdListings(of: ["harbor"])
        bench.shown()
        #expect(await RunnerTabTests.until { bench.restored && desk.heldListings == 1 })
        #expect(bench.emptySaid == .listing && bench.emptyCard?.button == nil && bench.landingWake?.isValid == true, "said \(bench.emptySaid) before the wait was out")
        clock = Self.start.addingTimeInterval(SessionsSweep.landingWait)
        bench.landingWake?.fire()
        #expect(bench.emptySaid == .stillListing && bench.emptyCard?.button?.title == "New Chat", "said \(bench.emptySaid) once the wait was out")
        bench.emptyPressed()
        #expect(bench.model.tabs.isEmpty && bench.landing?.asked == true, "New Chat did not join the landing")
        desk.answerListings()
        #expect(await RunnerTabTests.until { bench.model.focusedPane != nil }, "no chat opened once harbor answered: \(bench.emptySaid)")
        #expect(bench.model.focusedPane?.form == .newChat && bench.model.focusedPane?.place == Self.dock)
        await bench.sweeping?.value
        #expect(bench.model.tabs.count == 1, "the landing and New Chat opened \(bench.model.tabs.count) tabs")
    }

    /// Invariant 4: a chat the sweep adopts while a Chat person's landing waits is what they see;
    /// no new chat opens beside it.
    @Test func aLandingOpensNoChatOnceTheSweepAdoptedOne() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.shown()
        #expect(await RunnerTabTests.until { bench.model.focusedPane != nil })
        await bench.sweeping?.value
        #expect(bench.model.tabs.count == 1 && bench.model.focusedPane?.session == desk.chats.first, "the landing opened a chat beside the adopted one")
        let adopted = try #require(bench.model.focusedPane.flatMap { bench.chats[$0.id] })
        #expect(await RunnerTabTests.until { !adopted.conversation.modes.isEmpty })
        #expect(desk.requests.filter { $0.path.hasSuffix("/agents") }.count == 1, "the landing read the agents with a tab open, beside the adopted chat's own read of its modes")
    }

    /// Scenario 8: a Chat person with no workspace sees the line and Workspaces; a projects listing
    /// that fails is never said as none: it says so with Try Again.
    @Test func aChatPersonWithNoWorkspaceIsToldSoButAFailedListingIsNotNone() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: nil)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        var workspaces = 0
        bench.onWorkspaces = { workspaces += 1 }
        bench.shown()
        #expect(await RunnerTabTests.until { bench.emptySaid == .unlisted }, "a failed listing said \(bench.emptySaid)")
        #expect(bench.emptySaid.button == "Try Again" && bench.model.tabs.isEmpty)
        desk.lists([])
        bench.emptyPressed()
        #expect(await RunnerTabTests.until { bench.emptySaid == .noWorkspace }, "said \(bench.emptySaid)")
        #expect(bench.model.tabs.isEmpty, "a Chat person with no workspace got a tab")
        bench.emptyPressed()
        #expect(workspaces == 1)
    }

    /// Invariant 3: a workspace's agents that cannot be read are said so, in the landing and in a
    /// move, never as "Nothing chats". Said, it stays until Try Again is pressed, whether this Mac's
    /// shells were listed before it or are listed after: neither a later sweep nor that listing
    /// reads the agents again. Listed after is the order that took the refusal away; listed before
    /// never did, and is held here so the test's order is never the machine's.
    @Test(arguments: [false, true])
    func agentsThatCannotBeReadAreNeverSaidAsNothingChats(thisMacListedLast: Bool) async throws {
        let desk = try ChatDesk()
        desk.agents(as: "refusal-not-found-workspace")
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        if thisMacListedLast { local.holdSessionListings() } else { desk.holdListings() }
        bench.shown()
        if !thisMacListedLast {
            try #require(await RunnerTabTests.until { bench.thisMacListed }, "this Mac's shells were not listed")
            desk.answerListings()
        }
        #expect(await RunnerTabTests.until { if case .unread = bench.emptySaid { true } else { false } }, "said \(bench.emptySaid)")
        await bench.sweeping?.value
        desk.agents(as: "workspace-agents-dock-signed-in")
        bench.sweepSessions()
        await bench.sweeping?.value
        if thisMacListedLast {
            local.releaseSessionListings()
            try #require(await RunnerTabTests.until { bench.thisMacListed }, "this Mac's shells were not listed")
        }
        #expect(bench.emptySaid.button == "Try Again" && bench.landing == nil, "the refusal went before Try Again was pressed: \(bench.emptySaid)")
        bench.emptyPressed()
        #expect(await RunnerTabTests.until { bench.model.focusedPane != nil })
        let id = try #require(bench.model.focusedPane?.id), chat = try #require(bench.chats[id])
        desk.agents(as: "refusal-not-found-workspace")
        bench.move(id, to: Self.pier)
        #expect(await RunnerTabTests.until { !chat.conversation.notices.isEmpty })
        #expect(!chat.conversation.notices.contains(.refused("Nothing chats in harbor · pier")) && bench.model.panes[id]?.place == Self.dock, "\(chat.conversation.notices)")
    }

    /// A refusal said while this Mac's kept shell was awaited shows once this Mac is listed and the
    /// shell did not live: the listing lands no one again, and Sessions is never left blank.
    @Test func aRefusalSaidWhileThisMacsKeptShellWasAwaitedShowsOnceItIsListed() async throws {
        let desk = try ChatDesk()
        desk.agents(as: "refusal-not-found-workspace")
        var quit = Workbench()
        _ = quit.newTab(session: "mac-a", place: .thisMac(folder: "/"))
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"], kept: quit.arrangement(runner: "uday", holding: []))
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        local.holdSessionListings()
        bench.shown()
        try #require(await RunnerTabTests.until { bench.sweeping != nil }, "nothing was restored")
        bench.newTab(nil)
        try #require(await RunnerTabTests.until { if case .unread = bench.emptySaid { true } else { false } }, "said \(bench.emptySaid)")
        #expect(bench.emptyCard == nil, "the card showed while this Mac's kept shell was awaited")
        local.releaseSessionListings()
        try #require(await RunnerTabTests.until { bench.thisMacListed }, "this Mac's shells were not listed")
        #expect(bench.model.tabs.isEmpty && bench.landing == nil && bench.emptyCard?.button?.title == "Try Again", "Sessions shows \(bench.emptyCard?.words ?? "nothing") over \(bench.model.tabs.count) tabs")
    }

    /// A landing that ends with no answer, its person no longer a Chat person while their sessions
    /// were being listed, leaves no "Listing your sessions": the card says what it says with
    /// nothing open, with its button.
    @Test func aLandingThatEndsUnansweredLeavesNoListingCard() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        desk.holdListings()
        bench.shown()
        try #require(await RunnerTabTests.until { bench.restored && desk.listingsInFlight.now == 1 })
        #expect(bench.emptySaid == .listing && bench.emptyCard?.button == nil, "said \(bench.emptySaid) while dock was listed")
        bench.preference = .terminal
        desk.answerListings()
        await bench.sweeping?.value
        #expect(bench.landing == nil && bench.emptySaid == .noTerminal && bench.emptyCard?.button != nil, "the card says \(bench.emptyCard?.words ?? "nothing")")
    }

    /// Scenario 10 and ruling 4: a Terminal person's first Sessions, or a person's whose way of
    /// working was never known, opens a shell of this Mac's.
    @Test func aPersonNotKnownToChatLandsInAShell() async throws {
        for preference in [FormPreference.terminal, nil] {
            let desk = try ChatDesk()
            let (bench, window, local, runner) = try Self.unshown(desk, preference, listing: ["dock"])
            defer { window.orderOut(nil); local.stop(); runner.stop() }
            bench.shown()
            #expect(await RunnerTabTests.until { bench.model.tabs.count == 1 }, "\(String(describing: preference)): no shell")
            #expect(bench.model.focusedPane?.place.onRunner == false)
        }
    }

    /// A Terminal person's Sessions, this Mac's listing held: with nothing opened, the listing's end lands
    /// them in a shell of this Mac's.
    @Test func aListingThatEndsOverNothingOpenedLandsInAShell() async throws {
        let (bench, window, local, runner) = try Self.unshown(try ChatDesk(), .terminal, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        local.holdSessionListings()
        bench.shown()
        try #require(await RunnerTabTests.until { bench.arranged }, "nothing was restored")
        #expect(bench.model.tabs.isEmpty && !bench.thisMacListed)
        local.releaseSessionListings()
        #expect(await RunnerTabTests.until { bench.model.tabs.count == 1 }, "no shell: the card says \(bench.emptyCard?.words ?? "nothing")")
        #expect(bench.thisMacListed && bench.model.focusedPane?.place.onRunner == false)
    }

    /// A tab open when the listing ends: closing it afterwards leaves the empty card, no shell.
    @Test func aTabClosedAfterTheListingEndedLeavesNoTab() async throws {
        let (bench, window, local, runner) = try Self.unshown(try ChatDesk(), .terminal, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        local.holdSessionListings()
        bench.shown()
        try #require(await RunnerTabTests.until { bench.arranged }, "nothing was restored")
        bench.openTab(in: Self.dock)
        try #require(bench.model.tabs.count == 1)
        local.releaseSessionListings()
        try #require(await RunnerTabTests.until { bench.thisMacListed }, "this Mac's shells were not listed")
        try await Self.closeFront(bench)
        #expect(bench.model.tabs.isEmpty && bench.emptyCard != nil, "\(bench.model.tabs.count) tabs, the card says \(bench.emptyCard?.words ?? "nothing")")
    }

    /// The only tab opened and closed before the listing ends: its end lands no one in a shell by
    /// itself, whether or not the listing had finished.
    @Test func aTabClosedBeforeTheListingEndedIsNotFollowedByAShell() async throws {
        let (bench, window, local, runner) = try Self.unshown(try ChatDesk(), .terminal, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        local.holdSessionListings()
        bench.shown()
        try #require(await RunnerTabTests.until { bench.arranged }, "nothing was restored")
        bench.openTab(in: Self.dock)
        try #require(bench.model.tabs.count == 1)
        try await Self.closeFront(bench)
        local.releaseSessionListings()
        try #require(await RunnerTabTests.until { bench.thisMacListed }, "this Mac's shells were not listed")
        #expect(bench.model.tabs.isEmpty && bench.emptyCard != nil, "\(bench.model.tabs.count) tabs, the card says \(bench.emptyCard?.words ?? "nothing")")
    }

    /// The same, and ⌘T after it still opens a tab: only an unasked landing is held back.
    @Test func commandTAfterAClosedTabStillLands() async throws {
        let (bench, window, local, runner) = try Self.unshown(try ChatDesk(), .terminal, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        local.holdSessionListings()
        bench.shown()
        try #require(await RunnerTabTests.until { bench.arranged }, "nothing was restored")
        bench.openTab(in: Self.dock)
        try await Self.closeFront(bench)
        local.releaseSessionListings()
        try #require(await RunnerTabTests.until { bench.thisMacListed }, "this Mac's shells were not listed")
        bench.newTab(nil)
        #expect(await RunnerTabTests.until { bench.model.tabs.count == 1 }, "⌘T opened no tab")
    }

    /// This Mac's kept shell the listing does not find live, with nothing else opened: the person lands
    /// in a shell, as a first showing does.
    @Test func aKeptShellTheListingDoesNotFindLandsInAShell() async throws {
        var quit = Workbench()
        _ = quit.newTab(session: "mac-a", place: .thisMac(folder: "/"))
        let (bench, window, local, runner) = try Self.unshown(try ChatDesk(), .terminal, listing: ["dock"], kept: quit.arrangement(runner: "uday", holding: []))
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.shown()
        #expect(await RunnerTabTests.until { bench.thisMacListed && bench.model.tabs.count == 1 }, "\(bench.model.tabs.count) tabs, the card says \(bench.emptyCard?.words ?? "nothing")")
        #expect(bench.model.focusedPane?.session != "mac-a")
    }

    /// Closes the tab in front once its shell is attached, answering Close, and waits for the strip to be empty.
    static func closeFront(_ bench: WorkbenchView) async throws {
        try #require(await ReattachTests.attached(bench), "the shell never attached")
        bench.closeTab(nil)
        let window = try #require(bench.window)
        try #require(await RunnerTabTests.until { window.attachedSheet != nil }, "closing asked nothing")
        window.endSheet(try #require(window.attachedSheet), returnCode: .alertFirstButtonReturn)
        try #require(await RunnerTabTests.until { bench.model.tabs.isEmpty }, "the tab did not close: \(bench.model.tabs.count) tabs")
    }

    /// Ruling 2: a Chat person's ⌘T with a terminal in front opens a new chat in their workspace.
    @Test func aChatPersonsCommandTOnATerminalOpensAChat() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        desk.lists(["dock"])
        bench.sweepSessions()
        await bench.sweeping?.value
        #expect(bench.model.focusedPane?.place.onRunner == false, "no shell in front")
        bench.preference = .chat
        let tabs = bench.model.tabs.count
        #expect(NSApp.sendAction(#selector(WorkbenchView.newTab(_:)), to: bench, from: nil))
        #expect(await RunnerTabTests.until { bench.model.focusedPane?.form == .newChat }, "a Chat person's ⌘T on a terminal opened no chat")
        #expect(bench.model.tabs.count == tabs + 1 && bench.model.focusedPane?.place == Self.dock)
    }

    /// Invariant 3's bound: five Sessions showings a minute apart while the control plane answers no
    /// sessions listing: each sweep cancels the last, never more than four requests in flight.
    @Test func overlappingSweepsNeverHaveMoreThanFourRequestsInFlight() async throws {
        let desk = try ChatDesk(), who = Who("uday")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        await bench.sweeping?.value
        var clock = Self.start
        bench.now = { clock }
        desk.lists((1 ... 6).map { "w\($0)" })
        desk.holdListings()
        bench.sweepSessions()
        for showing in 1 ... 5 {
            #expect(await RunnerTabTests.until { desk.listingsInFlight.now == SessionsSweep.inFlight }, "showing \(showing): \(desk.listingsInFlight)")
            clock = Self.start.addingTimeInterval(Double(showing) * SessionsSweep.freshFor)
            bench.shown()
        }
        #expect(await RunnerTabTests.until { desk.listingsInFlight.now == SessionsSweep.inFlight })
        #expect(desk.listingsInFlight.most == SessionsSweep.inFlight, "at most \(desk.listingsInFlight.most) in flight")
    }

    /// Invariant 3: a sign-out cancels the sweep under way: none of its requests stays in flight.
    @Test func aSignOutCancelsTheSweepUnderWay() async throws {
        let desk = try ChatDesk(), who = Who("uday")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        await bench.sweeping?.value
        desk.lists((1 ... 6).map { "w\($0)" })
        desk.holdListings()
        bench.sweepSessions()
        #expect(await RunnerTabTests.until { desk.listingsInFlight.now == SessionsSweep.inFlight })
        who.handle = nil
        bench.standingChanged()
        #expect(await RunnerTabTests.until { desk.listingsInFlight.now == 0 }, "a sign-out left \(desk.listingsInFlight.now) in flight")
    }

    /// While a new sweep runs, the + goes by the last sweep's answers: New session for dock.
    @Test func thePlusKeepsTheLastSweepsWorkspaceWhileANewOneRuns() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        var asked: [Place] = []
        bench.onNewSession = { place, _ in asked.append(place) }
        desk.lists(["dock"])
        bench.sweepSessions()
        await bench.sweeping?.value
        desk.holdListings()
        bench.sweepSessions()
        #expect(await RunnerTabTests.until { desk.listingsInFlight.now == 1 })
        bench.strip.add.performClick(nil)
        #expect(asked == [Self.dock], "the + forgot dock while a sweep ran")
        desk.answerListings()
    }

    /// The owner's ruling (1 Dec): a chat whose tab was closed here while it ran on is not brought
    /// back by a sweep in this run of the app.
    @Test func aChatClosedHereIsNotBroughtBackByASweep() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        desk.lists(["dock"])
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(WorkbenchChatTests.chat(bench)), tab = try #require(bench.model.selectedTab).id
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        try #require(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        desk.refuse(.end, as: "refusal-workspace-stopped")
        bench.closePane(nil)
        #expect(await RunnerTabTests.until { !chat.banner.isHidden })
        #expect(chat.banner.press("Close Anyway"))
        #expect(!WorkbenchChatTests.holds(bench, tab))
        bench.sweepSessions()
        await bench.sweeping?.value
        let session = try #require(desk.chats.first)
        #expect(!bench.model.panes.values.contains { $0.session == session }, "a chat closed here came back")
        bench.open(Self.dock, attaching: Self.listing(session), for: "uday")
        #expect(bench.model.focusedPane?.session == session && bench.model.focusedPane?.form == .chat, "Open did not open a chat closed here")
        #expect(!bench.closedHere.contains(session), "a chat Open opened again is still remembered as closed here")
    }

    /// The owner's ruling (1 Dec) for a terminal: one whose keyboard is elsewhere, closed here, is
    /// only detached and goes on; no sweep of this run brings it back, and Open on its workspace
    /// still does.
    @Test func aTerminalDetachedHereIsNotBroughtBackByASweep() async throws {
        let (local, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        defer { local.stop(); runner.stop() }
        let bench = try await ReattachTests.workbench(local: local, runner: runner, who: Who("uday"))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = bench
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        bench.openWorkspace(project: "harbor", name: "dock")
        #expect(await RunnerTabTests.until(10) { ReattachTests.runnerSessions(bench).count == 1 })
        #expect(await ReattachTests.attached(bench))
        let pane = try #require(bench.panes.values.first { $0.place.onRunner }), name = pane.name
        runner.takeKeyboard(name, by: "uday")
        #expect(await RunnerTabTests.until(10) { pane.keyboardElsewhere })
        bench.model.focus(pane.id)
        bench.closePane(nil)
        #expect(ReattachTests.runnerSessions(bench).isEmpty, "the terminal stayed")
        let shell = RunnerSession(name: name, live: true, attached: 1, writer: "uday", opener: "uday", command: ["bash", "-l"], createdAt: Self.start, endedReason: nil)
        let listing = RunnerSessions(sessions: [shell], chats: [])
        bench.adopt(listing, in: Self.dock, sweep: bench.sweep.start(at: Self.start), for: "uday")
        #expect(ReattachTests.runnerSessions(bench).isEmpty, "a sweep brought back a terminal detached here")
        bench.open(Self.dock, attaching: listing, for: "uday")
        #expect(ReattachTests.runnerSessions(bench) == [name], "Open did not open the terminal detached here")
    }

    /// Every way from Workspaces to a session selects its tab before Sessions shows: from another
    /// tab in front, a workspace's Open (which waits on the runner's listing), New Session's Start,
    /// New Shell, a shell row's Open pressed and the Window menu's item each land on their own tab,
    /// and neither the showing of Sessions nor any frame drawn on the way has another selected.
    @Test func everyWayToASessionShowsItsOwnTabAndNoOther() async throws {
        let (door, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        defer { door.stop(); runner.stop() }
        let shell = try await LocalWorkspacesViewTests.shell(door)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, home = bench.locals.home, tickets = DoorTickets(runner)
        bench.signedIn = { ("uday", tickets) }
        bench.openShell(in: home)
        try #require(await RunnerTabTests.until(10) { door.sessions.count == 1 && shell.rail.selected == .sessions }, "the first shell never showed")
        let first = try #require(bench.model.selected)
        var seen: [TabID?] = []
        bench.showing = { seen.append($0) }
        func lands(_ way: String, on asked: () -> TabID?, _ act: () throws -> Void) async throws {
            shell.select(.workspaces)
            bench.change { $0.select(first) }
            seen = []
            try act()
            let landed = await RunnerTabTests.until(10) {
                shell.window.displayIfNeeded()
                return shell.rail.selected == .sessions && asked().map { $0 != first && $0 == bench.model.selected } == true
            }
            #expect(landed, "\(way) never landed: \(String(describing: bench.model.selected)) selected")
            #expect(!seen.isEmpty && seen.allSatisfy { $0 == bench.model.selected }, "\(way) showed \(seen), not only \(String(describing: bench.model.selected))")
        }
        let count = { bench.model.tabs.count }
        var before = count()
        let newest = { count() > before ? bench.model.tabs.last?.id : nil }
        try await lands("Open", on: newest) { view.onOpen("harbor", "dock") }
        let opened = try #require(bench.model.selected)
        before = count()
        try await lands("Start", on: newest) { view.onStart(nil, "harbor", "dock") }
        before = count()
        try await lands("New Shell", on: newest) { view.onLocal(.newShell(home)) }
        let shellTab = try #require(bench.model.selected), pane = try #require(bench.model.selectedTab?.focused)
        try await lands("a row's Open", on: { shellTab }) {
            view.panel.onChoose(home)
            view.local.layoutSubtreeIfNeeded()
            view.local.list.point(at: LocalWorkspaceView.rowID(pane))
            view.local.layoutSubtreeIfNeeded()
            let row = try #require(view.local.list.row(LocalWorkspaceView.rowID(pane))?.view, "Home lists no row for the second shell")
            row.layoutSubtreeIfNeeded()
            try NewSessionPanelTests.press(WorkspacesViewTests.found(SailButton.self, in: row).first { $0.title == "Open" && !$0.isHiddenOrHasHiddenAncestor })
        }
        try await lands("the Window menu", on: { opened }) {
            let item = NSMenuItem()
            item.representedObject = opened
            bench.selectTab(item)
        }
    }

    /// One ask at a time: Workspaces keeps the keys while Open waits on the runner's listing, so a
    /// second Open pressed meanwhile opens no second tab; once the first landed the next is taken,
    /// and finds the session in its tab.
    @Test func aSecondOpenWhileTheFirstWaitsOpensNoSecondTab() async throws {
        let (door, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        defer { door.stop(); runner.stop() }
        let shell = try await LocalWorkspacesViewTests.shell(door)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, tickets = DoorTickets(runner)
        bench.signedIn = { ("uday", tickets) }
        bench.openShell(in: bench.locals.home)
        try #require(await RunnerTabTests.until(10) { door.sessions.count == 1 && shell.rail.selected == .sessions }, "the first shell never showed")
        let before = bench.model.tabs.count
        for presses in [2, 1] {
            shell.select(.workspaces)
            for _ in 0 ..< presses { view.onOpen("harbor", "dock") }
            #expect(shell.rail.selected == .workspaces, "Sessions showed before the listing said which tab")
            #expect(await RunnerTabTests.until(10) { shell.rail.selected == .sessions }, "Open pressed \(presses) times never landed")
            #expect(await RunnerTabTests.until(10) { runner.sessions.count == 1 }, "the runner holds \(runner.sessions.count) sessions")
            #expect(bench.model.tabs.count == before + 1 && bench.model.focusedPane?.place == Self.dock, "Open pressed \(presses) times left \(bench.model.tabs.count - before) new tabs")
        }
        #expect(runner.sessions.count == 1, "the runner holds \(runner.sessions.count) sessions")
    }

    /// A Chat person's ⌘T from another section with a terminal in front and no workspace listed
    /// opens nothing: Sessions is shown with the tabs there, and no ask is left waiting, so the
    /// next one is taken too.
    @Test func aChatPersonsNewTabThatOpensNothingShowsTheTabsAndLeavesNoAskWaiting() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(nil, project: "harbor", name: "dock")
        let open = bench.model.tabs.count
        try #require(bench.model.focusedPane?.converses == false)
        desk.lists([])
        bench.preference = .chat
        bench.sweepSessions()
        await bench.sweeping?.value
        var shows = 0
        bench.onShow = { shows += 1 }
        for asks in 1 ... 2 {
            bench.newTab(nil)
            #expect(await RunnerTabTests.until { shows == asks }, "⌘T number \(asks) showed Sessions \(shows) times")
        }
        #expect(bench.model.tabs.count == open, "a Chat person with no workspace got a tab")
    }

    /// A chat that ends on its own, its tab left open, has its workspace counted again.
    @Test func aChatEndingOnItsOwnIsCountedAgain() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let chat = try #require(WorkbenchChatTests.chat(bench))
        chat.composer.text = "Fix the berths"
        chat.composer.sendPressed()
        try #require(await RunnerTabTests.until { bench.model.focusedPane?.form == .chat })
        var counted: [String] = []
        bench.onRunnerTabs = { counted.append("\($0) · \($1)") }
        desk.end(try #require(desk.chats.first))
        #expect(await RunnerTabTests.until { counted == ["harbor · dock"] }, "counted \(counted)")
    }

    /// The bench with no tab, the person working in chats, `desk` listing `workspaces`, and its
    /// sweep of them done.
    static func emptied(_ desk: ChatDesk, listing workspaces: [String], _ bench: WorkbenchView) async {
        for tab in bench.model.tabs {
            bench.change { $0.closeTab(tab.id) }
        }
        desk.lists(workspaces)
        bench.preference = .chat
        bench.sweepSessions()
        await bench.sweeping?.value
    }

    /// Ruling 1: a Chat person's ⌘T with nothing open opens a new chat in their last workspace, its
    /// field holding the keys; when the newest sweep did not list it, in the first workspace it
    /// listed, never in the one remembered.
    @Test func aChatPersonLandsInTheirLastWorkspaceOnlyWhenTheSweepListedIt() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "pier")
        #expect(bench.model.lastWorkspace(for: "uday") == Self.pier)
        for listed in [["dock", "pier"], ["dock"]] {
            await Self.emptied(desk, listing: listed, bench)
            #expect(NSApp.sendAction(#selector(WorkbenchView.newTab(_:)), to: bench, from: nil))
            #expect(await RunnerTabTests.until { bench.model.focusedPane != nil }, "no chat opened listing \(listed)")
            let front = try #require(bench.model.focusedPane)
            #expect(front.form == .newChat && front.place == (listed.contains("pier") ? Self.pier : Self.dock), "listing \(listed) the chat opened in \(front.place)")
            #expect(bench.chats[front.id]?.holdsKeys == true, "the new chat's field does not hold the keys")
        }
    }

    /// Scenario 2: ⌘T on Claude Code's terminal in pier opens Claude Code in a terminal in pier, in
    /// the same mode.
    @Test func commandTOnAWorkspacesTerminalOpensItsAgentThereAgain() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let agent = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan")
        bench.startSession(agent, project: "harbor", name: "pier")
        let first = try #require(bench.model.focusedPane)
        #expect(first.place == Self.pier && !first.converses)
        #expect(NSApp.sendAction(#selector(WorkbenchView.newTab(_:)), to: bench, from: nil))
        let front = try #require(bench.model.focusedPane)
        #expect(front.id != first.id && front.place == Self.pier && !front.converses)
        #expect(front.agent?.harness == "claude-code" && front.agent?.mode == "plan")
    }

    /// Scenario 6: pier's sessions cannot be listed and dock's can: dock's chat is adopted as a last
    /// tab, and nothing is said of pier.
    @Test func aFailedListingKeepsTheOtherWorkspacesSessions() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let chat = try #require(desk.chats.first), tabs = bench.model.tabs.count
        desk.lists(["dock", "pier"], failing: ["pier"])
        bench.sweepSessions()
        await bench.sweeping?.value
        let last = try #require(bench.model.tabs.last?.focused)
        #expect(bench.model.tabs.count == tabs + 1 && bench.model.panes[last]?.session == chat && bench.model.panes[last]?.place == Self.dock)
        #expect(bench.sweep.finding.answered == [Self.dock], "dock's listing went")
    }

    /// Invariant 3: a sign-in sweeps that person's sessions; showing Sessions sweeps again once the
    /// last sweep is a minute old, and not before.
    @Test func aSignInAndAStaleShowingSweep() async throws {
        let desk = try ChatDesk("chat-items")
        let who = Who("uday")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk, who: who)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        await bench.sweeping?.value
        var clock = Self.start
        bench.now = { clock }
        who.handle = nil
        bench.standingChanged()
        desk.lists(["dock"])
        let before = bench.sweep.number
        who.handle = "uday"
        bench.standingChanged()
        #expect(bench.sweep.number == before + 1, "a sign-in did not sweep")
        bench.standingChanged()
        #expect(bench.sweep.number == before + 1, "the same person's standing swept again")
        await bench.sweeping?.value
        #expect(bench.model.panes.values.contains { $0.session == desk.chats.first }, "the sign-in's sweep adopted nothing")
        clock = Self.start.addingTimeInterval(SessionsSweep.freshFor - 1)
        bench.shown()
        #expect(bench.sweep.number == before + 1, "a showing swept again within the minute")
        clock = Self.start.addingTimeInterval(SessionsSweep.freshFor)
        bench.shown()
        #expect(bench.sweep.number == before + 2, "a showing a minute on did not sweep")
    }

    /// Invariant 3: a workspace's Open adopts its live chat as shipped for terminals, the newest
    /// chosen; its composer offers the modes a chat of that workspace opened here offers.
    @Test func openOnAWorkspaceAdoptsItsChat() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        let chat = try #require(desk.chats.first)
        bench.open(Self.dock, attaching: Self.listing(chat), for: "uday")
        let front = try #require(bench.model.focusedPane)
        #expect(front.session == chat && front.form == .chat && bench.chats[front.id] != nil)
        let mode = try #require(bench.chats[front.id]?.composer.mode)
        #expect(await RunnerTabTests.until { !mode.offers.isEmpty && mode.offers == ChatPaneTests.modes }, "the adopted chat offers no modes")
        let tabs = bench.model.tabs.count
        bench.open(Self.dock, attaching: Self.listing(chat), for: "uday")
        #expect(bench.model.tabs.count == tabs && bench.model.focusedPane?.session == chat, "Open again added a tab or chose another")
    }

    /// Scenario 9 and invariant 5: a new chat's workspace menu lists the person's own workspaces;
    /// choosing pier moves the draft there with its words and its harness, the bar then naming
    /// pier; the first message opens the chat in pier, the bar's menu goes, and pier is counted again.
    @Test func aNewChatMovesToAnotherWorkspaceUntilItsFirstMessage() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        var counted: [String] = []
        bench.onRunnerTabs = { counted.append("\($0) · \($1)") }
        desk.lists(["dock", "pier"])
        bench.sweepSessions()
        await bench.sweeping?.value
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let id = try #require(bench.model.focusedPane?.id)
        #expect(bench.setChatDraft("Count the moorings"))
        let keys = window.firstResponder, picker = bench.barPicker
        ChatCardsTests.press(bench.bar.workspace)
        try #require(picker.isOpen && picker.anchor === bench.bar.workspace, "the bar's workspace pop-up listed nothing")
        #expect(bench.bar.workspace.held && picker.popover.frame.maxY <= window.convertToScreen(bench.bar.workspace.convert(bench.bar.workspace.bounds, to: nil)).minY, "the workspaces do not hang under their pop-up, shown pressed")
        #expect(!bench.bar.workspace.isHidden && bench.bar.workspace.title == "dock" && !bench.bar.inWords.isHidden)
        #expect(picker.list.rows.map(\.content.title) == ["harbor · dock", "harbor · pier"] && picker.list.rows.map(\.content.current) == [true, false])
        picker.keys.keyDown(with: try NewSessionPanelTests.down())
        #expect(picker.list.highlighted == 0, "↓ highlighted \(String(describing: picker.list.highlighted))")
        picker.keys.cancelOperation(nil)
        #expect(!picker.isOpen && !bench.bar.workspace.held && window.firstResponder === keys, "Escape left the workspaces open, or the keys elsewhere")
        ChatCardsTests.press(bench.bar.workspace)
        try #require(picker.isOpen, "the workspaces did not open again")
        let choose = try #require(picker.list.rows.last?.onChoose)
        #expect(NSApp.sendAction(#selector(WorkbenchView.newTab(_:)), to: bench, from: nil))
        let second = try #require(bench.model.focusedPane?.id)
        try #require(second != id && bench.model.panes[second]?.form == .newChat && !bench.bar.workspace.isHidden, "⌘T did not put another new chat in front")
        #expect(!picker.isOpen && !bench.bar.workspace.held, "the first chat's workspaces stayed open over another tab")
        choose()
        #expect(bench.model.panes[second]?.place == bench.model.panes[id]?.place, "a choice let go after the tab changed moved a chat")
        bench.focus(id)
        ChatCardsTests.press(bench.bar.workspace)
        try #require(picker.isOpen && picker.list.rows.count == 2)
        bench.focus(second)
        #expect(!picker.isOpen, "the first chat's workspaces stayed open as another chat came in front")
        bench.choseWorkspace(Self.pier, for: id)
        #expect(await RunnerTabTests.until { bench.model.panes[id]?.place == Self.pier })
        let moved = try #require(bench.chats[id])
        #expect(moved.conversation.place == Self.pier && moved.composer.text == "Count the moorings" && bench.model.panes[id]?.agent?.harness == "claude-code")
        bench.focus(id)
        #expect(bench.bar.workspace.title == "pier" && moved.holdsKeys)
        _ = await moved.conversation.send("Count the moorings", following: bench.readers)
        #expect(await RunnerTabTests.until { bench.model.panes[id]?.form == .chat })
        #expect(await RunnerTabTests.until { bench.bar.workspace.isHidden }, "the menu stayed after the first message")
        #expect(bench.bar.place.stringValue.hasPrefix("Claude Code · pier · harbor"), "the bar says \(bench.bar.place.stringValue)")
        #expect(counted == ["harbor · pier"])
    }

    /// Invariant 5: where nothing chats, the move is refused in one line and the draft stays.
    @Test func aMoveWhereNothingChatsIsSaidAndTheDraftStays() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let id = try #require(bench.model.focusedPane?.id)
        desk.agents(as: "workspace-agents-quay")
        bench.move(id, to: Self.pier)
        let chat = try #require(bench.chats[id])
        #expect(await RunnerTabTests.until { !chat.conversation.notices.isEmpty })
        #expect(chat.conversation.notices == [.refused("Nothing chats in harbor · pier")] && bench.model.panes[id]?.place == Self.dock)
        let tab = try #require(bench.model.tab(holding: id)).id
        bench.change { $0.closeTab(tab) }
        bench.startSession(ChatPaneTests.claude, project: "harbor", name: "dock")
        let other = try #require(bench.model.focusedPane?.id)
        bench.move(other, to: Self.pier)
        #expect(Array(bench.moves.keys) == [other], "a closed chat's moves are kept: \(bench.moves)")
    }

    /// Ruling 4: how the person works is the server's last answer, kept on this Mac per person: a
    /// read that fails keeps the last known, used before the read answers; with none ever known,
    /// nothing is assumed.
    @Test func aFailedPreferenceReadKeepsTheLastKnownOne() async throws {
        let defaults = ReattachTests.defaults()
        defaults.set("http://127.0.0.1:7979", forKey: SignInMemory.addressKey)
        func shell(_ desk: Desk) throws -> ShellApp {
            let shell = try ShellApp(
                fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in Signs(sheet: nil) }, connect: { _ in desk },
                vault: OneSession(fde: "uday"), defaults: defaults
            )
            UserMenuTests.own(shell)
            shell.flow.show(AccountPaneTests.someone)
            return shell
        }
        let failing = try Desk([])
        let first = try shell(failing)
        await first.readingPreference?.value
        #expect(first.thisMac.preference == nil, "a failed read with none known was taken as an answer")
        let second = try shell(try Desk(["preferences"]))
        await second.readingPreference?.value
        #expect(second.thisMac.preference == .chat)
        let third = try shell(failing)
        #expect(third.thisMac.preference == .chat, "the last known was not used while the read was out")
        await third.readingPreference?.value
        #expect(third.thisMac.preference == .chat, "a failed read lost the last known")
        third.flow.show(nil)
        #expect(third.thisMac.preference == nil, "signed out, someone's preference stayed")
    }

    /// How you work chosen in Account is taken at once, by Sessions and by New session, and kept as
    /// the last known; Sign Out here forgets it on this Mac.
    @Test func howYouWorkChosenInAccountIsTakenAtOnce() async throws {
        let defaults = ReattachTests.defaults()
        defaults.set("http://127.0.0.1:7979", forKey: SignInMemory.addressKey)
        let desk = try Desk(AccountPaneTests.goldens)
        try await HowYouWorkTests.keep("terminal", on: desk)
        let shell = try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in Signs(sheet: nil) }, connect: { _ in desk },
            vault: OneSession(fde: "uday"), defaults: defaults
        )
        UserMenuTests.own(shell)
        shell.flow.show(AccountPaneTests.someone)
        await shell.readingPreference?.value
        #expect(shell.thisMac.preference == .terminal)
        shell.select(.account)
        #expect(await RunnerTabTests.until { shell.account.workChoice.chosen == .terminal && shell.account.workChoice.isEnabled })
        try await HowYouWorkTests.keep("chat", on: desk)
        try HowYouWorkTests.click(.chat, in: shell.account)
        await shell.account.acting?.value
        let key = ShellApp.chosenKey(WorkspacesModel.Person(AccountPaneTests.someone), ShellApp.preferenceKind)
        #expect(shell.thisMac.preference == .chat && shell.workspaces.preference == .chat, "a choice in Account was not taken")
        #expect(defaults.string(forKey: key) == "chat")
        shell.account.signOutHere(nil)
        #expect(defaults.string(forKey: key) == nil, "Sign Out kept the last known")
    }

    /// Ruling 4: How you work as Account's showing reads it (changed on another Mac since the
    /// sign-in's read) is how the app works at once, as a choice there is: the page and ⌘T never
    /// disagree, and choosing what the page shows already needs no save.
    @Test func howYouWorkReadInAccountIsTakenAtOnce() async throws {
        let defaults = ReattachTests.defaults()
        defaults.set("http://127.0.0.1:7979", forKey: SignInMemory.addressKey)
        let desk = try Desk(AccountPaneTests.goldens)
        try await HowYouWorkTests.keep("chat", on: desk)
        let shell = try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in Signs(sheet: nil) }, connect: { _ in desk },
            vault: OneSession(fde: "uday"), defaults: defaults
        )
        UserMenuTests.own(shell)
        shell.flow.show(AccountPaneTests.someone)
        await shell.readingPreference?.value
        #expect(shell.thisMac.preference == .chat)
        try await HowYouWorkTests.keep("terminal", on: desk)
        shell.select(.account)
        #expect(await RunnerTabTests.until { shell.account.workChoice.chosen == .terminal })
        #expect(await RunnerTabTests.until { shell.thisMac.preference == .terminal && shell.workspaces.preference == .terminal }, "Account read Terminal and the app still works in \(String(describing: shell.thisMac.preference))")
        let key = ShellApp.chosenKey(WorkspacesModel.Person(AccountPaneTests.someone), ShellApp.preferenceKind)
        #expect(defaults.string(forKey: key) == "terminal")
    }

    /// What stops a sweep a landing waits on, and what ends it: the app hidden and shown, the
    /// window put in the Dock and back, closed and opened from the Dock, the view out of its window
    /// and back in.
    enum Stop: String, CaseIterable, Sendable {
        case hidden, minimised, closed, outOfItsWindow

        /// Stops `shell`'s sweep; answers what ends the stop. The window's showing is said with each, so a notice of the real
        /// window's, told late, says what the stop made so.
        @MainActor func stop(_ shell: ShellApp) -> @MainActor () -> Void {
            func shows(_ shown: Bool) {
                shell.onScreen = { _ in shown }
                shell.shown = { _ in shown }
            }
            switch self {
            case .hidden:
                shows(false)
                shell.applicationDidHide(Notification(name: NSApplication.didHideNotification))
                return {
                    shows(true)
                    shell.applicationDidUnhide(Notification(name: NSApplication.didUnhideNotification))
                }
            case .minimised:
                shows(false)
                shell.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
                return {
                    shows(true)
                    shell.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification))
                }
            case .closed:
                shows(false)
                _ = shell.windowShouldClose(shell.window)
                return {
                    shows(true)
                    _ = shell.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
                }
            case .outOfItsWindow:
                let bench = shell.thisMac, parent = bench.superview
                bench.removeFromSuperview()
                return { parent?.addSubview(bench) }
            }
        }
    }

    /// The owner's rule (1 Dec): whatever stops the sweep a Chat person's landing waits on starts it
    /// again once its cause ends, and the landing goes on to one new chat; ⌘T meanwhile joins it.
    @Test(arguments: Stop.allCases)
    func aLandingWaitingOnAStoppedSweepGoesOnWhenItsCauseEnds(_ stop: Stop) async throws {
        let desk = try ChatDesk(), (local, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        defer { local.stop(); runner.stop() }
        let shell = try LocalWorkspacesViewTests.app(local, home: try LocalWorkspacesViewTests.folder())
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, tickets = DoorTickets(runner), calls = ChatPaneTests.client(desk)
        bench.signedIn = { ("uday", tickets) }
        bench.chatClient = { calls }
        bench.chatReader = { calls }
        bench.preference = .chat
        desk.lists(["dock"])
        desk.holdListings()
        shell.window.orderFront(nil)
        shell.select(.sessions)
        #expect(await RunnerTabTests.until { bench.restored && desk.heldListings == 1 })
        let end = stop.stop(shell)
        #expect(await RunnerTabTests.until { desk.listingsInFlight.now == 0 }, "\(stop.rawValue): the sweep went on")
        #expect(bench.emptySaid == .listing && bench.model.tabs.isEmpty && bench.sweep.startedAt == nil, "\(stop.rawValue): the sweep was not stopped")
        end()
        #expect(await RunnerTabTests.until { desk.heldListings == 1 }, "\(stop.rawValue): nothing swept once it ended")
        #expect(NSApp.sendAction(#selector(WorkbenchView.newTab(_:)), to: bench, from: nil))
        desk.answerListings()
        #expect(await RunnerTabTests.until { bench.model.focusedPane != nil }, "\(stop.rawValue): still \(bench.emptySaid)")
        #expect(bench.model.focusedPane?.form == .newChat && bench.model.focusedPane?.place == Self.dock)
        await bench.sweeping?.value
        #expect(bench.model.tabs.count == 1, "\(stop.rawValue): \(bench.model.tabs.count) tabs")
    }

    /// A sign-out while a Chat person's landing waits ends the wait: the sweep stops and the card
    /// says what it says with no one signed in, with its button, which opens a tab.
    @Test func aSignOutEndsTheWaitWithWhatThePersonCanDo() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try Self.unshown(desk, .chat, listing: ["dock"])
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        var who: String? = "uday"
        let tickets = DoorTickets(runner)
        bench.signedIn = { who.map { ($0, tickets) } }
        desk.holdListings()
        bench.shown()
        #expect(await RunnerTabTests.until { bench.restored && desk.heldListings == 1 })
        who = nil
        bench.standingChanged()
        #expect(await RunnerTabTests.until { desk.listingsInFlight.now == 0 }, "a sign-out left the sweep in flight")
        #expect(bench.emptySaid != .listing && bench.emptyCard?.button?.title == bench.emptySaid.button, "a sign-out left \(bench.emptySaid)")
        bench.emptyPressed()
        #expect(bench.model.tabs.count == 1, "the card's button opened nothing")
    }

    /// Invariant 3's bound when a request does not end at its cancel: a stale showing's sweep asks
    /// nothing until the one before it has ended, so never more than four of the sweeps' requests,
    /// the projects and workspaces listings counted, are in flight.
    @Test func aSweepAsksNothingUntilTheOneBeforeItHasEnded() async throws {
        let desk = try ChatDesk()
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        await bench.sweeping?.value
        var clock = Self.start
        bench.now = { clock }
        desk.lists((1 ... 6).map { "w\($0)" })
        desk.holdListings(heedsCancel: false)
        bench.sweepSessions()
        #expect(await RunnerTabTests.until { desk.listingsInFlight.now == SessionsSweep.inFlight })
        clock = Self.start.addingTimeInterval(SessionsSweep.freshFor)
        bench.shown()
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(desk.listingsInFlight.most == SessionsSweep.inFlight, "\(desk.listingsInFlight.most) in flight while the cancelled sweep's requests went on")
        desk.answerListings()
        await bench.sweeping?.value
        #expect(desk.listingsInFlight.most == SessionsSweep.inFlight, "at most \(desk.listingsInFlight.most) in flight")
    }

    /// The ground `panel` draws, read back as the window draws it, against `token`'s, a swatch of it
    /// filled the same way.
    static func ground(of panel: NewSessionPanel, is token: RGB) -> Bool {
        panel.popover.ground.fill == NSColor(Tint(token)).cgColor
    }

    /// The app's window at the top of the screen, its terminals at a door of the test's, Sessions
    /// shown with no tab (uday works in chats, so no shell opens there), signed in with dock swept,
    /// and New session's asks answered from the goldens.
    static func plusShell() throws -> (ShellApp, FakeRunnerDoor, FakeRunnerDoor) {
        let (local, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        let shell = try LocalWorkspacesViewTests.app(local, home: try LocalWorkspacesViewTests.folder())
        let tickets = DoorTickets(runner)
        shell.thisMac.signedIn = { ("uday", tickets) }
        shell.thisMac.preference = .chat
        shell.thisMac.sweep.answered(Self.dock)
        shell.workspaces.client = SailClient(transport: RecordedServer([try Exchange("workspace-agents-dock")]), token: "tok")
        let screen = try #require(shell.window.screen ?? NSScreen.main, "no screen to put the window on")
        shell.window.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX, y: screen.visibleFrame.maxY))
        shell.window.orderFront(nil)
        shell.select(.sessions)
        return (shell, local, runner)
    }

    /// The owner's rulings (1 Dec): from the strip's +, New session hangs 4 pt under the +, reaching
    /// its middle, inside the window, over the bar, the window at the top of the screen pushing it
    /// no lower; it takes the look in force as it opens, switched while Workspaces was hidden, and a
    /// look switched while it is open: its ground is that look's. The + sends its action as a click
    /// ends: `performClick` on a button in the app's title bar stops the main run loop, which ends a
    /// test process under Swift's asynchronous `main`; the app, under `NSApp.run`, goes on.
    @Test func newSessionFromTheStripHangsUnderThePlusInTheLookInForce() async throws {
        let (shell, local, runner) = try Self.plusShell()
        defer { shell.window.orderOut(nil); local.stop(); runner.stop() }
        let plus = shell.thisMac.strip.add, panel = shell.workspaces.newSession
        shell.apply(.dark)
        #expect(plus.sendAction(plus.action, to: plus.target), "the + sent no action")
        try #require(await RunnerTabTests.until { panel.isOpen }, "New session never opened from the strip")
        let anchor = shell.window.convertToScreen(plus.convert(plus.bounds, to: nil)), box = panel.popover.frame
        #expect(abs(Double(anchor.minY - box.maxY) - NewSessionPanel.gap) <= 0.5, "the box's top \(box.maxY) is \(anchor.minY - box.maxY) pt under the + at \(anchor)")
        #expect(box.minX - 0.5 <= anchor.midX && anchor.midX <= box.maxX + 0.5, "the box \(box) does not reach under the + at \(anchor)")
        #expect(shell.window.frame.contains(box), "the box \(box) leaves the window \(shell.window.frame)")
        #expect(panel.look == .dark && Self.ground(of: panel, is: Look.dark.surfacePop), "the strip's New session opened in the look before the switch")
        shell.apply(.light)
        #expect(panel.look == .light && Self.ground(of: panel, is: Look.light.surfacePop), "New session kept the dark look after a switch while open")
        panel.close()
    }

    /// An adopted chat whose workspace's agents cannot be read says so where its mode menu stands,
    /// with Try Again, which reads them and offers the modes.
    @Test func anAdoptedChatsUnreadModesAreSaidWithTryAgain() async throws {
        let desk = try ChatDesk("chat-items")
        let (bench, window, local, runner) = try await WorkbenchChatTests.bench(desk)
        defer { window.orderOut(nil); local.stop(); runner.stop() }
        desk.agents(as: "refusal-not-found-workspace")
        let chat = try #require(desk.chats.first)
        bench.open(Self.dock, attaching: Self.listing(chat), for: "uday")
        let pane = try #require(bench.model.focusedPane.flatMap { bench.chats[$0.id] }), mode = pane.composer.mode
        #expect(await RunnerTabTests.until { mode.button.title == ChatWords.modesUnread }, "a failed read of the modes went unsaid: \(mode.button.title)")
        pane.composer.layoutSubtreeIfNeeded()
        pane.picker.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        #expect(!mode.button.isHidden && mode.button.isEnabled && mode.button.menu == nil)
        desk.agents(as: "workspace-agents-dock-signed-in")
        ChatCardsTests.press(mode.button)
        #expect(pane.picker.list.rows.map(\.content) == [MenuRow.Content(ChatWords.tryAgain)], "the unread modes offer \(pane.picker.list.words)")
        let again = try #require(pane.picker.isOpen ? pane.picker.list.rows.first : nil, "the unread modes opened no picker")
        try ChatCardsTests.click(again, at: NSPoint(x: 5, y: 5))
        #expect(await RunnerTabTests.until { !mode.offers.isEmpty && mode.offers == ChatPaneTests.modes }, "Try Again did not read the modes")
    }
}
