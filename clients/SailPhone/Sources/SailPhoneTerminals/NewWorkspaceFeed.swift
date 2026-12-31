import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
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

/// The New workspace page open now, held by the hub and not by the page: a page drawn again (the width changed, the fold opened, its
/// tab shown again) finds what was typed, the create on its way and the wait after it. It goes once no path holds the page.
@MainActor @Observable
final class NewWorkspaceOpenings {
    /// Goes up as the page is opened afresh where it already stands: the page is another one then.
    private(set) var opening = 0
    /// Not observed, as it is made while the page is first drawn.
    @ObservationIgnored private(set) var held: NewWorkspaceFeed?

    /// The page's feed on `session`: the one held, else one made and held.
    func feed(for session: PhoneSession, hub: TerminalsHub) -> NewWorkspaceFeed {
        if let held, held.session === session { return held }
        let feed = NewWorkspaceFeed(session: session, hub: hub)
        feed.onClose = { [weak self, weak feed] in
            if let self, held === feed { held = nil }
        }
        held = feed
        return feed
    }

    /// The person chose New workspace. Beside the list the page may already stand: with a form it is that form; with a workspace made,
    /// waiting or failed, it is a fresh form, and the workspace is the list's.
    func choose() {
        guard let held, held.model.created != nil else { return }
        held.close()
        opening += 1
    }

    /// The session `session` ended: its page is held no more.
    func letGo(of session: PhoneSession) {
        if let held, held.session === session { held.close() }
    }
}

/// A New workspace page's hold of the shared ``NewWorkspaceModel`` on the phone's session: started as the page first shows, told of each
/// change it is drawn from, asked by the shell before the page is taken away with what was typed (``EditWatcher``), and let go when no
/// path holds the page, not when another tab is shown over it. The workspace made, the page is its terminal's (``WorkspaceTerminal``)
/// until that is held and takes its place.
@MainActor @Observable
final class NewWorkspaceFeed {
    let model: NewWorkspaceModel
    private(set) var terminal: WorkspaceTerminal?
    /// The person is asked whether to let what they typed go.
    var asksLeave = false
    /// What the launch asks of the page was done.
    @ObservationIgnored var launched = false
    /// It was let go: told to who holds it, never as it is deallocated, when no one does.
    @ObservationIgnored var onClose: @MainActor () -> Void = {}
    @ObservationIgnored let session: PhoneSession
    @ObservationIgnored private let watcher = EditWatcher()
    @ObservationIgnored private weak var shell: PhoneShellModel?
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var closed = false

    init(session: PhoneSession, hub: TerminalsHub) {
        self.session = session
        model = NewWorkspaceModel(store: session.store, standing: hub.list.standing)
        model.onCreated = { [weak self, weak hub] thread in
            guard let self, let hub else { return }
            keepEditing()
            terminal = WorkspaceTerminal(thread: thread, runner: model.host, hub: hub, session: session) { [weak self] id in
                self?.shell?.replace(.newWorkspace, with: .terminal(id))
            }
        }
        watcher.page = .newWorkspace
        watcher.holds = { [weak self] in self?.losesTyped ?? false }
        watcher.ask = { [weak self] in
            self?.asksLeave = true
            return self != nil
        }
    }

    /// Whether leaving now would lose what was typed. A create on its way is not asked about: leaving would not undo it, and what it
    /// makes is in the list.
    private var losesTyped: Bool {
        !model.busy && model.leaving != nil
    }

    /// Whether a page of it has shown and it was not let go since.
    var shows: Bool {
        subscription != nil
    }

    /// The page shows on `shell`, the first time or again.
    func appear(in shell: PhoneShellModel?) {
        guard !closed else { return }
        shell?.guardUnsaved(watcher)
        guard subscription == nil else { return }
        self.shell = shell
        subscription = session.subscribe(to: NewWorkspaceModel.kinds) { [weak self] _ in self?.model.heard() }
        model.start()
        if let shell { follow(shell) }
    }

    /// Lets go of the page once no path of the shell's holds it, whichever tab is shown.
    private func follow(_ shell: PhoneShellModel) {
        let held = withObservationTracking {
            shell.holds(.newWorkspace)
        } onChange: { [weak self, weak shell] in
            Task { @MainActor in
                guard let self, let shell, self.shows else { return }
                self.follow(shell)
            }
        }
        if !held { close() }
    }

    /// Back: off the path, which the shell asks of the form first where it holds what was typed.
    func leave() {
        shell?.pop(.newWorkspace)
    }

    /// The person let what they typed go: the leave that asked goes on.
    func discard() {
        asksLeave = false
        shell?.releaseUnsaved(watcher)
        watcher.goOn()
    }

    /// The person kept editing: the leave that asked is dropped.
    func keepEditing() {
        asksLeave = false
        watcher.stay()
    }

    /// The page is gone from its path.
    func close() {
        guard !closed else { return }
        closed = true
        end()
        onClose()
    }

    private func end() {
        shell?.releaseUnsaved(watcher)
        guard let subscription else { return }
        subscription.cancel()
        self.subscription = nil
        model.stop()
        terminal?.stop()
    }

    isolated deinit {
        end()
    }
}
