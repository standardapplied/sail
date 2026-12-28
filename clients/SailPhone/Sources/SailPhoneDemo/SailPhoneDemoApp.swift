import SailPhoneComposition
import SailPhoneDemoLaunch
import SailPhoneShell
import SailTouchLook
import SailTouchTerminalDemo
import SwiftUI

/// The demo app, which the simulator's frames are taken of: the app as ``DemoLaunch`` reads the launch arguments, on the server's
/// recorded wire with `-fake`. It is never what a person's phone runs.
@main
struct SailPhoneDemoApp: App {
    @State private var composition: PhoneComposition
    /// `-fake-terminal*`: the terminal surface alone, on a scripted shell, with no session.
    private let terminal: TerminalDemo?
    @State private var terminalModel: PhoneShellModel
    /// `-press ID`: the row held down for the frame.
    private let pressHeld: String?
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var delegate

    init() {
        let terminal = TerminalDemo(arguments: CommandLine.arguments)
        let launch = DemoLaunch()
        _composition = State(initialValue: launch.composition())
        pressHeld = launch.pressHeld
        self.terminal = terminal
        _terminalModel = State(initialValue: terminal?.model() ?? PhoneShellModel())
    }

    var body: some Scene {
        WindowGroup {
            if let terminal {
                PhoneShell(model: terminalModel, screens: terminal.screens)
            } else {
                PhoneRoot(composition).environment(\.heldRow, pressHeld)
            }
        }
    }
}
