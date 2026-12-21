import Foundation
import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailSession

/// The Inbox screen's model: the shared ``InboxPanelModel`` fed from the phone's session. It listens to the kinds of change the inbox
/// is drawn from (`inbox`, `me`, `connection`) and to no other, so an agent's words arriving or a terminal changing draw nothing here;
/// each one it hears draws the panel again from the store, which the panel keeps unchanged where nothing it shows did.
///
/// The store holds the inbox open only while the screen shows (``start()`` to ``stop()``), as the Mac does.
@MainActor @Observable
final class InboxFeed {
    /// What the shared model shows and does.
    let panel = InboxPanelModel()
    private(set) var selection = InboxSelection()
    /// How many acts the person made, which a view reads to give a haptic.
    private(set) var acted = 0
    /// How many times the panel was drawn again from the store, which a test reads.
    @ObservationIgnored private(set) var draws = 0
    @ObservationIgnored private let session: PhoneSession
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var refreshing = false
    /// The pull to refresh waiting for its read, resumed once the read lands or fails, or the pull is cancelled.
    @ObservationIgnored private var refresh: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var launch: InboxLaunch?
    /// Pushes a thread over the list: what a thread opened does where the width is compact. The screen gives it, the shell's.
    @ObservationIgnored var pushes: (@MainActor (InboxThread) -> Void)?

    /// The kinds of change the inbox is drawn from.
    static let kinds: SessionStore.Changed = [.inbox, .me, .connection]

    init(session: PhoneSession, launch: InboxLaunch? = nil, now: @escaping @MainActor () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent) {
        self.session = session
        self.launch = launch
        if let tab = launch?.tab { panel.choose(tab) }
        panel.store = session.store
        panel.now = now
        panel.calendar = calendar
        panel.onChoose = { [weak self] thread, byItself in self?.choose(thread, byItself: byItself) }
    }

    /// The screen shows: the store holds the inbox open, and every change of its kinds draws it again.
    func start() {
        guard subscription == nil else { return }
        subscription = session.subscribe(to: Self.kinds) { [weak self] _ in self?.redraw() }
        redraw()
    }

    /// The screen is gone (the person chose another place): the store lets the inbox go.
    /// A feed that never started opened nothing, so it closes nothing: the store's inbox may be another screen's.
    isolated deinit {
        guard let subscription else { return }
        subscription.cancel()
        session.store.closeInbox()
    }

    /// The panel drawn again from the store, the inbox opened in it first where the person is read and the list is not held.
    func redraw() {
        let store = session.store
        if store.me != nil, store.inbox?.list != panel.tab.list { store.openInbox(panel.tab.list) }
        guard !refreshing || readEnded else { return }
        endRefresh()
        draws += 1
        panel.draw()
        if launch?.opensFirst == true, let first = panel.rows.first {
            launch = nil
            panel.choose(first.id)
        }
    }

    /// The rows' times said again, as of now.
    func tick() {
        panel.draw()
    }

    func choose(_ tab: InboxTab) {
        panel.choose(tab)
    }

    /// Whether the read of the list chosen came to an end: it landed, or it failed.
    private var readEnded: Bool {
        let store = session.store
        return store.inbox?.isRead == true || store.failed[.inbox(panel.tab.list)] != nil
    }

    /// Pull to refresh: the list read again, shown as it was until the new read lands or fails, and not before. Leaves at once when
    /// the pull is cancelled; nothing polls.
    func refresh() async {
        let store = session.store
        guard !refreshing else { return }
        refreshing = true
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiting: CheckedContinuation<Void, Never>) in
                refresh = waiting
                store.closeInbox()
                store.openInbox(panel.tab.list)
                if Task.isCancelled || readEnded { endRefresh() }
            }
        } onCancel: {
            Task { @MainActor in self.endRefresh() }
        }
        redraw()
    }

    /// The pull to refresh is over: the rows drawn from the store again, and whoever waits on it let go.
    private func endRefresh() {
        refreshing = false
        refresh?.resume()
        refresh = nil
    }

    func open(_ id: String) {
        panel.choose(id)
    }

    func act(_ act: InboxAct, on row: InboxRowFacts) {
        acted += 1
        panel.act(act.id, on: row.id)
    }

    func answer(_ answer: InboxAnswer, on row: String) {
        acted += 1
        panel.answer(answer.id, on: row)
    }

    /// The placement the size class calls for. Beside the list the thread open stays; over it, the page is the shell's, and none is held.
    func place(_ placement: InboxPlacement) {
        selection.placement = placement
        if placement == .push, selection.open != nil {
            selection.open = nil
            panel.opened(nil)
        }
    }

    /// A thread chosen: pushed over the list where the width is compact, where one the person did not choose (the item open left the
    /// list) takes no page from under them; shown beside the list where it is regular.
    private func choose(_ thread: InboxThread?, byItself: Bool) {
        if selection.placement == .push {
            if let thread, !byItself { pushes?(thread) }
            return
        }
        selection.open = thread
        panel.opened(thread)
    }
}
