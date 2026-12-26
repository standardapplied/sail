import SailAPI
import SailPanels
import SailPhoneAgents
import SailPhoneChannels
import SailPhoneConfigure
import SailPhoneInbox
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

    /// `terminalLinks` makes the way terminal sessions are reached from who is signed in: the device's runner doors by default.
    public init(
        environment: PhoneEnvironment, launch: AppLaunch = AppLaunch(),
        terminalLinks: @MainActor (_ reach: @escaping @MainActor @Sendable () -> Reach?) -> any TerminalLinks = { LiveTerminalLinks(current: $0) }
    ) {
        let app = PhoneApp(environment: environment, launch: launch.phone)
        let terminals = TerminalsHub(app: app, links: terminalLinks)
        terminals.showsTerminal = { [weak shell = app.shell] id in shell?.select(.terminal(id)) }
        PushDelegate.notices = app.notices
        var destinations = ChannelsPhone.destinations(shell: app.shell, launch: launch.channels)
        destinations.inbox = { place in AnyView(InboxScreen(session: place.session, launch: launch.inbox)) }
        destinations.empty = { tab in
            switch tab {
            case .home: nil
            case .inbox: AnyView(InboxEmptyDetail())
            case .terminals: AnyView(TerminalsEmptyDetail())
            }
        }
        destinations.terminals = { _ in terminals.destination(launch: launch.terminals) }
        destinations.terminal = { id, _ in terminals.session(id, launch: launch.terminals) }
        AgentsPhone.install(
            into: &destinations, standing: { [weak app] in Self.standing(app) }, refreshStanding: { [weak app] in await app?.flow.refresh() }, launch: launch.agents
        )
        ConfigurePhone.install(into: &destinations, standing: { [weak app] in Self.standing(app) }, launch: launch.configure)
        self.app = app
        self.terminals = terminals
        signIns = SignInDoors(app: app, terminals: terminals)
        self.launch = launch.signIn
        screens = LiveScreens(app: app, destinations: destinations)
    }
}

extension PhoneComposition {
    /// What the person may do on the agents' pages, as their sign-in's `whoami` says it, read each time a page draws (so a sign-in read
    /// again is followed); where it could not be read, nothing is offered and the refusal's words say why.
    @MainActor
    static func standing(_ app: PhoneApp?) -> AgentsStanding {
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
