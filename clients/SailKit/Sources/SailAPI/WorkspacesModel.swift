import Foundation

/// What the Workspaces view shows, from what the person did and what the server answered: the left
/// panel's projects, this Mac's workspaces first, and the chosen project's workspaces (yours, then other
/// people's) with opening and creating one. The view only draws ``screen`` and sends the person's
/// actions here; every word a person reads is the server's or this model's, never a command or a
/// route.
public struct WorkspacesModel: Sendable {
    public struct Person: Equatable, Sendable {
        public let handle: String
        public let admin: Bool
        /// Whether the role was confirmed by the control plane this time; not yet, the panel says so
        /// and a refusal says it may follow from it. Keeping the last confirmed role for what is
        /// offered belongs to the reach spec (`sail-app-says-when-it-cannot-reach-the-control-plane`).
        public let confirmed: Bool
        public let controlPlane: String
        /// Their `whoami` names the write capability, which a project's create needs (the journal
        /// decides it), and the build one, which its template's build needs: a project no one here
        /// could build would go nowhere.
        public let creates: Bool
        /// Their `whoami` names the build capability: a template's build is theirs to ask again.
        public let builds: Bool

        public init(handle: String, admin: Bool, confirmed: Bool, controlPlane: String, creates: Bool = false, builds: Bool = false) {
            self.handle = handle
            self.admin = admin
            self.confirmed = confirmed
            self.controlPlane = controlPlane
            self.creates = creates
            self.builds = builds
        }

        /// The control plane as a person reads it: its host, and its port when it has one.
        public var named: String {
            (try? ControlPlane(address: controlPlane))?.named ?? controlPlane
        }

        /// Who `signedIn` is, as its `whoami` confirmed this time, at the control plane's full
        /// address (two control planes on one host are two places); no one, signed out.
        public init(_ signedIn: SignedIn?) {
            let whoami = signedIn.flatMap { try? $0.whoami.get() }
            self.init(
                handle: whoami?.fde ?? signedIn?.fde ?? "", admin: whoami?.role == .known(.admin), confirmed: whoami != nil,
                controlPlane: signedIn?.controlPlane.description ?? "", creates: whoami.map { [Open<Capability>.known(.write), .known(.build)].allSatisfy($0.capabilities.contains) } ?? false,
                builds: whoami?.capabilities.contains(.known(.build)) ?? false
            )
        }
    }

    public enum Screen: Equatable, Sendable {
        /// Nothing listed yet.
        case loading
        /// The projects could not be listed and nothing is shown: what went wrong, and that the
        /// terminals here are untouched.
        case unreachable(Empty)
        case shown(Panel, Content)
    }

    /// The left panel: this Mac's group, then the control plane's projects under its host, each open
    /// one with the person's own workspaces under it.
    public struct Panel: Equatable, Sendable {
        public let projects: [Project]
        /// The project chosen, or the folder of this Mac's workspace chosen, which starts with "/" as
        /// no project's name does.
        public let chosen: String?
        /// The person's own workspace chosen in the project chosen, whose row under it is the panel's
        /// row chosen while that project is open.
        public let chosenRow: String?
        /// The control plane's host, which heads its projects' group.
        public let controlPlane: String
        /// Who is signed in and their role ("ana · member"), which the empty card's line says.
        public let who: String
        /// The control plane's projects were listed: until then its head counts nothing.
        public let listed: Bool
        /// What the panel says when it lists no project: none open to the person, or, never listed,
        /// that the control plane could not be asked.
        public let emptyLine: String?
        /// Never listed, for a failure that asking again can mend: Try Again under that line.
        public let tryAgain: Bool
        /// What is shown is the last listed, its refresh having failed: the panel is drawn dimmed.
        public let stale: Bool
        /// Create Project is offered beside the projects listed: wherever the main area does not
        /// offer it, which it does only with no project and no local workspace shown.
        public let creates: Bool
    }

    public struct Project: Equatable, Sendable {
        public let name: String
        public let mark: Mark?
        /// It is open in the panel: what it holds is listed under it.
        public let expanded: Bool
        /// What it holds as last listed while it is open; nil while shut, or before its workspaces were
        /// asked and answered.
        public let holds: Nest?
    }

    /// What a project holds as the panel says it, from the one listing its page shows: the person's
    /// own workspaces, how many of other people's, and, when its listing failed, a line saying so.
    public struct Nest: Equatable, Sendable {
        public let yours: [Workspace]
        public let others: Int
        public let failed: String?

        public init(yours: [Workspace], others: Int, failed: String?) {
            self.yours = yours
            self.others = others
            self.failed = failed
        }

        /// The one row other people's workspaces are in the panel; nil for none.
        public var othersSaid: String? {
            others == 0 ? nil : "Other people's · \(others)"
        }

        /// It holds nothing to show: listed with no workspace and no failure.
        public var empty: Bool {
            yours.isEmpty && others == 0 && failed == nil
        }
    }

    /// One of the person's own workspaces under its project in the panel, as its page's row says it.
    public struct Workspace: Equatable, Sendable {
        public let name: String
        /// Its thread's title, a thread's computer's alone (``WorkspaceRow/title(for:)``).
        public let title: String?
        public let state: Open<WorkspaceState>
        /// What is under way on it, its state said so.
        public let busy: Action?
        /// What Return does on it, as its page's row's Open or Start and Open; nil, nothing.
        public let primary: Primary?
        /// Its + offers New Session, as its page's row does.
        public let newSession: Bool
        /// What can start in it is being asked, its + in flight as its page's row's is.
        public let askingAgents: Bool

        public init(name: String, title: String? = nil, state: Open<WorkspaceState>, busy: Action?, primary: Primary?, newSession: Bool, askingAgents: Bool = false) {
            self.name = name
            self.title = title
            self.state = state
            self.busy = busy
            self.primary = primary
            self.newSession = newSession
            self.askingAgents = askingAgents
        }

        /// What a person reads as its name: its thread's title, else its name.
        public var named: String {
            title ?? name
        }

        init(_ line: Line) {
            self.init(name: line.name, title: line.title, state: line.state, busy: line.busy, primary: line.primary, newSession: line.menu.contains(.newSession), askingAgents: line.askingAgents)
        }
    }

    /// What the panel says under a project whose workspaces could not be listed.
    public static let unlisted = "Couldn’t list its workspaces"
    /// Said where a list has no room for a dimmed head: what is shown was listed before the control
    /// plane stopped answering.
    public static let stale = "Can’t reach the control plane. This list may be old."

    /// A project with no workspace of the person's or anyone's.
    public static func noWorkspaces(in project: String) -> String {
        "No workspaces in \(project) yet"
    }

    /// A project's template when no version is current, as its row says it.
    public enum Mark: Equatable, Sendable {
        case noTemplate, building, buildFailed
    }

    /// Whose a row is, as its owner column says it.
    public enum Owner: Equatable, Sendable {
        case person(String)
        /// The server names no one: the owner's account is not active (removed or disabled, which
        /// the server does not tell apart).
        case inactive
        /// No one owns it.
        case nobody
    }

    public enum Content: Equatable, Sendable {
        case noProjects(Empty)
        case project(Page)
        /// The page of this Mac's workspace at that folder.
        case local(String)
    }

    public struct Page: Equatable, Sendable {
        public let name: String
        /// The line under the project's name.
        public let lede: String
        public let canCreate: Bool
        /// Why New Workspace is unavailable, said beside it; nil while it is offered.
        public let createWhy: String?
        public let banner: Notice?
        public let body: Body
        /// The list is the last one taken, its refresh having failed: drawn dimmed.
        public let stale: Bool
        public let listedAt: Date?

        /// Workspace row `name`'s line, nil while it is not listed.
        public func line(_ name: String?) -> Line? {
            guard case let .list(table) = body else { return nil }
            return (table.yours + table.others).first { $0.name == name }
        }

        /// The keys its foot names with row `chosen` chosen and the keys `held` so, each only while it
        /// does what it says: none with no workspace row chosen, nor while nothing of the window holds
        /// them; Return and ⌥⌘T, the list's own keys, only while the list holds them, Return only where
        /// the row opens (its Open or Start and Open, which Return presses); ⌘N, New Workspace's key
        /// equivalent, which reaches it from anywhere in the window, while a workspace can be made.
        public func keys(chosen: String?, held: Held) -> [Key] {
            guard let line = line(chosen), held != .none else { return [] }
            let listed: [Key] = held == .list ? (line.primary == nil ? [] : [.open]) + [.newSession] : []
            return listed + (canCreate ? [.newWorkspace] : [])
        }
    }

    /// A key a page's foot names.
    public enum Key: Equatable, Sendable {
        case open, newSession, newWorkspace
    }

    /// What holds the keys, as the app's one rule for it says (the first responder of a window that
    /// is key): the list; another view of the page's window, which is key; or nothing of that
    /// window, a sheet over it or another window being key.
    public enum Held: Equatable, Sendable {
        case list, window, none
    }

    public enum Body: Equatable, Sendable {
        case loading
        /// The list could not be had; the banner says why.
        case unlisted
        case empty(Empty)
        case list(Table)
        /// No workspace yet, and the template's build under way, ended short, or asked and not started.
        case build(BuildCard)
    }

    public struct Empty: Equatable, Sendable {
        public let title: String
        public let body: String
        public let line: String?
        /// Nil when nothing a person can press would mend it.
        public let action: EmptyAction?
        /// Something is missing rather than empty: the tile is dashed.
        public let missing: Bool
    }

    public enum EmptyAction: Equatable, Sendable {
        case newWorkspace, checkAgain, createProject
    }

    public struct Notice: Equatable, Sendable {
        public enum Tone: Equatable, Sendable {
            case warning, error
        }

        public let tone: Tone
        public let title: String
        public let line: String
        /// Its Try Again asks again for the list it could not get.
        public let tryAgain: Bool

        public init(tone: Tone, title: String, line: String, tryAgain: Bool) {
            self.tone = tone
            self.title = title
            self.line = line
            self.tryAgain = tryAgain
        }

        /// A list titled `title` that could not be had, said as `error` is at `place`, with Try
        /// Again when asking again can mend it.
        static func failed(_ title: String, _ error: SailError, at place: String) -> Notice {
            Notice(tone: .error, title: title, line: error.said(at: place), tryAgain: error.mayTryAgain)
        }
    }

    public struct Table: Equatable, Sendable {
        public let yours: [Line]
        public let others: [Line]
        public let create: CreateLine?
        /// The create under way, drawn as the row it will be: its name, its instance, Creating.
        public let creating: Line?
        public let count: Int
    }

    public struct Line: Equatable, Sendable {
        public let name: String
        /// Its thread's title, a thread's computer's alone and to its owner alone (``WorkspaceRow/title(for:)``).
        public let title: String?
        public let instance: String
        public let state: Open<WorkspaceState>
        /// It is the create under way here, not a row the server listed.
        public let creating: Bool
        /// It is the person's own.
        public let mine: Bool
        /// Whose it is, shown only when it is not the person's own.
        public let owner: Owner?
        public let chosen: Bool
        public let primary: Primary?
        /// Why it offers no Open: whose it is.
        public let why: String?
        /// Its ⋯ menu: on the person's own row that opens, New Session, after the harness they started
        /// last.
        public let menu: [Entry]
        /// How many of the person's sessions are live in it, terminals and chats, on their own
        /// running workspace.
        public let sessions: Int

        /// What a person reads as its name: its thread's title, else its name.
        public var named: String {
            title ?? name
        }

        /// What the row says of its sessions beside its state: nothing for none.
        public var sessionsSaid: String? {
            sessions == 0 ? nil : sessions == 1 ? "1 session" : "\(sessions) sessions"
        }
        /// What is under way on it, its row said so and its actions waiting.
        public let busy: Action?
        /// What can start in it is being asked, for its New Session panel.
        public let askingAgents: Bool
    }

    /// What a person does to a workspace that waits for the runner: Stop and Delete ask first; Start,
    /// offered where the person may start it but not open it (an admin, another person's), does not.
    public enum Action: Equatable, Sendable {
        case start
        case stop
        case delete(force: Bool)
    }

    /// One question asked before a stop or a delete, a value the sheet is made from and holds: its
    /// project, its workspace, what it does, and the words the person reads. Confirming sends exactly
    /// this; a forced delete is only ever the question made from the server's "holds work" refusal of
    /// that workspace.
    public struct Question: Equatable, Sendable {
        public let project: String
        public let name: String
        public let action: Action
        public let title: String
        public let body: String
        public let confirm: String
        /// The person's own terminals counted when it was asked (a stop of their own workspace).
        public let terminals: Int?
        /// What the server said beyond the sentence shown, kept for the log.
        public let detail: String?
        /// Asked once each, so a question asked again in the same words is still another.
        let asked: Int
    }

    /// What a person's choice of Stop or Delete does: sends at once (a stop that ends nothing), asks
    /// this question, or nothing (the row is under way, or another question is open).
    public enum Asked: Equatable, Sendable {
        case send(project: String, name: String, action: Action)
        case question(Question)
    }

    public enum Primary: Equatable, Sendable {
        case open, startAndOpen
    }

    /// A row's action. New Session opens the panel of what can start in it; starting the harness
    /// last started (`startLast`, by that harness's name) starts it again without the panel.
    public enum Entry: Equatable, Sendable {
        case open, startAndOpen, startLast(String), newSession, copyName, start, stop, delete
    }

    /// The server's rule for a workspace's name, said under the name field.
    public static let nameRule = "Lowercase letters, digits and dashes."

    /// A project's create row: the name typed, sent, or refused. Each project keeps its own, so an
    /// answer lands on the project it was asked for wherever the person is by then.
    public struct CreateLine: Equatable, Sendable {
        public var name: String
        public var underWay: Bool
        /// The server's refusal, a line each; empty when none.
        public var refusal: [String]
        /// A workspace of that name in the project's list as shown, which the refusal offers to show.
        public var existing: String?

        public init(name: String, underWay: Bool, refusal: [String], existing: String?) {
            self.name = name
            self.underWay = underWay
            self.refusal = refusal
            self.existing = existing
        }
    }

    /// Who is signed in; a new role or its confirmation keeps what is shown and under way.
    public var person: Person
    /// The device the page is shown on, which its words name.
    public let device: Device
    /// The harness the person started last, by its name: their own rows offer to start it again.
    public var lastStarted: String?
    /// The workspace whose agents route is being asked, for its New Session panel, by its project
    /// and its name: another project's workspace of the same name is not asked.
    public var askingAgentsIn: (project: String, workspace: String)?
    /// The control plane's project chosen, kept while a workspace of this Mac's is shown in its place.
    public private(set) var chosen: String?
    /// The folder of this Mac's workspace shown, not ``chosen``.
    public private(set) var chosenLocal: String?

    /// Whether `chosen`, a name the panel chose or kept, is a workspace of this Mac's: its folder,
    /// which starts with "/" as no project's name does.
    public static func isLocal(_ chosen: String) -> Bool {
        chosen.hasPrefix("/")
    }

    public private(set) var chosenRow: String?
    private var projects: [ProjectSummary]?
    private var projectsFailure: SailError?
    private var projectsAsked = 0
    /// Every project's workspaces as listed, the panel's and the pages' alike.
    private var listing = WorkspaceListing()
    private var listedAt: [String: Date] = [:]
    private var listFailures: [String: SailError] = [:]
    /// The projects open in the panel: the person's arrangement on this Mac, never sent anywhere.
    public private(set) var expanded: Set<String>
    private var creates: [String: CreateLine] = [:]
    /// The person's live sessions in each of their workspaces, by workspace, as last listed.
    private var sessions: [String: Int] = [:]
    /// The newest request for each workspace's sessions, so an older answer never replaces it.
    private var sessionsAsked: [String: Int] = [:]
    private var sessionsAskedCount = 0
    /// The workspace created in this project, chosen once a list shows it.
    private var choosingAfterList: [String: String] = [:]
    /// The project the person created, chosen when the projects listed next show it.
    private var created: String?
    /// Each project's template as last read, which its build card is drawn from, and the projects
    /// asked last when it was read: a list asked no later is older than the read. A project listed
    /// away forgets them, and how its last read went.
    private var templates: [String: TemplateStatus] = [:]
    private var readAt: [String: Int] = [:]
    /// The projects whose last read got no answer, with what is said of it.
    private var templateMissed: [String: String] = [:]
    /// The projects whose last read the server refused, with its words (none when the session ended:
    /// the welcome says that): read again only once the page is shown again.
    private var templateRefused: [String: [String]] = [:]
    /// The projects whose build was asked and not yet answered.
    private var buildsAsked: Set<String> = []
    /// What a project's build card says of the build asked that did not start (its refusal, or that
    /// it got no answer), until a build is asked again, or the template reads as building or ready.
    private var buildSaid: [String: [String]] = [:]
    /// The projects whose build got no answer: their template is read to learn whether it started.
    private var buildUnanswered: Set<String> = []
    /// Where the person reads a clock: a build's start is said in it.
    public var timeZone = TimeZone.current

    /// The chosen project's create row.
    private var create: CreateLine? {
        get { chosen.flatMap { creates[$0] } }
        set { if let chosen { creates[chosen] = newValue } }
    }

    /// The model for `person` on `device`, the project they chose last (`chosen`) kept chosen while
    /// it is listed and open with those they left `expanded`.
    public init(person: Person, on device: Device, chosen: String? = nil, expanded: [String] = []) {
        self.person = person
        self.device = device
        let local = chosen.map(Self.isLocal) == true
        chosenLocal = local ? chosen : nil
        self.chosen = local ? nil : chosen
        self.expanded = Set(expanded + [self.chosen].compactMap { $0 })
    }

    // MARK: Projects and lists

    /// Takes the projects listed; the first is chosen when none still is, and a project no longer
    /// listed is no longer open. Returns the list request the chosen project needs: a project chosen
    /// again is listed again too, as what was shown before may have changed, keeping what is under
    /// way on it.
    @discardableResult
    public mutating func projectsListed(_ result: Result<ProjectList, SailError>, request: Int? = nil) -> Int? {
        if let request, request != projectsAsked { return nil }
        switch result {
        case let .success(list):
            projects = list.projects.map { listed in
                guard let request, let read = templates[listed.name], readAt[listed.name, default: 0] >= request else { return listed }
                return ProjectSummary(name: listed.name, containerStatus: listed.containerStatus, template: read.state)
            }
            projectsFailure = nil
            expanded.formIntersection(list.projects.map(\.name))
            buildSaid = buildSaid.filter { name, _ in list.projects.contains { $0.name == name && [.known(.missing), .known(.failed)].contains($0.template) } }
            let listed = Set(list.projects.map(\.name))
            buildUnanswered.formIntersection(listed)
            templates = templates.filter { listed.contains($0.key) }
            readAt = readAt.filter { listed.contains($0.key) }
            templateMissed = templateMissed.filter { listed.contains($0.key) }
            templateRefused = templateRefused.filter { listed.contains($0.key) }
            if let created {
                self.created = nil
                if list.projects.contains(where: { $0.name == created }) {
                    chosenLocal = nil
                    return select(created)
                }
            }
            guard let name = list.projects.first(where: { $0.name == chosen })?.name ?? list.projects.first?.name else {
                chosen = nil
                listing.clear()
                return nil
            }
            return name == chosen ? listAgain() : select(name)
        case let .failure(error):
            projectsFailure = error
            return nil
        }
    }

    /// The projects asked for again, the request's number: an older answer is dropped. With none ever
    /// listed, the loading frame, not the last failure, shows until the answer comes.
    @discardableResult
    public mutating func askingProjects() -> Int {
        if projects == nil { projectsFailure = nil }
        projectsAsked += 1
        return projectsAsked
    }

    /// Chooses project `name` in a local workspace's place, its list's request. A create row typed or
    /// sent in a project stays with it.
    public mutating func choose(_ name: String) -> Int {
        chosenLocal = nil
        return select(name)
    }

    /// Shows this Mac's workspace at folder `path`: nothing is asked, and the control plane's
    /// project chosen stays so.
    public mutating func chooseLocal(_ path: String) {
        chosenLocal = path
    }

    private mutating func select(_ name: String) -> Int {
        chosen = name
        chosenRow = nil
        sessions = [:]
        let request = listing.ask(name)
        if refused[name] != nil, refused[name]?.since == nil { refused[name]?.since = request }
        askNextWaiting()
        return request
    }

    /// The chosen project's list asked again (⌘R, Try Again, after an action).
    public mutating func listAgain() -> Int {
        listing.ask(chosen)
    }

    /// Takes a list answered for request `request` when it is still its project's latest; `at` is when.
    public mutating func listed(_ result: Result<WorkspaceList, SailError>, request: Int, at: Date) {
        switch result {
        case let .success(list):
            guard let project = listing.take(list.workspaces, request: request) else { return }
            listedAt[project] = at
            listFailures[project] = nil
            if let since = refused[project]?.since, request > since { refused[project] = nil }
            forgetGone(in: project, request: request)
            if project == chosen, let wanted = choosingAfterList[project], list.workspaces.contains(where: { $0.name == wanted }) {
                chosenRow = wanted
                choosingAfterList[project] = nil
            }
        case let .failure(error):
            guard let project = listing.project(of: request) else { return }
            listFailures[project] = error
        }
    }

    /// The project request `request` lists, while it is that project's latest.
    public func project(of request: Int) -> String? {
        listing.project(of: request)
    }

    /// Opens `project` in the panel: the request for its workspaces when they were never asked, or
    /// their last listing failed; nil when what was listed serves.
    public mutating func expand(_ project: String) -> Int? {
        expanded.insert(project)
        guard !listing.asked(project) || listFailures[project] != nil else { return nil }
        return listing.ask(project)
    }

    public mutating func collapse(_ project: String) {
        expanded.remove(project)
    }

    /// A refresh of every open project but the one chosen, which the projects' own answer lists:
    /// the requests, in the panel's order; none while the projects' last answer failed.
    public mutating func askExpanded() -> [Int] {
        guard projectsFailure == nil else { return [] }
        return (projects ?? []).map(\.name).filter { expanded.contains($0) && $0 != chosen }.map { listing.ask($0) }
    }

    /// The number of a new request for `workspace`'s sessions in the project shown.
    public mutating func askingSessions(of workspace: String) -> Int {
        sessionsAskedCount += 1
        sessionsAsked[workspace] = sessionsAskedCount
        return sessionsAskedCount
    }

    /// Takes how many live sessions of the person's own `listing`, the answer to `request`, holds in
    /// workspace `workspace` of the project shown, for its row; a listing for a project no longer
    /// shown, or one older than the newest asked, is dropped.
    public mutating func sessionsListed(_ listing: RunnerSessions, project: String, workspace: String, request: Int) {
        guard project == chosen, sessionsAsked[workspace] == request else { return }
        sessions[workspace] = listing.live(for: person.handle).count + listing.liveChats(for: person.handle).count
    }

    public mutating func chooseRow(_ name: String?) {
        chosenRow = name
    }

    // MARK: Create

    /// Opens the create row, the one row marked while it is open.
    public mutating func beginCreate() {
        guard canCreate else { return }
        create = CreateLine(name: "", underWay: false, refusal: [], existing: nil)
        chosenRow = nil
    }

    public mutating func type(_ name: String) {
        guard create?.underWay == false else { return }
        create = CreateLine(name: name, underWay: false, refusal: [], existing: nil)
    }

    /// The name to create, now under way; nil when nothing can be sent.
    public mutating func sendCreate() -> String? {
        guard let line = create, !line.underWay, !line.name.isEmpty else { return nil }
        create?.underWay = true
        return line.name
    }

    /// Takes the answer to the create sent in `project`, wherever the person is now: a created
    /// workspace is chosen once listed (the request to list that project again, shown or not, as its
    /// rows are the panel's too); a refusal is said under the name in that project's row, kept to be
    /// fixed.
    public mutating func created(_ result: Result<WorkspaceCreated, SailError>, project: String) -> Int? {
        guard let sent = creates[project], sent.underWay else { return nil }
        switch result {
        case let .success(created):
            creates[project] = nil
            choosingAfterList[project] = created.workspace
            return listing.ask(project)
        case let .failure(error):
            creates[project] = CreateLine(name: sent.name, underWay: false, refusal: lines(error), existing: nil)
            return nil
        }
    }

    /// Project `name` was created here: it is chosen, in a local workspace's place too, when the projects
    /// listed next show it.
    public mutating func projectCreated(_ name: String) {
        created = name
    }

    /// Asks project `name`'s build: false while one asked is not yet answered, so Build Again pressed
    /// again asks nothing.
    public mutating func asksBuild(_ name: String) -> Bool {
        buildsAsked.insert(name).inserted
    }

    /// The build of project `name`'s template answered: started or joined, its card drawn from the
    /// answer; refused, said on its card in the server's words and what to do; not answered, its
    /// template read to learn whether it started, said on its card only if none did. A session found
    /// ended is said on none: the welcome says it, as for a read.
    public mutating func built(_ name: String, _ answer: Result<TemplateStatus, SailError>) {
        buildsAsked.remove(name)
        switch answer {
        case .success:
            buildSaid[name] = nil
            buildUnanswered.remove(name)
            templateRead(name, answer)
        case .failure(.signIn):
            buildSaid[name] = nil
            buildUnanswered.remove(name)
        case let .failure(error):
            buildSaid[name] = lines(error)
            if case .refused = error { buildUnanswered.remove(name) } else { buildUnanswered.insert(name) }
        }
    }

    /// Takes project `name`'s template as read: its card is drawn from it, and its row's words and New
    /// Workspace follow its state at once. A read that got no answer keeps the card as read before,
    /// saying so; one the server refused says its words on the card and stops the reads, as one that
    /// found the session ended does, saying nothing. Whether the projects are to be listed again:
    /// the project is gone.
    @discardableResult
    public mutating func templateRead(_ name: String, _ answer: Result<TemplateStatus, SailError>) -> Bool {
        guard let index = projects?.firstIndex(where: { $0.name == name }), let project = projects?[index] else { return false }
        switch answer {
        case let .success(status):
            templates[name] = status
            readAt[name] = projectsAsked
            templateMissed[name] = nil
            templateRefused[name] = nil
            buildUnanswered.remove(name)
            if [.known(.building), .known(.ready)].contains(status.state) { buildSaid[name] = nil }
            projects?[index] = ProjectSummary(name: name, containerStatus: project.containerStatus, template: status.state)
            return false
        case .failure(.signIn):
            templateMissed[name] = nil
            templateRefused[name] = []
            return false
        case let .failure(.refused(refusal)):
            templateMissed[name] = nil
            templateRefused[name] = lines(.refused(refusal))
            return refusal.code == .known(.projectNotInCatalog)
        case let .failure(error):
            templateMissed[name] = error.said(at: person.controlPlane)
            templateRefused[name] = nil
            return false
        }
    }

    /// The project whose template its page reads: the one shown, while its template is being built,
    /// its last build failed, or a build asked of it got no answer.
    public var templateShown: String? {
        guard chosenLocal == nil, let project = projects?.first(where: { $0.name == chosen }) else { return nil }
        return [.building, .buildFailed].contains(Self.mark(project.template)) || buildUnanswered.contains(project.name) ? project.name : nil
    }

    /// Whether `name`'s template is read again: its page is still shown, its last read was not
    /// refused, and its build still runs, or the last read or the build asked got no answer.
    public func readsAgain(_ name: String) -> Bool {
        guard templateShown == name, templateRefused[name] == nil else { return false }
        return projects?.first { $0.name == name }?.template == .known(.building) || templateMissed[name] != nil || buildUnanswered.contains(name)
    }

    // MARK: Stop and delete

    /// The question open now; nil when none is. Never replaced while it is open.
    public private(set) var asking: Question?
    /// Delete Anyway questions that came while another was open, each waiting its turn.
    private var waiting: [Question] = []
    /// Each project's actions under way, by workspace: an answer lands on its own project.
    private var busy: [String: [String: Action]] = [:]
    /// A stop's or a delete's refusal, said over its project's page until a listing asked after the
    /// person has seen it (`since`; nil until they come back to that project).
    private var refused: [String: (notice: Notice, since: Int?)] = [:]
    private var questionsAsked = 0

    /// How many Delete Anyway questions wait behind the one open, for the drive.
    public var questionsWaiting: Int {
        waiting.count
    }

    /// The person chose `action` (Stop, or Delete: never a forced delete) on `name` in the project
    /// shown; `terminals` is how many of their own terminals run in it (nil: not known). A stop of
    /// their own workspace that ends none is sent at once. A stop of someone else's always asks: the
    /// runner tells the person only of their own terminals. Nothing is asked while a question is
    /// open or the row is under way.
    public mutating func ask(_ action: Action, _ name: String, terminals: Int?) -> Asked? {
        guard let project = chosen, busy[project]?[name] == nil, let row = listing.rows[project]?.first(where: { $0.name == name }) else { return nil }
        guard asking == nil else {
            notAsked(action, name, project: project)
            return nil
        }
        let mine = row.owner == person.handle
        switch action {
        case .start:
            return send(.start, name, project: project) ? .send(project: project, name: name, action: .start) : nil
        case .stop:
            if mine, terminals == 0 { return send(.stop, name, project: project) ? .send(project: project, name: name, action: .stop) : nil }
            let owner = row.owner.flatMap { $0 == WorkspaceRow.removedOwner ? nil : $0 }
            return .question(open(Self.stop(name, project: project, ends: mine ? Self.yours(terminals) : owner.map { "Any terminal \($0) has open in it ends." } ?? Self.yours(nil), terminals: mine ? terminals : nil)))
        case .delete:
            return .question(open(Question(
                project: project, name: name, action: .delete(force: false), title: "Delete \(name)?",
                body: "Its files on the runner go with it, and commits you pushed are kept by the repo host. If anything runs in it, or it holds work not pushed, Sail asks again before deleting it.",
                confirm: "Delete Workspace", terminals: nil, detail: nil, asked: 0
            )))
        }
    }

    private static func stop(_ name: String, project: String, ends: String, terminals: Int?) -> Question {
        Question(
            project: project, name: name, action: .stop, title: "Stop \(name)?", body: "\(ends) Its files stay, and Start and Open brings it back.", confirm: "Stop",
            terminals: terminals, detail: nil, asked: 0
        )
    }

    private static func yours(_ terminals: Int?) -> String {
        switch terminals {
        case 1?: "Your terminal in it ends."
        case let count?: "Your \(count) terminals in it end."
        case nil: "Any terminal open in it ends."
        }
    }

    /// A choice not taken because another question is open, said over the page (never over a
    /// refusal) until the next list: choosing it again once that one is answered asks it.
    private mutating func notAsked(_ action: Action, _ name: String, project: String) {
        guard refused[project] == nil else { return }
        let verb = switch action {
        case .start: "Start"
        case .stop: "Stop"
        case .delete: "Delete"
        }
        refused[project] = (Notice(tone: .warning, title: "\(name) is not asked about yet: answer the question open, then choose \(verb) again.", line: "", tryAgain: false), listing.latest)
    }

    /// A folder this Mac would not take as a workspace, asked for while a project's page is shown:
    /// said over that page, as a refusal of the panel's is, until the next list. False when no
    /// project's page is shown to say it on.
    public mutating func folderRefused(_ words: String) -> Bool {
        guard chosenLocal == nil, let project = chosen, projects?.contains(where: { $0.name == project }) == true else { return false }
        refused[project] = (Notice(tone: .error, title: words, line: "", tryAgain: false), listing.latest)
        return true
    }

    private mutating func open(_ question: Question) -> Question {
        questionsAsked += 1
        let asked = Question(
            project: question.project, name: question.name, action: question.action, title: question.title, body: question.body, confirm: question.confirm,
            terminals: question.terminals, detail: question.detail, asked: questionsAsked
        )
        asking = asked
        return asked
    }

    /// `question` confirmed: what to send, exactly as asked; nil when it is not the question open. The
    /// next question waiting in the project shown is then asked.
    public mutating func confirm(_ question: Question) -> (project: String, name: String, action: Action)? {
        guard asking == question else { return nil }
        asking = nil
        defer { askNextWaiting() }
        return send(question.action, question.name, project: question.project) ? (question.project, question.name, question.action) : nil
    }

    /// `question`, an open stop, asked again in its new words: the person's terminals in it grew to
    /// `terminals` while it was asked. Nil, and nothing changed, when it is not the question open.
    public mutating func askAgain(_ question: Question, terminals: Int) -> Question? {
        guard asking == question, question.action == .stop, question.terminals != nil else { return nil }
        return open(Self.stop(question.name, project: question.project, ends: Self.yours(terminals), terminals: terminals))
    }

    /// `question` cancelled (or answered): the next waiting in the project shown, if any, is asked.
    public mutating func cancel(_ question: Question) {
        guard asking == question else { return }
        asking = nil
        askNextWaiting()
    }

    /// Questions about workspaces no longer in `project`'s list are not asked: a waiting one is
    /// dropped, and an open one is withdrawn and said.
    private mutating func forgetGone(in project: String, request: Int) {
        let names = Set((listing.rows[project] ?? []).map(\.name))
        waiting.removeAll { $0.project == project && !names.contains($0.name) }
        guard let open = asking, open.project == project, !names.contains(open.name) else { return }
        asking = nil
        refused[project] = (Notice(tone: .warning, title: "\(open.name) is no longer in \(project), so Sail stopped asking about it.", line: "", tryAgain: false), request)
        askNextWaiting()
    }

    private mutating func askNextWaiting() {
        guard asking == nil, let next = waiting.firstIndex(where: { $0.project == chosen }) else { return }
        asking = waiting.remove(at: next)
    }

    private mutating func send(_ action: Action, _ name: String, project: String) -> Bool {
        guard busy[project]?[name] == nil else { return false }
        busy[project, default: [:]][name] = action
        refused[project] = nil
        return true
    }

    /// Takes the answer to `action` on `name` in `project`, wherever the person is now, its row
    /// settled at once, and the request to list that project again, shown or not: its rows are the
    /// panel's too. A plain delete refused for the work it holds asks Delete Anyway in the server's
    /// sentence (after the question open, if one is); in a project left, and any other refusal, it is
    /// said over that project's page, from the person's return there when they left it.
    public mutating func changed(_ action: Action, _ name: String, project: String, _ result: Result<WorkspaceChanged, SailError>) -> Int? {
        guard busy[project]?[name] == action else { return nil }
        busy[project]?[name] = nil
        let request = listing.ask(project), since = project == chosen ? request : nil
        switch result {
        case let .success(answer):
            switch answer.change {
            case .known(.deleted): listing.settle(name, in: project, as: nil)
            case .known(.stopped), .known(.alreadyStopped): listing.settle(name, in: project, as: .stopped)
            case .known(.started), .known(.alreadyRunning): listing.settle(name, in: project, as: .running)
            default: break
            }
        case let .failure(.refused(refusal)) where refusal.code == .known(.workspaceHoldsWork) && action == .delete(force: false) && project == chosen:
            let (said, detail) = Self.holdsWork(refusal.message, name)
            questionsAsked += 1
            let anyway = Question(
                project: project, name: name, action: .delete(force: true), title: "Delete \(name) anyway?", body: said, confirm: "Delete Anyway",
                terminals: nil, detail: detail, asked: questionsAsked
            )
            if asking == nil { asking = anyway } else { waiting.append(anyway) }
        case let .failure(.refused(refusal)) where refusal.code == .known(.workspaceHoldsWork):
            refused[project] = (Notice(tone: .error, title: Self.holdsWork(refusal.message, name).said, line: "", tryAgain: false), since)
        case let .failure(error):
            let said = lines(error)
            refused[project] = (Notice(tone: .error, title: said.first ?? "", line: said.dropFirst().joined(separator: " "), tryAgain: false), since)
        }
        return request
    }

    /// The server's "holds work" sentence as a person reads it: whole when it says what the work is;
    /// "could not tell" in Sail's words when the server could not look, its own text kept for the log.
    private static func holdsWork(_ message: String, _ name: String) -> (said: String, detail: String?) {
        guard message.contains("cannot be told") else { return (message, nil) }
        return ("Sail could not tell whether \(name) holds work, so it does not delete it unasked.", message)
    }

    public mutating func cancelCreate() {
        guard create?.underWay != true else { return }
        create = nil
    }

    // MARK: What is shown

    /// The left panel, this Mac's group listed whether or not the control plane's projects are.
    public var panel: Panel {
        let shownFailed = chosen.map { listing.rows[$0] != nil && listFailures[$0] != nil } ?? false
        return Panel(
            projects: (projects ?? []).map { Project(name: $0.name, mark: Self.mark($0.template).flatMap { $0 == .noTemplate && !person.builds ? nil : $0 }, expanded: expanded.contains($0.name), holds: expanded.contains($0.name) ? nest($0.name) : nil) },
            chosen: chosenLocal ?? chosen, chosenRow: panelRow, controlPlane: person.named, who: who, listed: projects != nil, emptyLine: emptyLine,
            tryAgain: projects == nil && projectsFailure?.mayTryAgain == true,
            stale: projects != nil && (projectsFailure != nil || shownFailed),
            creates: person.creates && projects != nil && (projects?.isEmpty == false || chosenLocal != nil)
        )
    }

    /// What `project` holds as last listed, as the panel says it; nil before any answer.
    private func nest(_ project: String) -> Nest? {
        let failed = listFailures[project].map { _ in Self.unlisted }
        guard let rows = listing.rows[project] else { return failed.map { Nest(yours: [], others: 0, failed: $0) } }
        let sorted = WorkspaceList(project: project, workspaces: rows).rows(for: person.handle), mine = sorted.filter { $0.owner == person.handle }
        return Nest(yours: mine.map { Workspace(line($0, in: project)) }, others: sorted.count - mine.count, failed: failed)
    }

    /// The row chosen in the project chosen when it is one of the person's own, which the panel holds.
    private var panelRow: String? {
        guard chosenLocal == nil, let chosen, let chosenRow else { return nil }
        return listing.rows[chosen]?.contains { $0.name == chosenRow && $0.owner == person.handle } == true ? chosenRow : nil
    }

    /// What the panel says under the control plane's head: no project listed, none at all to one who
    /// reads every project, else none of them open to the person; or, none ever listed, why they
    /// could not be, in words that leave its name to the head.
    private var emptyLine: String? {
        guard projects == nil else { return projects?.isEmpty == true ? person.creates ? "No projects yet." : "No project is open to you yet." : nil }
        guard let projectsFailure else { return nil }
        if case .unreachable = projectsFailure { return "Can’t reach the control plane." }
        return "Couldn’t list your projects."
    }

    public var screen: Screen {
        let panel = panel
        if let chosenLocal { return .shown(panel, .local(chosenLocal)) }
        guard let projects else { return projectsFailure.map { .unreachable(unreachable($0)) } ?? .loading }
        guard let project = projects.first(where: { $0.name == chosen }) else {
            if person.creates {
                return .shown(panel, .noProjects(Empty(
                    title: "Create your first project",
                    body: "A project holds the repositories, agents and size that every workspace starts from. Create one, and Sail builds its template on the runner.",
                    line: "\(person.named) · you can create projects as \(person.admin ? "an admin" : "a member")", action: .createProject, missing: false
                )))
            }
            let body = person.admin
                ? "Your sign-in may not create projects on \(person.controlPlane). Once one is added, it appears on the left, and you can create your own workspaces in it."
                : "An admin adds you to a project on \(person.controlPlane). Once they do, it appears on the left, and you can create your own workspaces in it."
            return .shown(panel, .noProjects(Empty(
                title: "No project is open to you yet", body: body, line: "signed in as \(panel.who) · \(person.controlPlane)", action: .checkAgain, missing: false
            )))
        }
        return .shown(panel, .project(page(project)))
    }

    /// Who is signed in and their role, as the panel's foot says it ("ana · member").
    public var who: String {
        "\(person.handle) · \(person.confirmed ? person.admin ? "admin" : "member" : "role not yet confirmed")"
    }

    /// The projects' refresh that failed while projects are shown, said over the page.
    private var projectsBanner: Notice? {
        projectsFailure.map { Notice.failed("Couldn’t list your projects", $0, at: person.controlPlane) }
    }

    /// The card when no project could be listed: what is true, in Sail's words with the address and
    /// not again what its title says, and, on a device with shells of its own, that its terminals
    /// are untouched.
    private func unreachable(_ error: SailError) -> Empty {
        var unreached = false
        if case .unreachable = error { unreached = true }
        let network = unreached ? " If it is on your private network, check that the network is connected." : ""
        return Empty(
            title: unreached ? "Sail can’t reach the control plane" : "Sail can’t list your projects",
            body: (unreached && !person.controlPlane.isEmpty ? "\(person.controlPlane) did not answer." : error.said(at: person.controlPlane)) + network
                + (device.hasLocalShells ? " Your terminals on \(device.this) keep working; your workspaces" : " Your workspaces")
                + " come back when the control plane answers.",
            line: nil, action: error.mayTryAgain ? .checkAgain : nil, missing: false
        )
    }

    /// Why New Workspace is not offered in `project`; nil when it is.
    private func createWhy(_ project: ProjectSummary) -> String? {
        if let unready = Self.unready(project) { return unready.why }
        guard let create = creates[project.name] else { return nil }
        return create.underWay ? "The runner creates one workspace at a time" : "A new workspace is open below"
    }

    private var canCreate: Bool {
        guard let project = projects?.first(where: { $0.name == chosen }) else { return false }
        return Self.unready(project) == nil && create == nil
    }

    /// What a project with no current template says, by its template's state: only `ready` names a
    /// current version, so any other state, or none, offers no create.
    private static func unready(_ project: ProjectSummary) -> Unready? {
        let name = project.name
        switch mark(project.template) {
        case nil: return nil
        case .building?:
            return Unready(
                lede: building, why: "\(name)’s template is being built", withRows: "\(name)’s template is being rebuilt; new workspaces wait for it.", missing: nil
            )
        case .buildFailed?:
            return Unready(
                lede: building, why: "\(name)’s template could not be built", withRows: "\(name)’s template could not be built, so no new workspace can be created in it.",
                missing: nil
            )
        case .noTemplate?:
            return Unready(
                lede: "\(name) has no template yet, so no workspace can be created in it.", why: "\(name) has no template yet",
                withRows: "\(name) has no template now, so no new workspace can be created in it.",
                missing: Empty(
                    title: "\(name) isn’t ready yet", body: "\(name) has no template yet. An admin builds \(name)’s template on the runner first; then you can create workspaces here.",
                    line: nil, action: .checkAgain, missing: true
                )
            )
        }
    }

    /// The line under a project's name while its build card shows.
    static let building = "Workspaces open once the template is ready."

    /// What a project whose template is not current says: its line and New Workspace's reason, its
    /// line over the workspaces it has, and, with none listed and no build card, what is missing.
    private struct Unready {
        let lede: String, why: String, withRows: String, missing: Empty?
    }

    /// What a project whose template is not current shows with no workspace listed: its build's card;
    /// nothing, when its template could not be read (the banner says why); the loading frame while
    /// its build is asked or its template not read yet; else what is missing.
    private func notCurrent(_ project: ProjectSummary, _ unready: Unready) -> Body {
        if let card = build(project) { return .build(card) }
        if unread(project) != nil { return .unlisted }
        if buildsAsked.contains(project.name) || buildUnanswered.contains(project.name) { return .loading }
        return unready.missing.map(Body.empty) ?? .loading
    }

    /// `project`'s build card: from its template as last read while that read agrees with the state
    /// listed; or, with no template and a build asked that did not start, what was said instead.
    private func build(_ project: ProjectSummary) -> BuildCard? {
        let name = project.name, refusal = buildSaid[name] ?? templateRefused[name] ?? [], asking = buildsAsked.contains(name)
        if let status = templates[name], status.state == project.template,
           let card = BuildCard(status, project: name, person: person, missed: templateMissed[name] != nil, asking: asking, refusal: refusal, timeZone: timeZone) {
            return card
        }
        guard let said = buildSaid[name], !said.isEmpty, !buildUnanswered.contains(name), Self.mark(project.template) == .noTemplate else { return nil }
        return BuildCard(unstarted: name, person: person, asking: asking, refusal: said)
    }

    /// What stands over `project`'s page when its template, wanted for its card, could not be read
    /// and no card shows: the server's refusal, or that it got no answer, with Try Again.
    private func unread(_ project: ProjectSummary) -> Notice? {
        let name = project.name
        guard templateShown == name, build(project) == nil else { return nil }
        if let said = templateRefused[name], let first = said.first {
            return Notice(tone: .error, title: first, line: said.dropFirst().joined(separator: " "), tryAgain: false)
        }
        return templateMissed[name].map { Notice(tone: .error, title: "Couldn’t read \(name)’s template", line: $0, tryAgain: true) }
    }

    /// A project's page. A template not current offers no create, but never hides the workspaces
    /// the project already has: during a rebuild they stay listed, with Open, and New Workspace
    /// says why it waits; only a project with none listed says what is missing in its place.
    private func page(_ project: ProjectSummary) -> Page {
        let name = project.name, listed = listing.rows[name] != nil, unready = Self.unready(project), listFailure = listFailures[name]
        let banner = refused[name]?.notice ?? listFailure.map { Notice.failed("Couldn’t list \(name)’s workspaces", $0, at: person.controlPlane) } ?? unread(project) ?? projectsBanner
        let rows = WorkspaceList(project: name, workspaces: listing.rows[name] ?? []).rows(for: person.handle)
        if let unready, rows.isEmpty, listed, listFailure == nil {
            return Page(
                name: name, lede: unready.lede, canCreate: false, createWhy: unready.why, banner: banner,
                body: notCurrent(project, unready), stale: false, listedAt: nil
            )
        }
        let body: Body
        let create = creates[name]
        if !listed {
            body = listFailure == nil ? .loading : .unlisted
        } else {
            if rows.isEmpty, create == nil, let unready {
                body = notCurrent(project, unready)
            } else if rows.isEmpty, create == nil {
                body = .empty(Empty(
                    title: Self.noWorkspaces(in: name),
                    body: "A workspace is your own copy of \(name) on the runner, created from its template in about 3 s. Open it and it becomes a terminal tab.",
                    line: nil, action: .newWorkspace, missing: false
                ))
            } else {
                let lines = rows.map { line($0, in: name) }
                let yours = lines.filter(\.mine), others = lines.filter { !$0.mine }
                let shown = create.map { line in
                    let taken = !line.refusal.isEmpty && rows.contains { $0.name == line.name }
                    return CreateLine(name: line.name, underWay: line.underWay, refusal: line.refusal, existing: taken ? line.name : nil)
                }
                body = .list(Table(yours: yours, others: others, create: shown, creating: creating(in: name), count: lines.count))
            }
        }
        return Page(
            name: name, lede: unready.map { rows.isEmpty ? $0.lede : $0.withRows } ?? "", canCreate: canCreate,
            createWhy: createWhy(project), banner: banner,
            body: body, stale: listed && listFailure != nil, listedAt: listedAt[name]
        )
    }

    /// The create under way in `project` as its row: Creating, about the server's measured median.
    private func creating(in project: String) -> Line? {
        guard let create = creates[project], create.underWay else { return nil }
        return Line(
            name: create.name, title: nil, instance: "\(project)-\(create.name)", state: .known(.notCreated), creating: true, mine: true, owner: nil, chosen: false,
            primary: nil, why: "about 3 s", menu: [], sessions: 0, busy: nil, askingAgents: false
        )
    }

    /// Row `row` of `project` as its page says it, chosen and counted only in the project chosen.
    private func line(_ row: WorkspaceRow, in project: String) -> Line {
        let mine = row.owner == person.handle, opens = row.opens(for: person.handle), shown = project == chosen
        let primary: Primary? = switch row.state {
        case .known(.running): opens ? .open : nil
        case .known(.stopped), .known(.frozen): opens ? .startAndOpen : nil
        default: nil
        }
        let underWay = busy[project]?[row.name]
        let entry: [Entry] = primary.map { [$0 == .open ? .open : .startAndOpen] } ?? []
        let acts: [Entry] = switch (row.enters(for: person.handle, admin: person.admin), row.state) {
        case (false, _): []
        case (true, .known(.running)), (true, .known(.frozen)): [.stop, .delete]
        case (true, .known(.stopped)) where !opens: [.start, .delete]
        case (true, _): [.delete]
        }
        let agents: [Entry] = mine && primary != nil ? lastStarted.map { [.startLast($0), .newSession] } ?? [.newSession] : []
        let owner: Owner? = switch row.owner {
        case _ where mine: nil
        case nil: .nobody
        case WorkspaceRow.removedOwner?: .inactive
        case let handle?: .person(handle)
        }
        return Line(
            name: row.name, title: row.title(for: person.handle), instance: row.instance, state: row.state, creating: false, mine: mine, owner: owner, chosen: shown && row.name == chosenRow,
            primary: underWay == nil ? primary : nil, why: row.whyNotOpened(for: person.handle),
            menu: underWay == nil ? entry + agents + [.copyName] + acts : [.copyName],
            sessions: shown && mine && row.state == .known(.running) ? sessions[row.name] ?? 0 : 0, busy: underWay, askingAgents: shown && askingAgentsIn.map { $0.project == project && $0.workspace == row.name } == true
        )
    }

    /// What a person reads of a failure, a line each: the server's sentence and what they can do,
    /// and, while their role is not yet confirmed, that the refusal may follow from it.
    private func lines(_ error: SailError) -> [String] {
        var said: [String]
        if case let .refused(refusal) = error { said = refusal.lines } else { said = [error.said(at: person.controlPlane)] }
        if !person.confirmed, case .refused = error {
            said.append("Your role is not yet confirmed: Sail has not reached \(person.controlPlane) to check it.")
        }
        return said
    }

    /// A project's template as both its row and its page say it: only `ready` names a current
    /// version, so no field, or a word this app does not know, is no template.
    static func mark(_ template: Open<TemplateState>?) -> Mark? {
        switch template {
        case .known(.ready): nil
        case .known(.building): .building
        case .known(.failed): .buildFailed
        default: .noTemplate
        }
    }
}
