import SailPhoneChannels
import SailPhoneInbox
import SailPhoneSession
import SailPhoneShell
import SailPhoneTerminals
import SailPhoneTerminalsDemo
import SailTouchTerminalDemo
import SwiftUI

@main
struct SailPhoneApp: App {
    @State private var app: PhoneApp
    private let screens: LiveScreens
    /// `-fake-terminal*`: the terminal surface alone, on a scripted shell, with no session.
    private let terminal: TerminalDemo?
    @State private var terminalModel: PhoneShellModel
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var delegate

    init() {
        let launch = PhoneLaunch()
        let app = PhoneApp(environment: .make(for: launch, scripts: launch.fake ? TerminalsDemo.scripts() : []), launch: launch)
        let terminals = launch.fake ? TerminalsHub(app: app) { _ in DemoTerminalLinks() } : TerminalsHub(app: app)
        let terminal = TerminalDemo(arguments: CommandLine.arguments)
        _app = State(initialValue: app)
        PushDelegate.notices = app.notices
        var destinations = ChannelsPhone.destinations(shell: app.shell)
        destinations.inbox = { place in AnyView(InboxScreen(session: place.session)) }
        destinations.empty = { tab in
            switch tab {
            case .home: nil
            case .inbox: AnyView(InboxEmptyDetail())
            case .terminals: AnyView(TerminalsEmptyDetail())
            }
        }
        destinations.terminals = { _ in terminals.destination() }
        destinations.terminal = { id, _ in terminals.session(id) }
        screens = LiveScreens(app: app, destinations: destinations)
        self.terminal = terminal
        _terminalModel = State(initialValue: terminal?.model() ?? PhoneShellModel())
    }

    var body: some Scene {
        WindowGroup {
            if let terminal {
                PhoneShell(model: terminalModel, screens: terminal.screens)
            } else {
                PhoneShell(model: app.shell, screens: screens)
                    .task { await app.launchApp() }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active { app.becameActive() }
                    }
                    // Inactive (the Control Center, the notification shade, a system alert) leaves the thread drawn: only the background ends it.
                    .onChange(of: scenePhase, initial: true) { _, phase in app.scene(inFront: phase != .background) }
            }
        }
    }
}
