import Foundation
import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession

/// Each thread's one visit to its kept points, what changed since them and its files' diffs while any page shows them (WIRE.md 4q,
/// 4zr W6, 4zt): made and read as the first page of them shows (its computer's page, Kept, a file's changes), shared by every page over
/// it, and closed once none of the shell's paths holds a page of them, so the next visit reads them again. A file's diff is let go once
/// no page of it is on a path, and every one once a restore is done, as the files are not what they were; what changed since a point,
/// once neither its sheet nor its page shows it. It listens to the session itself (``watch(_:)``): told a thread's checkpoints changed
/// (`checkpoints.changed`), that thread's points and what changed since each held are read again, and nothing of any other thread's;
/// after a break in the stream, in which such a change may have gone untold, every thread held is read again once. Pages draw from
/// their visits, so an event of a thread no page shows redraws nothing.
@MainActor
public final class KeptHub {
    private let reach: @MainActor () -> SailClient?
    private let shell: PhoneShellModel
    private var points: [String: ThreadCheckpointsVisit] = [:]
    private var diffs: [String: DocumentDiffRead] = [:]
    private var changes: [String: CheckpointChangesRead] = [:]
    /// The session listened to, and the listening.
    private weak var watched: PhoneSession?
    private var subscription: Subscription?

    /// `reach` is the server as the signed-in person, nil while no one is; `shell` says which pages are on screen.
    public init(reach: @escaping @MainActor () -> SailClient?, shell: PhoneShellModel) {
        self.reach = reach
        self.shell = shell
    }

    /// Thread `thread`'s kept points, made and read where none is held.
    public func points(_ thread: String) -> ThreadCheckpointsVisit {
        if let held = points[thread] { return held }
        let made = ThreadCheckpointsVisit(thread: thread, reach: reach) { [weak self] in self?.restored(thread) }
        points[thread] = made
        made.start()
        return made
    }

    /// Thread `thread`'s files' diffs, made where none is held.
    public func diffs(_ thread: String) -> DocumentDiffRead {
        if let held = diffs[thread] { return held }
        let made = DocumentDiffRead(thread: thread, reach: reach)
        diffs[thread] = made
        return made
    }

    /// What changed since thread `thread`'s kept points, made where none is held.
    public func changes(_ thread: String) -> CheckpointChangesRead {
        if let held = changes[thread] { return held }
        let made = CheckpointChangesRead(thread: thread, reach: reach)
        changes[thread] = made
        return made
    }

    /// Listens to `session`'s checkpoint changes, once however many pages ask; another session (another sign-in) in place of the one
    /// listened to.
    public func watch(_ session: PhoneSession) {
        guard session !== watched else { return }
        subscription?.cancel()
        watched = session
        _ = session.store.takeCheckpointsTold()
        subscription = session.subscribe(to: .checkpoints) { [weak self, weak session] _ in
            guard let session else { return }
            self?.told(session.store.takeCheckpointsTold())
        }
    }

    /// What the stream told of checkpoints: each told thread's points and what changed since each held read again; every thread's
    /// held after a break.
    func told(_ told: CheckpointsTold) {
        let threads = told.afterBreak ? Set(points.keys).union(changes.keys) : told.threads
        for thread in threads {
            points[thread]?.refresh()
            changes[thread]?.refresh()
        }
    }

    /// The sheet or the page of what changed since point `point` of thread `thread` went: it is let go once the shell holds no page of
    /// it (the sheet goes as its row pushes the page), then the thread's visit as ``leave(_:)`` lets it go.
    public func leave(_ thread: String, changesSince point: String) {
        if !shows(thread, changesSince: point) { changes[thread]?.letGo(point) }
        leave(thread)
    }

    /// A restore of thread `thread`'s was done, or may have been: every diff of its files held is let go, to be read again, and what
    /// changed since each point held is read again.
    func restored(_ thread: String) {
        diffs[thread]?.letGoAll()
        changes[thread]?.refresh()
    }

    /// A page of file `path`'s diff in thread `thread` went: the diff is let go once the shell holds no page of it, then the thread's
    /// visit as ``leave(_:)`` lets it go.
    public func leave(_ thread: String, diff path: String) {
        if !shows(thread, diff: path) { diffs[thread]?.letGo(path) }
        leave(thread)
    }

    /// A page of thread `thread`'s went: what it held is let go once the shell holds no page of them.
    public func leave(_ thread: String) {
        guard !shows(thread) else { return }
        points.removeValue(forKey: thread)?.close()
        diffs.removeValue(forKey: thread)?.close()
        changes.removeValue(forKey: thread)?.close()
    }

    /// Whether any tab's path holds the page of what changed since point `point` of thread `thread`.
    func shows(_ thread: String, changesSince point: String) -> Bool {
        PhoneTab.allCases.contains { tab in
            shell.path(of: tab).contains { page in
                if case let .keptChanges(held, shown) = page { held == thread && shown == point } else { false }
            }
        }
    }

    /// Whether any tab's path holds a page of file `path`'s diff in thread `thread`.
    func shows(_ thread: String, diff path: String) -> Bool {
        PhoneTab.allCases.contains { tab in
            shell.path(of: tab).contains { page in
                if case let .threadDiff(held, shown, _) = page { held == thread && shown == path } else { false }
            }
        }
    }

    /// Whether any tab's path holds a page that shows thread `thread`'s points or diffs.
    func shows(_ thread: String) -> Bool {
        PhoneTab.allCases.contains { tab in
            shell.path(of: tab).contains { page in
                switch page {
                case let .computer(held), let .kept(held), let .threadDiff(held, _, _), let .threadFiles(held, _), let .keptChanges(held, _): held == thread
                default: false
                }
            }
        }
    }
}
