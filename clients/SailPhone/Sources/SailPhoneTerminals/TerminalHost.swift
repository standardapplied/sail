import SailSurface
import SailTerminal
import SailTouchLook
import SailTouchTerminal
import SwiftUI

/// A terminal the list opened: the touch terminal's screen on the session the hub holds for it, its phase the hub's (reaching it, why
/// it could not be) or the connection's, which the hub keeps from the session's own events, so a screen that came back to a session
/// that lost its connection while away says so. A session this app does not hold (let go, or opened by the launch) is attached as the screen shows.
struct TerminalHost: View {
    let hub: TerminalsHub
    let id: String
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TerminalScreen(
            title: hub.title(of: id), link: hub.link(of: id), phase: hub.phase(of: id), retry: { hub.retry(id) },
            onEvent: { event in
                if case .screen(.bell) = event, scenePhase == .active { Haptics.bell() }
            },
            keyboardUp: LaunchTerminals.keyboard
        )
        .task(id: hub.entries[id]) { if hub.entries[id] == nil { hub.open(id) } }
    }
}

/// The one haptic the Terminals make: a session in view rang the bell.
@MainActor
enum Haptics {
    static func bell() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
