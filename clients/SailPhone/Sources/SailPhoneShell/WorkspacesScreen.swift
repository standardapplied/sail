import SailAPI
import SailChat
import SailDesign
import SailTouch
import SailWorkbench
import UIKit

/// The Workspaces tab: the control plane's name over its projects, each opening in place to the
/// person's workspaces, which say their state only when they are not running. It draws what the
/// kit's desk leaves in its model; a pull asks again. A workspace's row opens its page.
@MainActor
public final class WorkspacesScreen: UIViewController {
    public static let title = "Workspaces"
    /// The system's symbol the Mac's rail shows for Workspaces, so the tab's too.
    public static let symbol = "shippingbox"

    public let desk: WorkspacesDesk
    public let list: TouchList
    /// The person's initial in the bar: their account.
    public var onAccount: @MainActor () -> Void = {}
    public private(set) var avatar: Avatar?
    /// A workspace's sessions were asked for and not listed: who is signed in is worth asking again.
    public var onRefused: @MainActor () -> Void = {}
    /// A chat's row on a workspace's page was tapped.
    public var onOpen: @MainActor (SessionLine) -> Void = { _ in }
    /// Opens a new chat in a workspace; why not, in words, where none opens.
    public var onNewChat: @MainActor (Place) async -> String? = { _ in nil }
    /// Asks what starts in a workspace, and shows New Session over its page.
    public var onNewSession: @MainActor (Place, UIViewController) async -> Void = { _, _ in }

    private let type: TouchType
    private let spinner = Spinner()
    private weak var page: WorkspaceScreen?

    public init(desk: WorkspacesDesk, type: TouchType) {
        self.desk = desk
        self.type = type
        list = TouchList(type: type)
        super.init(nibName: nil, bundle: nil)
        title = Self.title
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("WorkspacesScreen is made in code")
    }

    /// Everything the list says now, a line each, as a drive reads it.
    public var text: [String] {
        list.groups.flatMap { group in
            [group.head].compactMap { $0 } + group.rows.map { [$0.content.name, $0.content.detail, $0.content.end].compactMap { $0 }.joined(separator: " · ") } + group.words
        }
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ground { $0.canvas }
        view.addSubview(list)
        view.addSubview(spinner)
        list.fill(view)
        NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor), spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        list.onRefresh = { [unowned self] in await desk.askProjects().value }
        desk.onChange = { [weak self] in self?.render() }
        render()
    }

    /// Who is signed in changed: their initial in the bar.
    public func show(person initial: String?) {
        avatar = TouchBar.account(initial, on: self, type: type) { [unowned self] in onAccount() }
    }

    private func render() {
        spinner.isHidden = desk.model.screen != .loading
        switch desk.model.screen {
        case .loading: list.show([])
        case let .unreachable(empty): list.show([TouchList.Group(words: [empty.title, empty.body, empty.line].compactMap { $0 })])
        case let .shown(panel, _):
            let said = [panel.emptyLine, panel.stale ? WorkspacesModel.stale : nil].compactMap { $0 }
            list.show([TouchList.Group(head: panel.controlPlane, rows: panel.projects.flatMap(rows), words: said)])
        }
        if let page, let state = state(of: page.place) { page.show(state) }
    }

    /// The state the list now has for the workspace at `place`; nil while it lists none.
    private func state(of place: WorkspaceScreen.Place) -> RunState? {
        guard case let .shown(panel, _) = desk.model.screen else { return nil }
        let listed = panel.projects.first { $0.name == place.project }?.holds?.yours.first { $0.name == place.name }
        return listed.map { RunState.of($0.state, busy: $0.busy) }
    }

    private func rows(_ project: WorkspacesModel.Project) -> [TouchRow] {
        var head = TouchRow.Content(name: project.name)
        head.strong = true
        head.letter = project.name.first.map { String($0) }
        head.lead = .disclosure(open: project.expanded)
        let name = project.name
        var rows = [TouchRow(head, type: type) { [unowned self] in desk.toggle(name) }]
        guard project.expanded, let nest = project.holds else { return rows }
        for workspace in nest.yours {
            var content = TouchRow.Content(name: workspace.name)
            content.nested = true
            content.opens = true
            content.end = RunState.of(workspace.state, busy: workspace.busy).said
            rows.append(TouchRow(content, type: type) { [unowned self] in open(workspace, in: name) })
        }
        for words in [nest.othersSaid, nest.failed, nest.empty ? WorkspacesModel.noWorkspaces(in: name) : nil].compactMap({ $0 }) {
            var content = TouchRow.Content(name: words)
            content.nested = true
            rows.append(TouchRow(content, type: type))
        }
        return rows
    }

    private func open(_ workspace: WorkspacesModel.Workspace, in project: String) {
        guard let client = desk.client else { return }
        let place = WorkspaceScreen.Place(project: project, name: workspace.name), state = RunState.of(workspace.state, busy: workspace.busy)
        let page = WorkspaceScreen(place, state: state, handle: desk.model.person.handle, type: type) { [weak self] () async -> RunnerSessions? in
            do {
                return try await client.send(.sessions(workspace: place.name, project: place.project))
            } catch {
                self?.onRefused()
                return nil
            }
        }
        page.onPull = { [desk] in await desk.askProjects().value }
        page.onOpen = { [unowned self] line in onOpen(line) }
        page.onNewChat = { [unowned self] in await onNewChat(.workspace(project: place.project, name: place.name)) }
        page.onNewSession = { [unowned self, unowned page] in await onNewSession(.workspace(project: place.project, name: place.name), page) }
        self.page = page
        TouchBar.pushed(page)
        navigationController?.pushViewController(page, animated: true)
    }
}

/// A workspace's page: its name in the bar, its project and its state when it is not running, and
/// the person's live sessions in it as a list. Its state is the list's own, told again whenever the
/// list hears of it; a pull asks the list and the sessions again. A row opens its chat or its
/// terminal; under them New Chat, and New Session, which asks what starts here.
@MainActor
public final class WorkspaceScreen: UIViewController {
    public struct Place: Equatable, Sendable {
        public let project: String
        public let name: String
    }

    public static let sessions = "Sessions", unlisted = "Couldn’t list its sessions. Pull down to try again."

    public let list: TouchList
    public let place: Place
    /// The sessions asked for last: what a drive awaits.
    public private(set) var asked: Task<Void, Never>?
    /// Asks the list its workspaces again, before a pull asks the sessions.
    public var onPull: @MainActor () async -> Void = {}
    public var onOpen: @MainActor (SessionLine) -> Void = { _ in }
    /// Opens a new chat here; why not, in words, where none opens.
    public var onNewChat: @MainActor () async -> String? = { nil }
    /// Asks what starts here and shows New Session.
    public var onNewSession: @MainActor () async -> Void = {}
    /// The new chat or New Session asked for last: what a drive awaits.
    public private(set) var opening: Task<Void, Never>?

    private var listing: RunnerSessions?
    private var refusal: String?
    private var state: RunState
    private let handle: String
    private let type: TouchType
    private let ask: @MainActor () async -> RunnerSessions?

    public init(_ place: Place, state: RunState, handle: String, type: TouchType, ask: @escaping @MainActor () async -> RunnerSessions?) {
        self.place = place
        self.state = state
        self.handle = handle
        self.type = type
        self.ask = ask
        list = TouchList(type: type)
        super.init(nibName: nil, bundle: nil)
        title = place.name
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("WorkspaceScreen is made in code")
    }

    public var text: [String] {
        list.groups.flatMap { [$0.head].compactMap { $0 } + $0.rows.map { "\($0.content.name) · \($0.content.detail ?? "")" } + $0.words }
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ground { $0.canvas }
        view.addSubview(list)
        list.fill(view)
        list.onRefresh = { [unowned self] in
            await onPull()
            await listSessions()
        }
        show(nil, asked: false)
        asked = Task { [weak self] in await self?.listSessions() }
    }

    /// The workspace's state as the list now has it: one that began running lists its sessions.
    public func show(_ state: RunState) {
        guard state != self.state else { return }
        self.state = state
        show(nil, asked: false)
        asked = Task { [weak self] in await self?.listSessions() }
    }

    private func listSessions() async {
        guard state == .running else { return }
        show(await ask(), asked: true)
    }

    private func show(_ listing: RunnerSessions?, asked: Bool) {
        let about = TouchList.Group(head: place.project, words: [state.said].compactMap { $0 })
        guard state == .running, asked else { return list.show([about]) }
        self.listing = listing
        guard let listing else { return list.show([about, TouchList.Group(head: Self.sessions, words: [Self.unlisted])]) }
        let lines = SessionLine.lines(listing, in: .workspace(project: place.project, name: place.name), for: handle)
        let rows = lines.map { line -> TouchRow in
            var content = TouchRow.Content(name: line.name)
            content.detail = line.detail
            content.opens = true
            return TouchRow(content, type: type) { [unowned self] in onOpen(line) }
        }
        let said = rows.isEmpty ? [SessionLine.none] : []
        var new = TouchRow.Content(name: ChatWords.newChat)
        new.opens = true
        let start = TouchRow(new, type: type) { [unowned self] in newChat() }
        let session = TouchRow(TouchRow.Content(name: NewSessionWords.newSession), type: type) { [unowned self] in newSession() }
        list.show([about, TouchList.Group(head: Self.sessions, rows: rows, words: said), TouchList.Group(rows: [start, session], words: [refusal].compactMap { $0 })])
    }

    /// New Session, once at a time, and never while a new chat is asked.
    private func newSession() {
        guard opening == nil else { return }
        opening = Task { [weak self] in
            await self?.onNewSession()
            self?.opening = nil
        }
    }

    /// New Chat, once at a time; a refusal is said under it until the next try.
    private func newChat() {
        guard opening == nil else { return }
        opening = Task { [weak self] in
            let words = await self?.onNewChat()
            guard let self else { return }
            opening = nil
            guard words != refusal else { return }
            refusal = words
            show(listing, asked: true)
        }
    }
}
