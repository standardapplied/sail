import SailAPI
import SailPhoneShell
import SailPhoneShellDemo
import SailSurface
import SailTerminal
import SailTouchTerminal
import SailVT
import SwiftUI

/// What the launch arguments ask of the terminal demo: a Cloud terminal's screen played from memory, with no server.
///
///     -fake-terminal               a shell, its colour, a keyboard that types into it
///     -fake-terminal-tui           a full-screen program drawn over the whole screen
///     -fake-terminal-connecting    the screen before its session is open
///     -fake-terminal-reconnecting  the screen while its connection is made again
///     -fake-terminal-ended         the screen once its session is over
///     -fake-terminal-parked        the screen once its connection gave up and waits to be asked again
///     -fake-terminal-failed        the screen before its session, which could not be opened
///     -fake-terminal-keyboard      opens with the keyboard up
///     -fake-terminal-select        opens with a word selected
public struct TerminalDemo {
    public enum Mode: Equatable, Sendable {
        case shell, tui, connecting, reconnecting, ended, parked, failed
    }

    public let mode: Mode
    public let keyboard: Bool
    public let selected: Bool

    public init?(arguments: [String]) {
        guard arguments.contains(where: { $0.hasPrefix("-fake-terminal") }) else { return nil }
        let modes: [(String, Mode)] = [
            ("-fake-terminal-tui", .tui), ("-fake-terminal-connecting", .connecting), ("-fake-terminal-reconnecting", .reconnecting),
            ("-fake-terminal-ended", .ended), ("-fake-terminal-parked", .parked), ("-fake-terminal-failed", .failed),
        ]
        mode = modes.first { arguments.contains($0.0) }?.1 ?? .shell
        keyboard = arguments.contains("-fake-terminal-keyboard")
        selected = arguments.contains("-fake-terminal-select")
    }

    /// The app signed in to the fake, at its terminals.
    @MainActor public func model() -> PhoneShellModel {
        let model = PhoneShellModel()
        model.signedIn(FakeShell.me)
        model.select(.terminals)
        return model
    }

    @MainActor public var screens: TerminalDemoScreens {
        TerminalDemoScreens(demo: self)
    }
}

/// The shell's pages with the Terminals page the demo's terminal.
public struct TerminalDemoScreens: PhoneScreens {
    let demo: TerminalDemo

    @ViewBuilder
    public func screen(for destination: PhoneDestination, me: Me) -> some View {
        if destination == .terminals {
            DemoTerminalPage(demo: demo)
        } else {
            PlaceholderScreens().screen(for: destination, me: me)
        }
    }

    public func signIn(model: PhoneShellModel) -> some View {
        PlaceholderScreens().signIn(model: model)
    }
}

private struct DemoTerminalPage: View {
    let demo: TerminalDemo
    @State private var link: DemoLink?

    var body: some View {
        TerminalScreen(title: "harbor · sail", place: "harbor", link: link, phase: phase, retry: {}, keyboardUp: demo.keyboard)
            .task {
                guard link == nil, demo.mode == .shell || demo.mode == .tui || demo.mode == .reconnecting || demo.mode == .ended || demo.mode == .parked else { return }
                let made = try? DemoLink(fullScreen: demo.mode == .tui)
                if demo.selected { made?.selectListing() }
                link = made
            }
    }

    private var phase: TerminalLife {
        switch demo.mode {
        case .shell, .tui: .live
        case .connecting: .connecting
        case .reconnecting: .reconnecting
        case .ended: .ended(.ended("the shell exited"))
        case .parked: .parked("the runner does not answer")
        case .failed: .failed("the server did not answer")
        }
    }
}
