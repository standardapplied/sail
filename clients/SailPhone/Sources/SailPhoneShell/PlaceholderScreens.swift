import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The screens until a feature builder replaces them: each destination says what it will hold. A feature takes over by its own
/// ``PhoneScreens``; the shell does not change.
public struct PlaceholderScreens: PhoneScreens {
    private let signInAction: (@MainActor (PhoneShellModel) -> Void)?

    /// `signInAction` is what the sign-in button does, nil while nothing can be signed in to (the button is then off).
    public init(signInAction: (@MainActor (PhoneShellModel) -> Void)? = nil) {
        self.signInAction = signInAction
    }

    public func screen(for destination: PhoneDestination, me: Me) -> some View {
        PlaceholderPage(symbol: destination.symbol, title: title(destination, me: me), about: about(destination))
    }

    public func signIn(model: PhoneShellModel) -> some View {
        SignInPlaceholder(action: signInAction.map { action in { action(model) } })
    }

    private func title(_ destination: PhoneDestination, me: Me) -> String {
        if case let .channel(id) = destination, let channel = me.channels.first(where: { $0.id == id }) { return "# " + channel.name }
        return destination.title
    }

    private func about(_ destination: PhoneDestination) -> String {
        switch destination {
        case .home: "Your channels and their threads."
        case .inbox: "What needs you, in one place."
        case .terminals: "Your terminals, here and in the cloud."
        case .channel: "The threads of this channel."
        case .settings: "Your account, notifications and server."
        case .account: "Your account, devices and sign-out."
        case .thread, .subthread: "The conversation of this thread."
        case .terminal: "One terminal session."
        case .newWorkspace: "A thread and a sandbox of your own."
        case .newThread: "The first message of a new thread."
        case .search: "Threads, messages and people."
        case .working: "Every thread at work."
        case .unread: "Every unread thread."
        case .recent: "The threads you opened last."
        case .artifacts: "What the agents of this thread published."
        case .artifact: "One artifact, shown."
        case .agents: "The company's agents and what they are doing."
        case .agent: "One agent: what it does and when it runs."
        case .agentEdit, .newAgent: "An agent: who it is, what triggers it, what it may do."
        case .configure: "The company's compute, skills and connectors."
        case .channelSetup: "What this channel is set up with."
        case .environment: "What this channel's sandboxes start from."
        case .sandbox: "This thread’s sandbox."
        case .threadFiles: "This thread’s files."
        case .threadFile: "One file of this thread’s sandbox."
        case .kept: "Points this thread’s sandbox can go back to."
        case .threadDiff: "What changed in one file."
        case .keptChanges: "The files changed since a restore point."
        case .knowledge: "What the company, its channels and you keep for agents to read."
        }
    }
}

/// What an unbuilt screen shows: its symbol, its name in the serif and a line on what it will hold, centred.
struct PlaceholderPage: View {
    let symbol: Symbol
    let title: String
    let about: String
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.m) {
            Image(symbol)
                .sailSymbol(.hero)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            Text(title)
                .sailTitle(.title)
                .foregroundStyle(Color(look.text))
                .multilineTextAlignment(.center)
            Text(about)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .multilineTextAlignment(.center)
        }
        .padding(Look.Space.xxl)
        .frame(maxWidth: Look.readableWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.ground).ignoresSafeArea())
    }
}

/// The sign-in until the account builder's: the company's mark, a title, and a button that is off while nothing can be signed in to.
struct SignInPlaceholder: View {
    let action: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.l) {
            Spacer()
            CompanyTile(company: .unnamed, side: 56)
            Text("Sign in to Sail")
                .sailTitle(.display)
                .foregroundStyle(Color(look.text))
                .multilineTextAlignment(.center)
            Text("Your company's channels, threads and terminals.")
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .multilineTextAlignment(.center)
            Spacer()
            Button { action?() } label: {
                Text("Sign in")
                    .sailText(.labelStrong)
                    .foregroundStyle(action == nil ? Color(look.textTertiary) : Color(look.onInverse))
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar + 4)
                    .background(action == nil ? Color(look.fillWellStrong) : Color(look.inverse), in: RoundedRectangle(cornerRadius: Look.Corner.box))
            }
            .buttonStyle(.dim)
            .disabled(action == nil)
            .accessibilityIdentifier("sign-in")
        }
        .padding(.horizontal, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: Look.readableWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(look.ground).ignoresSafeArea())
    }
}
