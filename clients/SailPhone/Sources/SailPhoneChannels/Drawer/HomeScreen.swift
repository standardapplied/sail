import SailPhoneSession
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// Home, the first tab: the person's channels with their threads inline, one tap on a thread to open it. The shell gives it the bar
/// (the menu button and the large title); New thread is at its trailing side.
struct HomeScreen: View {
    let shell: PhoneShellModel
    let session: PhoneSession
    /// The list starts at its end, where the one who composes the app asks for it.
    var atEnd = false
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            ChannelsSection(shell: shell, session: session, headed: false)
                .padding(.horizontal, Look.Space.s)
                .padding(.bottom, Look.Space.m)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(atEnd ? .bottom : .top)
        .background(Color(look.surface).ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { shell.select(.newThread(channel: nil)) } label: { Image(systemName: "square.and.pencil").barSymbol() }
                    .tip("New thread")
                    .accessibilityIdentifier("home-new-thread")
            }
        }
        .accessibilityIdentifier("home")
    }
}
