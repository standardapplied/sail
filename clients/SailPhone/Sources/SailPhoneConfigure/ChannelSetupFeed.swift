import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession

/// What the one who composes the app asks a channel's Setup to open with, for frames. The app itself asks nothing.
public struct ChannelSetupLaunch: Equatable, Sendable {
    /// The pick up over the page: `template` or `skill`.
    public var picks: String?
    /// The template, by its slug, the page assigns as it opens, as a pick does.
    public var assigns: String?
    /// The page starts at its end.
    public var scrolled = false

    public init() {}
}

/// A channel's Setup page's hold of the shared ``ChannelSetupModel`` on the phone's session: started as the page first shows, told of
/// each change it is drawn from, and let go when the page goes for good, not when a page it opened is pushed over it.
@MainActor
final class ChannelSetupFeed {
    let model: ChannelSetupModel
    private let session: PhoneSession
    private var subscription: Subscription?

    static let kinds: SessionStore.Changed = [.channelSetup, .skills, .me, .threads, .connection]

    init(session: PhoneSession, channel: String, standing: @escaping @MainActor () -> AgentsStanding) {
        self.session = session
        model = ChannelSetupModel(store: session.store, channel: channel, standing: standing)
    }

    /// Where the page's rows and offers lead, each pushed by `push`.
    func leads(_ push: @escaping @MainActor (PhoneDestination) -> Void) {
        model.onAgent = { push(.agent($0)) }
        model.onSkill = { push(.configure(.skill($0))) }
        model.onConnector = { push(.configure(.connector($0))) }
        model.onNewAgent = { push(.newAgent(channel: $0)) }
        model.onNewConnector = { push(.configure(.catalog(channel: $0))) }
        model.onEnvironment = { push(.environment($0)) }
    }

    func appear() {
        guard subscription == nil else { return }
        subscription = session.subscribe(to: Self.kinds) { [weak self] _ in self?.model.heard() }
        model.start()
    }

    /// The page left the screen: kept while `covered`, a page of its own over it.
    func disappear(covered: Bool) {
        if !covered { close() }
    }

    private func close() {
        guard let subscription else { return }
        subscription.cancel()
        self.subscription = nil
        model.stop()
    }

    isolated deinit {
        close()
    }
}
