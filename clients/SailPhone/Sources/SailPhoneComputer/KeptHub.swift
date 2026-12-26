import Foundation
import SailAPI
import SailPanels
import SailPhoneShell

/// Each thread's one visit to its kept points and its files' diffs while any page shows them (WIRE.md 4q, 4zr W6): made and read as
/// the first page of them shows (its computer's page, Kept, a file's changes), shared by every page over it, and closed once none of
/// the shell's paths holds a page of them, so the next visit reads them again. Nothing tells the app of a checkpoint (WIRE.md names no
/// event): a visit is as true as its read and the person's own acts.
@MainActor
public final class KeptHub {
    private let reach: @MainActor () -> SailClient?
    private let shell: PhoneShellModel
    private var points: [String: ThreadCheckpointsVisit] = [:]
    private var diffs: [String: DocumentDiffRead] = [:]

    /// `reach` is the server as the signed-in person, nil while no one is; `shell` says which pages are on screen.
    public init(reach: @escaping @MainActor () -> SailClient?, shell: PhoneShellModel) {
        self.reach = reach
        self.shell = shell
    }

    /// Thread `thread`'s kept points, made and read where none is held.
    public func points(_ thread: String) -> ThreadCheckpointsVisit {
        if let held = points[thread] { return held }
        let made = ThreadCheckpointsVisit(thread: thread, reach: reach)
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

    /// A page of thread `thread`'s went: what it held is let go once the shell holds no page of them.
    public func leave(_ thread: String) {
        guard !shows(thread) else { return }
        points.removeValue(forKey: thread)?.close()
        diffs.removeValue(forKey: thread)?.close()
    }

    /// Whether any tab's path holds a page that shows thread `thread`'s points or diffs.
    func shows(_ thread: String) -> Bool {
        PhoneTab.allCases.contains { tab in
            shell.path(of: tab).contains { page in
                switch page {
                case let .computer(held), let .kept(held), let .threadDiff(held, _, _), let .threadFiles(held, _): held == thread
                default: false
                }
            }
        }
    }
}
