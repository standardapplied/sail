/// Every thread's Files this app holds, one per thread: the one place they are made into and borrowed from, by the thread's Files
/// drawer and by Terminals beside the thread's session, so the tree, its open folders and scroll, and the open file go with them
/// from one place to the other, never made twice. A thread's Files are lent to one holder at a time; borrowed by another, they
/// move there, the holder before no longer holding them. Given back (a thread left, a session of another thread shown), they are
/// parked: hidden, out of every view, their connection open, so their tree keeps up meanwhile. At most ``cap`` are kept, the most
/// recently shown; the least recent past them, and every one not shown at a memory warning, ends, unless its file holds unsaved
/// text, which is never lost unasked. Signing out ends every one parked.
///
/// Files holding unsaved text are never left parked where an end would discard them: given back, or their thread gone, they are
/// handed to the ``keeper`` (the thread pane, which keeps them over itself for their owner, ``ThreadPane/letGoFiles(gone:)``).
/// While it keeps another, they stay kept here, never let go and past the cap if need be, and are handed over as it frees
/// (``shelterNext()``). What bounds them: one per thread whose Files were left with unsaved text while the keeper was busy, each
/// such leave unasked (Terminals asks before it lets a thread's Files go).
@MainActor
protocol UnsavedFilesKeeper: AnyObject {
    /// `files`, holding unsaved text and held by no one, kept for their owner, `gone` their thread or its computer; false where
    /// the keeper keeps others already.
    func keepUnsaved(_ files: ThreadFiles, gone: Bool) -> Bool
}

@MainActor
final class CloudFiles {
    /// How many threads' Files are kept.
    static let cap = 4

    /// Files let go past the cap or at a memory warning, parked or held out of sight (Terminals holds each thread's it showed):
    /// ended, their holder told first, so it makes or borrows them again as they next show.
    private lazy var kept = RecentlyKept<String, ThreadFiles>(cap: Self.cap, keeps: Self.keeps) { _, files in
        files.holder?.filesTaken(files)
        Self.end(files)
    }

    /// Who keeps Files with unsaved text that no place holds.
    weak var keeper: (any UnsavedFilesKeeper)?
    /// The threads gone whose Files with unsaved text wait for the keeper.
    private var gone: Set<String> = []

    nonisolated init() {}

    /// Whether `files` must stay: shown by their holder, or holding unsaved text.
    private static func keeps(_ files: ThreadFiles) -> Bool {
        files.superview != nil && !files.isHiddenOrHasHiddenAncestor || files.unsavedFile != nil
    }

    private static func end(_ files: ThreadFiles) {
        files.end()
        files.removeFromSuperview()
    }

    /// Thread `thread`'s kept Files lent to `holder`, the most recently shown, its holder from now on, the holder before told
    /// (``ThreadFilesHolder/filesTaken(_:)``): nil where none are kept. The holder places them in its view, which takes them out
    /// of any other.
    func borrow(_ thread: String, by holder: any ThreadFilesHolder) -> ThreadFiles? {
        guard let files = kept[thread], !files.ended, files.keptBecause == nil else { return nil }
        if let before = files.holder, before !== holder { before.filesTaken(files) }
        files.holder = holder
        kept.use(thread, files)
        return files
    }

    /// `files`, made for their thread by their holder, kept from now on, the most recently shown.
    func keep(_ files: ThreadFiles) {
        assert(kept[files.thread] == nil || kept[files.thread] === files, "a second Files made for \(files.thread)")
        kept.use(files.thread, files)
    }

    /// `files` let go by `holder` (its thread left): parked, hidden and out of every view, still connected and kept, held by no
    /// one. Files another holder borrowed since are not its to give back; Files no longer kept (a sign-out left them to it) end.
    func giveBack(_ files: ThreadFiles, by holder: any ThreadFilesHolder) {
        guard kept[files.thread] === files else { return Self.end(files) }
        guard files.holder === holder else { return }
        files.holder = nil
        if files.unsavedFile != nil, shelter(files) { return }
        files.isHidden = true
        files.removeFromSuperview()
    }

    /// `files` ended by their holder (their computer gone, their thread no longer the person's): forgotten where they are the ones
    /// kept, never another thread's Files kept since under the same thread.
    func end(_ files: ThreadFiles) {
        if kept[files.thread] === files { kept.forget(files.thread) }
        Self.end(files)
    }

    /// Thread `thread`'s Files ended, whoever holds them, their holder told first: their computer gone, or their thread deleted or
    /// left. Ones with unsaved text are never ended: a holder keeps the text for its owner (``ThreadPane/letGoFiles(gone:)``), and
    /// parked ones are handed to the keeper.
    func end(thread: String) {
        guard let files = kept[thread] else { return }
        guard files.unsavedFile == nil else {
            // Held, its holder keeps the text for its owner as its thread goes; parked, the keeper is handed it, said gone.
            if files.holder != nil {
                kept.forget(thread)
            } else {
                gone.insert(thread)
                _ = shelter(files)
            }
            return
        }
        kept.forget(thread)
        files.holder?.filesTaken(files)
        Self.end(files)
    }

    /// Parked Files with unsaved text handed to the keeper, the next of them, as it frees.
    func shelterNext() {
        guard let files = kept.all.lazy.map(\.item).first(where: { $0.holder == nil && $0.unsavedFile != nil }) else { return }
        _ = shelter(files)
    }

    /// `files`, unsaved and held by no one, handed to the keeper; kept parked here where it keeps others.
    private func shelter(_ files: ThreadFiles) -> Bool {
        guard let keeper, keeper.keepUnsaved(files, gone: gone.contains(files.thread)) else { return false }
        gone.remove(files.thread)
        return true
    }

    /// The system warned that memory is short: every Files not shown and holding nothing unsaved ended.
    func relieve() {
        kept.relieve()
    }

    /// No one is signed in, or another person is: every Files parked ended, and every one a holder holds left to it, which keeps
    /// one holding unsaved text for its owner (``ThreadPane/letGoFiles(gone:)``) and ends the others.
    func endAll() {
        for (thread, files) in kept.all where files.holder != nil || files.unsavedFile == nil {
            kept.forget(thread)
            if files.holder == nil { Self.end(files) }
        }
        shelterNext()
    }
}
