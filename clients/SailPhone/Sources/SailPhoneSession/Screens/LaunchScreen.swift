import SailAPI
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// What stands where the shell would be while the app waits for the server to say who is signed in and to send the person: the
/// mark and what it waits on. A wait that fails (the server is out of reach) says why, in the account's words, and offers to try
/// again or to sign out.
struct LaunchScreen: View {
    let app: PhoneApp
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.l) {
            Spacer()
            SailMark(side: 64)
            if let session = app.session, let words = failure(of: session) {
                VStack(spacing: Look.Space.s) {
                    ForEach(Array(words.enumerated()), id: \.offset) { place, line in
                        Text(line)
                            .sailText(place == 0 ? .label : .small)
                            .foregroundStyle(Color(place == 0 ? look.text : look.textSecondary))
                            .multilineTextAlignment(.center)
                    }
                }
                actions(session)
            } else {
                ProgressView()
                    .tint(Color(look.textSecondary))
                Text("Connecting")
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
            }
            Spacer()
        }
        .padding(.horizontal, Look.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.surface).ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("launching")
    }

    /// Why the person could not be read, said, while the store is not asking any more or is asking again.
    private func failure(of session: PhoneSession) -> [String]? {
        _ = session.watch([.me, .connection])
        guard let error = session.store.failed[.me] else { return nil }
        return AccountPage.lines(error, at: app.flow.standing?.controlPlane.named ?? "the server")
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
