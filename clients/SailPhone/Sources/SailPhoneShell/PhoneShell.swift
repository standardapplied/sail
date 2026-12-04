import SailAPI
import SailChat
import SailDesign
import SailRenderer
import SailTerminal
import SailTouch
import SailWorkbench
import UIKit

/// The app under its window: who is signed in decides what the window shows. No one, first run;
/// someone, or a session held and still being checked at a launch, Workspaces and Sessions, a tab
/// each. It wires the kit's flow, steps, desks and chat readers to the screens and decides nothing
/// else.
@MainActor
public final class PhoneShell {
    public let window: UIWindow
    public let flow: AccountFlow
    public let steps: WelcomeFlow
    public let desk: WorkspacesDesk
    public let sessionsDesk = SessionsDesk()
    public let readers: ChatReaders
    public private(set) var firstRun: FirstRunScreen?
    public private(set) var workspaces: WorkspacesScreen?
    public private(set) var sessions: SessionsScreen?
    /// The chat in front, while one is.
    public private(set) weak var chat: ChatScreen?
    /// The terminal in front, while one is.
    public private(set) weak var terminal: TerminalScreen?
    /// Every terminal screen there is: the one owner of the connections they hold, ended with the
    /// root they stand in.
    private let terminals = NSHashTable<TerminalScreen>.weakObjects()
    public private(set) var account: AccountSheet?
    /// The workspace's sessions, in a sheet, while a chat's or a terminal's title has them up.
    public private(set) weak var switcher: PickerSheet?
    /// New Session, in a sheet, while a workspace's page or the switcher has it up.
    public private(set) weak var newSession: NewSessionSheet?
    /// What the person typed and did not send, by chat, while they are signed in.
    public let drafts: ChatDrafts
    /// The check of the session held at a launch: what a drive awaits.
    public private(set) var checking: Task<Void, Never>?
    /// The switcher's New Chat or New Session, while its workspace's agents are asked: what a drive awaits.
    public private(set) var asking: Task<Void, Never>?

    private let device: Device
    private let type: TouchType
    private let fonts: TerminalFonts
    private let open: OpenProjects
    private let defaults: UserDefaults

    public init(window: UIWindow, account: Account, defaults: UserDefaults, on device: Device, type: TouchType, fonts: TerminalFonts, readers: ChatReaders = ChatReaders()) {
        self.window = window
        self.readers = readers
        self.device = device
        self.type = type
        self.fonts = fonts
        open = OpenProjects(defaults)
        self.defaults = defaults
        drafts = ChatDrafts(defaults)
        flow = AccountFlow(account: account, memory: SignInMemory(defaults))
        steps = WelcomeFlow(flow: flow, on: device)
        desk = WorkspacesDesk(model: WorkspacesModel(person: WorkspacesModel.Person(nil), on: device))
        flow.onStanding = { [unowned self] signedIn, byAPerson in standing(signedIn, byAPerson: byAPerson) }
        flow.onChecked = { [unowned self] answer, endedOn in steps.checked(answer, endedOn: endedOn) }
        desk.onExpanded = { [weak self] names in
            guard let self else { return }
            open.keep(names, of: desk.model.person)
        }
    }

    /// The launch: straight to Workspaces while a session held is checked, else first run.
    public func start() {
        window.tintColor = .ground { $0.accent }
        if flow.holdsASession() {
            showWorkspaces()
            checking = Task { await flow.refresh() }
        } else {
            showFirstRun()
        }
        window.makeKeyAndVisible()
    }

    /// Back in front: who is signed in is asked again, and the lists with it; the chat in front
    /// reads on from the last item it took, so it is whole and nothing in it is twice: at once,
    /// and again once the session is confirmed, which makes the readers anew. The terminal in
    /// front proves its connection, which iOS may have closed while the app was away.
    public func activated() {
        guard flow.standing != nil else { return }
        chat?.follow()
        terminal?.reconnect()
        checking = Task {
            await flow.refresh()
            guard flow.standing != nil else { return }
            desk.askProjects()
            sessionsDesk.ask()
        }
    }

    /// The network changed and reaches somewhere: the terminal in front tries now, not after its wait.
    public func reached() {
        terminal?.reconnect()
    }

    private func standing(_ signedIn: SignedIn?, byAPerson: Bool) {
        guard let signedIn else { return signedOut() }
        let person = WorkspacesModel.Person(signedIn)
        if person.handle != desk.model.person.handle || person.controlPlane != desk.model.person.controlPlane {
            desk.era += 1
            desk.model = WorkspacesModel(person: person, on: device, expanded: open.last(of: person))
        } else {
            desk.model.person = person
        }
        desk.client = flow.client()
        sessionsDesk.client = desk.client
        sessionsDesk.handle = person.handle
        readers.signedIn(desk.client)
        chat?.follow()
        if workspaces == nil { showWorkspaces() }
        let initial = flow.menuContent.name.first.map { String($0).uppercased() }
        workspaces?.show(person: initial)
        sessions?.show(person: initial)
        desk.askProjects()
        sessionsDesk.ask()
        if byAPerson { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    /// No one is signed in: the session's client and the list go with them, and no answer was kept
    /// (the kit's transports are ephemeral). What the device's memory keeps is the Mac's own: the
    /// address and the name for Welcome back, and which projects the person left open.
    private func signedOut() {
        desk.era += 1
        desk.client = nil
        desk.model = WorkspacesModel(person: WorkspacesModel.Person(nil), on: device)
        sessionsDesk.reset()
        drafts.forget()
        readers.signedIn(nil)
        account = nil
        workspaces = nil
        sessions = nil
        guard let under = window.rootViewController, under.presentedViewController != nil else { return showSignedOut() }
        under.dismiss(animated: false) { [self] in showSignedOut() }
    }

    /// First run again, once nothing is over the window: a root changed under a sheet leaves the
    /// sheet's dimming over the new one, where it takes every tap.
    private func showSignedOut() {
        showFirstRun()
        steps.reset()
    }

    private func showFirstRun() {
        let screen = FirstRunScreen(steps: steps, type: type)
        firstRun = screen
        root(screen)
    }

    /// `screen` is what the window shows from now on. A terminal in the root it replaces is never
    /// popped, so nothing else would close its connection: a phone no one is signed in on would
    /// stay attached to the runner.
    private func root(_ screen: UIViewController) {
        terminals.allObjects.forEach { $0.end() }
        terminals.removeAllObjects()
        window.rootViewController = screen
    }

    private func showWorkspaces() {
        let screen = WorkspacesScreen(desk: desk, type: type)
        screen.onAccount = { [unowned self] in showAccount() }
        screen.onRefused = { [unowned self] in activated() }
        screen.onOpen = { [unowned self, unowned screen] line in open(line, over: screen) }
        screen.onNewChat = { [unowned self, weak screen] place in
            guard let screen else { return nil }
            return await newChat(in: place, over: screen)
        }
        screen.onNewSession = { [unowned self] place, page in await askNewSession(in: place, over: page) }
        let all = SessionsScreen(desk: sessionsDesk, type: type)
        all.onAccount = { [unowned self] in showAccount() }
        all.onOpen = { [unowned self, unowned all] line in open(line, over: all) }
        firstRun = nil
        workspaces = screen
        sessions = all
        root(TouchBar.tabs([
            (TouchBar.stack(screen, type: type), WorkspacesScreen.title, .symbol(WorkspacesScreen.symbol)), (TouchBar.stack(all, type: type), SessionsScreen.title, .drawn(.chatOverTerminal)),
        ]))
    }

    /// Pushes the chat or the terminal `line` lists onto the stack `screen` heads, unless a session
    /// heads it already: a second tap that lands before the first one's screen covers the row
    /// opens nothing more, so a session is not attached twice.
    private func open(_ line: SessionLine, over screen: UIViewController) {
        guard let stack = screen.navigationController, stack.topViewController.map(Self.isASession) != true, let next = self.screen(of: line) else { return }
        stack.pushViewController(next, animated: true)
    }

    /// The screen of the session `line` lists: its chat, or its terminal.
    private func screen(of line: SessionLine) -> UIViewController? {
        guard let listed = line.chat else { return terminal(line.id, named: line.name, in: line.place, start: .attach) }
        return chat(line.id, named: line.name, in: line.place, with: listed.agent.start.opened(as: .chat))
    }

    /// The screen of terminal `session` in `place`, one that runs or one `start` opens, reached as
    /// whoever is signed in at each ticket: never as someone who signed out since. None where the
    /// renderer cannot start.
    private func terminal(_ session: String, named name: String, in place: Place, start: TerminalScreen.Start) -> TerminalScreen? {
        let handle = desk.model.person.handle
        let tickets = SignedInTickets(for: handle) { [flow] in flow.client().map { (handle, $0) } }
        guard let terminal = try? TerminalScreen(session: session, name: name, place: place, start: start, tickets: tickets, person: handle, on: device, fonts: fonts, type: type) else {
            return nil
        }
        terminal.onSwitch = { [unowned self, unowned terminal] in showSessions(of: terminal, in: terminal.place, showing: terminal.session) }
        terminal.onStarted = { [unowned self] in sessionsDesk.ask() }
        self.terminal = terminal
        terminals.add(terminal)
        TouchBar.pushed(terminal)
        return terminal
    }

    /// The screen of chat `id` in `place`, a new chat where nil, holding the words left in it;
    /// where a send gave them back while the chat was away, it says they were not sent. The
    /// chat's draft is kept by its conversation's id, not by its screen: a send that ends after
    /// the screen has gone still has where to put its words.
    private func chat(_ id: String?, named name: String, in place: Place, with agent: AgentStart) -> ChatScreen {
        let person = desk.model.person, left = id.flatMap { drafts.draft(of: $0, for: person) }
        let chat = ChatScreen(
            chat: id, name: name, place: place, agent: agent, draft: left?.words ?? "", person: person.handle, client: { [flow] in flow.client() },
            readers: readers, on: device, type: type
        )
        let conversation = chat.conversation
        if let left, !left.notSent.isEmpty { conversation.notSent(because: left.reason) }
        chat.onDraft = { [drafts, weak conversation] words in
            guard let id = conversation?.chat else { return }
            drafts.keep(words, of: id, for: person)
        }
        conversation.onLeft = { [drafts, weak conversation] words, reason in
            guard let id = conversation?.chat else { return }
            drafts.giveBack(words, because: reason, to: id, for: person)
        }
        chat.onSwitch = { [unowned self, unowned chat] in showSessions(of: chat, in: chat.conversation.place, showing: chat.conversation.chat) }
        chat.onActed = { [unowned self] in sessionsDesk.ask() }
        self.chat = chat
        TouchBar.pushed(chat)
        return chat
    }

    /// A new chat in `place` with the agent its workspace chats with, pushed onto the stack
    /// `screen` is on, in `screen`'s place where that is a chat; why not, in words, where none
    /// opens. The workspace's agents are asked first: if the person left `screen` meanwhile the
    /// answer is dropped, since a chat opening over wherever they went would be one they did not
    /// ask for there, and nothing was opened on the server yet.
    private func newChat(in place: Place, over screen: UIViewController) async -> String? {
        guard let client = flow.client(), case let .workspace(project, name) = place else { return nil }
        weak var stack = screen.navigationController
        weak var asked = stack?.topViewController
        do throws(SailError) {
            let agents = try await client.send(.agents(workspace: name, project: project))
            guard let stack, let asked, stack.topViewController === asked, asked.viewIfLoaded?.window != nil else { return nil }
            guard case let .start(agent) = NewSession(agents, memory: ModeMemory(), preference: .chat).readiness else { return ChatWords.nothingChats }
            let chat = chat(nil, named: Workbench.newChat, in: place, with: agent)
            stack.setViewControllers(stack.viewControllers.filter { !Self.isASession($0) } + [chat], animated: true)
            return nil
        } catch {
            return ChatWords.refusal(error) ?? error.description
        }
    }

    /// New Session in `place`, asked from `screen`: what starts there is asked without the
    /// workspace's sign-ins, which are slow to read, with how the person works, and the sheet
    /// rises over `screen`; the answer that read the sign-ins fills them in once it lands. A route
    /// that refuses or does not answer is said in the sheet. If the person left `screen`
    /// meanwhile, or someone else signed in, nothing rises. What the sheet starts takes the place
    /// of the session on `screen`'s stack, and the person's starts are kept for them.
    private func askNewSession(in place: Place, over screen: UIViewController) async {
        guard let client = flow.client(), case let .workspace(project, name) = place, screen.presentedViewController == nil else { return }
        let person = desk.model.person
        async let asked = WorkspacesDesk.result { () async throws(SailError) in try await client.send(.agents(workspace: name, project: project)) }
        async let works = try? client.send(.preferences)
        async let full = try? client.send(.agents(workspace: name, project: project, signIns: true))
        let (answer, preferences) = await (asked, works)
        guard screen.viewIfLoaded?.window != nil, screen.presentedViewController == nil, screen.navigationController?.topViewController === screen, desk.model.person.handle == person.handle, desk.model.person.controlPlane == person.controlPlane else {
            return
        }
        var preference = FormPreference.terminal
        if case let .known(form)? = preferences?.sessionForm { preference = form }
        let content = NewSession.Content(NewSession.Answer(answer, at: person.controlPlane), memory: ModeMemory.stored(in: defaults, for: person), preference: preference)
        let sheet = NewSessionSheet(content, workspace: name, type: type)
        sheet.onStart = { [unowned self, weak screen] start, memory in
            memory.store(in: defaults, for: person)
            begin(start, in: place, over: screen)
        }
        sheet.onShell = { [unowned self, weak screen] in begin(nil, in: place, over: screen) }
        newSession = sheet
        TouchSheet.present(sheet, from: screen)
        guard case let .success(quick) = answer, let read = await full else { return }
        sheet.read(read, over: quick, preference: preference)
    }

    /// What New Session started in `place` takes the place of the session on `screen`'s stack: a
    /// chat as New Chat opens it, else a terminal that opens a new session, `start`'s harness or,
    /// nil, a shell.
    private func begin(_ start: AgentStart?, in place: Place, over screen: UIViewController?) {
        guard let stack = screen?.navigationController else { return }
        let next: UIViewController? = if let start, start.form == .chat {
            chat(nil, named: Workbench.newChat, in: place, with: start)
        } else {
            terminal(place.newSessionName, named: start?.display ?? NewSessionWords.shell, in: place, start: .open(start))
        }
        guard let next else { return }
        stack.setViewControllers(stack.viewControllers.filter { !Self.isASession($0) } + [next], animated: true)
    }

    /// The sessions of `place` in a sheet over `screen`, the one it shows checked, New Chat and
    /// New Session after them: a pick takes the screen's place on its stack. A new chat that could not open says why
    /// above the chat box it was asked from.
    private func showSessions(of screen: UIViewController, in place: Place, showing current: String?) {
        guard screen.presentedViewController == nil, let stack = screen.navigationController else { return }
        let lines = sessionsDesk.list.lines(in: place)
        let sheet = PickerSheet(title: place.names.name, type: type)
        let rows = lines.map { line -> TouchRow.Content in
            var row = SessionsScreen.content(of: line)
            row.detail = line.told
            row.opens = false
            row.checked = line.id == current
            return row
        }
        sheet.show(rows + [TouchRow.Content(name: ChatWords.newChat), TouchRow.Content(name: NewSessionWords.newSession)], apart: 2)
        sheet.onPick = { [unowned self, weak screen, weak stack] index in
            guard let screen, let stack else { return }
            guard index <= lines.count else {
                asking = Task { [weak screen] in
                    guard let screen else { return }
                    await askNewSession(in: place, over: screen)
                }
                return
            }
            guard lines.indices.contains(index) else {
                asking = Task { [weak screen] in
                    guard let screen, let refused = await newChat(in: place, over: screen) else { return }
                    (screen as? ChatScreen)?.conversation.moveRefused(refused)
                }
                return
            }
            guard lines[index].id != current, let next = self.screen(of: lines[index]) else { return }
            stack.setViewControllers(stack.viewControllers.filter { !Self.isASession($0) } + [next], animated: false)
        }
        switcher = sheet
        TouchSheet.present(sheet, from: screen)
    }

    private static func isASession(_ screen: UIViewController) -> Bool {
        screen is ChatScreen || screen is TerminalScreen
    }

    private func showAccount() {
        guard let presenter = window.rootViewController, presenter.presentedViewController == nil else { return }
        let sheet = AccountSheet(flow: flow, on: device, type: type)
        account = sheet
        TouchSheet.present(sheet, from: presenter)
    }
}
