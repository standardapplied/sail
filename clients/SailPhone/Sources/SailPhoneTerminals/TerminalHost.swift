import SailPhoneShell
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
    var keyboardUp = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TerminalScreen(
            title: hub.title(of: id), place: hub.computer(of: id) ?? "the computer", link: hub.link(of: id), phase: hub.phase(of: id), retry: { hub.retry(id) }, firstShow: hub.firstShow(of: id),
            onEvent: { event in
                if case .screen(.bell) = event, scenePhase == .active { Haptics.bell() }
            },
            keyboardUp: keyboardUp
        )
    }
}

/// The one haptic the Terminals make: a session in view rang the bell.
@MainActor
enum Haptics {
    static func bell() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

/// A terminal as a page of the shell's path: shown for as long as it is the page on top of the tab shown, parked when it is not (it
/// is covered, its tab is not shown, or it is gone), and taken off the path when the hub says it is over (closed, or gone from the host
/// when asked to try again). It tells the drawer's Recent what it is called once the list names it, never a fallback.
struct TerminalPage: View {
    let hub: TerminalsHub
    let id: String
    var keyboardUp = false
    @State private var viewer = UUID()
    @Environment(\.phoneShell) private var shell
    @Environment(\.threadIsOnTop) private var onTop

    var body: some View {
        TerminalHost(hub: hub, id: id, keyboardUp: keyboardUp)
            .onChange(of: onTop, initial: true) { _, top in
                if top { hub.show(id, to: viewer) } else { hub.hide(id, from: viewer) }
            }
            .onDisappear { hub.hide(id, from: viewer) }
            .task(id: Asked(entry: hub.entries[id], listed: hub.isListed)) { hub.resume(id) }
            .onChange(of: hub.over.contains(id)) { _, over in
                if over { shell?.pop(.terminal(id)) }
            }
            .remembered(Recent(kind: .terminal, place: id, title: named ?? "", subtitle: named == nil ? "" : "Terminal · " + (hub.computer(of: id) ?? "")))
    }

    /// What decides whether the session is asked for again: its own state, and the list being read (a session is not judged by a list
    /// that is not here yet). Asked only for a page that shows it, so a session let go behind a tab nobody is looking at stays let go.
    private struct Asked: Equatable {
        let entry: TerminalOpening?
        let listed: Bool
    }

    /// What the list calls the terminal, nil until the list has it.
    private var named: String? {
        hub.list.row(id)?.title
    }
}

/// What stands beside the Terminals' list while no terminal is open.
public struct TerminalsEmptyDetail: View {
    @Environment(\.look) private var look

    public init() {}

    public var body: some View {
        VStack(spacing: Look.Space.m) {
            LineIconView(icon: .terminal, size: 32).foregroundStyle(Color(look.textTertiary))
            Text("Choose a terminal")
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.terminal).ignoresSafeArea())
    }
}
