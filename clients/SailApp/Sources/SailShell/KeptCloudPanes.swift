import Dispatch
import SailTerminalView

/// The Cloud panes this Mac keeps attached while hidden, across every thread's terminal (Terminals' and a thread's Terminal
/// drawer's), so coming back to one is a flip of `isHidden`: no ticket, no attach, no replay. At most
/// ``KeptTerminals/cloudPanes``, the most recently shown; the least recent beyond them, and every one not on screen at a
/// memory-pressure warning, is let go, detached cleanly, its session living on at the host, and coming back attaches it as a choice
/// does. One session of a thread is attached by one terminal: shown by another, the first lets it go.
@MainActor
final class KeptCloudPanes {
    private struct Kept {
        weak var terminal: ThreadTerminal?
        let session: String

        func of(_ other: ThreadTerminal?, _ name: String) -> Bool {
            terminal === other && session == name
        }
    }

    private let limit: Int
    /// The panes kept, the most recently shown first.
    private var recent: [Kept] = []
    private var pressure: (any DispatchSourceMemoryPressure)?

    nonisolated init(limit: Int = KeptTerminals.cloudPanes) {
        self.limit = limit
    }

    /// The sessions kept, most recently shown first, each with its thread.
    var sessions: [(thread: String, session: String)] {
        recent.compactMap { kept in kept.terminal.map { ($0.thread, kept.session) } }
    }

    /// `terminal` shows its pane of `session`: first now; another terminal's pane of the same session of its thread, and the
    /// least recent beyond the limit, let go.
    func shown(_ session: String, by terminal: ThreadTerminal) {
        recent.removeAll { $0.terminal == nil || $0.of(terminal, session) }
        let twins = recent.filter { $0.session == session && $0.terminal?.thread == terminal.thread }
        recent.removeAll { $0.session == session && $0.terminal?.thread == terminal.thread }
        recent.insert(Kept(terminal: terminal, session: session), at: 0)
        let beyond = Array(recent.dropFirst(limit))
        recent.removeLast(beyond.count)
        twins.forEach { $0.terminal?.letGo($0.session, takenHere: true) }
        letGo(beyond)
    }

    /// Whether a terminal other than `terminal` keeps a pane of thread `thread`'s session `session`.
    func holds(_ session: String, of thread: String, besides terminal: ThreadTerminal) -> Bool {
        recent.contains { $0.session == session && $0.terminal?.thread == thread && $0.terminal !== terminal }
    }

    /// `terminal` let go of its pane of `session` itself.
    func forget(_ session: String, by terminal: ThreadTerminal) {
        recent.removeAll { $0.terminal == nil || $0.of(terminal, session) }
    }

    /// `terminal` ended: none of its panes is kept.
    func forget(_ terminal: ThreadTerminal) {
        recent.removeAll { $0.terminal == nil || $0.terminal === terminal }
    }

    /// The system warned that memory is short: every pane not on screen let go.
    func relieve() {
        let hidden = recent.filter { $0.terminal?.hides($0.session) ?? true }
        recent.removeAll { $0.terminal?.hides($0.session) ?? true }
        letGo(hidden)
    }

    /// The system's memory-pressure warnings heard, on the main queue, from now on.
    func hearPressure() {
        guard pressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.relieve() } }
        source.resume()
        pressure = source
    }

    private func letGo(_ panes: [Kept]) {
        for kept in panes {
            kept.terminal?.letGo(kept.session)
        }
    }

    isolated deinit {
        pressure?.cancel()
    }
}

/// The stopgap for BACKEND-GAPS I17 (a kept, hidden attachment counts as attached at the server): a Cloud pane hidden for
/// ``KeptTerminals/cloudAttachedHidden`` lets go, so a computer nobody looks at reaches its 2 h idle stop (WIRE 4i rule 12) and the
/// session stops showing as open elsewhere on the person's other devices. Once the server tells a parked attachment from a shown
/// one, this type and its one use go.
enum HiddenCloudLetGo {
    /// `pane`, kept hidden by a thread's terminal, lets go by `letGo` once it has stayed hidden that long.
    @MainActor
    static func arm(_ pane: TerminalPane, letGo: @escaping @MainActor () -> Void) {
        pane.terminal.whileHidden.after(KeptTerminals.cloudAttachedHidden, letGo)
    }
}
