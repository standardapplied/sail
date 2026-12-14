import AppKit
import SailAPI
import SailControls
import SailLook
import SailWorkbench

/// The Workspaces section: the left panel with this Mac's workspaces and the projects and, beside
/// it, the chosen project's Workspaces view, or a workspace of this Mac's page, which needs nothing
/// listed; while a session held at launch is checked, Sail's mark drawing itself; with no project
/// listed, a card beside the panel saying why (signed out, the welcome stands in their place). It
/// asks the control plane, hands the answers to ``WorkspacesModel`` and draws what the model says. Only
/// a person's action holds a control (#462): a refresh never does. Under a 720 pt card the panel
/// hides, and ⌃⌘S (View ▸ Show Sidebar) shows it over the content until a project is chosen or
/// Escape; on a wider card ⌃⌘S hides and shows it beside the content. A row's New Session asks the
/// workspace's agents route and shows its answer in the New Session panel under the row, or beside
/// the left panel's row. A project opened in the left panel has its workspaces asked once and again
/// on every refresh; choosing one of them shows its project's page with its row chosen.
@MainActor
public final class WorkspacesView: NSView {
    package static let narrow = 720.0, cardWidth = 440.0
    /// Below the window's own size priority: a width the section would like never holds the window
    /// wider than the person made it (a 750 here held the card at 472 pt, not the least 416).
    static let yields = NSLayoutConstraint.Priority.defaultLow

    var client: SailClient? {
        get { desk.client }
        set { desk.client = newValue }
    }

    /// Who is signed in: someone else, or another control plane, starts the section afresh; their
    /// role confirmed or changed keeps what is shown and under way.
    package var person = WorkspacesModel.Person(handle: "", admin: false, confirmed: false, controlPlane: "") {
        didSet {
            guard person != oldValue else { return }
            if person.handle == oldValue.handle, person.controlPlane == oldValue.controlPlane {
                model.person = person
                render()
            } else {
                projectSheet?.withdraw()
                lastReads?.cancel()
                reading = (nil, true)
                model = WorkspacesModel(person: person, on: .mac, chosen: lastChosen(person), expanded: lastExpanded(person))
                memory = remembered(person)
                model.lastStarted = memory.last?.display
                preference = .terminal
                era += 1
                project.forgetList()
                newSession.close()
            }
        }
    }

    var onOpen: @MainActor (_ project: String, _ name: String) -> Void = { _, _ in }
    /// Told a new session to start in workspace `name` of `project`: an agent, after ``memory`` took
    /// it, or a shell when `start` is nil.
    var onStart: @MainActor (_ start: AgentStart?, _ project: String, _ name: String) -> Void = { _, _, _ in }
    /// How the person works, as the server last said for the person signed in now: what New
    /// session offers, asked beside each ask of what can start.
    var preference = FormPreference.terminal {
        didSet { newSession.preference = preference }
    }
    /// Told How you work as the server says it beside an ask of what can start.
    var onPreference: @MainActor (FormPreference) -> Void = { _ in }
    /// Reads the starts kept for a person on a control plane: asked again whenever someone else signs in.
    var remembered: @MainActor (WorkspacesModel.Person) -> ModeMemory = { _ in ModeMemory() }
    /// Keeps the person's starts between launches, told each time they change.
    var keep: @MainActor (ModeMemory, WorkspacesModel.Person) -> Void = { _, _ in }
    /// The project a person chose last on a control plane, which the section opens on.
    var lastChosen: @MainActor (WorkspacesModel.Person) -> String? = { _ in nil }
    /// Keeps the project a person chose, told each time they choose one.
    var keepChosen: @MainActor (String, WorkspacesModel.Person) -> Void = { _, _ in }
    /// The projects a person left open in the left panel on a control plane.
    var lastExpanded: @MainActor (WorkspacesModel.Person) -> [String] = { _ in [] }
    /// Keeps the projects a person has open, told each time they open or shut one.
    var keepExpanded: @MainActor ([String], WorkspacesModel.Person) -> Void = { _, _ in }
    /// The person's starts: the mode and the way in chosen for each harness and the last start,
    /// which their own rows offer to start again.
    var memory = ModeMemory() {
        didSet {
            guard memory != oldValue else { return }
            keep(memory, person)
            model.lastStarted = memory.last?.display
            render()
        }
    }
    /// The terminals of this Mac's workspace at a folder now, which its page lists while it is shown.
    var terminals: @MainActor (String) -> LocalWorkspaceView.Terminals = { _ in .listing }
    /// A workspace of this Mac's page is shown: its terminals are to be had, restored once.
    var onLocalShown: @MainActor () -> Void = {}
    /// Runs what it is given once this Mac's terminals are listed, restored first when they are not,
    /// and answers true; false, running nothing, when their listing failed: Remove from Sail asks
    /// only once they are listed, its count true.
    var whenListed: @MainActor (_ then: @escaping @MainActor () -> Void) -> Bool = { $0(); return true }
    /// This Mac's workspaces, by folder, removed from Sail while their shells end: their rows and
    /// pages say so.
    var beingRemoved: @MainActor () -> Set<String> = { [] }
    /// What its page does in Terminals: Open, End Session, a shell started in a folder, the shells
    /// of a workspace removed ended.
    var onLocal: @MainActor (LocalWorkspaceView.Act) -> Void = { _ in }
    /// Reads this Mac's name: on being shown, the app coming to the front, and each time it is
    /// given; the panel's head draws the name read last.
    package var macName: @MainActor () -> String = LocalWorkspaceView.macName {
        didSet { readMacName() }
    }
    private lazy var nameOfMac: String = macName()
    /// This Mac's workspaces, the workbench's one list, whose ``LocalWorkspaces/onChange`` the shell
    /// sends to ``localsChanged()``.
    package let locals: LocalWorkspaces
    /// The system's folder chooser as a sheet on the window, folders only, opening at the home, its
    /// button saying `prompt`: the folder chosen, nil for Cancel. A test's own answers in its place.
    package var chooseFolder: @MainActor (_ prompt: String, _ window: NSWindow, _ answer: @escaping @MainActor (String?) -> Void) -> Void = WorkspacesView.folderChooser
    /// The pasteboard Copy Path writes: the person's; a test's own.
    var copied = NSPasteboard.general
    /// The New Shell asked whose folder's look has not answered: the workspace and which ask it is.
    private var wantedShell: (path: String, ask: Int)?
    private var shellAsks = 0
    /// Remove from Sail asks so far: one waiting on the listing asks nothing once another came since,
    /// or the person moved on (``forgetTheRemove()``).
    private var removeAsks = 0
    /// The Remove waiting on this Mac's shells being listed: which ask, of which workspace.
    private var waitingRemove: (ask: Int, path: String, name: String)?
    /// The gone workspace whose Choose Folder's folder is being looked at: asked again, it asks nothing.
    private var choosingFolder: String?
    /// What a workspace's page tells of the person's last act there, until the next act.
    private var told: (path: String, what: LocalWorkspaceView.Told)?
    /// That shells of a workspace removed may still run, not yet told: told on the next page of this
    /// Mac's workspace drawn, wherever the person was when the removal ended, and kept there until
    /// the next act.
    private var unseen: LocalWorkspaceView.Told?
    /// Remove from Sail's question while it asks.
    package private(set) var removing: Sheet?
    /// Change Server and Sign Out, from the cards that wait on the control plane.
    var onChangeServer: @MainActor () -> Void = {}
    var onSignOut: @MainActor () -> Void = {}
    /// Whether those two may act now: not while a person's action of the account's is under way.
    var canLeave = true {
        didSet { exits.forEach { $0.isEnabled = canLeave } }
    }
    /// The clipboard a login's sheet reads and clears: the person's; a test's own.
    var pasteboard = NSPasteboard.general
    /// Its look, taken at once while shown and on being shown while hidden: a look switched under
    /// another section costs that section's redraw nothing (the drive's panes4 step waited 101 ms when it did).
    /// New session takes it at once, shown or not: the strip's + opens it while the section is hidden.
    var look: Look {
        didSet {
            guard look != oldValue else { return }
            newSession.look = look
            painter.changed(hidden: isHidden)
        }
    }

    private lazy var painter = PaintWhenShown { [unowned self] in self.relook() }
    /// This Mac's group and page drawn for a change of its workspaces or their shells: at once while
    /// shown, once on being shown while hidden, so a title that changes many times a second under
    /// Terminals costs the section nothing.
    private lazy var localPainter = PaintWhenShown { [unowned self] in
        self.localPaints += 1
        self.render()
    }
    /// How many times the section was drawn for a change of this Mac's workspaces or their shells.
    package private(set) var localPaints = 0
    /// How many times the section was painted for a change of look: none while it is hidden, once
    /// when it is next shown.
    package private(set) var lookPaints = 0

    package let panel: LeftPanel
    /// The floating shadow the panel casts while it is slid over the content; none beside it.
    let panelShadow: ShadowView
    package let project: ProjectView
    /// The page of the workspace of this Mac's chosen, in the project's place.
    package let local: LocalWorkspaceView
    package let newSession: NewSessionPanel
    /// The workspace the New Session panel was last asked for.
    private var startingIn: (project: String, name: String)?
    /// The newest ask of an agents route: an answer to any earlier one is dropped when it lands.
    private var asks = 0
    /// Where the panel's row was when it opened, and what it said: the panel follows it or closes.
    /// `inPanel`, the row is the left panel's.
    private var panelRow: (frame: NSRect, line: WorkspacesModel.Line, inPanel: Bool)?
    /// The card shown in place of the panel and the project: an empty state saying why.
    package let card = NSView()
    /// The card's first action as last drawn: Sign In or Try Again.
    private(set) var tryAgain: SailButton
    private var cardSaid: [String] = []
    /// The card's Change Server and Sign Out, as last drawn.
    private var exits: [SailButton] = []
    /// When the projects were last asked for and not listed.
    private var triedAt: Date? {
        desk.triedAt
    }

    private let titleFont: TitleFont
    private let mono: LabelFont
    /// What asks the control plane, the kit's: it holds the model this view draws.
    private let desk = WorkspacesDesk(model: WorkspacesModel(person: WorkspacesModel.Person(handle: "", admin: false, confirmed: false, controlPlane: ""), on: .mac))
    private var model: WorkspacesModel {
        get { desk.model }
        set { desk.model = newValue }
    }

    /// Which model an answer was asked by: one asked for someone signed in before is dropped, as its
    /// request numbers start again in the new model.
    private var era: Int {
        get { desk.era }
        set { desk.era = newValue }
    }

    private var door = Door.signedOut
    private var overlaid = false
    /// A person's action is under way; the drive waits on it.
    package var busy: Bool {
        underWay > 0
    }

    /// How the reads of a template being built wait between them: a test's own.
    var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// The project whose template its page reads (nil: none), whether those reads ended, and the
    /// last reads started, cancelled before others start: what a test awaits.
    private var reading: (project: String?, ended: Bool) = (nil, true)
    package private(set) var lastReads: Task<Void, Never>?
    /// The reads started: an answer to reads since replaced is dropped.
    private var reads = 0
    /// The window is off screen (closed, in the Dock, the app hidden): nothing is read, nothing ticks.
    var away = false {
        didSet {
            project.buildCard.away = away
            readTemplate()
            if away { forgetTheRemove() }
        }
    }

    private var underWay = 0

    private enum Door: Equatable {
        case asking(String), signedOut, signedIn
    }

    init(look: Look, title: TitleFont, mono: LabelFont, locals: LocalWorkspaces) {
        self.look = look
        self.locals = locals
        titleFont = title
        self.mono = mono
        panel = LeftPanel(look: look, mono: mono)
        panelShadow = ShadowView(.floating, look: look)
        panelShadow.isHidden = true
        project = ProjectView(look: look, mono: mono, titleFont: title)
        local = LocalWorkspaceView(look: look, mono: mono, titleFont: title)
        local.isHidden = true
        newSession = NewSessionPanel(look: look, mono: mono)
        tryAgain = SailButton("Try Again", kind: .primary, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        desk.onChange = { [weak self] in self?.render() }
        desk.onExpanded = { [weak self] open in
            guard let self else { return }
            keepExpanded(open, person)
        }
        let cardWidth = card.widthAnchor.constraint(equalToConstant: Self.cardWidth)
        cardWidth.priority = Self.yields
        for view in [project, local, card, panelShadow, panel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: leadingAnchor), panel.topAnchor.constraint(equalTo: topAnchor), panel.bottomAnchor.constraint(equalTo: bottomAnchor),
            project.topAnchor.constraint(equalTo: topAnchor), project.bottomAnchor.constraint(equalTo: bottomAnchor), project.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.centerXAnchor.constraint(equalTo: project.centerXAnchor), card.centerYAnchor.constraint(equalTo: project.centerYAnchor), cardWidth,
            card.widthAnchor.constraint(lessThanOrEqualTo: project.widthAnchor, constant: -2 * Look.Space.l),
            panelShadow.leadingAnchor.constraint(equalTo: panel.leadingAnchor), panelShadow.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            panelShadow.topAnchor.constraint(equalTo: panel.topAnchor), panelShadow.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            local.leadingAnchor.constraint(equalTo: project.leadingAnchor), local.trailingAnchor.constraint(equalTo: project.trailingAnchor),
            local.topAnchor.constraint(equalTo: project.topAnchor), local.bottomAnchor.constraint(equalTo: project.bottomAnchor),
        ])
        contentLeading = project.leadingAnchor.constraint(equalTo: panel.trailingAnchor)
        contentFull = project.leadingAnchor.constraint(equalTo: leadingAnchor)
        contentLeading.isActive = true
        panel.onChoose = { [weak self] name in self?.choose(name) }
        panel.onChooseRow = { [weak self] project, name in self?.choose(project, row: name) }
        panel.onToggle = { [weak self] project in self?.toggle(project) }
        panel.onOpen = { [weak self] project, name in self?.onOpen(project, name) }
        panel.onNewSession = { [weak self] project, name in
            guard let self, let client else { return }
            choose(project, row: name, keepingThePanel: true)
            askAgents(name, project: project, client, again: false, from: .panel)
        }
        panel.onTryAgain = { [weak self] in self?.askAgain(nil) }
        panel.onAddWorkspace = { [weak self] in self?.addWorkspace() }
        panel.onLocal = { [weak self] act in self?.act(act) }
        local.on = { [weak self] act in self?.act(act) }
        panel.onCreate = { [weak self] in self?.createProject() }
        project.on = { [weak self] act in self?.act(act) }
        newSession.onStart = { [weak self] start, memory in self?.started(start, memory) }
        newSession.onStoreKey = { [weak self] offer in self?.storeKey(offer) }
        newSession.onClose = { [weak self] in
            self?.panelRow = nil
            self?.panel.opened = nil
            self?.project.list.primaryElsewhere = false
        }
        for clip in [project.listScroll?.contentView, panel.scroll.contentView].compactMap({ $0 }) {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(listScrolled(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        }
        paint()
        render()
    }

    private func relook() {
        lookPaints += 1
        let typing = project.fieldHasKeys
        panel.look = look
        panelShadow.look = look
        question?.sheet.look = look
        removing?.look = look
        projectSheet?.look = look
        project.look = look
        local.look = look
        paint()
        render(typing: typing)
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        localPainter.shown(drawn: painter.shown())
        showQuestion()
        readTemplate()
    }

    override public func viewDidHide() {
        super.viewDidHide()
        newSession.close()
        readTemplate()
    }

    /// The section's ground, the card's canvas, as the approved frames draw it around the list.
    private func paint() {
        wantsLayer = true
        layer?.backgroundColor = NSColor(look.canvas).cgColor
    }

    private var contentLeading: NSLayoutConstraint!
    private var contentFull: NSLayoutConstraint!

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Everything the section says now, a line each, as the drive reads it.
    public var text: String {
        switch door {
        case .asking, .signedOut: return (["Workspaces"] + cardSaid).joined(separator: "\n")
        case .signedIn: break
        }
        switch model.screen {
        case .loading: return "Workspaces"
        case .unreachable: return (["Workspaces"] + cardSaid).joined(separator: "\n")
        case let .shown(panel, .noProjects(empty)): return (["Workspaces", panel.emptyLine, empty.title, empty.body, empty.line].compactMap { $0 }).joined(separator: "\n")
        case .shown(_, .local):
            return (["Workspaces"] + local.text).joined(separator: "\n")
        case let .shown(_, .project(page)):
            var lines = ["Workspaces", page.name, page.lede] + (page.banner.map { [$0.title, $0.line] } ?? [])
            switch page.body {
            case .loading, .unlisted: break
            case let .empty(empty): lines += [empty.title, empty.body]
            case let .build(build): lines += build.lines
            case let .list(table):
                lines += table.create?.refusal ?? []
                lines += table.creating.map { [said($0)] } ?? []
                lines += (table.yours + table.others).map(said)
            }
            return lines.filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    /// A row as the drive reads it: its name, its state, its owner when not theirs, and how many of
    /// their sessions run in their own ("quay · running · ana", "dock · running · 1 session"). It
    /// says running, which the row leaves unsaid, so a step can tell a running row from one whose
    /// state is yet to come.
    private func said(_ line: WorkspacesModel.Line) -> String {
        var parts = [line.named, WorkspaceLine.state(line).label.lowercased()]
        if let owner = line.owner { parts.append(WorkspaceLine.said(owner)) }
        if let sessions = line.sessionsSaid { parts.append(sessions) }
        return parts.joined(separator: " · ")
    }

    // MARK: The door

    /// Until the session held for `host` is checked, at a launch.
    package func waitForSignIn(at host: String) {
        door = .asking(host)
        render()
    }

    /// Whether the section waits for the session held at launch to be checked.
    package var asking: Bool {
        if case .asking = door { true } else { false }
    }

    func signedOut() {
        door = .signedOut
        forgetTheRemove()
        unseen = nil
        told = nil
        render()
    }

    /// The section is shown: its projects asked again, then the chosen one's workspaces; a template
    /// whose reads stopped (its build stopped, a refusal, an ended session the check found holding)
    /// is read once more.
    func shown() {
        guard client != nil else { return }
        nameOfMac = macName()
        door = .signedIn
        if reading.ended { reading.project = nil }
        desk.askProjects()
    }

    func refresh() async {
        await desk.askProjects().value
    }

    @objc func askAgain(_: Any?) {
        guard door == .signedIn else { return }
        desk.askProjects()
    }

    /// The projects asked for last: what a test awaits.
    package var projectsAsked: Task<Void, Never>? {
        desk.projectsAsked
    }

    /// A runner tab in workspace `name` of `project` started or went: its row counts again.
    func recount(project: String, name: String) {
        desk.recount(project: project, name: name)
    }

    /// Chooses `name` in the panel: a workspace of this Mac's by its folder, its page asking the
    /// control plane nothing and its folder looked at, or a project, its page with workspace `row`
    /// chosen (none for the project's own row). The panel shown over the content goes, unless
    /// `keepingThePanel` (a row's +, whose New Session opens beside it).
    private func choose(_ name: String, row: String? = nil, keepingThePanel: Bool = false) {
        let local = WorkspacesModel.isLocal(name)
        let shown = local ? model.chosenLocal == name : name == model.chosen && model.chosenLocal == nil
        guard !shown || (!local && model.chosenRow != row) else { return }
        newSession.close()
        wantedShell = nil
        forgetTheRemove()
        told = nil
        if overlaid, !keepingThePanel {
            overlaid = false
            arrange()
        }
        if local {
            model.chooseLocal(name)
            keepChosen(name, person)
            Task { await locals.open(name) }
            return render()
        }
        let request = shown ? nil : model.choose(name)
        model.chooseRow(row)
        if !shown { keepChosen(name, person) }
        render()
        guard let request else { return }
        desk.list(request)
        showQuestion()
    }

    private func toggle(_ project: String) {
        desk.toggle(project)
    }

    /// Runs a person's action: busy while it runs.
    private func byAPerson(_ work: @escaping @MainActor () async -> Void) {
        underWay += 1
        Task {
            await work()
            underWay -= 1
            render()
        }
    }

    private func act(_ act: ProjectView.Act) {
        guard let client else { return }
        if act == .createProject { return createProject() }
        guard let projectName = model.chosen else {
            if act == .checkAgain || act == .listAgain { desk.askProjects() }
            return
        }
        if let name = act.starts, let line = model.screen.line(name), WorkspacesModel.startsElsewhere(line) { return }
        switch act {
        case let .open(name), let .startAndOpen(name): onOpen(projectName, name)
        case let .newSession(name): askAgents(name, project: projectName, client, again: false)
        case let .startLast(name): askAgents(name, project: projectName, client, again: true)
        case let .start(name): ask(.start, name)
        case let .stop(name): ask(.stop, name)
        case let .delete(name): ask(.delete(force: false), name)
        case let .copyName(name):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(name, forType: .string)
        case .newWorkspace:
            model.beginCreate()
            render(claim: .field)
        case let .typed(name):
            let refused = model.screen.createRefused
            model.type(name)
            guard refused else { return }
            render()
        case .create:
            guard let name = model.sendCreate() else { return }
            render()
            let era = self.era
            byAPerson { [weak self] in
                guard let self else { return }
                let answer = await WorkspacesDesk.result { () async throws(SailError) in try await client.send(.createWorkspace(name, project: projectName)) }
                guard era == self.era else { return }
                let request = model.created(answer, project: projectName)
                let claim: Keys? = switch answer {
                case _ where model.chosen != projectName || !holdsTheKeys: nil
                case .failure: .field
                case .success: .list
                }
                render(claim: claim)
                if let request { desk.list(request) }
            }
        case .cancelCreate:
            model.cancelCreate()
            render(claim: .list)
        case let .chose(name):
            model.chooseRow(name)
            panel.render(model.panel)
        case let .show(name):
            model.chooseRow(name)
            render()
        case .listAgain, .checkAgain:
            desk.askProjects()
        case .buildAgain:
            let era = self.era
            byAPerson { [weak self] in await self?.build(projectName, era: era) }
        case .createProject: break
        }
    }

    /// The New project sheet while it shows.
    package private(set) var projectSheet: CreateProjectSheet?

    /// Create Project: the server's harnesses asked, then the sheet on the window with each one
    /// checked; harnesses that could not be listed leave AGENTS saying why with Try Again, and
    /// Create off. Its Create sends the definition once, and a project created is listed and chosen,
    /// then has its template built.
    private func createProject() {
        guard let client, projectSheet == nil, model.person.creates else { return }
        let era = self.era, handle = model.person.handle
        byAPerson { [weak self] in
            guard let self else { return }
            let ask: @MainActor () async -> Result<KnownAgents, SailError> = { await WorkspacesDesk.result { () async throws(SailError) in try await client.send(.knownAgents) } }
            let agents = await ask()
            guard era == self.era, projectSheet == nil, let window, !isHiddenOrHasHiddenAncestor else { return }
            let address = model.person.controlPlane
            var asked = NewProject(agents: [])
            asked.agentsListed(agents, at: address)
            let (width, room) = Self.sheetRoom(window)
            let sheet = CreateProjectSheet(asked, width: width, room: room, direction: userInterfaceLayoutDirection, address: address, look: look, titleFont: titleFont, mono: mono)
            sheet.send = { definition in await client.create(definition, by: handle) }
            sheet.askAgents = ask
            sheet.onCreated = { [weak self] name in self?.created(name, era: era) }
            sheet.onEnd = { [weak self] in self?.projectSheet = nil }
            projectSheet = sheet
            window.beginSheet(sheet) { _ in }
        }
    }

    /// The sheet's width and the most it may be tall on `window`: 600 pt, or the window less 12 pt
    /// each side.
    private static func sheetRoom(_ window: NSWindow) -> (width: Double, room: Double) {
        let content = window.contentLayoutRect
        return (min(CreateProjectSheet.width, Double(content.width) - 2 * CreateProjectSheet.inset), Double(content.height) - CreateProjectSheet.inset)
    }

    /// Project `name` created: the projects listed and it chosen, so it shows at once, then its
    /// template's build asked; nothing once the person signed out.
    private func created(_ name: String, era: Int) {
        byAPerson { [weak self] in
            guard let self, era == self.era else { return }
            model.projectCreated(name)
            await desk.askProjects().value
            guard era == self.era else { return }
            if model.chosen == name, model.chosenLocal == nil { keepChosen(name, person) }
            await build(name, era: era)
        }
    }

    /// Project `name`'s template's build asked once while it is unanswered, which the server joins
    /// when one is under way: its answer draws the build card, which then reads the template; a
    /// refusal, or no answer, is said on the card.
    private func build(_ name: String, era: Int) async {
        guard let client, model.asksBuild(name) else { return }
        render()
        let built = await WorkspacesDesk.result { () async throws(SailError) in try await client.send(.buildTemplate(project: name)) }
        guard era == self.era else { return }
        model.built(name, built)
        render()
    }

    /// Reads the template of the project whose page shows its build: once each time that page is
    /// shown, then every 2 s while the build runs or a read got no answer, one read at a time.
    /// Leaving the page (another project, a workspace of this Mac's, another section, the window off
    /// screen), signing out, the build ending or a refusal stops the reads; a project gone lists the
    /// projects again.
    private func readTemplate() {
        let wanted = door == .signedIn && !isHiddenOrHasHiddenAncestor && !away ? model.templateShown : nil
        if wanted == reading.project, !reading.ended || wanted.map(model.readsAgain) != true { return }
        lastReads?.cancel()
        reading = (wanted, true)
        guard let client, let project = wanted else { return }
        let era = self.era, pause = self.pause
        reads += 1
        let read = reads
        reading.ended = false
        lastReads = Task { [weak self] in
            await client.readTemplate(project, sleep: pause) { answer in
                guard let self, era == self.era, self.reads == read else { return false }
                let listsProjects = self.model.templateRead(project, answer)
                self.render()
                if listsProjects { self.desk.askProjects() }
                return self.model.readsAgain(project)
            }
            if let self, reads == read { reading.ended = true }
        }
    }

    // MARK: New Session

    /// New session for workspace `place` from the strip's + (`anchor`), hanging 4 pt under it over
    /// `page`, the Sessions card, within its sides and foot: as a row's +, with no row to follow.
    func newSession(in place: Place, from anchor: NSView, page: NSView) {
        guard let client, place.onRunner else { return }
        askAgents(place.names.name, project: place.names.project, client, again: false, from: .strip(anchor: anchor, page: page))
    }

    /// Asks what can start in workspace `name` of `project`, its row's + in flight meanwhile, and
    /// shows it under its row; asked again for the workspace it shows, the panel closes. `again`,
    /// the row's quick item: the last start starts at once when it still can (``NewSession/startsAgain``),
    /// else the panel opens at its harness saying why. The newest press wins: a press during an ask
    /// takes it over, its row then marked asking, and the earlier answer is dropped when it lands.
    /// The panel opens on the quick answer, which reads no sign-in; the answer with the workspace's
    /// sign-ins, asked beside it, fills them in once it lands, unless the panel shows another
    /// press's by then; one that fails leaves the quick answer. It opens where `placement` says, and
    /// only while what it hangs from is shown when the answer lands.
    private func askAgents(_ name: String, project projectName: String, _ client: SailClient, again: Bool, from placement: Placement = .row) {
        if projectName == model.chosen, let line = model.screen.line(name), WorkspacesModel.startsElsewhere(line) { return }
        let asked = startingIn.map { $0.project == projectName && $0.name == name } ?? false
        if newSession.isOpen {
            newSession.close()
            if asked, !again { return }
        }
        asks += 1
        let ask = asks
        model.askingAgentsIn = (projectName, name)
        startingIn = (projectName, name)
        render()
        let era = self.era
        byAPerson { [weak self] in
            guard let self else { return }
            async let asked = WorkspacesDesk.result { () async throws(SailError) in try await client.send(.agents(workspace: name, project: projectName)) }
            async let preferences = try? client.send(.preferences)
            async let full = try? client.send(.agents(workspace: name, project: projectName, signIns: true))
            let (answer, works) = await (asked, preferences)
            guard era == self.era, ask == asks else { return }
            if case let .known(form)? = works?.sessionForm {
                preference = form
                onPreference(form)
            }
            model.askingAgentsIn = nil
            render()
            let shown = switch placement {
            case let .strip(_, page): !page.isHiddenOrHasHiddenAncestor
            case .row, .panel: model.chosen == projectName && !isHiddenOrHasHiddenAncestor
            }
            guard shown else { return }
            let memory = again ? self.memory.atLastHarness : self.memory
            if again, case let .success(agents) = answer, agents.refusal == nil {
                var panel = NewSession(agents, memory: memory, preference: preference)
                if panel.startsAgain, let start = panel.start() { return started(start, panel.memory) }
            }
            switch placement {
            case let .strip(anchor, page):
                newSession.open(said(answer), workspace: name, memory: memory, under: anchor.convert(anchor.bounds, to: nil), page: page, narrow: false, hanging: true, anchor: anchor)
            case .row, .panel:
                let inPanel = if case .panel = placement { true } else { false }
                guard let row = inPanel ? panel.rowFrame(projectName, name) : project.rowFrame(name), let line = model.screen.line(name) else { return }
                let anchor = inPanel ? panel.plus(projectName, name) : project.plus(name)
                newSession.open(said(answer), workspace: name, memory: memory, under: row, page: inPanel ? self : project, narrow: !inPanel && project.narrow, beside: inPanel, anchor: anchor)
                guard newSession.isOpen else { return }
                panelRow = (row, line, inPanel)
                panel.opened = inPanel ? LeftPanel.id(projectName, name) : nil
                project.list.primaryElsewhere = true
            }
            guard case let .success(quick) = answer, let read = await full, era == self.era, ask == asks else { return }
            newSession.read(read, over: quick)
        }
    }

    /// Where New session hangs: under a project's row, beside the left panel's row, or under the
    /// strip's + over the Sessions card, with no row to follow.
    enum Placement {
        case row, panel
        case strip(anchor: NSView, page: NSView)
    }

    /// The agents route's answer as the panel says it.
    private func said(_ answer: Result<WorkspaceAgents, SailError>) -> NewSessionPanel.Answer {
        switch answer {
        case let .success(agents): .agents(agents)
        case let .failure(.refused(refusal)): .failed(refusal.message, remedy: NewSessionWords.remedy(refusal))
        case let .failure(error): .failed(error.said(at: model.person.controlPlane), remedy: nil)
        }
    }

    /// Store a Key on `offer`: the person's keys asked, so the sheet asks a name only where they
    /// have one of the harness; not read, the panel says why and no sheet opens (a name not asked
    /// could replace one they have). Then the sheet over the panel, 420 pt or the window less 12 pt
    /// each side on a narrow page. Asked for a workspace the panel no longer shows, nothing opens.
    private func storeKey(_ offer: AgentOffer) {
        guard let client, let place = startingIn else { return }
        let era = self.era
        byAPerson { [weak self] in
            guard let self else { return }
            let listed = await WorkspacesDesk.result { () async throws(SailError) in try await client.send(.logins) }
            guard era == self.era, newSession.isOpen, startingIn.map({ $0 == place }) == true, let window else { return }
            let address = model.person.controlPlane
            let logins: [StoredLogin]
            switch listed {
            case let .success(list): logins = list.logins
            case let .failure(error): return newSession.say(.unread(StoreLogin.unread(error, address: address)))
            }
            if case .unread = newSession.line { newSession.say(nil) }
            guard let asked = StoreLogin(offer.declaration, logins: logins, address: address) else { return }
            let width = project.narrow ? Double(window.contentLayoutRect.width) - 2 * LoginSheet.inset : LoginSheet.width
            let sheet = LoginSheet(asked, width: width, direction: project.userInterfaceLayoutDirection, look: look, titleFont: titleFont, mono: mono, pasteboard: pasteboard)
            sheet.send = { endpoint in await WorkspacesDesk.result { () async throws(SailError) in try await client.send(endpoint) } }
            sheet.onStored = { [weak self] stored in self?.loginStored(stored, in: place, era: era) }
            newSession.present(sheet)
        }
    }

    /// A key stored: where the panel is still open on its workspace, it says so at once, the
    /// clipboard cleared there and then when it still held the key, so the line that says so shows.
    /// A key stored beside a default the person had is then made the one in use; once it is, and the
    /// same person is still signed in there, their starts take the key as the harness's way in, and
    /// where it is not, the line says so and the way in is left as it was. Then it shows what the
    /// route answers now, the harness chosen. With the panel gone, nothing says it, so the clipboard
    /// is left as it is.
    private func loginStored(_ stored: StoreLogin, in place: (project: String, name: String), era: Int) {
        guard let client, let line = stored.stored, let notUsed = stored.notUsed, era == self.era, newSession.isOpen, startingIn.map({ $0 == place }) == true else { return }
        if case .stored(_, clearsClipboard: true) = stored.stage { pasteboard.clearContents() }
        newSession.say(.stored(line))
        byAPerson { [weak self] in
            guard let self else { return }
            let inUse = await useStored(stored, by: client)
            guard era == self.era else { return }
            let answer = await WorkspacesDesk.result { () async throws(SailError) in try await client.send(.agents(workspace: place.name, project: place.project, signIns: true)) }
            guard era == self.era, newSession.isOpen, startingIn.map({ $0 == place }) == true else { return }
            newSession.show(said(answer), memory: memory, stored: inUse ? line : notUsed, harness: stored.harness, inUse: inUse)
        }
    }

    /// Makes the key just stored the one Start takes where the server did not make it the default
    /// as it stored it; once it is, and the same person is still signed in, their starts take it as
    /// the harness's way in. Whether it is. A key stored from the Account view is made so here too.
    func useStored(_ stored: StoreLogin, by client: SailClient) async -> Bool {
        let era = self.era
        let inUse = await Self.inUse(stored, client)
        if inUse, era == self.era { memory.choose(.key, for: stored.harness) }
        return inUse
    }

    /// Whether the key just stored is the one Start takes: the server made it the default as it
    /// stored it, or made it so when asked now.
    private static func inUse(_ stored: StoreLogin, _ client: SailClient) async -> Bool {
        guard let use = stored.use else { return true }
        return (try? await client.send(use)) != nil
    }

    /// The panel follows its row or closes: a row that moved (the list scrolled or drawn again), went,
    /// changed state or changed hands is no longer the one its Start acts on.
    private func keepPanelOnItsRow() {
        guard newSession.isOpen, let place = startingIn, let opened = panelRow else { return }
        let line = model.chosen == place.project ? model.screen.line(place.name) : nil
        let frame = opened.inPanel ? panel.rowFrame(place.project, place.name) : project.rowFrame(place.name)
        guard let line, line.state == opened.line.state, line.owner == opened.line.owner, line.mine == opened.line.mine, frame == opened.frame else { return newSession.close() }
    }

    @objc private func listScrolled(_: Notification) {
        keepPanelOnItsRow()
    }

    /// The primary pressed, a harness started or the Shell (nil) opened: the person's starts
    /// remember it, and it opens.
    private func started(_ start: AgentStart?, _ memory: ModeMemory) {
        guard let place = startingIn else { return }
        self.memory = memory
        onStart(start, place.project, place.name)
    }

    // MARK: Stop and delete

    /// The sheet asking now, held while it shows.
    private var question: (sheet: Sheet, asked: WorkspacesModel.Question)?

    /// Asks before `action` on `name`. A stop counts the person's own terminals in it first, from
    /// the runner's sessions, so its sheet says what ends; one of their own that ends none is sent
    /// at once. One chosen while a question is open is not asked, and the page says so.
    private func ask(_ action: WorkspacesModel.Action, _ name: String) {
        guard let client, let project = model.chosen else { return }
        let era = self.era
        byAPerson { [weak self] in
            guard let self else { return }
            let terminals = action == .stop ? await terminals(in: name, project: project, client) : nil
            guard era == self.era, model.chosen == project else { return }
            switch model.ask(action, name, terminals: terminals) {
            case let .send(project, name, action)?: send(action, name, project: project)
            case .question?: showQuestion()
            case nil: break
            }
        }
    }

    /// How many of the person's own terminals are live in `name`, as the runner says now; nil when
    /// it does not answer.
    private func terminals(in name: String, project: String, _ client: SailClient) async -> Int? {
        let handle = model.person.handle
        return (try? await client.send(.sessions(workspace: name, project: project))).map { $0.live(for: handle).count }
    }

    /// The question open, in the library's sheet on the window: the sheet holds that one question,
    /// and confirming it sends exactly that, to its own project. A question waiting its turn is
    /// shown once this one ends, and only over this section, never over This Mac's terminals.
    private func showQuestion() {
        guard let asked = model.asking, let window, question == nil, !isHiddenOrHasHiddenAncestor else { return }
        if let detail = asked.detail { NSLog("Sail: %@", detail) }
        let sheet = Sheet(title: asked.title, body: asked.body, confirm: asked.confirm, kind: asked.action == .stop ? .destructiveQuiet : .destructive, look: look, titleFont: titleFont)
        question = (sheet, asked)
        sheet.ask(on: window) { [weak self] confirmed in
            guard let self else { return }
            guard confirmed else {
                question = nil
                model.cancel(asked)
                render()
                showQuestion()
                return
            }
            confirm(asked)
        }
    }

    /// A confirmed question sent. A stop of the person's own workspace counts their terminals again
    /// first: one opened while the sheet asked is asked about before it ends. The sheet's question
    /// is held until then, so nothing shows it twice.
    private func confirm(_ asked: WorkspacesModel.Question) {
        guard let client, asked.action == .stop, let counted = asked.terminals else { return sendConfirmed(asked) }
        let era = self.era
        byAPerson { [weak self] in
            guard let self else { return }
            let now = await terminals(in: asked.name, project: asked.project, client)
            question = nil
            guard era == self.era else { return }
            guard let now, now > counted, model.askAgain(asked, terminals: now) != nil else { return sendConfirmed(asked) }
            showQuestion()
        }
    }

    private func sendConfirmed(_ asked: WorkspacesModel.Question) {
        question = nil
        guard let sent = model.confirm(asked) else { return render() }
        send(sent.action, sent.name, project: sent.project)
        showQuestion()
    }

    /// Sends `action` on `name` in `project`, its row waiting; its answer lists the project again, asks
    /// Delete Anyway in the server's words (after any question open), or says the refusal over its page.
    private func send(_ action: WorkspacesModel.Action, _ name: String, project: String) {
        guard let client else { return }
        render()
        let era = self.era
        byAPerson { [weak self] in
            guard let self else { return }
            let answer = await WorkspacesDesk.result { () async throws(SailError) in
                switch action {
                case .start: try await client.send(.startWorkspace(name, project: project))
                case .stop: try await client.send(.stopWorkspace(name, project: project))
                case let .delete(force): try await client.send(.deleteWorkspace(name, project: project, force: force))
                }
            }
            guard era == self.era else { return }
            let request = model.changed(action, name, project: project, answer)
            if let request { desk.list(request) }
            showQuestion()
        }
    }

    /// Delete Anyway questions waiting behind the one open, for the drive.
    package var questionsWaiting: Int {
        model.questionsWaiting
    }

    /// Where a person's action sends the keys: into the name field (New Workspace, a refusal), or
    /// to the list (a create done or cancelled, so ⏎ opens).
    private enum Keys {
        case field, list
    }

    // MARK: Drawing

    /// Draws what the model says. The keys the name field held are given back to it only when the
    /// redraw took them (a create row made for another taken name), so a field that kept them keeps
    /// its selection. A `claim` is honoured then or never, and only while the project's page is shown
    /// in the key window.
    private func render(claim: Keys? = nil, typing: Bool? = nil) {
        defer { onPlace() }
        if let chosen = model.chosenLocal, locals.workspace(chosen) == nil {
            choose(locals.home)
            guard claim != nil || typing != nil else { return }
        }
        if let shown = question, model.asking != shown.asked {
            question = nil
            shown.sheet.withdraw()
        }
        defer { keepPanelOnItsRow() }
        let typing = typing ?? project.fieldHasKeys
        draw()
        let naming = model.screen.createOpen, shown = window?.isKeyWindow == true && !project.isHiddenOrHasHiddenAncestor
        switch claim {
        case .field? where shown && naming:
            project.showCreateRow()
        case .list? where shown: window?.makeFirstResponder(project.list)
        default: if typing, naming, !project.fieldHasKeys { project.focusField() }
        }
    }

    /// The project's page shown in the key window with the keys in the section or in no view: an
    /// answer that comes while the person is elsewhere (a create can wait 60 s) claims nothing.
    private var holdsTheKeys: Bool {
        guard let window, window.isKeyWindow, !project.isHiddenOrHasHiddenAncestor else { return false }
        return switch window.firstResponder {
        case nil: true
        case let view as NSView: view.isDescendant(of: self)
        case let responder?: responder === window
        }
    }

    private func draw() {
        defer { readTemplate() }
        panel.local = (nameOfMac, locals.all)
        panel.removing = beingRemoved()
        panel.choosing = choosingFolder
        panel.openingShell = wantedShell?.path
        let screen: WorkspacesModel.Screen? = door == .signedIn ? model.screen : nil
        switch (door, screen) {
        case let (_, .shown(panelModel, content)?):
            card.isHidden = true
            panel.render(panelModel)
            setPanel(shown: true)
            if case .local = content {} else { local.isHidden = true }
            switch content {
            case let .project(page):
                project.isHidden = false
                project.render(page)
            case let .noProjects(empty):
                project.isHidden = false
                project.renderEmpty(empty)
            case let .local(path):
                project.isHidden = true
                local.isHidden = false
                showLocal(path)
            }
        case (_, .loading?):
            card.isHidden = true
            local.isHidden = true
            panel.render(model.panel)
            setPanel(shown: true)
            project.isHidden = false
            project.renderLoading()
        default:
            project.isHidden = true
            local.isHidden = true
            if door == .signedIn { panel.render(model.panel) }
            setPanel(shown: door == .signedIn)
            card.isHidden = false
            showCard(screen)
        }
    }

    /// The page of this Mac's workspace at `path` drawn with its terminals now, its terminals asked
    /// for first, restored once (one no longer listed gave way to Home before the draw). Why a Remove
    /// asked nothing, its shells unlisted, goes once they are listed, however; it tells what was not
    /// yet told, to be seen there.
    private func showLocal(_ path: String) {
        guard let workspace = locals.workspace(path) else { return }
        onLocalShown()
        if told?.what.unlisted == true, case .listed = terminals(path) { told = nil }
        if let shown = unseen {
            unseen = nil
            told = (path, shown)
        }
        local.render(LocalWorkspaceView.Shown(
            workspace: workspace, terminals: terminals(path), opening: wantedShell?.path == path, told: told?.path == path ? told?.what : nil,
            choosing: choosingFolder == path, removing: beingRemoved().contains(path)
        ))
    }

    /// This Mac's group and the page of its workspace shown drawn again, now or once shown: the list
    /// changed, its terminals did, or the person's own act on it. A Remove waiting on a listing that
    /// failed is dropped first.
    package func localsChanged() {
        dropTheRemoveUnlisted()
        localPainter.changed(hidden: isHidden)
    }

    /// The Remove waiting on this Mac's shells, whose listing failed, waits no more: the workbench
    /// forgot what waited on that listing, so it asks nothing, ever, wherever the person is; while
    /// the section is shown, it says why, as a Remove pressed then would.
    private func dropTheRemoveUnlisted() {
        guard let waiting = waitingRemove, case let .unlisted(why) = terminals(waiting.path) else { return }
        waitingRemove = nil
        guard !isHiddenOrHasHiddenAncestor else { return }
        tell(.notRemoved(waiting.name, why: why))
    }

    /// The Remove waiting on this Mac's shells asks nothing, ever, nor says why if its listing then
    /// fails: the person moved on (another page, the window closed or away, signed out).
    private func forgetTheRemove() {
        removeAsks += 1
        waitingRemove = nil
    }

    /// This Mac's name read again, and the panel's head drawn with it.
    package func readMacName() {
        nameOfMac = macName()
        render()
    }

    /// Whether this Mac's workspaces are shown, and so can be added to: only while signed in, as the
    /// welcome stands in the panel's place signed out.
    var addsWorkspaces: Bool {
        door == .signedIn
    }

    /// What a person does on a workspace of this Mac's page or its panel row: New Shell once its
    /// folder's look says it is there and the person still wants it; Remove from Sail asked once;
    /// Choose Folder through the system's chooser; Show in Finder, Copy Path and Open Settings at
    /// once; Open and End Session in Terminals.
    private func act(_ act: LocalWorkspaceView.Act) {
        told = nil
        switch act {
        case let .newShell(path): newShell(in: path)
        case let .remove(path): askToRemove(path)
        case let .chooseFolder(path): chooseAnotherFolder(for: path)
        case let .showInFinder(path): NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case let .copyPath(path):
            copied.clearContents()
            copied.setString(path, forType: .string)
        case .openSettings: NSWorkspace.shared.open(FilesPanel.privacySettings)
        case .open, .end, .listAgain: onLocal(act)
        }
        render()
    }

    /// A shell in workspace `path`, chosen for it, once a look at its folder answers that it is there,
    /// however long macOS's question or a slow disk takes; meanwhile its New Shell is in flight. An
    /// answer the person no longer waits for (another workspace or ask since, or the section left)
    /// starts nothing.
    private func newShell(in path: String) {
        choose(path, keepingThePanel: true)
        shellAsks += 1
        let ask = (path: path, ask: shellAsks)
        wantedShell = ask
        Task { [weak self] in
            guard let self else { return }
            let looked = await locals.open(path)
            guard wantedShell?.ask == ask.ask else { return }
            wantedShell = nil
            if looked?.offers.contains(.newShell) == true, model.chosenLocal == path, !isHiddenOrHasHiddenAncestor { onLocal(.newShell(path)) }
            render()
        }
    }

    /// Remove from Sail on workspace `path`, asked once on the window once this Mac's terminals are
    /// listed (restored first, before which none is known), its question counting the shells still
    /// running: they end and their tabs close, the folder stays. A listing that answers once the
    /// person moved on (another page, the section left, another Remove) asks nothing; one that failed,
    /// then or once it does, asks nothing and says why where the person is. A workspace being
    /// removed, or moved to a folder chosen still looked at, is asked nothing, then or once listed.
    private func askToRemove(_ path: String) {
        guard let workspace = removable(path) else { return }
        removeAsks += 1
        let asked = removeAsks, shown = model.chosenLocal
        waitingRemove = (asked, path, workspace.name)
        let listed = whenListed { [weak self] in
            guard let self else { return }
            if waitingRemove?.ask == asked { waitingRemove = nil }
            guard removeAsks == asked, model.chosenLocal == shown, !isHiddenOrHasHiddenAncestor else { return }
            ask(toRemove: path)
        }
        guard !listed, let why = terminals(path).why else { return }
        waitingRemove = nil
        tell(.notRemoved(workspace.name, why: why))
    }

    private func ask(toRemove path: String) {
        guard let workspace = removable(path), let window, window.attachedSheet == nil else { return }
        let asked = LocalWords.removeQuestion(workspace.name, shells: terminals(path).rows.filter { $0.ended == nil }.count)
        let sheet = Sheet(title: asked.title, body: asked.detail, confirm: LocalWords.remove, kind: .destructive, look: look, titleFont: titleFont)
        removing = sheet
        sheet.ask(on: window) { [weak self] confirmed in
            guard let self else { return }
            removing = nil
            guard confirmed else { return }
            onLocal(.remove(path))
            if model.chosenLocal == path { choose(locals.home) }
        }
    }

    /// Add Workspace: a folder chosen with the system's chooser, then added, or the workspace already
    /// listing it chosen; while it is looked at the head's + is in flight. A folder refused is said
    /// where the person is (``tell(_:)``). Nothing is asked while a sheet already asks, or while a
    /// folder chosen is still looked at.
    func addWorkspace() {
        guard addsWorkspaces, let window, window.attachedSheet == nil, panel.addWorkspace.busyWord == nil else { return }
        chooseFolder(LocalWords.add, window) { [weak self] chosen in
            guard let self, let chosen else { return }
            panel.adding(LocalWorkspaceView.adding)
            Task { [weak self] in
                guard let self else { return }
                do throws(LocalWorkspaces.Refusal) {
                    let added = try await locals.add(chosen)
                    panel.adding(nil)
                    choose(added.workspace.path)
                } catch {
                    panel.adding(nil)
                    tell(.refused(error.description))
                }
            }
        }
    }

    /// What came of the person's act, said where they are: over the page of this Mac's workspace
    /// shown, else over the project's page shown as the panel's refusals are, else over Home's page,
    /// chosen to say it. That shells may still run waits for the next page of this Mac's workspace
    /// shown, a warning, as no project's page tells of this Mac; signed out, it is the last person's,
    /// so it is not kept for the next.
    func tell(_ what: LocalWorkspaceView.Told) {
        if case .mayStillRun = what {
            guard door == .signedIn else { return }
            unseen = what
            return localPainter.changed(hidden: isHidden)
        }
        if model.chosenLocal == nil, model.folderRefused(what.words) { return render() }
        if model.chosenLocal == nil { choose(locals.home) }
        told = (model.chosenLocal ?? locals.home, what)
        render()
    }

    /// Choose Folder on gone workspace `path`'s page: the folder chosen lists it in its place, or the
    /// workspace already listing that folder is chosen; asked again while that folder is looked at,
    /// it asks nothing.
    private func chooseAnotherFolder(for path: String) {
        guard choosingFolder == nil, let window, window.attachedSheet == nil else { return }
        chooseFolder(LocalWords.chooseFolder, window) { [weak self] chosen in
            guard let self, let chosen else { return }
            choosingFolder = path
            render()
            Task { [weak self] in
                guard let self else { return }
                defer {
                    choosingFolder = nil
                    render()
                }
                do throws(LocalWorkspaces.Refusal) {
                    if let moved = try await locals.move(path, to: chosen) { choose(moved.workspace.path) }
                } catch {
                    told = (path, .refused(error.description))
                    render()
                }
            }
        }
    }

    /// Workspace `path` when Remove may ask of it: listed, not Home, not being removed, and not moved
    /// to a folder chosen still looked at.
    private func removable(_ path: String) -> LocalWorkspace? {
        guard let workspace = locals.workspace(path), !workspace.isHome, !beingRemoved().contains(path), choosingFolder != path else { return nil }
        return workspace
    }

    /// The system's folder chooser, as ``chooseFolder`` runs it in the app.
    static func folderChooser(_ prompt: String, _ window: NSWindow, _ answer: @escaping @MainActor (String?) -> Void) {
        let chooser = NSOpenPanel()
        chooser.canChooseFiles = false
        chooser.canChooseDirectories = true
        chooser.allowsMultipleSelection = false
        chooser.canCreateDirectories = true
        chooser.prompt = prompt
        chooser.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        chooser.beginSheetModal(for: window) { response in
            answer(response == .OK ? chooser.url?.path : nil)
        }
    }

    /// The card while a session held at launch is checked: that wait, Sail's mark drawing itself
    /// over its words, the control plane named with no ellipsis.
    package static func connecting(to host: String) -> String {
        "Connecting to \(host)"
    }

    /// The card: the session held at launch being checked, or an empty state saying the control
    /// plane is out of reach with when it was last tried; signed out, nothing.
    private func showCard(_ screen: WorkspacesModel.Screen?) {
        if case let .asking(host) = door { return showAsking(host) }
        card.subviews.forEach { $0.removeFromSuperview() }
        guard case let .unreachable(said)? = screen else {
            cardSaid = []
            return
        }
        cardSaid = [said.title, said.body].filter { !$0.isEmpty }
        var actions = makeExits()
        if said.action != nil {
            let first = SailButton("Try Again", kind: .primary, look: look, target: self, action: #selector(askAgain(_:)))
            first.shortcut("r", modifiers: .command, mono: mono)
            tryAgain = first
            actions.insert(first, at: 0)
        }
        let line = triedAt.map { "last tried " + Self.clock.string(from: $0) }
        let empty = EmptyState(icon: .cloudOff, title: said.title, body: said.body, actions: actions, line: line, look: look, titleFont: titleFont)
        empty.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(empty)
        NSLayoutConstraint.activate([
            empty.leadingAnchor.constraint(equalTo: card.leadingAnchor), empty.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            empty.topAnchor.constraint(equalTo: card.topAnchor), empty.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
    }

    /// The mark already drawing stays, in this look, so a redraw while asking does not begin its
    /// cycle again. It spans the card's width, so its centre is the card's on any pixel grid: a view as
    /// wide as its label would stand half a point off on a 1x screen wherever the two widths' parities
    /// differ. The two ways out stand under it, the group as a whole centred in the card.
    private func showAsking(_ host: String) {
        let words = Self.connecting(to: host)
        cardSaid = [words]
        if let drawing = card.subviews.first as? BrandMark, drawing.presentation == .drawing(label: words) {
            drawing.look = look
            exits.forEach { $0.look = look }
            return
        }
        card.subviews.forEach { $0.removeFromSuperview() }
        let mark = BrandMark(.drawing(label: words), look: look, mono: mono)
        mark.translatesAutoresizingMaskIntoConstraints = false
        let row = NSStackView(views: makeExits())
        row.spacing = Look.Space.s
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(mark)
        card.addSubview(row)
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: card.leadingAnchor), mark.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            mark.topAnchor.constraint(equalTo: card.topAnchor), row.topAnchor.constraint(equalTo: mark.bottomAnchor, constant: Look.Space.xxl),
            row.centerXAnchor.constraint(equalTo: card.centerXAnchor), row.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
    }

    /// Change Server and Sign Out, quiet, the way out of every card that waits on the control plane.
    private func makeExits() -> [SailButton] {
        exits = [("Change Server", #selector(changeServer(_:))), ("Sign Out", #selector(signOut(_:)))].map { title, action in
            SailButton(title, kind: .quiet, look: look, target: self, action: action)
        }
        exits.forEach { $0.isEnabled = canLeave }
        return exits
    }

    private static let clock = {
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss"
        return clock
    }()

    @objc private func changeServer(_: Any?) {
        onChangeServer()
    }

    @objc private func signOut(_: Any?) {
        onSignOut()
    }

    private var panelShown = true

    private func setPanel(shown: Bool) {
        panelShown = shown
        arrange()
    }

    /// What its panel has chosen may have changed: told after every drawing of what the model says.
    var onPlace: @MainActor () -> Void = {}

    /// The project, or This Mac's workspace by its folder, chosen in the panel; nil while none is.
    package var chosenPlace: String? {
        model.chosenLocal ?? model.chosen
    }

    /// The places its panel lists, each by what choosing it takes and what it is called: This Mac's
    /// workspaces, then the control plane's projects.
    package var places: [(name: String, title: String)] {
        locals.all.map { ($0.path, $0.name) } + model.panel.projects.map { ($0.name, $0.name) }
    }

    /// Whether its panel stands beside the content, not hidden nor floating over it.
    package var panelBeside: Bool {
        !panel.isHidden && contentLeading?.isActive == true
    }

    /// Whether `name` is a place its panel lists now.
    package func lists(_ name: String) -> Bool {
        WorkspacesModel.isLocal(name) ? locals.workspace(name) != nil : model.panel.projects.contains { $0.name == name }
    }

    /// Chooses `name` as a click on its row in the panel does, where the panel lists it: whether it
    /// did.
    @discardableResult
    package func go(to name: String) -> Bool {
        guard lists(name) else { return false }
        choose(name)
        return true
    }

    /// ⌃⌘S: on a narrow card the panel shown over the content or put away; on a wider one, hidden
    /// or shown beside it.
    @objc func toggleSidebar(_: Any?) {
        if isNarrow { overlaid.toggle() } else { tucked.toggle() }
        arrange()
    }

    /// Escape puts away the panel shown over the content; with none over it, it goes on up the
    /// chain.
    override public func cancelOperation(_ sender: Any?) {
        guard overlaid else { return passCancelUp() }
        overlaid = false
        arrange()
    }

    /// The panel put away on a wide card by ⌃⌘S.
    private var tucked = false

    private var isNarrow: Bool {
        Double(bounds.width) < Self.narrow
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
        if let window, let projectSheet {
            let (width, room) = Self.sheetRoom(window)
            projectSheet.fit(width: width, room: room)
        }
    }

    /// The panel beside the content, put away by ⌃⌘S, or hidden under a narrow card unless shown
    /// over it. It runs from `setFrameSize`, inside the superview's layout pass, and swaps the
    /// content's constraints only when the panel's place changes (crossing 720 pt, or ⌃⌘S).
    private func arrange() {
        guard let contentLeading, let contentFull else { return }
        let narrow = isNarrow, beside = panelShown && !narrow && !tucked
        let hidden = !panelShown || (narrow ? !overlaid : tucked)
        if panel.isHidden != hidden { panel.isHidden = hidden }
        let floating = !hidden && narrow
        if panelShadow.isHidden == floating { panelShadow.isHidden = !floating }
        guard contentLeading.isActive != beside else { return }
        if beside {
            contentFull.isActive = false
            contentLeading.isActive = true
        } else {
            contentLeading.isActive = false
            contentFull.isActive = true
        }
    }
}

extension ProjectView.Act {
    /// The workspace it would start, or start a session in, which a thread's computer not running refuses outside its thread.
    var starts: String? {
        switch self {
        case let .startAndOpen(name), let .newSession(name), let .startLast(name), let .start(name): name
        default: nil
        }
    }
}

extension WorkspacesModel.Screen {
    /// The listed row of workspace `name` in the project shown.
    func line(_ name: String) -> WorkspacesModel.Line? {
        guard case let .shown(_, .project(page)) = self else { return nil }
        return page.line(name)
    }

    /// A create was refused and its refusal is shown.
    var createRefused: Bool {
        guard case let .shown(_, .project(page)) = self, case let .list(table) = page.body else { return false }
        return !(table.create?.refusal.isEmpty ?? true)
    }

    /// The create row is open for a name, not under way.
    var createOpen: Bool {
        guard case let .shown(_, .project(page)) = self, case let .list(table) = page.body, let create = table.create else { return false }
        return !create.underWay
    }
}

extension WorkspacesView {
    /// What View ▸ ⌃⌘S says and does here: Hide Sidebar while the panel is shown; off, and why,
    /// while the section is one card with no projects beside it.
    var sidebarCommand: (title: String, enabled: Bool, reason: String?) {
        let title = panel.isHidden ? "Show Sidebar" : "Hide Sidebar"
        return panelShown && !isHidden ? (title, true, nil) : (title, false, "The sidebar lists projects, and none is listed here yet.")
    }
}
