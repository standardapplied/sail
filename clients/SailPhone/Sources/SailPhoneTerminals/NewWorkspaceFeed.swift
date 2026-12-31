import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailSession

/// What a New workspace form chooses on a sheet.
public enum NewWorkspacePick: String, Identifiable, Sendable {
    case channel, template, host

    public var id: String {
        rawValue
    }
}

/// What the one who composes the app asks the New workspace form to open with, for frames. The app itself asks nothing.
public struct NewWorkspaceLaunch: Equatable, Sendable {
    public var title = ""
    /// The template and the machine picked, once they are offered: a template's slug, a machine's id.
    public var template: String?
    public var host: String?
    /// The pick up over the form.
    public var picks: NewWorkspacePick?
    /// Create is pressed as the form shows.
    public var creates = false
    /// Back is pressed as the form shows.
    public var leaves = false

    public init() {}
}

/// A New workspace page's hold of the shared ``NewWorkspaceModel`` on the phone's session: started as the page first shows, told of each
/// change it is drawn from, and let go when the page goes for good, not when another tab is shown over it. The workspace made, the page
/// is its terminal's (``WorkspaceTerminal``) until that is held.
@MainActor @Observable
final class NewWorkspaceFeed {
    let model: NewWorkspaceModel
    private(set) var terminal: WorkspaceTerminal?
    /// The workspace's terminal is held, by its row's id: the page gives it its place.
    @ObservationIgnored var onTerminal: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored private let session: PhoneSession
    @ObservationIgnored private var subscription: Subscription?

    init(session: PhoneSession, hub: TerminalsHub) {
        self.session = session
        model = NewWorkspaceModel(store: session.store, standing: hub.list.standing)
        model.onCreated = { [weak self, weak hub] thread in
            guard let self, let hub else { return }
            terminal = WorkspaceTerminal(thread: thread, hub: hub, session: session) { [weak self] in self?.onTerminal($0) }
        }
    }

    func appear() {
        guard subscription == nil else { return }
        subscription = session.subscribe(to: NewWorkspaceModel.kinds) { [weak self] _ in self?.model.heard() }
        model.start()
    }

    /// The page is gone from its path.
    func close() {
        guard let subscription else { return }
        subscription.cancel()
        self.subscription = nil
        model.stop()
        terminal?.stop()
    }

    isolated deinit {
        close()
    }
}
