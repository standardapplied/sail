import SailAPI
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What stands where the shell would be while the app waits for the server to say who is signed in and to send the person, at a
/// launch and right after a sign-in: Sail's mark drawing itself in the middle of the screen, alone (DESIGN-SYSTEM.md section 3.6:
/// the mark drawing stands for the app's own launch wait). Past ``Look/Timing/slowSaid`` one quiet line under it says what it
/// waits on. A wait that fails (the server is out of reach) holds the mark still and whole where it stood and says why under it, in
/// the account's words, with Try again and Sign out. VoiceOver hears "Connecting".
struct LaunchScreen: View {
    let app: PhoneApp
    @State private var slow = false
    @Environment(\.look) private var look

    static let connecting = "Connecting", waitsOn = "Waiting for the server"

    var body: some View {
        let failure = app.session.flatMap(failure(of:))
        ZStack(alignment: Alignment(horizontal: .center, vertical: .mark)) {
            Color(look.surface).ignoresSafeArea()
            VStack(spacing: Look.Space.l) {
                DrawingMark(label: slow ? "\(Self.connecting), \(Self.waitsOn)" : Self.connecting, held: app.markHeld, still: failure != nil)
                    .alignmentGuide(.mark) { $0[VerticalAlignment.center] }
                    .accessibilityHidden(failure != nil)
                if let session = app.session, let failure {
                    words(failure)
                    actions(session)
                } else if slow {
                    Text(Self.waitsOn)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textTertiary))
                        .transition(.opacity.animation(.linear(duration: Look.Timing.fade)))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Look.Space.xxl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launching")
        .task {
            try? await Task.sleep(for: .seconds(Look.Timing.slowSaid))
            if !Task.isCancelled { slow = true }
        }
    }

    /// Why the person could not be read, said, while the store is not asking any more or is asking again.
    private func failure(of session: PhoneSession) -> [String]? {
        _ = session.watch([.me, .connection])
        guard let error = session.store.failed[.me] else { return nil }
        return AccountPage.lines(error, at: app.flow.standing?.controlPlane.named ?? "the server")
    }

    private func words(_ lines: [String]) -> some View {
        VStack(spacing: Look.Space.s) {
            ForEach(Array(lines.enumerated()), id: \.offset) { place, line in
                Text(line)
                    .sailText(place == 0 ? .label : .small)
                    .foregroundStyle(Color(place == 0 ? look.text : look.textSecondary))
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func actions(_ session: PhoneSession) -> some View {
        HStack(spacing: Look.Space.m) {
            Button("Try again") { session.store.reconnectNow() }
                .accessibilityIdentifier("launch-retry")
            Button("Sign out") { _ = app.signOut() }
                .accessibilityIdentifier("launch-sign-out")
        }
        .sailText(.label)
        .foregroundStyle(Color(look.text))
        .frame(minHeight: 44)
    }
}

private extension VerticalAlignment {
    /// The middle of the launch's mark, which stands at the middle of the screen whatever is said under it.
    enum Mark: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    static let mark = VerticalAlignment(Mark.self)
}
