import AppKit
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTestPasskey
import SailWorkbench
import Testing

/// A1: a person starts an agent from a workspace row of their own. The row's + and its menu's
/// items, and none of them on someone else's row; ⌥⌘T on the chosen row; the New Session panel
/// drawn from the recorded agents route of the drive's own workspaces: what it lists, in the
/// server's words, where it hangs at every width and right to left, what each key does, what Start
/// starts and what is remembered; every refusal said in place and never a command; every control in
/// reach in the turn it shows, in both looks, with one accent primary and no grey.
///
/// One test at a time: each waits on the one main actor every AppKit test shares for the route's
/// answer, within a bound of the clock, while the sweeps beside it (every scene at every width,
/// both directions) hold that actor in long stretches. Side by side on a loaded runner the bound
/// ran out on waits that take a fraction of it alone (CI; and the owner's Mac on its efficiency
/// cores, red in 6 of 6 runs in parallel and green in 3 of 3 one at a time).
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct NewSessionPanelTests {
    init() {
        ExitWatch.install()
    }

    static let claude = AgentStart(harness: "claude-code", display: "Claude Code", mode: "default")
    static let storedLine = "Stored “default”. Clipboard cleared."

    /// What the line under Sign in says once a key named each of `names` is stored, as `StoreLogin`
    /// says it: stored, the clipboard cleared and not, and not taken by Start.
    static func storedLines(_ names: [String] = ["default", "work-2"]) throws -> [String] {
        try names.flatMap { name in
            let answer = try stored(as: name)
            return try [true, false].flatMap { cleared in
                var sheet = try LoginSheetTests.model()
                sheet.typed(holdsSomething: true)
                _ = sheet.store(LoginSheetTests.pasted, clipboard: StoreLogin.Clipboard(count: 1, text: cleared ? LoginSheetTests.pasted : nil))
                sheet.answered(.success(answer), clipboard: 1)
                return [sheet.stored, cleared ? nil : sheet.notUsed].compactMap(\.self)
            }
        }
    }

    /// The store the golden `login-stored` answered, of a key named `name`.
    static func stored(as name: String) throws -> LoginStored {
        var body = try #require(try JSONSerialization.jsonObject(with: Exchange("login-stored").body) as? [String: Any])
        var login = try #require(body["login"] as? [String: Any])
        login["name"] = name
        body["login"] = login
        let response = HTTPResponse(status: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: body))
        return try Endpoint.storeLogin(LoginSheetTests.pasted, kind: "api-key", harness: "claude-code", name: name).decode(response)
    }

    /// harbor listed for uday (dock and pier his, quay ana's), what starts in each answered as
    /// `agents` recorded, `width` wide in `look`. The listing is awaited, not looked for until a
    /// time is up: in a session whose windows are not on screen the window server holds the main
    /// thread up to 10 s in a commit (`_CGSTransactionCommitSync`), the answers landed meanwhile.
    static func listed(
        _ agents: [String], rows: Exchange? = nil, also: [Exchange] = [], width: Double = 1000, look: Look = .light, person: WorkspacesModel.Person = WorkspacesViewTests.uday,
        saying words: String = "dock"
    ) async throws -> (WorkspacesView, KeyWindow, RecordedServer) {
        let listing = try rows.map { $0 } ?? Exchange("workspaces-three")
        let recorded = try agents.map { try Exchange($0) }
        let server = RecordedServer([try Exchange("projects"), listing] + recorded + also)
        let (view, window) = try WorkspacesViewTests.view(server, width: width)
        view.person = person
        view.look = look
        view.project.list.pointer = { nil }
        view.newSession.view.pointer = { nil }
        view.newSession.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        view.shown()
        await view.projectsAsked?.value
        try #require(!view.busy && view.text.contains(words), "nothing listed: \(view.text)")
        view.layoutSubtreeIfNeeded()
        return (view, window, server)
    }

    static func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    static func optionCommandT() throws -> NSEvent {
        try key(17, "t", [.command, .option])
    }

    /// The panel opened by ⌥⌘T on row `name`, chosen with the list's keys, once it shows.
    static func open(_ name: String, in view: WorkspacesView) async throws -> NewSessionPanel {
        view.project.list.choose(name)
        view.window?.makeFirstResponder(view.project.list)
        #expect(view.project.list.onKey?(try optionCommandT()) == true, "⌥⌘T was not the list's")
        try #require(await RunnerTabTests.until { view.newSession.isOpen }, "⌥⌘T on \(name) opened nothing: \(view.text)")
        return view.newSession
    }

    /// A key pressed while the panel holds the window's keys.
    static func press(_ event: NSEvent, in window: NSWindow) throws {
        let keys = try #require(window.firstResponder as? NewSessionKeys, "the panel does not hold the keys: \(String(describing: window.firstResponder))")
        if event.modifierFlags.contains(.command) { _ = keys.performKeyEquivalent(with: event) } else { keys.keyDown(with: event) }
    }

    /// A button pressed through its action, as its click ends: no AppKit click is run, which here,
    /// where the press draws the panel anew and takes the button out of its window, stopped the
    /// test process's main run loop.
    static func press(_ button: NSButton?) throws {
        let button = try #require(button)
        #expect(button.sendAction(button.action, to: button.target), "\(button.title) sent nothing")
    }

    /// Store a Key chosen in `panel`'s Sign in pop-up, as its menu chooses it.
    static func storeKey(_ panel: NewSessionPanel) throws {
        try choose(NewSessionWords.storeKey, from: panel.view.signIn, in: panel)
    }

    /// The rows the pop-up `button` of `panel` lists in the picker under it, opened as its press
    /// opens it where it is not open already.
    static func listed(_ button: SailButton?, in panel: NewSessionPanel) throws -> [MenuRow] {
        let button = try #require(button, "no pop-up: \(panel.view.words)"), picker = panel.view.picker
        if picker.anchor !== button { ChatCardsTests.press(button) }
        try #require(picker.isOpen && picker.anchor === button && picker.popover.panel.parent === panel.popover.panel, "the press listed nothing under its pop-up")
        return picker.list.rows
    }

    /// The row titled `title` of the pop-up `button` chosen, as a click on it chooses it.
    static func choose(_ title: String, from button: SailButton?, in panel: NewSessionPanel) throws {
        let rows = try listed(button, in: panel)
        let row = try #require(rows.first { $0.content.title == title }, "the pop-up offers no \(title): \(panel.view.listed)")
        #expect(row.accessibilityPerformPress() && !panel.view.picker.isOpen, "choosing \(title) left its list open")
    }

    static func down() throws -> NSEvent {
        try key(125, String(Character(try #require(UnicodeScalar(UInt16(NSDownArrowFunctionKey))))), [.function, .numericPad])
    }

    static func up() throws -> NSEvent {
        try key(126, String(Character(try #require(UnicodeScalar(UInt16(NSUpArrowFunctionKey))))), [.function, .numericPad])
    }

    static func home() throws -> NSEvent {
        try key(115, String(Character(try #require(UnicodeScalar(UInt16(NSHomeFunctionKey))))), [.function])
    }

    static func end() throws -> NSEvent {
        try key(119, String(Character(try #require(UnicodeScalar(UInt16(NSEndFunctionKey))))), [.function])
    }

    static func returnKey() throws -> NSEvent {
        try key(36, "\r")
    }

    static func escape() throws -> NSEvent {
        try key(53, "\u{1b}")
    }

    /// The ⋯ menu of row `name`, as drawn.
    static func menu(_ name: String, in view: WorkspacesView) throws -> NSMenu {
        let list = view.project.list
        list.choose(name)
        let index = try #require(list.entries.firstIndex { if case let .item(item) = $0 { item.id == name } else { false } })
        let row = try #require(list.rowView(atRow: index, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let more = try #require(WorkspacesViewTests.found(SailButton.self, in: row).first { $0.menu != nil })
        return try #require(more.menu)
    }

    /// The row's actions on it while it is chosen, by title, in order.
    static func onRow(_ name: String, in view: WorkspacesView) throws -> [String] {
        let list = view.project.list
        list.choose(name)
        let index = try #require(list.entries.firstIndex { if case let .item(item) = $0 { item.id == name } else { false } })
        let row = try #require(list.rowView(atRow: index, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        return WorkspacesViewTests.found(SailButton.self, in: row).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.title)
    }

    // MARK: The row

    /// The person's own row shows + beside ⋯, and its menu New Session ⌥⌘T after Open, then the
    /// harness last started once there is one; someone else's row, an admin's view of it included,
    /// shows neither; ⌘T is no row's.
    @Test func ownRowsOfferANewSessionAndOtherPeoplesNone() async throws {
        let (view, window, _) = try await Self.listed([])
        defer { window.orderOut(nil) }
        let dockActions = try Self.onRow("dock", in: view), quayActions = try Self.onRow("quay", in: view)
        #expect(dockActions == ["Open", NewSessionWords.newSession, "More"], "dock shows \(dockActions)")
        _ = try Self.onRow("dock", in: view)
        let plus = try #require(view.project.plus("dock") as? SailButton), size = plus.intrinsicContentSize
        #expect(near(size.width, size.height) && near(size.height, ButtonSize.small.height), "the + is not the small icon button ⋯ is: \(size)")
        #expect(quayActions == ["Open", "More"], "quay, ana's, shows \(quayActions)")
        let dock = try Self.menu("dock", in: view)
        #expect(dock.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Open", "New Session", "Copy Name", "Stop", "Delete"])
        let item = try #require(dock.items.first { $0.title == "New Session" })
        #expect(item.keyEquivalent == "t" && item.keyEquivalentModifierMask == [.command, .option], "New Session's key is not ⌥⌘T")
        #expect(!dock.items.contains { $0.keyEquivalent == "t" && $0.keyEquivalentModifierMask == .command }, "⌘T is taken from New Tab")
        view.memory = ModeMemory(modes: [:], last: Self.claude)
        let again = try Self.menu("dock", in: view)
        #expect(again.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Open", "New Claude Code Session", "New Session", "Copy Name", "Stop", "Delete"])
        let quay = try Self.menu("quay", in: view)
        #expect(!quay.items.contains { $0.title.hasPrefix("New ") }, "quay's menu offers \(quay.items.map(\.title))")
        #expect(!quay.items.contains { $0.title.contains("…") } && !again.items.contains { $0.title.contains("…") })
    }

    /// The row's quick item, "New Claude Code Session", asks what starts in the workspace first:
    /// the last start starts at once while it still can (a stored login; signing in there when
    /// that is how it last started), else the panel opens at that harness saying why, nothing started.
    static func quickItem(_ golden: String, last: AgentStart, shellLast: Bool = false, row: String = "dock") async throws -> (view: WorkspacesView, window: KeyWindow, started: [AgentStart?], asked: Int) {
        let (view, window, server) = try await Self.listed([golden])
        var memory = ModeMemory()
        memory.remember(last)
        if shellLast { memory.rememberShell() }
        view.memory = memory
        var started: [AgentStart?] = []
        view.onStart = { start, _, _ in started.append(start) }
        let menu = try Self.menu(row, in: view)
        let index = try #require(menu.items.firstIndex { $0.title == "New \(last.display) Session" })
        menu.performActionForItem(at: index)
        try #require(await RunnerTabTests.until { !view.busy }, "the quick item's ask never ended")
        let asked = await server.requests.filter { $0.route.hasSuffix("/agents") }.count
        return (view, window, started, asked)
    }

    /// The Shell opened since makes no difference: the quick item names the harness and starts it.
    @Test(arguments: [false, true])
    func theQuickItemStartsAStoredLoginsLastStartAtOnce(_ shellLast: Bool) async throws {
        let plan = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan")
        let quick = try await Self.quickItem("workspace-agents-dock", last: plan, shellLast: shellLast)
        defer { quick.window.orderOut(nil) }
        #expect(quick.started == [plan] && quick.asked == 1 && !quick.view.newSession.isOpen, "started \(quick.started), asked \(quick.asked)")
    }

    @Test func theQuickItemSignsInThereAgainWhenThatIsHowItLastStarted() async throws {
        let inside = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan", inside: true)
        let quick = try await Self.quickItem("workspace-agents-dock-no-login", last: inside)
        defer { quick.window.orderOut(nil) }
        #expect(quick.started == [inside] && !quick.view.newSession.isOpen, "started \(quick.started)")
    }

    /// The key it last started on gone, the quick item opens the panel at the harness on its own
    /// sign-in rather than start it another way unasked.
    @Test func theQuickItemOpensThePanelWhenItsKeyIsGone() async throws {
        let plan = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan")
        let quick = try await Self.quickItem("workspace-agents-dock-no-login", last: plan)
        defer { quick.window.orderOut(nil) }
        let panel = quick.view.newSession
        #expect(quick.started.isEmpty && panel.isOpen, "started \(quick.started), the panel \(panel.isOpen ? "open" : "closed")")
        #expect(panel.view.rows.first(where: \.chosen)?.content.title == "Claude Code" && panel.view.signIn?.title == "Your Claude account")
        #expect(panel.view.primary?.title == "Start Claude Code")
    }

    @Test(arguments: [false, true])
    func theQuickItemOpensThePanelAtAHarnessNoLongerInstalled(_ shellLast: Bool) async throws {
        let codex = AgentStart(harness: "codex", display: "Codex CLI", mode: "full-access")
        let quick = try await Self.quickItem("workspace-agents-dock-not-installed", last: codex, shellLast: shellLast)
        defer { quick.window.orderOut(nil) }
        let panel = quick.view.newSession
        #expect(quick.started.isEmpty && panel.isOpen && panel.view.rows.first(where: \.chosen)?.content.title == "Codex CLI")
        #expect(panel.view.words.contains("Codex CLI is not installed in harbor's workspaces; its agent installation lists Claude Code.") && panel.view.primary == nil)
    }

    @Test func theQuickItemOpensThePanelForAModeNoLongerOffered() async throws {
        let ghost = AgentStart(harness: "claude-code", display: "Claude Code", mode: "ghost")
        let quick = try await Self.quickItem("workspace-agents-dock", last: ghost)
        defer { quick.window.orderOut(nil) }
        #expect(quick.started.isEmpty && quick.view.newSession.isOpen && quick.view.newSession.view.modes?.title == "Claude Code's own", "a mode no longer offered started, or the panel did not fall back to the harness's own")
    }

    /// While what starts is asked, the row's + is in flight; a second ⌥⌘T takes the ask over (the
    /// newest press wins), and the panel opens once, for it.
    @Test func thePlusSaysItIsAskingAndTheNewestPressTakesTheAskOver() async throws {
        let transport = Held(RecordedServer([try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("workspace-agents-dock")]), holding: "agents")
        let (view, window) = try WorkspacesViewTests.view(transport)
        defer { window.orderOut(nil) }
        view.project.list.pointer = { nil }
        view.newSession.view.pointer = { nil }
        view.newSession.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("quay") })
        view.project.list.choose("dock")
        window.makeFirstResponder(view.project.list)
        #expect(view.project.list.onKey?(try Self.optionCommandT()) == true)
        #expect(await RunnerTabTests.until { (view.project.plus("dock") as? SailButton)?.busyWord == NewSessionWords.asking }, "the + never said it was asking")
        #expect(view.project.list.onKey?(try Self.optionCommandT()) == true)
        transport.release()
        #expect(await RunnerTabTests.until { view.newSession.isOpen })
        #expect(transport.routes.filter { $0.hasSuffix("/agents") }.count == 2, "the second press did not ask again: \(transport.routes)")
        #expect(window.childWindows?.filter { $0 === view.newSession.popover.panel }.count == 1, "the panel opened twice")
        #expect((view.project.plus("dock") as? SailButton)?.busyWord == nil, "the + stayed in flight")
    }

    /// The newest press wins: a quick item pressed on pier while dock's ask is out takes it over,
    /// pier then marked asking; dock's answer, landing after, starts nothing.
    @Test func aQuickItemOnAnotherRowTakesOverTheAsk() async throws {
        let pier = Exchange(method: "GET", path: "/v1/projects/harbor/workspaces/pier/agents", status: 200, body: try Exchange("workspace-agents-dock").body)
        let transport = Held(RecordedServer([try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("workspace-agents-dock"), pier]), holding: "agents")
        let (view, window) = try WorkspacesViewTests.view(transport)
        defer { window.orderOut(nil) }
        view.project.list.pointer = { nil }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("quay") })
        view.memory = ModeMemory(modes: ["claude-code": "plan"], last: AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan"))
        var started: [String] = []
        view.onStart = { _, _, name in started.append(name) }
        view.project.on(.startLast("dock"))
        view.project.on(.startLast("pier"))
        _ = try Self.onRow("pier", in: view)
        #expect((view.project.plus("pier") as? SailButton)?.busyWord == NewSessionWords.asking, "pier is not marked asking")
        transport.release()
        #expect(await RunnerTabTests.until { !view.busy }, "the asks never ended")
        #expect(started == ["pier"], "the earlier ask's answer acted: started \(started)")
    }

    /// The newest press wins on one row too: + pressed while dock's quick item is asking opens the
    /// panel, and the quick item's answer starts nothing.
    @Test func thePlusDuringAQuickItemsAskOpensThePanelAndStartsNothing() async throws {
        let transport = Held(RecordedServer([try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("workspace-agents-dock")]), holding: "agents")
        let (view, window) = try WorkspacesViewTests.view(transport)
        defer { window.orderOut(nil) }
        view.project.list.pointer = { nil }
        view.newSession.view.pointer = { nil }
        view.newSession.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("quay") })
        view.memory = ModeMemory(modes: ["claude-code": "plan"], last: AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan"))
        var started = 0
        view.onStart = { _, _, _ in started += 1 }
        view.project.on(.startLast("dock"))
        view.project.on(.newSession("dock"))
        transport.release()
        #expect(await RunnerTabTests.until { !view.busy && view.newSession.isOpen }, "the + did not open the panel")
        #expect(started == 0, "the quick item's answer started an agent the person did not last ask for")
    }

    /// An answer landing while the section is hidden takes its row's "Asking" away all the same.
    @Test func anAnswerWhileHiddenTakesTheAskingMarkAway() async throws {
        let transport = Held(RecordedServer([try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("workspace-agents-dock")]), holding: "agents")
        let (view, window) = try WorkspacesViewTests.view(transport)
        defer { window.orderOut(nil) }
        view.project.list.pointer = { nil }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("quay") })
        view.project.on(.newSession("dock"))
        view.isHidden = true
        transport.release()
        #expect(await RunnerTabTests.until { !view.busy })
        view.isHidden = false
        _ = try Self.onRow("dock", in: view)
        #expect((view.project.plus("dock") as? SailButton)?.busyWord == nil && !view.newSession.isOpen, "dock still says it is asking, or a panel opened over a hidden section")
    }

    /// The defaults key joins control plane and handle by a separator neither holds: two people can
    /// never share one.
    @Test func noTwoPeopleShareAKey() {
        let one = WorkspacesModel.Person(handle: "c", admin: false, confirmed: true, controlPlane: "a.b")
        let other = WorkspacesModel.Person(handle: "b.c", admin: false, confirmed: true, controlPlane: "a")
        #expect(ModeMemory.key(for: one) != ModeMemory.key(for: other))
    }

    /// Two control planes on one host, on two ports, are two places: the same handle signed in to
    /// each is a person of each, with keys of their own.
    @Test func twoControlPlanesOnOneHostAreTwoPlaces() throws {
        let unconfirmed: AccountRefusal
        do { _ = try ControlPlane(address: "not an address"); Issue.record("a non-address was taken"); return } catch { unconfirmed = error }
        let signedIn = { (address: String) throws -> SignedIn in
            SignedIn(controlPlane: try ControlPlane(address: address), fde: "uday", until: .distantFuture, whoami: .failure(unconfirmed))
        }
        let one = WorkspacesModel.Person(try signedIn("https://main.acme.dev")), other = WorkspacesModel.Person(try signedIn("https://main.acme.dev:8443"))
        #expect(one.controlPlane == "https://main.acme.dev" && other.controlPlane == "https://main.acme.dev:8443", "the people are at \(one.controlPlane) and \(other.controlPlane)")
        #expect(ModeMemory.key(for: one) != ModeMemory.key(for: other))
    }

    /// What a person started is theirs on that control plane: the next person signing in on this
    /// Mac, or the same handle on another control plane, inherits no quick item and no mode.
    @Test func startsAreRememberedPerPersonAndControlPlane() async throws {
        let defaults = ReattachTests.defaults()
        let plan = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan")
        var udays = ModeMemory()
        udays.remember(plan)
        udays.store(in: defaults, for: WorkspacesViewTests.uday)
        let other = WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "main.acme.dev")
        #expect(ModeMemory.stored(in: defaults, for: WorkspacesViewTests.uday) == udays)
        #expect(ModeMemory.stored(in: defaults, for: WorkspacesViewTests.ana) == ModeMemory() && ModeMemory.stored(in: defaults, for: other) == ModeMemory())
        let (view, window, _) = try await Self.listed([])
        defer { window.orderOut(nil) }
        view.remembered = { ModeMemory.stored(in: defaults, for: $0) }
        view.person = WorkspacesViewTests.ana
        #expect(view.memory == ModeMemory(), "ana inherited uday's starts")
        view.person = WorkspacesViewTests.uday
        #expect(view.memory == udays, "uday's starts did not come back with him")
    }

    // MARK: The panel

    /// The panel opens on the quick answer, which reads no sign-in, so Sign in says the sign-in's
    /// own sentence; the answer with the workspace's sign-ins, asked beside it, then says that dock
    /// holds it, the harness chosen meanwhile kept. Where that answer fails, the quick one stays.
    @Test func thePanelFillsTheSignInInOnceItIsRead() async throws {
        let (view, window, server) = try await Self.listed(["workspace-agents-dock-quick", "workspace-agents-dock-signed-in"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        try #require(await RunnerTabTests.until { panel.view.words.contains("Already signed in.") }, "the sign-in read never landed: \(panel.view.words)")
        let routes = await server.requests.map(\.route)
        #expect(routes.contains("GET /v1/projects/harbor/workspaces/dock/agents") && routes.contains("GET /v1/projects/harbor/workspaces/dock/agents?sign_ins=true"), "\(routes)")
        let (alone, aloneWindow, aloneServer) = try await Self.listed(["workspace-agents-dock-quick"])
        defer { aloneWindow.orderOut(nil) }
        let quick = try await Self.open("dock", in: alone)
        var asked = false
        for _ in 0 ..< 10000 where !asked {
            asked = await aloneServer.requests.contains { $0.route.hasSuffix("?sign_ins=true") }
            await Task.yield()
        }
        try #require(asked, "the panel never asked for the sign-ins")
        #expect(quick.isOpen && !quick.view.words.contains("Already signed in.") && quick.view.words.contains("Sign in with Claude when it starts."), "\(quick.view.words)")
    }

    /// The answer with the sign-ins swaps only Sign in's words, "Sign in with Claude when it
    /// starts." for "Already signed in.", in place: the panel, its rows, Sign in, its line and the
    /// primary stay where they were, so nothing moves.
    @Test func theSignInsReadSwapsSignInsWordsInPlace() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock-quick"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        let agents = { (name: String) throws -> WorkspaceAgents in
            try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: try Exchange(name).body))
        }
        func frames(saying line: String) throws -> [NSRect] {
            let shown = panel.view
            shown.layoutSubtreeIfNeeded()
            let said = try #require(shown.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == line }, "Sign in does not say “\(line)”: \(shown.words)")
            return [shown.frame, try #require(shown.signIn).frame, said.frame, try #require(shown.primary).frame] + shown.rows.map(\.frame)
        }
        let before = try frames(saying: "Sign in with Claude when it starts.")
        panel.read(try agents("workspace-agents-dock-signed-in"), over: try agents("workspace-agents-dock-quick"))
        let after = try frames(saying: NewSessionWords.signedIn)
        #expect(before == after, "the sign-ins' answer moved the panel: \(before) became \(after)")
    }

    /// The answer with the sign-ins replaces the whole panel, a refusal it says standing in the
    /// rows' place; and it changes nothing once the panel shows another answer than the quick one
    /// it was asked beside, which is newer.
    @Test func theSignInsReadReplacesThePanelOnlyOverItsOwnQuickAnswer() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock-quick"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        let agents = { (name: String) throws -> WorkspaceAgents in
            try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: try Exchange(name).body))
        }
        let quick = try agents("workspace-agents-dock-quick")
        panel.read(try agents("workspace-agents-dock-signed-in"), over: try agents("workspace-agents-dock-signed-out"))
        #expect(!panel.view.words.contains("Already signed in."), "an answer asked beside another replaced the panel: \(panel.view.words)")
        let refusal = try #require(try agents("workspace-agents-not-yours").refusal)
        panel.read(try agents("workspace-agents-not-yours"), over: quick)
        #expect(panel.isOpen && panel.view.words.contains(refusal.message), "the refusal the sign-ins' answer said is not shown: \(panel.view.words)")
    }

    /// The usual case (dock, holding both sign-ins): the title names the workspace; every kind an
    /// equal row in the route's order, then the Shell, each a tile (its monogram, the Shell's
    /// terminal), its name and how it signs in as its Sign in is set (its account, a key stored
    /// notwithstanding); the first chosen, with its options under its name: Mode at the harness's
    /// own default and that mode's words, then Sign in on its account and that dock holds it; the
    /// one primary names it. With room under the row it hangs 4 pt under it, its trailing edge on
    /// ⋯'s, 388 pt wide.
    @Test func thePanelListsWhatTheRouteOffersInItsWords() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock-signed-in"])
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 1000, height: 700))
        view.layoutSubtreeIfNeeded()
        let panel = try await Self.open("dock", in: view)
        let shown = panel.view
        #expect(shown.rows.map(\.content.title) == ["Claude Code", "Codex CLI", "Shell"])
        #expect(shown.rows.map(\.content.about) == ["Your Claude account", "Your ChatGPT account", "A terminal in dock, no agent"])
        #expect(shown.rows.allSatisfy { near($0.frame.height, NewSessionView.row) && near($0.frame.width, shown.rows[0].frame.width) }, "the rows are not equal")
        #expect(shown.rows.map(\.chosen) == [true, false, false])
        #expect(shown.words.first == "New session in dock")
        #expect(shown.modes?.title == "Claude Code's own" && shown.signIn?.title == "Your Claude account")
        let order = try ["Shell", "CLAUDE CODE", "Mode", "Claude Code's own", "Uses Claude Code's default mode.", "Sign in", "Already signed in.", "Start Claude Code"].map { said in
            try #require(shown.words.firstIndex(of: said), "\(said) is not said: \(shown.words)")
        }
        #expect(order == order.sorted(), "the options do not stand under the rows in order: \(shown.words)")
        #expect(!shown.words.contains { $0.hasPrefix("Sign in with") }, "a workspace holding the sign-in was told to sign in")
        #expect(shown.primary?.isEnabled == true && shown.words.contains(NewSessionWords.hint(.rows, modes: true)) && shown.warned == nil)
        #expect(!shown.words.contains { $0.contains("stopped") }, "a running workspace said it is stopped")
        let row = try #require(view.project.rowFrame("dock").map { window.convertToScreen($0) }), box = panel.popover.frame
        #expect(near(box.width, NewSessionPanel.width) && near(box.maxY, row.minY - NewSessionPanel.gap), "the panel is at \(box), the row at \(row)")
        #expect(near(box.maxX, row.maxX - RowStyle.list.trailing), "its trailing edge \(box.maxX) is not ⋯'s \(row.maxX - RowStyle.list.trailing)")
        #expect(near(box.height, shown.height + 2 * Popover.padding) && window.childWindows?.contains(panel.popover.panel) == true)
    }

    /// ↓ and ↑ choose and stop at the ends; the chosen harness alone shows its mode; Codex, of one
    /// mode, says it as a value with its own words, no button; ⌘M opens the mode's menu, its labels the
    /// server's with the chosen one checked; a mode chosen there is what Return starts, on the
    /// harness's own sign-in where nothing else was chosen, with no command, and is remembered for
    /// that harness with the start.
    @Test func theKeysChooseAndStartAndTheChoiceIsRemembered() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        try Self.press(try Self.down(), in: window)
        #expect(panel.view.rows.map(\.chosen) == [false, true, false] && panel.view.modes == nil)
        #expect(panel.view.modeValue?.stringValue == "Full access", "Codex's one mode is not said: \(panel.view.words)")
        #expect(!WorkspacesViewTests.found(NSButton.self, in: panel.view).contains { $0.title == "Full access" }, "a harness of one mode shows it as a button")
        let value = try #require(panel.view.modeValue), signIn = try #require(panel.view.signIn)
        #expect(value.attributedStringValue.length > 0 && value.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(view.look.text) && !value.isSelectable, "the value is not said in ink")
        #expect(abs(value.frame.minX - signIn.frame.insetBy(dx: Look.controlRoom, dy: Look.controlRoom).minX) < 0.5, "the value does not stand where Sign in's pop-up does")
        #expect(panel.view.words.contains("Runs everything without asking.") && panel.view.primary?.title == "Start Codex CLI")
        try Self.press(try Self.key(46, "m", .command), in: window)
        #expect(!panel.view.picker.isOpen, "⌘M listed modes for a harness of one mode")
        #expect(panel.view.words.contains(NewSessionWords.hint(.rows, modes: false)) && !panel.view.words.contains(NewSessionWords.hint(.rows, modes: true)), "⌘M is named where it opens nothing")
        for _ in 0 ..< 3 { try Self.press(try Self.down(), in: window) }
        #expect(panel.view.rows.map(\.chosen) == [false, false, true], "↓ went past the Shell")
        #expect(panel.view.words.contains(NewSessionWords.hint(.rows, modes: false)) && !panel.view.words.contains(NewSessionWords.hint(.rows, modes: true)), "⌘M is named on the Shell")
        for _ in 0 ..< 4 { try Self.press(try Self.up(), in: window) }
        #expect(panel.view.rows.map(\.chosen) == [true, false, false], "↑ went past the first")
        try Self.press(try Self.key(46, "m", .command), in: window)
        let picker = panel.view.picker, keys = window.firstResponder
        try #require(picker.isOpen && picker.anchor === panel.view.modes, "⌘M listed no modes")
        let opener = try #require(panel.view.modes), under = try #require(opener.window).convertToScreen(opener.convert(opener.bounds, to: nil))
        let hung = picker.popover.frame
        #expect(opener.held && (hung.maxY <= under.minY || hung.minY >= under.maxY), "the modes cover their pop-up, or it is not shown pressed")
        #expect(picker.list.rows.count == 7 && near(hung.height, 7 * MenuRow.height + 2 * Popover.padding) && near(picker.list.scroll.contentSize.height, picker.list.contentHeight), "the seven modes do not all show: \(hung) for \(picker.list.contentHeight) pt of rows")
        #expect(panel.view.listed == ["Claude Code's own", "Manual", "Accept edits", "Plan", "Auto", "Don't ask", "Bypass permissions"])
        #expect(picker.list.highlighted == 0 && window.firstResponder === keys, "opened by the keys, the mode in force is not highlighted, or the keys left the panel")
        try Self.press(try Self.down(), in: window)
        #expect(picker.list.highlighted == 1 && panel.view.rows.map(\.chosen) == [true, false, false], "↓ under the open modes moved the kinds")
        try Self.press(try Self.key(53, "\u{1B}"), in: window)
        #expect(!picker.isOpen && panel.isOpen && panel.view.modes?.title == "Claude Code's own" && panel.view.modes?.held == false, "Escape under the modes did not close them alone")
        try Self.press(try Self.key(46, "m", .command), in: window)
        let modes = picker.list.rows
        #expect(modes.filter { $0.content.current == true }.map(\.content.title) == ["Claude Code's own"])
        for _ in 0 ..< 3 { try Self.press(try Self.down(), in: window) }
        try Self.press(try Self.returnKey(), in: window)
        #expect(!picker.isOpen && window.firstResponder === keys, "Return under the modes left them open, or took the keys")
        #expect(panel.view.modes?.title == "Plan" && panel.view.words.contains("Edits nothing until you approve its plan."))
        var started: [(AgentStart?, String, String)] = []
        view.onStart = { started.append(($0, $1, $2)) }
        try Self.press(try Self.returnKey(), in: window)
        let plan = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan", inside: true)
        #expect(started.count == 1 && started.first?.0 == plan && started.first?.1 == "harbor" && started.first?.2 == "dock")
        #expect(plan.wire.harness == "claude-code" && plan.wire.mode == "plan" && plan.wire.inside)
        #expect(!panel.isOpen && window.firstResponder === view.project.list, "the keys did not go back to the list")
        #expect(view.memory == ModeMemory(modes: ["claude-code": "plan"], ways: ["claude-code": .signIn], last: plan))
        let reopened = try await Self.open("dock", in: view)
        #expect(reopened.view.modes?.title == "Plan", "the mode chosen was not remembered")
    }

    /// The Shell starts a new shell in the workspace, never the row's Open; Escape closes and
    /// nothing starts; so does a click outside; the + again closes it.
    @Test func theShellStartsANewShellAndEscapeStartsNothing() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        var opened: [String] = [], shells: [String] = [], started = 0
        view.onOpen = { opened.append("\($0) \($1)") }
        view.onStart = { start, project, name in
            if start == nil { shells.append("\(project) \(name)") } else { started += 1 }
        }
        _ = try await Self.open("dock", in: view)
        #expect(WorkspacesViewTests.footSays(view.project) == ["New"], "the foot names the list's keys while the panel holds them: \(WorkspacesViewTests.footSays(view.project))")
        try Self.press(try Self.optionCommandT(), in: window)
        #expect(view.newSession.isOpen && shells.isEmpty && started == 0 && opened.isEmpty, "⌥⌘T, not named while the panel is open, did something")
        try Self.press(try Self.escape(), in: window)
        #expect(!view.newSession.isOpen && started == 0 && opened.isEmpty, "Escape left it open or started something")
        #expect(WorkspacesViewTests.footSays(view.project) == ["Open", "New Session", "New"])
        _ = try await Self.open("dock", in: view)
        let outside = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        view.newSession.popover.clickedAnywhere(outside)
        #expect(!view.newSession.isOpen && started == 0, "a click outside left it open")
        _ = try await Self.open("dock", in: view)
        let panelWindow = view.newSession.popover.panel
        let onTheShadow = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 2, y: 2), modifierFlags: [], timestamp: 0, windowNumber: panelWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        view.newSession.popover.clickedAnywhere(onTheShadow)
        #expect(!view.newSession.isOpen, "a click on its shadow, outside the card, left it open")
        let panel = try await Self.open("dock", in: view)
        for _ in 0 ..< 2 { try Self.press(try Self.down(), in: window) }
        #expect(panel.view.primary?.title == "Open Shell" && panel.view.modes == nil && panel.view.signIn == nil)
        #expect(!panel.view.words.contains { $0 == "Mode" || $0 == "Sign in" }, "the Shell shows options: \(panel.view.words)")
        try Self.press(try Self.returnKey(), in: window)
        #expect(shells == ["harbor dock"] && opened.isEmpty && started == 0, "the Shell started \(shells) and opened \(opened)")
        #expect(view.memory.shellLast, "the Shell opened is not remembered")
        let again = try await Self.open("dock", in: view)
        #expect(again.view.rows.map(\.chosen) == [false, false, true], "the Shell opened last is not chosen first")
        try Self.press(try Self.escape(), in: window)
        view.project.on(.newSession("dock"))
        #expect(await RunnerTabTests.until { view.newSession.isOpen })
        view.project.on(.newSession("dock"))
        #expect(!view.newSession.isOpen, "the + again did not close it")
        _ = try await Self.open("dock", in: view)
        #expect(try WorkspacesViewTests.commandNReachesNewWorkspace(from: window.firstResponder, in: view.project), "⌘N, named while the panel is open, does not reach New Workspace")
    }

    /// Whether `words` stand alone on their line in `panel`: the line's ink starts where theirs
    /// does, so nothing is drawn before them.
    static func standAlone(_ words: String, in panel: NewSessionPanel) throws -> Bool {
        let label = try #require(WorkspacesViewTests.found(NSTextField.self, in: panel.view).first { $0.stringValue == words }, "not shown: \(panel.view.words)")
        let frame = label.convert(label.bounds, to: panel.view)
        let line = try #require(try ChatPaneTests.ink(in: panel.view, NSRect(x: 2, y: frame.minY, width: frame.maxX - 2, height: frame.height)))
        let own = try #require(try ChatPaneTests.ink(in: label, label.bounds))
        return abs(line.lowerBound - (Double(frame.minX) + own.lowerBound)) < 0.5
    }

    /// The panel's lines are words alone, in both looks: a stopped workspace, a risky mode's
    /// warning in the warning tone, and a key that could not be stored, in crimson.
    @Test(arguments: [Look.light, Look.dark]) func itsLinesAreWordsAlone(look: Look) async throws {
        let (stopped, stoppedWindow, _) = try await Self.listed(["workspace-agents-pier"], look: look)
        defer { stoppedWindow.orderOut(nil) }
        #expect(try Self.standAlone("pier is stopped. Starting a session starts it.", in: try await Self.open("pier", in: stopped)))
        let (running, runningWindow, _) = try await Self.listed(["workspace-agents-dock"], look: look)
        defer { runningWindow.orderOut(nil) }
        let risky = try await Self.open("dock", in: running)
        try Self.mode("Bypass permissions", in: risky)
        #expect(try Self.standAlone("Runs everything without asking.", in: risky))
        let (unread, unreadWindow, _) = try await Self.listed(["workspace-agents-dock-no-login"], look: look)
        defer { unreadWindow.orderOut(nil) }
        let panel = try await Self.open("dock", in: unread)
        try Self.storeKey(panel)
        try #require(await RunnerTabTests.until { panel.line != nil }, "the ask of the logins never ended")
        let said = "Can't reach 127.0.0.1 to store a key."
        #expect(try Self.standAlone(said, in: panel))
        let label = try #require(WorkspacesViewTests.found(NSTextField.self, in: panel.view).first { $0.stringValue == said })
        #expect(label.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(Tint(look.error)))
    }

    /// A stopped workspace is a fact under the title; it is not read for its sign-in, so Start signs
    /// in as for a workspace not holding it.
    @Test func aStoppedWorkspaceIsSaidAsAFact() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-pier"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("pier", in: view)
        #expect(panel.view.words.contains("pier is stopped. Starting a session starts it."))
        #expect(panel.view.primary?.title == "Start Claude Code" && panel.view.words.contains("Sign in with Claude when it starts."))
    }

    /// No key stored: no refusal, the harness's own sign-in is the way in. Sign in reads its name and
    /// lists it, a separator and Store a Key; the server's sentence says what happens, once; Start
    /// and Sign In starts it with `inside`. No command shows, ever.
    @Test func noKeyStoredTheSignInIsTheWayIn() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock-no-login"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        let words = panel.view.words
        #expect(panel.view.rows.first?.content.about == "Your Claude account")
        let ways = try Self.listed(panel.view.signIn, in: panel)
        #expect(panel.view.picker.list.items.map { ($0.divided ? "-" : "") + $0.row.title } == ["Your Claude account", "-Store a Key"])
        #expect(ways.filter { $0.content.current == true }.map(\.content.title) == ["Your Claude account"])
        panel.view.picker.close()
        #expect(panel.view.signIn?.title == "Your Claude account")
        let order = try ["Mode", "Claude Code's own", "Sign in", "Sign in with Claude when it starts."].map { said in
            try #require(words.firstIndex(of: said), "\(said) is not said: \(words)")
        }
        #expect(order == order.sorted(), "\(words)")
        #expect(!words.contains { $0.contains("login stored") || $0.contains("Store a") }, "a refusal or a link of the old panel shows: \(words)")
        #expect(panel.view.primary?.title == "Start Claude Code" && !words.contains("Start and Sign In"))
        #expect(!words.contains { $0.contains("agent login") || $0.contains("/login") || $0.contains("sail ") }, "a command shows: \(words)")
        var started: [AgentStart?] = []
        view.onStart = { start, _, _ in started.append(start) }
        try Self.press(try Self.returnKey(), in: window)
        #expect(started.map { [$0?.wire.harness, $0?.wire.mode] } == [["claude-code", "default"]] && started.allSatisfy { $0?.wire.inside == true })
        #expect(view.memory.last == AgentStart(harness: "claude-code", display: "Claude Code", mode: "default", inside: true), "a start that signed in is not remembered as one")
    }

    /// With a key stored, Sign in lists the account first, then the key, a separator and Store a
    /// Key; the account is chosen until the key is, and the row says what Sign in says. The key
    /// chosen: the row says it, the sentence goes, Start is plain and starts on the key, and the
    /// choice is remembered for that harness.
    @Test func theSignInPopUpOffersTheAccountThenTheKeyAndTheChoiceIsRemembered() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        _ = try Self.listed(panel.view.signIn, in: panel)
        #expect(panel.view.picker.list.items.map { ($0.divided ? "-" : "") + $0.row.title } == ["Your Claude account", "API key “default”", "-Store a Key"])
        panel.view.picker.close()
        #expect(panel.view.signIn?.title == "Your Claude account" && panel.view.primary?.title == "Start Claude Code")
        #expect(panel.view.rows.first?.content.about == "Your Claude account", "the row says other than Sign in")
        #expect(panel.view.words.contains("Sign in with Claude when it starts."))
        #expect(panel.view.signIn?.accessibilityLabel() == "Sign in" && panel.view.signIn?.accessibilityValue() as? String == "Your Claude account")
        try Self.choose("API key “default”", from: panel.view.signIn, in: panel)
        #expect(panel.view.signIn?.title == "API key “default”" && panel.view.rows.first?.content.about == "API key “default”")
        #expect(panel.view.primary?.title == "Start Claude Code" && !panel.view.words.contains { $0.hasPrefix("Sign in with") })
        #expect(Array(panel.view.words.drop { $0 != NewSessionWords.signIn }.prefix(3)) == ["Sign in", "API key “default”", "Start Claude Code"], "something is said under Sign in on the key: \(panel.view.words)")
        var started: [AgentStart?] = []
        view.onStart = { start, _, _ in started.append(start) }
        try Self.press(try Self.returnKey(), in: window)
        #expect(started.map { [$0?.wire.harness, $0?.wire.mode] } == [["claude-code", "default"]] && started.allSatisfy { $0?.wire.inside == false })
        let reopened = try await Self.open("dock", in: view)
        #expect(reopened.view.signIn?.title == "API key “default”", "the key chosen was not remembered")
        try Self.press(try Self.down(), in: window)
        #expect(reopened.view.signIn?.title == "Your ChatGPT account", "Codex took Claude Code's choice")
        #expect(reopened.view.rows.map(\.content.about).prefix(2) == ["API key “default”", "Your ChatGPT account"], "a row says other than its Sign in")
    }

    /// ⇥ reaches Sign in, drawn holding the keys; Space and ↑ ↓ open its menu there; ⇥ again gives
    /// the keys back to the rows, which ↓ then moves. Choosing a row puts Sign in's focus away.
    @Test func tabReachesSignInAndSpaceOrTheArrowsOpenIt() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        let picker = panel.view.picker
        try Self.press(try Self.key(48, "\t"), in: window)
        #expect(panel.signInFocused && panel.view.signIn?.holdsKeys == true)
        for opener in [try Self.key(49, " "), try Self.down(), try Self.up()] {
            try Self.press(opener, in: window)
            #expect(picker.isOpen && picker.anchor === panel.view.signIn, "Space or an arrow listed nothing under Sign in")
            try Self.press(try Self.key(53, "\u{1B}"), in: window)
            #expect(!picker.isOpen && panel.isOpen && panel.signInFocused, "Escape under Sign in's list did not close it alone")
        }
        #expect(panel.view.rows.map(\.chosen) == [true, false, false], "an arrow moved the rows while Sign in held the keys")
        try Self.press(try Self.key(48, "\t", .shift), in: window)
        #expect(!panel.signInFocused && panel.view.signIn?.holdsKeys == false)
        try Self.press(try Self.down(), in: window)
        #expect(panel.view.rows.map(\.chosen) == [false, true, false] && !picker.isOpen)
        try Self.press(try Self.key(48, "\t"), in: window)
        try Self.press(try Self.down(), in: window)
        try Self.press(try Self.key(53, "\u{1B}"), in: window)
        try Self.press(try Self.key(48, "\t"), in: window)
        try Self.press(try Self.down(), in: window)
        #expect(panel.view.rows.map(\.chosen) == [false, false, true] && !panel.signInFocused)
        try Self.press(try Self.key(48, "\t"), in: window)
        #expect(!panel.signInFocused, "⇥ focused a Sign in the Shell does not have")
    }

    /// Mode and Sign in stand on one column: their pop-ups start at the same place.
    @Test func modeAndSignInStandOnOneColumn() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        let mode = try #require(panel.view.modes), signIn = try #require(panel.view.signIn)
        #expect(near(mode.frame.minX, signIn.frame.minX), "Mode's pop-up starts at \(mode.frame.minX), Sign in's at \(signIn.frame.minX)")
        #expect(signIn.frame.minY > mode.frame.maxY)
    }

    /// A harness not installed: its row is dimmed and says the server's few words for it; chosen,
    /// the server's sentence and its remedy's words stand in place of its options, and there is no
    /// primary, the keys still named.
    @Test func aHarnessNotInstalledIsSaidInPlace() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock-not-installed"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        #expect(panel.view.rows.map(\.content.about).dropFirst().first == "Not installed in harbor")
        try Self.press(try Self.down(), in: window)
        #expect(panel.view.words.contains("Codex CLI is not installed in harbor's workspaces; its agent installation lists Claude Code."))
        #expect(panel.view.words.contains("An admin adds codex to harbor's agent install list and builds its template again."))
        #expect(panel.view.primary == nil && panel.view.modes == nil && panel.view.signIn == nil, "a harness that does not start offers a Start or options")
        #expect(panel.view.words.contains(NewSessionWords.hint(.rows, modes: false)))
        var started = 0
        view.onStart = { _, _, _ in started += 1 }
        try Self.press(try Self.returnKey(), in: window)
        #expect(started == 0 && panel.isOpen, "Return started a harness not installed")
    }

    /// A mode the server calls risky says its words in the warning tone after the warning mark,
    /// wherever they show: Bypass permissions chosen by ⌘M, Codex's one mode, and a
    /// made-up harness's mode under a name the app has never seen; a mode not flagged says them
    /// quietly, Bypass permissions too once the server stops flagging it.
    @Test func aRiskyModeWarnsInItsOwnTone() async throws {
        let tide = try Exchange("workspace-agents-dock").offering([Exchange.madeUpOffer("Tide", risky: true)])
        let unflagged = try Exchange("workspace-agents-dock").altered(at: ["offered", 0, "modes", 6, "risky"], to: false)
        let (view, window, _) = try await Self.listed([], also: [tide])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        #expect(panel.view.warned == nil)
        #expect(panel.view.modes?.accessibilityLabel() == "Mode")
        try Self.mode("Bypass permissions", in: panel)
        #expect(panel.view.warned == "Runs everything without asking.")
        #expect(panel.view.modes?.accessibilityLabel() == NewSessionWords.modeWarning, "VoiceOver hears no warning, or hears its words twice")
        let label = try #require(WorkspacesViewTests.found(NSTextField.self, in: panel.view).first { $0.stringValue == "Runs everything without asking." })
        #expect(label.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(Tint(view.look.warning)), "the warning is not in the warning tone")
        try Self.mode("Plan", in: panel)
        #expect(panel.view.warned == nil, "a mode not flagged warns")
        try Self.press(try Self.down(), in: window)
        #expect(panel.view.warned == "Runs everything without asking.", "Codex's one risky mode says its words quietly")
        #expect(panel.view.modeValue?.accessibilityLabel() == NewSessionWords.modeWarning, "VoiceOver hears no warning on Codex's one mode")
        try Self.press(try Self.down(), in: window)
        #expect(panel.view.rows.first(where: \.chosen)?.content.title == "Tide" && panel.view.warned == nil)
        try Self.mode("Reckless", in: panel)
        #expect(panel.view.warned == "Runs anything without asking.", "a made-up harness's risky mode does not warn")
        let (calm, calmWindow, _) = try await Self.listed([], also: [unflagged])
        defer { calmWindow.orderOut(nil) }
        let quiet = try await Self.open("dock", in: calm)
        try Self.mode("Bypass permissions", in: quiet)
        #expect(quiet.view.warned == nil, "a mode warned by its name")
    }

    /// The owner, 28 November: "the mode warnings are so long. copy vomit. keep it short and
    /// simple." Every mode's words and every Sign in line are one line, at the design's window and
    /// the least, for each harness, each of its modes and each way in, from a workspace that holds
    /// no sign-in, one that holds both, and a person with no key; Learn more opens what a person must
    /// do first in place, its top where it was, the box in the page, and the line a stored key says
    /// is one line too, with nothing under Sign in but its one line. A chat mode's line is one the
    /// panel showed for a terminal mode, so it is one line too, until the panel draws chats.
    @Test func everyModeAndSignInSaysItInOneLine() async throws {
        var faults: [String] = [], said = Set<String>(), chats = Set<String>()
        let storedLines = try Self.storedLines()
        func oneLine(_ line: String, in panel: NewSessionPanel, _ at: String) {
            said.insert(line)
            guard let label = WorkspacesViewTests.found(NSTextField.self, in: panel.view).first(where: { $0.stringValue == line }) else { return faults.append("\(at): “\(line)” not shown") }
            let needs = NewSessionView.height(of: label, width: Double(label.frame.width))
            if needs > NewSessionView.about + 0.5 || Double(label.frame.height) > NewSessionView.about + 0.5 { faults.append("\(at): “\(line)” takes \(needs) pt in \(label.frame.height), not one line") }
        }
        func nothingMoreUnderSignIn(_ panel: NewSessionPanel, _ at: String) {
            guard let signIn = panel.view.signIn, let primary = panel.view.primary else { return faults.append("\(at): no Sign in or Start") }
            let below = Double(primary.frame.minY + Look.controlRoom) - Double(signIn.frame.maxY - Look.controlRoom), most = 4 + NewSessionView.about + 14 + 10
            if below > most + 0.5 { faults.append("\(at): \(below) pt under Sign in, not one line's \(most)") }
        }
        for golden in ["workspace-agents-dock", "workspace-agents-dock-signed-out", "workspace-agents-dock-signed-in", "workspace-agents-dock-no-login"] {
            for (width, height) in Self.windows {
                let answer = try Exchange(golden)
                let (view, window) = try await Self.atTheTop(answer, width: width, height: height)
                defer { window.orderOut(nil) }
                let panel = try await Self.open("dock", in: view)
                let top = panel.popover.frame.maxY
                for at in 0 ..< 2 {
                    if at > 0 { try Self.press(try Self.down(), in: window) }
                    guard case let .offered(shown)? = panel.content, case let .harness(harness) = shown.chosen, let offer = shown.offer(harness) else { continue }
                    for mode in offer.modes {
                        if offer.modes.count > 1 { try Self.mode(mode.label, in: panel) }
                        let ways = try Self.listed(panel.view.signIn, in: panel).map(\.content.title).filter { $0 != NewSessionWords.storeKey }
                        for way in ways {
                            try Self.choose(way, from: panel.view.signIn, in: panel)
                            let at = "\(golden) at \(width) pt, \(offer.display) in \(mode.label) on \(way)"
                            guard case let .offered(now)? = panel.content, let chosen = now.way(of: harness) else { faults.append("\(at): nothing offered"); continue }
                            for line in [mode.about, NewSessionWords.signInHelp(offer, way: chosen)].compactMap(\.self) {
                                oneLine(line, in: panel, at)
                            }
                            if NewSessionWords.more(offer, way: .signIn) == nil { nothingMoreUnderSignIn(panel, at) }
                            if let learnMore = panel.view.learnMore {
                                try Self.press(learnMore)
                                let more = try #require(NewSessionWords.more(offer, way: .signIn))
                                if !panel.view.words.contains(more) || panel.view.learnMore != nil { faults.append("\(at): Learn more opened nothing: \(panel.view.words)") }
                                oneLine(more, in: panel, "\(at), Learn more opened")
                                faults += Self.misplaced(panel, in: view, top: top, "\(at), Learn more opened")
                            }
                        }
                    }
                }
                let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: answer.body))
                chats.formUnion(agents.offered.flatMap { $0.chat?.modes.map(\.about) ?? [] })
                for line in storedLines {
                    panel.show(.agents(agents), memory: ModeMemory(modes: [:], ways: ["claude-code": .key]), stored: line, harness: "claude-code", inUse: true)
                    let at = "\(golden) at \(width) pt, a key stored"
                    oneLine(line, in: panel, at)
                    nothingMoreUnderSignIn(panel, at)
                }
            }
        }
        #expect(faults.isEmpty, "\(faults.count) faults: \(faults.prefix(20).joined(separator: "\n"))")
        let checked = ["Runs everything without asking.", "Sign in with Claude when it starts.", "Choose “Sign in with Device Code” when it starts.", "First turn it on in ChatGPT's security settings.", "Already signed in."] + storedLines
        #expect(said.isSuperset(of: checked), "a line was never checked: \(Set(checked).subtracting(said))")
        #expect(!chats.isEmpty && said.isSuperset(of: chats), "a chat mode's line was never measured: \(chats.subtracting(said))")
    }

    /// The owner, 28 November: "when I click on the text, it changes shape a little bit, loses its
    /// warning font color." A selectable label clicked becomes the first responder and hands its
    /// words to the field editor, in the field's own font and colour. What AppKit reads before a
    /// click installs that editor is off on every word the panel shows: none is selectable, keeps
    /// attributes for an editor or is editable, the warning's included, on Claude Code in Bypass
    /// permissions, Codex signed out, and Learn more opened. A unit test sends no click
    /// (`SweepTests`); the drive's `ml-click-the-warning` clicks the warning for real.
    @Test func noWordThePanelShowsIsSelectable() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock-signed-out"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        var faults: [String] = []
        func selectable(_ scene: String) {
            for label in WorkspacesViewTests.found(NSTextField.self, in: panel.view) where label.isSelectable || label.allowsEditingTextAttributes || label.isEditable {
                faults.append("\(scene): “\(label.stringValue)” is selectable \(label.isSelectable), keeps attributes \(label.allowsEditingTextAttributes), editable \(label.isEditable)")
            }
        }
        try Self.mode("Bypass permissions", in: panel)
        selectable("Claude Code in Bypass permissions")
        try Self.press(try Self.down(), in: window)
        selectable("Codex CLI signed out")
        try Self.press(panel.view.learnMore)
        selectable("Learn more opened")
        #expect(panel.view.warned == "Runs everything without asking." && window.firstResponder is NewSessionKeys, "the keys left the panel")
        #expect(faults.isEmpty, "\(faults.joined(separator: "\n"))")
    }

    /// `label` chosen in the chosen harness's mode menu, as the menu chooses it.
    static func mode(_ label: String, in panel: NewSessionPanel) throws {
        try choose(label, from: panel.view.modes, in: panel)
    }

    /// Past seven rows typing narrows them: "op" leaves the rows whose names start with it, the
    /// first chosen with its options, and the foot says what was typed and that ⌫ widens; ⌫ widens
    /// them again, all of it back to the row chosen before typing; what matches no row is not
    /// taken, and nothing typed reaches the list beneath. Seven rows are never narrowed.
    @Test func pastSevenRowsTypingNarrowsThem() async throws {
        let names = ["Pi", "OpenCode", "Gemini CLI", "Aider", "Goose", "Opal"]
        let eight = try Exchange("workspace-agents-dock").offering(names.map { Exchange.madeUpOffer($0) })
        let (view, window, _) = try await Self.listed([], also: [eight])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        #expect(panel.view.rows.count == 9)
        for _ in 0 ..< 2 { try Self.press(try Self.down(), in: window) }
        #expect(panel.view.rows.firstIndex(where: \.chosen) == 2 && !panel.view.words.contains { $0.contains("widen") })
        let tall = panel.view.height
        try Self.press(try Self.key(31, "o"), in: window)
        try Self.press(try Self.key(35, "p"), in: window)
        #expect(panel.view.rows.map(\.content.title) == ["OpenCode", "Opal"] && panel.view.rows.map(\.chosen) == [true, false])
        #expect(panel.view.words.contains(NewSessionWords.hint(.rows, modes: false, typed: "op")), "the foot does not say what was typed: \(panel.view.words)")
        #expect(panel.view.words.contains("OPENCODE") && panel.view.primary?.title == "Start OpenCode" && panel.view.height < tall)
        try Self.press(try Self.key(7, "x"), in: window)
        #expect(panel.view.rows.map(\.content.title) == ["OpenCode", "Opal"], "what matches no row was taken")
        try Self.press(try Self.key(0, "A", .shift), in: window)
        #expect(panel.view.rows.map(\.content.title) == ["Opal"] && panel.view.rows.first?.chosen == true)
        try Self.press(try Self.down(), in: window)
        #expect(panel.view.rows.map(\.chosen) == [true], "↓ left the narrowed rows")
        for _ in 0 ..< 4 { try Self.press(try Self.key(51, "\u{7f}"), in: window) }
        #expect(panel.view.rows.count == 9 && panel.view.rows.firstIndex(where: \.chosen) == 2, "erasing did not choose Pi again, chosen before typing")
        #expect(panel.view.words.contains(NewSessionWords.hint(.rows, modes: false)), "the foot still says something typed")
        #expect(panel.isOpen && WorkspacesViewTests.footSays(view.project) == ["New"], "typing reached the list or closed the panel")
        let five = try Exchange("workspace-agents-dock").offering(names.prefix(4).map { Exchange.madeUpOffer($0) })
        let (seven, sevenWindow, _) = try await Self.listed([], also: [five])
        defer { sevenWindow.orderOut(nil) }
        let few = try await Self.open("dock", in: seven)
        try Self.press(try Self.key(31, "o"), in: sevenWindow)
        #expect(few.view.rows.count == 7 && few.view.rows.first?.chosen == true, "seven rows took typing")
    }

    /// What was typed always shows: nine kinds and "c" typed, which leaves Claude Code chosen with its
    /// modes, at the design's window and the least, the foot says only what was typed and ⌫ widen,
    /// whole; its order is the box's whatever was typed.
    @Test func theFootCutsWhatWasTypedNeverAKey() async throws {
        let nine = try Exchange("workspace-agents-dock").offering(["Pi", "OpenCode", "Gemini CLI", "Aider", "Goose", "Opal"].map { Exchange.madeUpOffer($0) })
        for (width, height) in Self.windows {
            let (view, window) = try await Self.atTheTop(nine, width: width, height: height)
            defer { window.orderOut(nil) }
            let panel = try await Self.open("dock", in: view)
            try Self.press(try Self.key(8, "c"), in: window)
            #expect(panel.view.rows.map(\.content.title) == ["Claude Code", "Codex CLI"] && panel.view.modes != nil, "\(panel.view.words)")
            let hint = try #require(WorkspacesViewTests.found(NSTextField.self, in: panel.view).first { $0.stringValue.contains("widen") }, "no keys in the foot: \(panel.view.words)")
            #expect(Double(hint.fittingSize.width) <= Double(hint.frame.width) + 0.5, "at \(width) the foot's hint \(hint.stringValue) is \(hint.fittingSize.width) pt in \(hint.frame.width)")
            #expect(hint.stringValue == NewSessionWords.hint(.rows, modes: true, typed: "c"), "the foot says \(hint.stringValue) with \"c\" typed")
            let style = hint.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            #expect(style?.baseWritingDirection == .leftToRight, "the foot's order follows what was typed")
        }
    }

    /// The page's six kinds: equal two-line menu rows, a harness led by its letters in a tile and
    /// the Shell by the terminal's, the chosen one's tile and check in ink; one that does not start
    /// is dimmed, its line saying why, and is still chosen to read what to do. The chosen kind is
    /// on the neutral chosen fill and ↑ ↓ take the fill with them. The pointer over another row,
    /// where the window says it is, puts it on the hover fill, its tile quiet, with no check;
    /// drawn again under the pointer (↓) the row under it stays hovered; away from the rows, none
    /// is.
    @Test func sixKindsAreEqualRowsAndThePointerOutlinesOne() async throws {
        let (view, window, _) = try await Self.listed([], also: [try Self.sixKinds()])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        let rows = panel.view.rows, look = view.look
        #expect(rows.map(\.content.title) == ["Claude Code", "Codex CLI", "Pi", "OpenCode", "Gemini CLI", "Shell"])
        #expect(rows.map(\.content.about) == ["Your Claude account", "Your ChatGPT account", "Your Pi account", "Not installed in harbor", "Your Gemini CLI account", "A terminal in dock, no agent"])
        let named = { (name: String) in panel.view.rows.first { $0.content.title == name } }
        #expect(rows.allSatisfy { Double($0.frame.height) == MenuRow.twoLine } && rows[0].checkInk == look.text && rows[2].checkInk == nil && rows.map(\.fill) == [look.fillChosen, nil, nil, nil, nil, nil])
        let lettered = rows.dropLast().allSatisfy { if case let .monogram(letters)? = $0.content.lead { !letters.isEmpty } else { false } }
        #expect(lettered && rows.last?.content.lead == .icon(.terminal) && rows.allSatisfy { $0.leadBox?.size == NSSize(width: MenuRow.tile, height: MenuRow.tile) }, "the kinds lead with \(rows.map(\.content.lead))")
        #expect(rows[0].tilePaint == TilePaint(look: look, chosen: true) && rows[2].tilePaint == TilePaint(look: look), "the chosen kind's tile is \(rows[0].tilePaint)")
        #expect(rows.map(\.content.dimmed) == [false, false, false, true, false, false] && rows[3].strength == Look.dim)
        let over = try #require(rows[2].window).convertPoint(toScreen: rows[2].convert(NSPoint(x: rows[2].bounds.midX, y: rows[2].bounds.midY), to: nil))
        panel.view.pointer = { panel.popover.panel.convertPoint(fromScreen: over) }
        panel.view.pointed()
        let pi = try #require(named("Pi"))
        #expect(pi.highlighted && pi.fill == look.fillHover && pi.checkInk == nil && pi.tilePaint == TilePaint(look: look), "the pointer over Pi left it on \(String(describing: pi.fill))")
        #expect(panel.view.rows.filter(\.highlighted).count == 1 && !pi.chosen && rows[0].fill == look.fillChosen, "the pointer took the chosen kind's fill")
        try Self.press(try Self.down(), in: window)
        #expect(named("Pi")?.highlighted == true && named("Pi") !== pi, "the row under the pointer lost its highlight when drawn again")
        #expect(panel.view.rows.map(\.fill) == [nil, look.fillChosen, look.fillHover, nil, nil, nil] && named("Codex CLI")?.checkInk == look.text, "↓ did not take the chosen fill to Codex CLI: \(panel.view.rows.map(\.fill))")
        panel.view.pointer = { NSPoint(x: -100, y: -100) }
        panel.view.pointed()
        #expect(panel.view.rows.allSatisfy { !$0.highlighted }, "the pointer away from the rows left one highlighted")
        #expect(named("OpenCode")?.accessibilityPerformPress() == true)
        #expect(named("OpenCode")?.content.current == true && named("OpenCode")?.content.dimmed == true && panel.view.words.contains("Not installed in harbor"), "the kind that does not start was not chosen: \(panel.view.words)")
    }

    /// Someone else's workspace, by ⌥⌘T on its row: no list, the server's sentence and remedy, and
    /// Open Shell, which starts a new shell there. An owner gone: the sentence, no remedy (it
    /// names a command), and Close.
    @Test func whereNoAgentStartsForThePersonItSaysWhy() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-quay"])
        defer { window.orderOut(nil) }
        var opened: [String] = [], shells: [String] = []
        view.onOpen = { opened.append("\($0) \($1)") }
        view.onStart = { start, project, name in if start == nil { shells.append("\(project) \(name)") } }
        let panel = try await Self.open("quay", in: view)
        #expect(panel.view.rows.isEmpty && panel.view.primary == nil)
        #expect(panel.view.words == ["New session in quay", "quay is ana's workspace, so an agent starts in it only as ana, with ana's login.", "Open a shell in it, or start the agent in a workspace of your own.", "Open Shell"])
        try Self.press(panel.view.secondary)
        #expect(shells == ["harbor quay"] && opened.isEmpty && !panel.isOpen)
        let (gone, goneWindow, _) = try await Self.listed(["workspace-agents-pier-owner-gone"])
        defer { goneWindow.orderOut(nil) }
        let refused = try await Self.open("pier", in: gone)
        #expect(refused.view.words == ["New session in pier", "pier is ben's workspace, and ben is no longer active here, so no agent starts in it until the box's pass leaves it nobody's.", "Close"])
        try Self.press(refused.view.secondary)
        #expect(!refused.isOpen)
    }

    /// The route refused outright (a member's ⌥⌘T on someone else's row): its sentence, and Close.
    @Test func aRouteRefusedIsItsSentence() async throws {
        let (view, window, _) = try await Self.listed(["refusal-forbidden-not-assignee-agents"], person: WorkspacesViewTests.ana)
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        #expect(panel.view.rows.isEmpty && panel.view.primary == nil)
        #expect(panel.view.words == ["New session in dock", "Workspace 'dock' belongs to 'uday', not you.", "Ask uday to enter it, or have an admin do it.", "Close"], "\(panel.view.words)")
    }

    /// Where nothing starts for the person, the line in Sign in's place is said over the foot: why no
    /// key could be stored in crimson, a key stored in the secondary ink.
    @Test func overARefusalsFootAKeyNotStoredIsCrimson() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-quay"])
        defer { window.orderOut(nil) }
        let panel = try await Self.open("quay", in: view)
        let unread = StoreLogin.unread(.unreachable("refused"), address: "sail.standardapplied.com")
        for line in [NewSessionView.Line.unread(unread), .stored(try #require(Self.storedLines().first))] {
            panel.say(line)
            let label = try #require(WorkspacesViewTests.found(NSTextField.self, in: panel.view).first { $0.stringValue == line.said.words }, "\(line) is not said")
            let ink = label.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor ?? label.textColor
            let wanted = NSColor(line.said.failed ? Tint(Look.light.error) : Look.light.textSecondary)
            #expect(panel.view.rows.isEmpty && panel.view.secondary != nil && ink == wanted, "\(line) is drawn in \(String(describing: ink)), not \(wanted)")
        }
    }

    /// At the least window the panel spans what shows of the page less 8 pt on each side, under
    /// the row where its tallest choice fits there: never past the card, even where the section is
    /// laid out wider than the card shows.
    @Test func atTheLeastWindowThePanelSpansThePage() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"], width: WorkspacesViewTests.narrowestCard)
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: WorkspacesViewTests.narrowestCard, height: 700))
        let card = NSView(frame: try #require(window.contentView).frame)
        window.contentView = card
        view.frame = NSRect(x: 0, y: 0, width: WorkspacesViewTests.narrowestCard + 27, height: card.frame.height)
        card.addSubview(view)
        view.layoutSubtreeIfNeeded()
        #expect(view.project.narrow)
        let panel = try await Self.open("dock", in: view)
        let page = Self.shown(view.project, in: window), box = panel.popover.frame
        let row = try #require(view.project.rowFrame("dock").map { window.convertToScreen($0) })
        #expect(near(box.minX, page.minX + NewSessionPanel.inset) && near(box.maxX, page.maxX - NewSessionPanel.inset), "the panel is \(box) on what shows of the page \(page)")
        let content = window.convertToScreen(try #require(window.contentView).frame)
        #expect(box.minX >= content.minX + NewSessionPanel.inset - 0.5 && box.maxX <= content.maxX - NewSessionPanel.inset + 0.5, "the panel \(box) overhangs the window's content \(content)")
        #expect(near(box.maxY, row.minY - NewSessionPanel.gap))
    }

    /// What shows of the page is the page's own bounds as far as its ancestors show them: a card
    /// laid out wider than the page and cut by the window (the drive's `fi-least-codex-in-page` found
    /// the card 511 pt round a 444 pt page in a 508 pt window) does not widen the panel past the
    /// page less 8 pt. `visibleRect` alone reaches past the page's bounds to what the window shows.
    @Test func aCardWiderThanThePageWidensNotThePanel() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"], width: WorkspacesViewTests.narrowestCard)
        defer { window.orderOut(nil) }
        let width = WorkspacesViewTests.narrowestCard
        window.setContentSize(NSSize(width: width + 2, height: 700))
        let root = NSView(frame: NSRect(x: 0, y: 0, width: width + 2, height: 700)), card = NSView(frame: NSRect(x: 0, y: 0, width: width + 67, height: 700))
        window.contentView = root
        root.addSubview(card)
        view.frame = NSRect(x: 0, y: 0, width: width, height: 700)
        card.addSubview(view)
        view.layoutSubtreeIfNeeded()
        #expect(view.project.narrow)
        let panel = try await Self.open("dock", in: view)
        let page = window.convertToScreen(view.project.convert(view.project.bounds, to: nil)), box = panel.popover.frame
        #expect(near(box.minX, page.minX + NewSessionPanel.inset) && near(box.maxX, page.maxX - NewSessionPanel.inset), "the panel is \(box) on the page \(page)")
    }

    /// The box has one leading line, left to right and right to left: its title's label starts
    /// where its kinds' tiles do (``NewSessionView/padding`` is the rows' own inset).
    @Test(arguments: [false, true])
    func theTitleStartsWhereTheTilesDo(_ rightToLeft: Bool) async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        if rightToLeft {
            for each in [view.project] + WorkspacesViewTests.found(NSView.self, in: view.project) {
                each.userInterfaceLayoutDirection = .rightToLeft
            }
            view.project.list.reloadData()
        }
        let panel = try await Self.open("dock", in: view)
        let title = try #require(WorkspacesViewTests.found(NSTextField.self, in: panel.view).first { $0.stringValue.hasPrefix("New session in") }, "the box has no title")
        panel.view.layoutSubtreeIfNeeded()
        let rows = panel.view.kinds.rows
        try #require(!rows.isEmpty, "the box lists no kind")
        for row in rows {
            let lead = try #require(row.leadBox, "\(row.content.title) has no tile")
            let laid = rightToLeft ? NSRect(x: row.bounds.width - lead.maxX, y: lead.minY, width: lead.width, height: lead.height) : lead
            let tile = row.convert(laid, to: panel.view)
            let (titled, tiled) = rightToLeft ? (Double(title.frame.maxX) - NSTextField.labelPadding, Double(tile.maxX)) : (Double(title.frame.minX) + NSTextField.labelPadding, Double(tile.minX))
            #expect(abs(titled - tiled) < 0.5, "the title's words start at \(titled), a kind's tile at \(tiled)")
        }
    }

    /// Right to left the panel hangs from ⋯'s edge at the row's left, and its rows, bar and foot
    /// are mirrored.
    @Test func rightToLeftThePanelIsMirrored() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        for each in [view.project] + WorkspacesViewTests.found(NSView.self, in: view.project) {
            each.userInterfaceLayoutDirection = .rightToLeft
        }
        view.project.list.reloadData()
        let panel = try await Self.open("dock", in: view)
        let row = try #require(view.project.rowFrame("dock").map { window.convertToScreen($0) }), box = panel.popover.frame
        #expect(near(box.minX, row.minX + RowStyle.list.trailing), "the panel is \(box), the row \(row)")
        let first = try #require(panel.view.rows.first), width = panel.view.bounds.width
        #expect(first.userInterfaceLayoutDirection == .rightToLeft, "the row is not mirrored")
        let primary = try #require(panel.view.primary)
        #expect(primary.frame.midX < width / 2, "the primary is not at the leading edge right to left")
        #expect(panel.view.words.first == "New session in dock")
    }

    /// Three, seven and nine kinds (the most shown before typing narrows them, and past it), at the
    /// design's window and the least, the window at the top of the screen under the menu bar: the
    /// box, where the window server put it, stands in what shows of the page less 8 pt whichever
    /// row is chosen, its rows scrolling in what the title, the options and the foot leave, the
    /// chosen row whole in view; and its top stays where it opened as ↓ moves through every kind.
    /// The design's window and the least, each as wide and tall as its page draws.
    static let windows = [(1024 - Rail.width - 4, 684 - ShellApp.bandHeight), (WorkspacesViewTests.narrowestCard, Double(ShellApp.leastFrame.height) - ShellApp.bandHeight)]

    /// harbor listed with dock's harnesses answered as `answer`, `width` × `height`, the window at
    /// the top of the screen under the menu bar.
    static func atTheTop(_ answer: Exchange, width: Double, height: Double) async throws -> (WorkspacesView, KeyWindow) {
        let (view, window, _) = try await listed([], also: [answer], width: width)
        let screen = try #require(window.screen ?? NSScreen.main, "no screen to put the window on")
        window.setContentSize(NSSize(width: width, height: height))
        window.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX, y: screen.visibleFrame.maxY))
        view.layoutSubtreeIfNeeded()
        return (view, window)
    }

    /// What the window shows of `page`, measured apart from the panel's own measure: the page's
    /// bounds, cut by the window's content.
    static func shown(_ page: NSView, in window: NSWindow) -> NSRect {
        window.convertToScreen(page.convert(page.bounds, to: nil)).intersection(window.convertToScreen(window.contentLayoutRect))
    }

    /// What is wrong with `panel` as it stands, `said`: its box out of the page less 8 pt, its top
    /// not `top`, drawn other than it stands, or its chosen row not whole in view.
    static func misplaced(_ panel: NewSessionPanel, in view: WorkspacesView, top: Double, _ said: String) -> [String] {
        guard let window = view.window else { return ["\(said): no window"] }
        let page = Self.shown(view.project, in: window).insetBy(dx: NewSessionPanel.inset - 0.5, dy: NewSessionPanel.inset - 0.5)
        let box = panel.popover.frame, shown = panel.view.list.contentView.documentVisibleRect
        var faults: [String] = []
        if !page.contains(box) { faults.append("\(said): the box \(box) leaves the page \(page)") }
        if abs(box.maxY - top) > 0.5 { faults.append("\(said): its top moved from \(top) to \(box.maxY)") }
        let drawn = panel.view.height + 2 * Popover.padding
        if abs(box.height - drawn) > 0.5 { faults.append("\(said): the box is \(box.height) pt for \(drawn) pt drawn and padded") }
        guard let chosen = panel.view.rows.first(where: \.chosen) else { return faults + ["\(said): no row chosen"] }
        if !shown.insetBy(dx: -0.5, dy: -0.5).contains(chosen.frame) { faults.append("\(said): the chosen row at \(chosen.frame), the rows show \(shown) in their box \(panel.view.list.frame) of the list \(panel.view.kinds.frame), the box \(box) for \(drawn) pt drawn in the page \(page) at \(window.backingScaleFactor)x; the rows' clip \(panel.view.list.contentView.bounds) over \(panel.view.kinds.contentHeight) pt of rows") }
        return faults
    }

    @Test(arguments: [3, 7, 9])
    func thePanelStaysInThePageAndStillWhateverIsChosen(_ kinds: Int) async throws {
        let made = ["Pi", "OpenCode", "Gemini CLI", "Aider", "Goose", "Opal"].prefix(kinds - 3).map { Exchange.madeUpOffer($0) }
        let answer = try Exchange("workspace-agents-dock").offering(Array(made))
        for (width, height) in Self.windows {
            let (view, window) = try await Self.atTheTop(answer, width: width, height: height)
            defer { window.orderOut(nil) }
            let panel = try await Self.open("dock", in: view)
            let top = panel.popover.frame.maxY
            var faults: [String] = []
            for at in 1 ... kinds {
                if at > 1 { try Self.press(try Self.down(), in: window) }
                faults += Self.misplaced(panel, in: view, top: top, "row \(at) chosen")
            }
            for (key, at, name) in [(try Self.home(), 0, "Home"), (try Self.end(), kinds - 1, "End")] {
                try Self.press(key, in: window)
                if panel.view.rows.firstIndex(where: \.chosen) != at { faults.append("\(name) did not choose row \(at + 1)") }
                faults += Self.misplaced(panel, in: view, top: top, "after \(name)")
            }
            #expect(faults.isEmpty, "\(kinds) kinds at \(width) × \(height): \(faults.joined(separator: "\n"))")
        }
    }

    /// Everything that can show while the panel is open was measured as it opened, so its rows show
    /// as many as they did: a harness's help chosen by its mode that wraps past every other kind's,
    /// and a key stored there, its line said in the place of Sign in's words, the box as tall as it
    /// was, then every kind chosen under that line;
    /// at the design's window and the least (where the page holds a help two lines shorter), the
    /// window at the top of the screen. Its top stays and the box stays in the page.
    @Test func whatShowsWhileOpenShortensNoRows() async throws {
        for ((width, height), sentences) in zip(Self.windows, [3, 2]) {
            let answer = try Self.wordy(sentences)
            let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: answer.body))
            let (view, window) = try await Self.atTheTop(answer, width: width, height: height)
            defer { window.orderOut(nil) }
            let panel = try await Self.open("dock", in: view)
            let top = panel.popover.frame.maxY, rows = panel.view.list.frame.height
            var faults: [String] = []
            let check = { (said: String) in
                faults += Self.misplaced(panel, in: view, top: top, said)
                if abs(panel.view.list.frame.height - rows) > 0.5 { faults.append("\(said): the rows show \(panel.view.list.frame.height) pt of the \(rows) they opened with") }
            }
            try Self.mode("Auto", in: panel)
            check("Auto chosen")
            let tall = panel.view.height
            panel.show(.agents(agents), memory: ModeMemory(modes: ["claude-code": "auto"], ways: ["claude-code": .key]), stored: LoginSheetTests.notUsed, harness: "claude-code", inUse: false)
            #expect(panel.view.words.contains { $0.hasPrefix("Runs everything") } && panel.stored != nil, "\(panel.view.words)")
            #expect(near(panel.view.height, tall), "a key stored took the box from \(tall) pt to \(panel.view.height)")
            check("a key stored")
            for at in 2 ... 3 {
                try Self.press(try Self.down(), in: window)
                check("row \(at) chosen under the stored line")
            }
            #expect(faults.isEmpty, "at \(width) × \(height): \(faults.joined(separator: "\n"))")
        }
    }

    /// dock's answer with Claude Code's Auto said in `sentences` sentences, its words then wrapping
    /// past every other kind's.
    /// Learn more was measured as the panel opened: with what a person must do first said in as
    /// many sentences as wrap past every other look's slack, opening it at the design's window and
    /// the least keeps the box's top, the box in the page and the rows as they showed, unless the
    /// box already stands as high as the page lets it: there the page cannot hold that look whole,
    /// and only the rows give. Eight sentences sit at the edge of the least window's page, so which
    /// holds depends on the screen's text; twelve are more than it holds on any screen, and less than
    /// its rows can give.
    @Test(arguments: [8, 12]) func learnMoreOpenedWasMeasured(_ sentences: Int) async throws {
        let more = String(repeating: "First turn it on in ChatGPT's security settings. ", count: sentences)
        let answer = try Exchange("workspace-agents-dock-signed-out").altered(at: ["offered", 1, "sign_in", "more", 0, "text"], to: more)
        for (width, height) in Self.windows {
            let (view, window) = try await Self.atTheTop(answer, width: width, height: height)
            defer { window.orderOut(nil) }
            let panel = try await Self.open("dock", in: view)
            try Self.press(try Self.down(), in: window)
            let top = panel.popover.frame.maxY, rows = panel.view.list.frame.height, highest = try Self.highest(view, in: window)
            try Self.press(try #require(panel.view.learnMore, "no Learn more: \(panel.view.words)"))
            var faults = Self.misplaced(panel, in: view, top: top, "Learn more opened")
            if panel.view.learnMore != nil || !panel.view.words.contains(where: { $0.count > 200 }) { faults.append("Learn more opened nothing: \(panel.view.words)") }
            if abs(panel.view.list.frame.height - rows) > 0.5, top < highest - 0.5 { faults.append("the rows show \(panel.view.list.frame.height) pt of the \(rows) they opened with, the box's top at \(top) under the page's highest, \(highest)") }
            if sentences == 12, width == Self.windows[1].0, top < highest - 0.5 { faults.append("said in \(sentences) sentences, the box's top is \(top), not the page's highest, \(highest)") }
            #expect(faults.isEmpty, "\(sentences) sentences at \(width) × \(height): \(faults.joined(separator: "\n"))")
        }
    }

    /// As high as the panel's top may stand over `view`'s page: inside the page, and never so high
    /// that its shadow's room reaches over the screen's menu bar.
    static func highest(_ view: WorkspacesView, in window: NSWindow) throws -> Double {
        let screen = try #require(window.screen, "the window is on no screen")
        return min(Double(NewSessionPanel.shows(view.project, in: window).maxY) - NewSessionPanel.inset, Double(screen.visibleFrame.maxY) - Popover.room)
    }

    static func wordy(_ sentences: Int) throws -> Exchange {
        let words = String(repeating: "Runs everything, with a classifier reviewing each action first, and asks where it is unsure. ", count: sentences)
        return try Exchange("workspace-agents-dock").altered(at: ["offered", 0, "modes", 4, "about"], to: words)
    }

    /// With no room under the row, the panel hangs over it: its top placed by its tallest choice,
    /// Claude Code in Auto, whose words wrap past every other kind's, its foot 4 pt over the row,
    /// and kept there for a shorter one; a key stored, said in the place of Sign in's words, leaves
    /// the box as tall as it was. Its top is the same whichever mode is remembered: each was measured.
    @Test func withNoRoomUnderItsRowThePanelHangsOverIt() async throws {
        let rows = try WorkspacesReachTests.list((1 ... 30).map { ["name": String(format: "ws-%02d", $0), "instance": String(format: "harbor-ws-%02d", $0), "state": "running", "owner": "uday"] })
        let agents = Exchange(method: "GET", path: "/v1/projects/harbor/workspaces/ws-30/agents", status: 200, body: try Self.wordy(3).body)
        let (view, window, _) = try await Self.listed([], rows: rows, also: [agents], saying: "ws-30")
        defer { window.orderOut(nil) }
        let panel = try await Self.open("ws-30", in: view)
        let row = try #require(view.project.rowFrame("ws-30").map { window.convertToScreen($0) }), claude = panel.popover.frame
        #expect(claude.minY >= row.maxY + NewSessionPanel.gap - 0.5, "the panel is \(claude), the row \(row)")
        try Self.press(try Self.down(), in: window)
        let codex = panel.popover.frame
        try Self.press(try Self.up(), in: window)
        try Self.mode("Auto", in: panel)
        let auto = panel.popover.frame
        #expect(near(auto.minY, row.maxY + NewSessionPanel.gap) && near(codex.maxY, claude.maxY) && near(auto.maxY, claude.maxY), "the panel is \(auto) in Auto, \(codex) with Codex CLI chosen, \(claude) with Claude Code, the row \(row)")
        let decoded = try Endpoint.agents(workspace: "ws-30", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: agents.body))
        panel.show(.agents(decoded), memory: ModeMemory(modes: ["claude-code": "auto"], ways: ["claude-code": .key]), stored: LoginSheetTests.notUsed, harness: "claude-code", inUse: false)
        let faults = Self.misplaced(panel, in: view, top: claude.maxY, "a key stored")
        #expect(faults.isEmpty && near(panel.popover.frame.minY, auto.minY), "a key stored moved the box to \(panel.popover.frame) from \(auto): \(faults.joined(separator: "\n"))")
        for mode in try #require(decoded.offered.first).modes.map(\.mode) {
            panel.close()
            view.memory = ModeMemory(modes: ["claude-code": mode])
            let again = try await Self.open("ws-30", in: view)
            #expect(near(again.popover.frame.maxY, claude.maxY), "remembering \(mode) placed its top at \(again.popover.frame.maxY), not \(claude.maxY)")
        }
    }

    /// A key stored is said for the kind and the way in it was stored for: another kind or way
    /// chosen takes the line away, and that kind's own Sign in words show again.
    @Test func theStoredLineGoesWithAnotherKindOrWay() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: try Exchange("workspace-agents-dock").body))
        let panel = try await Self.open("dock", in: view)
        let store = { panel.show(.agents(agents), memory: ModeMemory(modes: [:], ways: ["claude-code": .key]), stored: Self.storedLine, harness: "claude-code", inUse: true) }
        let onAccount = "Sign in with Claude when it starts."
        store()
        #expect(panel.view.words.contains(Self.storedLine) && !panel.view.words.contains(onAccount), "\(panel.view.words)")
        try Self.press(try Self.down(), in: window)
        let codex = try #require(NewSessionWords.signInHelp(agents.offered[1], way: .signIn))
        #expect(panel.line == nil && !panel.view.words.contains(Self.storedLine) && panel.view.words.contains(codex), "Codex CLI chosen: \(panel.view.words)")
        try Self.press(try Self.up(), in: window)
        #expect(panel.line == nil && !panel.view.words.contains(Self.storedLine) && !panel.view.words.contains(onAccount), "back on Claude Code: \(panel.view.words)")
        store()
        let ways = try NewSessionPanelTests.listed(panel.view.signIn, in: panel)
        try NewSessionPanelTests.choose(try #require(ways.first).content.title, from: panel.view.signIn, in: panel)
        #expect(panel.line == nil && !panel.view.words.contains(Self.storedLine) && panel.view.words.contains(onAccount), "the account chosen: \(panel.view.words)")
    }

    /// A line too long for one line, a key of the longest name a person may give, Sail's address
    /// unreachable, a server's refusal, wraps whole under Sign in, at 388 pt and at the least window,
    /// where the workspace holds the sign-in as where it does not: never cut, and never reaching the
    /// foot. The measure ``everyModeAndSignInSaysItInOneLine()`` holds `StoreLogin`'s lines to finds
    /// the longest key's line not taken by Start longer than one line, as it would any longer line.
    /// A stored key's line is in the secondary ink; one that says why none was stored, in crimson.
    @Test func aLongLineUnderSignInWrapsWhole() async throws {
        let long = try Self.storedLines([String(repeating: "k", count: 32)]), notUsed = try #require(long.last)
        let lines: [NewSessionView.Line] = long.map(NewSessionView.Line.stored) + [
            .unread(StoreLogin.unread(.unreachable("refused"), address: "sail.standardapplied.com")),
            .unread(String(repeating: "The server says more of why nothing was stored. ", count: 6)),
        ]
        var faults: [String] = [], wrapped = Set<String>()
        for golden in ["workspace-agents-dock", "workspace-agents-dock-signed-in"] {
            for (width, height) in Self.windows {
                let answer = try Exchange(golden)
                let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: answer.body))
                let (view, window) = try await Self.atTheTop(answer, width: width, height: height)
                defer { window.orderOut(nil) }
                let panel = try await Self.open("dock", in: view)
                for line in lines {
                    let words = line.said.words
                    switch line {
                    case .unread: panel.say(line)
                    case .stored: panel.show(.agents(agents), memory: ModeMemory(modes: [:], ways: ["claude-code": .key]), stored: words, harness: "claude-code", inUse: true)
                    }
                    let at = "\(golden) at \(width) pt, \(words.prefix(24))"
                    guard let label = WorkspacesViewTests.found(NSTextField.self, in: panel.view).first(where: { $0.stringValue == words }), let primary = panel.view.primary else {
                        faults.append("\(at): not shown"); continue
                    }
                    let needs = NewSessionView.height(of: label, width: Double(label.frame.width)), foot = Double(panel.view.convert(primary.bounds, from: primary).minY)
                    if needs > Double(label.frame.height) + 0.5 { faults.append("\(at): cut, \(needs) pt in \(label.frame.height)") }
                    if Double(label.frame.maxY) > foot - 14 { faults.append("\(at): reaches \(label.frame.maxY) pt, the foot at \(foot)") }
                    if needs > NewSessionView.about + 0.5 { wrapped.insert(words) }
                    let ink = label.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor ?? label.textColor
                    let wanted = NSColor(line.said.failed ? Tint(Look.light.error) : Look.light.textSecondary)
                    if ink != wanted { faults.append("\(at): drawn in \(String(describing: ink)), not \(wanted)") }
                }
            }
        }
        #expect(faults.isEmpty, "\(faults.joined(separator: "\n"))")
        #expect(wrapped.contains(notUsed), "“\(notUsed)” passed for one line")
    }

    /// Where its tallest kind fits neither under its row nor over it (dock in the design's 1024 × 684
    /// window, with the three kinds of the drive's `a1-new-session`, Claude Code's Auto said in as
    /// few sentences as make it too tall to hang under dock), the panel covers the row whole, its top
    /// at the row's top edge, so none of the row's actions shows half under it. At the least window,
    /// where even that leaves the page, it stands as high as the page needs: over the row's top
    /// edge, the row still whole under it.
    @Test func withNoRoomUnderOrOverItsRowThePanelCoversItWhole() async throws {
        for (at, (width, height)) in Self.windows.enumerated() {
            var opened: (WorkspacesView, KeyWindow, NewSessionPanel, NSRect)?
            for sentences in 0 ... 8 where opened == nil {
                let (view, window) = try await Self.atTheTop(sentences == 0 ? try Exchange("workspace-agents-dock") : try Self.wordy(sentences), width: width, height: height)
                let panel = try await Self.open("dock", in: view)
                let row = try #require(view.project.rowFrame("dock").map { window.convertToScreen($0) })
                if near(panel.popover.frame.maxY, row.minY - NewSessionPanel.gap) { window.orderOut(nil) } else { opened = (view, window, panel, row) }
            }
            let (view, window, panel, row) = try #require(opened, "at \(width) × \(height) the panel hangs under dock however tall it is")
            defer { window.orderOut(nil) }
            let box = panel.popover.frame
            let page = Self.shown(view.project, in: window).insetBy(dx: NewSessionPanel.inset - 0.5, dy: NewSessionPanel.inset - 0.5)
            #expect(box.minY < row.minY && page.contains(box), "at \(width) × \(height) the panel \(box) hangs under dock \(row), or leaves the page \(page)")
            if at == 0 {
                #expect(near(box.maxY, row.maxY), "at \(width) × \(height) the panel's top \(box.maxY) is not dock's top edge \(row.maxY)")
            } else {
                #expect(box.maxY >= row.maxY - 0.5, "at \(width) × \(height) the panel's top \(box.maxY) cuts through dock \(row)")
            }
        }
    }

    /// The panel follows its row or closes: the list scrolled, or drawn again with its row gone or
    /// stopped by someone else, it closes, never floating over another row while Start acts on dock.
    @Test func thePanelFollowsItsRowOrCloses() async throws {
        let many = try WorkspacesReachTests.list([["name": "dock", "instance": "harbor-dock", "state": "running", "owner": "uday"]] + (1 ... 30).map { ["name": String(format: "ws-%02d", $0), "instance": String(format: "harbor-ws-%02d", $0), "state": "running", "owner": "uday"] })
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"], rows: many, saying: "ws-30")
        defer { window.orderOut(nil) }
        _ = try await Self.open("dock", in: view)
        let clip = try #require(view.project.listScroll?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: 40))
        view.project.listScroll?.reflectScrolledClipView(clip)
        #expect(!view.newSession.isOpen, "the list scrolled under the panel and it stayed")
        for (name, rows) in [("gone", [["name": "pier", "instance": "harbor-pier", "state": "stopped", "owner": "uday"]]), ("stopped by ana", [["name": "dock", "instance": "harbor-dock", "state": "stopped", "owner": "uday"]])] {
            let (shown, shownWindow, _) = try await Self.listed(["workspace-agents-dock"])
            defer { shownWindow.orderOut(nil) }
            _ = try await Self.open("dock", in: shown)
            shown.client = SailClient(transport: RecordedServer([try Exchange("projects"), try WorkspacesReachTests.list(rows)]), token: "tok")
            await shown.refresh()
            #expect(await RunnerTabTests.until { !shown.newSession.isOpen }, "dock \(name) and the panel stayed")
        }
        let (same, sameWindow, server) = try await Self.listed(["workspace-agents-dock"])
        defer { sameWindow.orderOut(nil) }
        _ = try await Self.open("dock", in: same)
        let before = await server.requests.count
        await same.refresh()
        #expect(await RunnerTabTests.until { !same.busy } && same.newSession.isOpen, "a listing that left dock where it was closed the panel")
        let after = await server.requests.count
        #expect(after > before, "the refresh asked nothing")
    }

    /// A closed panel's keys do nothing, and a list not shown takes no key: a Return after Start,
    /// with the section left, never presses the list's Open.
    @Test func aClosedPanelAndAHiddenListTakeNoKeys() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        var started = 0, opened = 0
        view.onStart = { _, _, _ in started += 1 }
        view.onOpen = { _, _ in opened += 1 }
        _ = try await Self.open("dock", in: view)
        let keys = try #require(window.firstResponder as? NewSessionKeys)
        try Self.press(try Self.escape(), in: window)
        keys.keyDown(with: try Self.returnKey())
        #expect(started == 0 && opened == 0, "a closed panel's keys started an agent or opened dock")
        view.isHidden = true
        view.project.list.keyDown(with: try Self.returnKey())
        #expect(opened == 0, "a hidden list's Return opened dock")
    }

    /// The panel closes when its section goes, another project is chosen, or the window is resized.
    @Test func thePanelGoesWithItsPlace() async throws {
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"])
        defer { window.orderOut(nil) }
        _ = try await Self.open("dock", in: view)
        view.isHidden = true
        #expect(!view.newSession.isOpen, "hiding the section left it open")
        view.isHidden = false
        _ = try await Self.open("dock", in: view)
        window.setContentSize(NSSize(width: 1100, height: 640))
        #expect(!view.newSession.isOpen, "a resize left it open")
    }

    /// What a person's starts remember outlives the app: kept in the defaults and read back by
    /// the next shell into its Workspaces section for whoever it signs in as.
    @Test func theStartsAreKeptBetweenLaunches() throws {
        let defaults = ReattachTests.defaults()
        let kept = ModeMemory(modes: ["claude-code": "plan"], ways: ["claude-code": .key], last: AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan"))
        #expect(ModeMemory.stored(in: defaults, for: WorkspacesViewTests.uday) == ModeMemory())
        kept.store(in: defaults, for: WorkspacesViewTests.uday)
        #expect(ModeMemory.stored(in: defaults, for: WorkspacesViewTests.uday) == kept)
        let shell = try ShellApp(fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in SoftwarePasskey(file: FileManager.default.temporaryDirectory.appending(path: "sail-a1-\(UUID().uuidString).json")) }, defaults: defaults)
        shell.workspaces.person = WorkspacesViewTests.uday
        #expect(shell.workspaces.memory == kept)
        defaults.set(Data("not a memory".utf8), forKey: ModeMemory.key(for: WorkspacesViewTests.uday))
        #expect(ModeMemory.stored(in: defaults, for: WorkspacesViewTests.uday) == ModeMemory(), "an unreadable memory is not read as nothing")
    }

    // MARK: Look, reach and calm

    /// The page's six kinds: dock's two, then Pi, OpenCode not installed, Gemini CLI and the Shell.
    static func sixKinds() throws -> Exchange {
        try Exchange("workspace-agents-dock").offering([Exchange.madeUpOffer("Pi"), Exchange.madeUpOffer("OpenCode", unavailable: "Not installed in harbor"), Exchange.madeUpOffer("Gemini CLI")])
    }

    /// Every scene the panel draws: each harness of dock chosen, a key just stored, dock holding its
    /// sign-ins, no key, not installed, stopped, someone else's, an owner gone, and six kinds.
    static func scenes() throws -> [(name: String, answer: Exchange, row: String, choices: Int)] {
        try [
            ("workspace-agents-dock", "dock", 3), ("workspace-agents-dock-signed-in", "dock", 2), ("workspace-agents-dock-no-login", "dock", 1),
            ("workspace-agents-dock-not-installed", "dock", 2),
            ("workspace-agents-pier", "pier", 1), ("workspace-agents-quay", "quay", 0), ("workspace-agents-pier-owner-gone", "pier", 0),
        ].map { ($0.0, try Exchange($0.0), $0.1, $0.2) } + [("six kinds", try sixKinds(), "dock", 6)]
    }

    /// Each scene at `width`, each of its first `choices` rows chosen in turn, handed to `check`.
    static func eachScene(width: Double, look: Look = .light, rightToLeft: Bool = false, _ check: (String, NewSessionPanel, KeyWindow) throws -> Void) async throws {
        for scene in try scenes() {
            let (view, window, _) = try await listed([], also: [scene.answer], width: width, look: look)
            defer { window.orderOut(nil) }
            if rightToLeft {
                for each in [view.project] + WorkspacesViewTests.found(NSView.self, in: view.project) {
                    each.userInterfaceLayoutDirection = .rightToLeft
                }
            }
            let panel = try await open(scene.row, in: view)
            for at in 0 ..< max(scene.choices, 1) {
                if at > 0 { try press(try down(), in: window) }
                try check("\(scene.name), row \(at + 1) chosen", panel, window)
            }
            if scene.name == "workspace-agents-dock" {
                let agents = try Endpoint.agents(workspace: "dock", project: "harbor").decode(HTTPResponse(status: 200, headers: [:], body: scene.answer.body))
                var chose = ModeMemory()
                chose.choose(.key, for: "claude-code")
                panel.show(.agents(agents), memory: chose, stored: Self.storedLine, harness: "claude-code", inUse: true)
                try check("\(scene.name), a key just stored", panel, window)
            }
        }
    }

    /// Nothing the panel shows is out of reach at any width the frames draw, the least included,
    /// left to right and right to left: nothing outside its parent, squeezed, overlapping, clipped
    /// or cut without an ellipsis, and every button and row taking a click across its face.
    @Test(arguments: 0 ..< 5)
    func nothingInThePanelIsOutOfReach(_ index: Int) async throws {
        let width = WorkspacesReachTests.widths[index].section
        var faults: [String] = []
        for rightToLeft in [false, true] {
            try await Self.eachScene(width: width, rightToLeft: rightToLeft) { scene, panel, _ in
                let root = try #require(panel.popover.panel.contentView)
                faults += WorkspacesReachTests.outOfReach(in: root).map { "\(scene) at \(width) pt\(rightToLeft ? " right to left" : ""): \($0)" }
                faults += panel.view.rows.compactMap { WorkspacesReachTests.missesAClick($0).map { "\(scene): a row: \($0)" } }
            }
        }
        #expect(faults.isEmpty, "\(faults.count) faults, the first: \(faults.prefix(30).joined(separator: "\n"))")
    }

    /// The person's own rows with the longest name the server allows, each chosen, + beside ⋯, at
    /// every width the frames draw: nothing out of reach.
    @Test(arguments: 0 ..< 5)
    func ownRowsWithTheirPlusAreInReach(_ index: Int) async throws {
        let width = WorkspacesReachTests.widths[index].section
        let rows = try WorkspacesReachTests.list([
            ["name": "dock", "instance": "harbor-dock", "state": "running", "owner": "uday"],
            ["name": WorkspacesReachTests.long, "instance": "harbor-\(WorkspacesReachTests.long)", "state": "stopped", "owner": "uday"],
            ["name": "quay", "instance": "harbor-quay", "state": "running", "owner": "ana"],
        ])
        let (view, window, _) = try await Self.listed([], rows: rows, width: width)
        defer { window.orderOut(nil) }
        view.memory = ModeMemory(modes: [:], last: Self.claude)
        window.makeFirstResponder(view.project.list)
        var faults: [String] = []
        for id in WorkspacesReachTests.ids(view.project.list) {
            view.project.list.choose(id)
            faults += WorkspacesReachTests.outOfReach(in: view).map { "\(id.prefix(12)) chosen at \(width) pt: \($0)" }
        }
        #expect(faults.isEmpty, "\(faults.count) faults, the first: \(faults.prefix(30).joined(separator: "\n"))")
    }

    /// What the panel shows takes a click in the turn it opens and each time it is drawn again,
    /// before any display pass: its rows, the mode's and Sign in's pop-ups and its button.
    @Test func whatThePanelShowsTakesAClickAtOnce() async throws {
        var faults: [String] = []
        try await Self.eachScene(width: 1000) { scene, panel, _ in
            let controls: [NSView] = panel.view.rows + [panel.view.primary, panel.view.secondary, panel.view.modes, panel.view.signIn].compactMap { $0 }
            faults += controls.compactMap { WorkspacesReachTests.missesAClick($0).map { "\(scene): \($0)" } }
        }
        #expect(faults.isEmpty, "\(faults.count) faults: \(faults.joined(separator: "\n"))")
    }

    /// Calm, in both looks: the panel's one accent fill is its primary, none where nothing starts;
    /// its one accent line, once a key is stored, the primary's halo (the chosen row's check is
    /// ink); the chosen row on its one chosen tile; no tint, no other grey; and the page under it
    /// draws no more than before it opened.
    @Test(arguments: [Look.light, .dark])
    func thePanelIsCalm(_ look: Look) async throws {
        var faults: [String] = []
        try await Self.eachScene(width: 1000, look: look) { scene, panel, _ in
            let count = CalmTests.Count(marks(in: panel.view))
            let primary = panel.view.primary == nil ? 0 : 1, halo = panel.view.primary?.holdsKeys == true ? 1 : 0
            let tiles = panel.view.rows.contains(where: \.chosen) ? 1 : 0, lines = halo
            let hovered = panel.view.rows.filter { $0.highlighted && !$0.chosen }.map { Double($0.bounds.width * $0.bounds.height) }.reduce(0, +)
            if count.fill != primary || count.line != lines || count.chosen != tiles || count.tint != 0 || count.neutral != hovered || count.error != 0 {
                faults.append("\(scene): \(count), wanted \(primary) fills, \(lines) lines and \(tiles) chosen tiles")
            }
        }
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"], look: look)
        defer { window.orderOut(nil) }
        let open = { () throws -> SailButton? in
            let index = try #require(view.project.list.entries.firstIndex { if case let .item(item) = $0 { item.id == "dock" } else { false } })
            let row = try #require(view.project.list.rowView(atRow: index, makeIfNecessary: true))
            return WorkspacesViewTests.found(SailButton.self, in: row).first { $0.title == "Open" }
        }
        _ = try await Self.open("dock", in: view)
        view.layoutSubtreeIfNeeded()
        let shown = CalmTests.Count(marks(in: window))
        #expect(shown.fill == 1 && shown.tint == 0 && shown.neutral == 0, "the window with the panel open draws \(shown): one primary on screen")
        #expect(try open()?.kind == .secondary, "the chosen row's Open stays primary under the panel")
        try Self.press(try Self.escape(), in: window)
        #expect(try open()?.kind == .primary, "the chosen row's Open is not primary again once the panel closed")
        #expect(CalmTests.Count(marks(in: window)).fill == 1)
        #expect(faults.isEmpty, "\(faults.joined(separator: "\n"))")
    }

    /// The floating box casts its shadow whole, rounded as its card is: in every look the shadow's
    /// reach fits the panel's room, so the window's edge never cuts it into a square band; each
    /// layer's blur stays inside the window; and no square corner of shadow stands past the card's
    /// rounded one. For the New Session panel and the user menu, which share the popover. The pixels
    /// of both, on screen, are the drive's (`newSessionShadowWhole`).
    @Test(arguments: [Look.light, .dark])
    func theFloatingBoxCastsItsShadowWhole(_ look: Look) async throws {
        #expect(Popover.room == 62, "the room is \(Popover.room) pt, the floating shadow reaches \(Look.Shadow.floating.reach) pt")
        let (view, window, _) = try await Self.listed(["workspace-agents-dock"], look: look)
        defer { window.orderOut(nil) }
        let panel = try await Self.open("dock", in: view)
        var faults = try Self.shadowCut(panel.popover, radius: Look.Corner.panel).map { "the New Session panel: \($0)" }
        let shell = try UserMenuTests.shell(look)
        defer { shell.window.orderOut(nil) }
        try UserMenuTests.open(shell, UserMenuTests.uday)
        faults += try Self.shadowCut(shell.userMenu.popover, radius: Look.Corner.panel).map { "the user menu: \($0)" }
        shell.userMenu.close()
        #expect(faults.isEmpty, "\(faults.joined(separator: "\n"))")
    }

    /// How `popover`'s shadow is cut or squared: a layer whose blurred, offset path leaves the window,
    /// or a path that holds `card`'s own corner, which its `radius` rounds away.
    static func shadowCut(_ popover: Popover, radius: Double) throws -> [String] {
        let host = try #require(popover.panel.contentView), card = try #require(host.subviews.last)
        host.layoutSubtreeIfNeeded()
        let shadow = try #require(card.subviews.compactMap { $0 as? ShadowView }.first)
        #expect(near(card.convert(shadow.frame, to: host), card.frame), "the shadow is cast by \(shadow.frame), not the card's \(card.frame)")
        var faults: [String] = []
        for cast in shadow.cast {
            let path = try #require(cast.shadowPath)
            let reach = 2 * Double(cast.shadowRadius)
            let extent = path.boundingBox.offsetBy(dx: cast.shadowOffset.width, dy: cast.shadowOffset.height).insetBy(dx: -reach, dy: -reach)
            let inHost = host.convert(extent, from: shadow)
            if !host.bounds.insetBy(dx: -0.5, dy: -0.5).contains(inHost) { faults.append("a shadow layer reaches \(inHost), out of the window's \(host.bounds)") }
            let corner = CGPoint(x: path.boundingBox.minX + 0.5, y: path.boundingBox.minY + 0.5)
            if path.contains(corner) { faults.append("a shadow layer's path is square at \(corner); the card's corners are \(radius) pt round") }
        }
        if shadow.cast.isEmpty { faults.append("no shadow is cast") }
        return faults
    }

    /// A change of look while it shows reaches everything in it, at every width.
    @Test func aChangeOfLookReachesEverythingThePanelShows() async throws {
        var kept: [String] = []
        for (width, _) in WorkspacesReachTests.widths {
            try await Self.eachScene(width: width) { scene, panel, window in
                guard let view = window.contentView as? WorkspacesView else { return }
                view.look = .dark
                kept += WorkspacesViewTests.keptLightAnywhere(view).map { "\(scene) at \(width) pt: \($0)" }
                view.look = .light
            }
        }
        #expect(kept.isEmpty, "\(kept.prefix(20).joined(separator: "\n"))")
    }
}

extension MenuRow {
    /// It is the value in force.
    var chosen: Bool {
        content.current == true
    }
}
