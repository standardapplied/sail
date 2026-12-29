import SailAPI
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What stands where the shell would be while the app waits for the server to say who is signed in and to send the person, at a
/// launch and right after a sign-in: Sail's mark drawing itself in the middle of the screen, alone (DESIGN-SYSTEM.md section 3.6:
/// the mark drawing stands for the app's own launch wait). Past ``Look/Timing/slowSaid`` one quiet line under it says what it
/// waits on. A wait that fails (the server is out of reach) holds the mark still and whole where it stood and says why under it, in
/// the account's words, in the welcome's composition: the primary Try again across the column, its spinner in it while the
/// server is asked again, and the quiet link Sign out. VoiceOver hears "Connecting".
struct LaunchScreen: View {
    let app: PhoneApp
    /// The person's read as it stood when Try again was pressed: Try again is busy until the store says anything new of it.
    @State private var triedAt: Int?
    @Environment(\.look) private var look

    static let connecting = "Connecting", waitsOn = "Waiting for the server", tryAgain = "Try again", signOut = "Sign out"
    var body: some View {
        let failure = app.session.flatMap(failure(of:))
        TouchMarkLoader(Self.connecting, line: false, waitsOn: Self.waitsOn, held: app.markHeld, failed: failure != nil) {
            if let session = app.session, let failure {
                words(failure)
                actions(session)
            }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .accessibilityIdentifier("launching")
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

    /// Try again, the welcome's primary across the column, then Sign out, its quiet link. Pressed, Try again holds its place
    /// and shows its spinner until the store says anything new of the person: the mark stays still, so nothing on the screen moves.
    private func actions(_ session: PhoneSession) -> some View {
        let busy = triedAt == session.watch([.me])
        return VStack(spacing: Look.Space.xs) {
            Button {
                triedAt = session.watch([.me])
                session.store.reconnectNow()
            } label: {
                BusyLabel(Self.tryAgain, busy: busy).frame(maxWidth: .infinity)
            }
            .buttonStyle(.card(.primary, look: look))
            .allowsHitTesting(!busy)
            .accessibilityIdentifier("launch-retry")
            QuietLink(words: Self.signOut) { _ = app.signOut() }
                .accessibilityIdentifier("launch-sign-out")
        }
        .padding(.top, Look.Space.m)
    }
}
