import Dispatch
import SailTerminalView

/// What shows a Cloud session's pane: a thread's terminal, in a thread's Terminal drawer or in Terminals, and, with splits, any
/// slot of a place. It borrows a pane from ``CloudPanes`` and is told when the pane leaves it.
@MainActor
protocol PaneBorrower: AnyObject {
    /// `pane` was borrowed by another place: it is no longer this one's, which draws its place without it.
    func paneTaken(_ pane: TerminalPane)
    /// The pane of `session` was let go (the least recent past the cap, or memory short), detached, its session living on at the
    /// host: what showed it draws its place without it, and shows it again only as it comes back into sight.
    func paneLetGo(_ session: String)
    /// The pane of `session` was ended by the app (its thread or computer gone): what showed it lets it go for good.
    func paneEnded(_ session: String)
}

/// Every Cloud session's pane this app holds, one per session, attached once: the one place a pane is made into and borrowed
/// from, so this app is never attached twice to one session. A pane is lent to one borrower at a time; borrowed by another, it
/// moves there, the one before told (``PaneBorrower/paneTaken(_:)``), with no detach and no second attach: its session, screen and
/// scrollback go with it. Given back (its borrower ended, a thread left), it is parked: hidden, which tells its host it is parked
/// (`Presence`), out of every view, still attached. At most ``KeptTerminals/cloudPanes`` are kept, the most recently shown; the
/// least recent past them, and every one not shown at a memory-pressure warning, is let go: detached cleanly, its session living
/// on at the host, its borrower told. A pane shown is never let go. Signing out ends them all.
@MainActor
final class CloudPanes {
    /// A session of a thread's computer.
    struct Key: Hashable {
        let thread: String
        let session: String
    }

    private struct Lent {
        weak var borrower: (any PaneBorrower)?
    }

    private lazy var kept = RecentlyKept<Key, TerminalPane>(cap: cap, keeps: Self.shown) { [weak self] key, pane in self?.letGo(key, pane) }
    private var lent: [Key: Lent] = [:]
    private let cap: Int
    private var pressure: (any DispatchSourceMemoryPressure)?

    nonisolated init(cap: Int = KeptTerminals.cloudPanes) {
        self.cap = cap
    }

    /// Whether `pane` is shown by its borrower now, which the host counts attached: never let go. A pane given back is out of
    /// every view.
    private static func shown(_ pane: TerminalPane) -> Bool {
        pane.superview != nil && !pane.isHiddenOrHasHiddenAncestor
    }

    /// The pane kept of session `key`, whoever borrows it.
    func pane(_ key: Key) -> TerminalPane? {
        kept[key]
    }

    /// The sessions kept, the most recently shown first.
    var sessions: [Key] {
        kept.order
    }

    /// The kept pane of `key` lent to `borrower`, the most recently shown: the borrower before told it went; nil where none is
    /// kept. The borrower places it in its view, which takes it out of any other. A pane still connecting or reconnecting (a wake,
    /// a network blip) changes hands as it is, its one attachment and its screen with it: its wait for the thread's computer is on
    /// the thread's one watch (``ThreadWatches``), which the borrower tells. Only one that holds no session any more (ended,
    /// detached) is let go instead, and nil answered, for the borrower to attach the session itself.
    func borrow(_ key: Key, by borrower: any PaneBorrower) -> TerminalPane? {
        guard let pane = kept[key] else { return nil }
        guard Self.holdsItsSession(pane) else {
            kept.forget(key)
            letGo(key, pane)
            return nil
        }
        if let before = lent[key]?.borrower, before !== borrower { before.paneTaken(pane) }
        lent[key] = Lent(borrower: borrower)
        kept.use(key, pane)
        return pane
    }

    /// `pane`, made for session `key` by `borrower`, kept from now on, lent to it, the most recently shown.
    func keep(_ pane: TerminalPane, as key: Key, by borrower: any PaneBorrower) {
        assert(kept[key] == nil || kept[key] === pane, "a second pane made for \(key)")
        lent[key] = Lent(borrower: borrower)
        kept.use(key, pane)
    }

    /// The pane of `key` shown again by its borrower: the most recent.
    func shown(_ key: Key) {
        guard let pane = kept[key] else { return }
        kept.use(key, pane)
    }

    /// Whether the pane of `key` is on screen in its borrower now.
    func isShown(_ key: Key) -> Bool {
        kept[key].map(Self.shown) ?? false
    }

    /// Whether this app holds a pane of `key`, lent or parked: the one connection of this app's to its session.
    func holds(_ key: Key) -> Bool {
        kept[key] != nil
    }

    /// `borrower` let go of the pane of `key` (it ended, or its thread was left): parked, hidden and out of every view, still
    /// attached, or still reconnecting on the thread's one watch, and kept, lent to no one; ended as soon as it holds its session
    /// no longer (the session ended, the sign-in lapsed, it was detached); one that holds none now is ended at once.
    func giveBack(_ key: Key, by borrower: any PaneBorrower) {
        guard lent[key]?.borrower === borrower else { return }
        park(key)
    }

    /// The pane of `key` lent to a borrower that is gone without giving it back (freed unended): parked as given back, so no pane
    /// stays shown or lent to no one. A pane lent to a live borrower stays as it is.
    /// Called from the borrower's deinit, so the pane is only hidden there: its superview, being freed, lets it go itself.
    func reclaim(_ key: Key) {
        guard let held = lent[key], held.borrower == nil else { return }
        park(key, removing: false)
    }

    private func park(_ key: Key, removing: Bool = true) {
        guard let pane = kept[key] else { return }
        guard Self.holdsItsSession(pane) else { return end(key) }
        lent[key] = nil
        pane.isHidden = true
        if removing { pane.removeFromSuperview() }
        pane.wire(.parked { [weak self, weak pane] in
            guard let self, let pane, kept[key] === pane, lent[key] == nil, !Self.holdsItsSession(pane) else { return }
            end(key)
        })
    }

    /// Whether `pane` still holds its session: attached, connecting, or reconnecting (waiting between its tries, or for a press);
    /// not once it ended or was detached.
    static func holdsItsSession(_ pane: TerminalPane) -> Bool {
        switch pane.session?.state.phase {
        case .connecting?, .attached?, .reconnecting?, .parked?: true
        case .detached?, .ended?, nil: false
        }
    }

    /// The thread's computer told newly running with no reconnect waiting for it: every pane of thread `thread`'s sessions waiting
    /// between its tries tries now, wherever it is (lent, hidden, parked).
    func reconnect(thread: String) {
        for key in kept.order where key.thread == thread {
            kept[key]?.reconnect()
        }
    }

    /// The sessions whose programs ended by themselves (``Ending``) while this app showed them, so a terminal they were borrowed
    /// from closes as it comes back into sight rather than saying they ended.
    private(set) var exited: Set<Key> = []

    /// The program of `key`'s session ended by itself: its pane ended, and the session remembered as exited.
    func exit(_ key: Key) {
        exited.insert(key)
        end(key)
    }

    /// The session of `key` ended or was closed: its pane detached and forgotten, its borrower told (``PaneBorrower/paneEnded(_:)``)
    /// where it did not end it itself.
    func end(_ key: Key) {
        let borrower = lent.removeValue(forKey: key)?.borrower
        guard let pane = kept.forget(key) else { return }
        borrower?.paneEnded(key.session)
        pane.detach()
        pane.removeFromSuperview()
    }

    /// Thread `thread` deleted or left, or its computer gone: every pane of its sessions detached and forgotten, each borrower
    /// still holding one told.
    func end(thread: String) {
        for key in kept.order where key.thread == thread { end(key) }
    }

    /// The system warned that memory is short: every pane not on screen let go.
    func relieve() {
        kept.relieve()
    }

    /// No one is signed in: every pane detached and forgotten, nothing told.
    func endAll() {
        exited = []
        for (key, pane) in kept.removeAll() {
            lent[key] = nil
            pane.detach()
            pane.removeFromSuperview()
        }
    }

    /// The system's memory-pressure warnings heard, on the main queue, from now on: the panes not shown let go, and `files` not
    /// shown and holding nothing unsaved ended.
    func hearPressure(alsoRelieving files: CloudFiles? = nil) {
        guard pressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak files] in
            MainActor.assumeIsolated {
                self?.relieve()
                files?.relieve()
            }
        }
        source.resume()
        pressure = source
    }

    private func letGo(_ key: Key, _ pane: TerminalPane) {
        let borrower = lent.removeValue(forKey: key)?.borrower
        pane.detach()
        pane.removeFromSuperview()
        borrower?.paneLetGo(key.session)
    }

    isolated deinit {
        pressure?.cancel()
    }
}
