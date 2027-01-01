import SailAPI
import SailPanels
import SailPhoneAgents
import SailPhoneChannels
import SailPhoneConfigure
import SailPhoneConnectors
import SailPhoneComputer
import SailPhoneInbox
import SailPhoneKnowledge
import SailPhoneSession
import SailPhoneShell
import SailPhoneTerminals
import SailTouchChat
import SwiftUI

/// What the one who composes the app asks each part of it to open with. The app itself asks nothing.
public struct AppLaunch: Equatable, Sendable {
    public var phone: PhoneLaunch
    public var channels: ChannelsLaunch
    public var inbox: InboxLaunch
    public var terminals: TerminalsLaunch
    public var agents: AgentsLaunch
    public var configure = ConfigureLaunch()
    /// A sign-in's sheet up over the app once someone is signed in, as its launch asks.
    public var signIn: GuidedSignInLaunch?
    /// What a thread's sandbox's pages open with.
    public var sandbox = SandboxLaunch()
    /// What Knowledge's pages open with.
    public var knowledge = KnowledgeLaunch()
    /// What the connectors' and machines' pages open with.
    public var connectors = ConnectorsLaunch()

    public init(
        phone: PhoneLaunch = PhoneLaunch(), channels: ChannelsLaunch = ChannelsLaunch(), inbox: InboxLaunch = InboxLaunch(), terminals: TerminalsLaunch = TerminalsLaunch(),
        agents: AgentsLaunch = AgentsLaunch(), signIn: GuidedSignInLaunch? = nil
    ) {
        self.phone = phone
        self.channels = channels
        self.inbox = inbox
        self.terminals = terminals
        self.agents = agents
        self.signIn = signIn
    }
}

/// The app put together over what it stands on: the root model, and every feature's screens handed to the shell. The app's entry
/// makes one over the device's own environment and shows ``PhoneRoot``; nothing else is the app's to decide.
@MainActor
public struct PhoneComposition {
    public let app: PhoneApp
    let screens: LiveScreens
    /// The sign-in a launch asks to show.
    let launch: GuidedSignInLaunch?
    /// The person's terminals.
    let terminals: TerminalsHub
    /// The sign-ins to harnesses a row offers: on a sheet where the server drives them, else in a terminal.
    let signIns: SignInDoors
    /// Each thread's one visit to its files, shared by its pages.
    let files: ThreadFilesHub
    /// The knowledge pages' one listener to the stream.
    public let knowledge: KnowledgeHub

    /// `terminalLinks` makes the way terminal sessions are reached from who is signed in: the device's runner doors by default;
    /// `filesDoor`, the way a thread's files are.
    public init(
        environment: PhoneEnvironment, launch: AppLaunch = AppLaunch(),
        terminalLinks: @MainActor (_ reach: @escaping @MainActor @Sendable () -> Reach?) -> any TerminalLinks = { LiveTerminalLinks(current: $0) },
        filesDoor: @MainActor (_ reach: @escaping @MainActor @Sendable () -> Reach?) -> any ThreadFilesDoor = { reach in
            LiveThreadFilesDoor { reach().map { (handle: $0.handle, client: $0.client) } }
        },
        signInPresenter: @escaping @MainActor () -> any WebSignInPresenter = { WebAuthPresenter() }
    ) {
        let app = PhoneApp(environment: environment, launch: launch.phone)
        let terminals = TerminalsHub(app: app, links: terminalLinks)
        terminals.showsTerminal = { [weak shell = app.shell] id in shell?.select(.terminal(id)) }
        PushDelegate.notices = app.notices
        let files = ThreadFilesHub(door: filesDoor(Self.reach(app)), shell: app.shell)
        var destinations = ChannelsPhone.destinations(shell: app.shell, launch: launch.channels, files: Self.reach(files))
        destinations.inbox = { place in AnyView(InboxScreen(session: place.session, launch: launch.inbox)) }
        destinations.empty = { tab in
            switch tab {
            case .home, .search: nil
            case .inbox: AnyView(InboxEmptyDetail())
            case .terminals: AnyView(TerminalsEmptyDetail())
            }
        }
        destinations.terminals = { _ in terminals.destination(launch: launch.terminals) }
        terminals.list.standing = { [weak app] in Self.standing(app) }
        destinations.newWorkspace = { place in terminals.newWorkspace(place.session, launch: launch.terminals) }
        destinations.terminal = { id, _ in terminals.session(id, launch: launch.terminals) }
        AgentsPhone.install(
            into: &destinations, standing: { [weak app] in Self.standing(app) }, refreshStanding: { [weak app] in await app?.flow.refresh() },
            server: { [weak app] in app?.flow.standing?.controlPlane.url }, launch: launch.agents
        )
        ConfigurePhone.install(
            into: &destinations, standing: { [weak app] in Self.standing(app) }, server: { [weak app] in app?.flow.standing?.controlPlane.url },
            terminals: Self.templateTerminals(terminals), launch: launch.configure
        )
        ConnectorsPhone.install(into: &destinations, standing: { [weak app] in Self.standing(app) }, presenter: signInPresenter, launch: launch.connectors)
        let kept = KeptHub(reach: { [weak app] () -> SailClient? in app?.flow.client() }, shell: app.shell)
        SandboxPhone.install(into: &destinations, terminals: Self.terminals(terminals, shell: app.shell), files: files, kept: kept, launch: launch.sandbox)
        let knowledge = KnowledgeHub(reach: { [weak app] () -> SailClient? in app?.flow.client() })
        KnowledgePhone.install(into: &destinations, hub: knowledge, launch: launch.knowledge)
        self.knowledge = knowledge
        self.files = files
        self.app = app
        self.terminals = terminals
        signIns = SignInDoors(app: app, terminals: terminals)
        self.launch = launch.signIn
        screens = LiveScreens(app: app, destinations: destinations)
    }
}

extension PhoneComposition {
    /// Who is signed in now and the API as them, as the app's account says it; nil while no one is.
    static func reach(_ app: PhoneApp) -> @MainActor @Sendable () -> Reach? {
        { [weak app] in
            guard let app, let standing = app.flow.standing, let client = app.flow.client() else { return nil }
            return Reach(handle: (try? standing.whoami.get())?.fde ?? standing.fde, client: client)
        }
    }

    /// How a thread's `@` list finds its files: the server's find, through the door the sandbox's pages share.
    static func reach(_ hub: ThreadFilesHub) -> ThreadFilesReach {
        ThreadFilesReach { (thread: String, words: String, limit: Int) async throws(SailError) -> ThreadDocuments in
            try await hub.documents(thread: thread, matching: words, limit: limit)
        }
    }

    /// What a template's page asks of the person's terminals: the terminal into its edit, which the hub holds.
    static func templateTerminals(_ hub: TerminalsHub) -> TemplateTerminals {
        TemplateTerminals(
            open: { [weak hub] slug, name, me, shown, refused in
                guard let hub else { return refused(nil) }
                hub.openTemplate(slug, named: name, me: me, shown: shown, refused: refused)
            },
            row: { TerminalsHub.templateRow($0) },
            close: { [weak hub] slug in hub?.closeTemplate(slug) }
        )
    }

    /// What a thread's sandbox's page asks of the person's terminals: the hub's list of the thread's, its newest opened (a new one
    /// started where it has none), shown pushed over the page.
    static func terminals(_ hub: TerminalsHub, shell: PhoneShellModel) -> SandboxTerminals {
        SandboxTerminals(
            count: { [weak hub] thread in hub.flatMap { $0.isListed ? $0.list.group(thread)?.rows.count ?? 0 : nil } },
            opening: { [weak hub] thread in hub?.creating == thread },
            failure: { [weak hub] in hub?.creationFailure },
            open: { [weak hub] thread, shown in
                guard let hub else { return }
                hub.creationFailure = nil
                if let newest = hub.list.group(thread)?.rows.max(by: { $0.createdAt < $1.createdAt }) {
                    shown(newest.id)
                } else {
                    hub.startSession(in: thread, shown: shown)
                }
            },
            list: { [weak shell] in shell?.select(.terminals) }
        )
    }

    /// What the person may do on the agents' pages, as their sign-in's `whoami` says it, read each time a page draws (so a sign-in read
    /// again is followed); where it could not be read, nothing is offered and the refusal's words say why. The flow is no model a view
    /// observes: its revision is, so a page is drawn again as a check answers.
    @MainActor
    static func standing(_ app: PhoneApp?) -> AgentsStanding {
        _ = app?.flowRevision
        guard let app, let standing = app.flow.standing else { return AgentsStanding(nil) }
        switch standing.whoami {
        case let .success(whoami): return AgentsStanding(whoami)
        case let .failure(refusal): return .unread(refusal.lines(on: app.device).joined(separator: " "))
        }
    }
}

/// The app's one scene's content: the shell over the composed screens, launched as it shows and told of the scene's coming and going.
public struct PhoneRoot: View {
    private let composition: PhoneComposition
    @Environment(\.scenePhase) private var scenePhase

    public init(_ composition: PhoneComposition) {
        self.composition = composition
    }

    public var body: some View {
        let app = composition.app
        PhoneShell(model: app.shell, screens: composition.screens)
            .guidedSignIns(.app)
            .environment(\.agentSignIns, composition.signIns)
            .task {
                await app.launchApp()
                if let launch = composition.launch { composition.signIns.guided?.launch(launch) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { app.becameActive() }
            }
            // Inactive (the Control Center, the notification shade, a system alert) leaves the thread drawn: only the background ends it.
            .onChange(of: scenePhase, initial: true) { _, phase in app.scene(inFront: phase != .background) }
    }
}
