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
    /// How the thread of an item is drawn: over the list, or beside it.
    enum Placement: Equatable {
        case push, split
    }

    /// A post's words open to edit first, for the row it is asked on, under the question it answers, and why they came back where
    /// they were sent and did not go.
    struct Editing: Identifiable, Equatable {
        let row: String
        let question: String
        let draft: String
        var why: String?
        /// How many times the words came back: each is a sheet of its own, its composer holding them anew.
        var returned = 0

        var id: String {
            "\(row).\(returned)"
        }
    }

    /// What the shared model shows and does.
    let panel = InboxPanelModel()
    /// Whether the list has the thread of its item beside it (a wide page) or over it, as the shell draws the list.
    private(set) var placement = Placement.push
    /// How many writes of an item the server took (``finished(_:in:)``), which a view reads to give the haptic of an act done.
    private(set) var done = 0
    /// The rows whose write was under way as the list was last drawn.
    @ObservationIgnored private var sending: Set<String> = []
    /// A post's words open to edit first, over the list.
    var editing: Editing?
    /// How many times the panel was drawn again from the store, which a test reads.
    @ObservationIgnored private(set) var draws = 0
    @ObservationIgnored private let session: PhoneSession
    @ObservationIgnored private var subscription: Subscription?
    /// A pull to refresh waits for its read.
    @ObservationIgnored private(set) var refreshing = false
    /// The pull to refresh waiting for its read, resumed once the read lands or fails, or the pull is cancelled.
    @ObservationIgnored private var refresh: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var launch: InboxLaunch?
    /// Shows a thread chosen as the Inbox's page on the shell's path, or none; the screen gives it.
    @ObservationIgnored var shows: (@MainActor (InboxThread?) -> Void)?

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
        guard !refreshing else { return }
        draws += 1
        draw()
        if launch?.opensFirst == true, let first = panel.rows.first {
            launch = nil
            panel.choose(first.id)
        }
        if let launch, launch.pressesFirst || launch.editsFirst, let first = panel.rows.first(where: { $0.ask != nil }) {
            self.launch?.pressesFirst = false
            self.launch?.editsFirst = false
            let actions = first.ask?.actions.main ?? []
            if launch.pressesFirst, let primary = actions.first { act(primary.does, on: first) }
            if launch.editsFirst, let edit = actions.first(where: { if case .edit = $0.does { true } else { false } }) { act(edit.does, on: first) }
        }
        if launch?.answersFirst == true, let first = panel.rows.first(where: { !$0.answers.isEmpty }), let given = first.answers.first {
            launch?.answersFirst = false
            answer(given, on: first.id)
        }
    }

    /// An action of a row that settles what its item asks: Edit first opens the post's words; any other is sent as the panel settles
    /// it (``InboxPanelModel/settle(_:on:)``).
    func act(_ does: InboxAskAction.Does, on row: InboxRowFacts) {
        if case let .edit(draft) = does, let ask = row.ask {
            editing = Editing(row: row.id, question: ask.question, draft: draft)
        } else {
            settle(does, on: row.id)
        }
    }

    /// The rows' times said again, as of now.
    func tick() {
        draw()
    }

    /// The panel drawn from the store, and each write that was under way and is now taken counted as done. Only a list that is
    /// read says so: one being read again holds no rows, which is not their writes ending.
    private func draw() {
        panel.draw()
        switch panel.shows {
        case .reading, .failed: return
        case .items, .empty:
            done += Self.finished(sending, in: panel.rows)
            sending = Set(panel.rows.filter(\.pending).map(\.id))
        }
    }

    /// How many of the writes under way in `sending` the server took, as `rows` now stand: the row left the list (marked done,
    /// snoozed, answered) or stays with no write under way and nothing said under it. One refused or not confirmed is not done.
    static func finished(_ sending: Set<String>, in rows: [InboxRowFacts]) -> Int {
        sending.filter { id in
            guard let row = rows.first(where: { $0.id == id }) else { return true }
            return !row.pending && row.outcome == nil
        }.count
    }

    /// Another list chosen: the writes under way on the one left are no longer followed, as their rows are not shown.
    func choose(_ tab: InboxTab) {
        if tab != panel.tab { sending = [] }
        panel.choose(tab)
    }

    /// The open list, where a place asked for it since this feed last looked (``PhoneShellModel/showInboxOpenList()``, counted by
    /// `asked`): a feed made after the ask honours it too, and an ask is honoured once, so the person may choose another list after.
    func follow(openListAsked asked: Int) {
        guard asked > openListSeen else { return }
        openListSeen = asked
        choose(.open)
    }

    @ObservationIgnored private var openListSeen = 0

    /// Pull to refresh: the list read again from the server (``SessionStore/refreshInbox(_:done:)``, one read for the Inbox and for
    /// what Home holds of the same list), shown as it was until the new read lands or fails, and not before. Leaves at once when the
    /// pull is cancelled; nothing polls.
    func refresh() async {
        let store = session.store
        guard !refreshing else { return }
        refreshing = true
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiting: CheckedContinuation<Void, Never>) in
                refresh = waiting
                if Task.isCancelled { return endRefresh() }
                store.refreshInbox(panel.tab.list) { [weak self] in self?.endRefresh() }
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
        panel.act(act.id, on: row.id)
    }

    func answer(_ answer: InboxAnswer, on row: String) {
        panel.answer(answer.id, on: row)
    }

    /// What a row settles itself sent, as the panel settles it.
    func settle(_ does: InboxAskAction.Does, on row: String) {
        panel.settle(does, on: row)
    }

    /// Edit first's words sent from `editing`: the sheet is put away and the words kept until the server takes them. Where they
    /// could not go (the row left, or an answer to it is on its way) or the server refused them, the sheet opens again holding
    /// them and says why, the server's words where it gave some.
    func send(edited words: String, from editing: Editing) {
        self.editing = nil
        let sent = panel.settle(.edit(words), on: editing.row) { [weak self] why in
            if let why { self?.give(back: words, of: editing, why: why) }
        }
        guard !sent else { return }
        give(back: words, of: editing, why: panel.rows.contains { $0.id == editing.row } ? InboxWords.editWaits : InboxWords.editLeft)
    }

    /// The sheet open again over `words`, saying `why`; none where the person opened another Edit first since.
    private func give(back words: String, of editing: Editing, why: String) {
        guard self.editing == nil else { return }
        self.editing = Editing(row: editing.row, question: editing.question, draft: words, why: why, returned: editing.returned + 1)
    }

    func place(_ placement: Placement) {
        self.placement = placement
    }

    /// The thread open as the shell's path has it (none, or one the Inbox did not open): the row of its item stands chosen.
    func opened(thread id: String?) {
        panel.opened(id.flatMap { id in panel.rows.first { $0.opens.thread == id }?.opens })
    }

    /// A thread chosen: it is the first page of the Inbox's path, which a wide page draws beside the list and a narrow one over it. An
    /// item that took the place of the one open as it left (`byItself`) takes none from under a person reading it over the list.
    private func choose(_ thread: InboxThread?, byItself: Bool) {
        if placement == .push, byItself || thread == nil { return }
        shows?(thread)
    }
}
