import Darwin
import Foundation

/// Where a shell of this Mac's terminals is now, as the system says it: what follows a terminal's folder when its shell sends no
/// report of its own (OSC 7).
@MainActor
protocol ShellFolderReading: AnyObject {
    /// Session `session`'s shell as it stands now: its folder, and whether it is in front, at its prompt (nothing it started holds
    /// the terminal); nil where the system does not say.
    func shell(of session: String) -> (folder: String, inFront: Bool)?
}

/// This Mac's shells as the system holds them, read with no help from the shell. This Mac's terminal host runs each session's
/// program under a child of its own that holds the session's terminal, one of whose arguments is the session's `<name>.exit` file
/// (the host's `SessionFiles`); the program it runs, the shell, is that child's child. Its folder is read as the system holds it
/// (`PROC_PIDVNODEPATHINFO`), and it is in front while its terminal's foreground process group is its own (or the terminal says
/// none): a command it runs, which may change folder for itself (`make -C`), is never taken for the shell. Which child holds which
/// session is found once and kept while its arguments still name the session.
@MainActor
final class SystemShellFolders: ShellFolderReading {
    private var holders: [String: pid_t] = [:]

    func shell(of session: String) -> (folder: String, inFront: Bool)? {
        guard let holder = holder(of: session), let shell = Self.children(of: holder).first, let folder = Self.folder(of: shell) else { return nil }
        let front = Self.foreground(of: shell)
        return (folder, front == nil || front == shell)
    }

    /// The child of the host holding session `session`'s terminal: the one kept while its arguments still name the session, else
    /// found among every process of this account.
    private func holder(of session: String) -> pid_t? {
        if let kept = holders[session], Self.holds(kept, session) { return kept }
        let found = Self.processes().first { Self.holds($0, session) }
        holders[session] = found
        return found
    }

    /// Whether one of `pid`'s arguments is a path ending in session `session`'s exit file.
    static func holds(_ pid: pid_t, _ session: String) -> Bool {
        let named = "/\(session).exit"
        return arguments(of: pid)?.contains { $0.hasSuffix(named) } == true
    }

    /// Every process the system lists now.
    static func processes() -> [pid_t] {
        let room = Int(proc_listallpids(nil, 0))
        guard room > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: room * 2)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return Array(pids.prefix(max(count, 0))).filter { $0 > 0 }
    }

    /// The arguments `pid` was started with, after its own name; nil where the system does not say (another account's
    /// process, or one gone). `KERN_PROCARGS2` holds the count, the executable's path and its padding, then the arguments, its name
    /// first, then the environment.
    static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let count = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var parts = bytes.prefix(size).dropFirst(MemoryLayout<Int32>.size).split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        guard !parts.isEmpty else { return nil }
        parts.removeFirst()
        return Array(parts.prefix(count).dropFirst())
    }

    static func children(of pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 64)
        let count = Int(proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return Array(pids.prefix(max(count, 0))).filter { $0 > 0 }
    }

    /// The leader of the foreground process group of `pid`'s controlling terminal; nil where it has none.
    static func foreground(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let group = info.kp_eproc.e_tpgid
        return group > 0 ? group : nil
    }

    /// The folder `pid` is in now; nil where the system does not say.
    static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return path.hasPrefix("/") ? path : nil
    }
}

/// When a terminal of this Mac's has its shell's folder read from the system (``ShellFolderReading``), the shell sending no report
/// of its own: once its output goes quiet after the person typed or pasted, and as it comes into sight; never while it is out of
/// sight, and never again once its shell reports its folder itself (OSC 7), which wins. Only a shell in front is taken: one still
/// running what was typed is read again at its next quiet output. A folder read that is the one last told is not told again.
/// A shell inside the shell (`bash` typed at `zsh`) is never in front, so only its own OSC 7 is followed.
/// Its wait is a clock a test may hold.
@MainActor
final class ShellFolderWatch {
    /// How long output stays quiet after typing before the folder is read: past a prompt drawn after a command.
    static let settle = Duration.milliseconds(250)

    /// How it waits for output to go quiet.
    var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Told a folder read that differs from the last.
    var onFolder: @MainActor (String) -> Void = { _ in }

    private let session: String
    private let reader: any ShellFolderReading
    private var typed = false
    private var shown = false
    private var reportsItself = false
    private var last: String?
    private var settling: Task<Void, Never>?

    /// Whether it waits for output to go quiet now.
    var waits: Bool {
        settling != nil
    }

    init(session: String, reader: any ShellFolderReading) {
        self.session = session
        self.reader = reader
    }

    /// The person typed into the terminal.
    func typedIn() {
        typed = true
    }

    /// Output reached the terminal: after typing, the folder is read once it has been quiet for ``settle``.
    func output() {
        guard typed, shown, !reportsItself else { return }
        settling?.cancel()
        let wait = wait
        settling = Task { [weak self] in
            do {
                try await wait(Self.settle)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            settling = nil
            typed = false
            read()
        }
    }

    /// It came into sight, or went out of it: in sight, its folder is read now; out of it, nothing waits.
    func shows(_ now: Bool) {
        guard now != shown else { return }
        shown = now
        guard now else {
            settling?.cancel()
            settling = nil
            return
        }
        read()
    }

    /// Its shell reported its folder itself: it is read from the system no more.
    func reported() {
        reportsItself = true
        settling?.cancel()
        settling = nil
    }

    /// It is let go: nothing waits.
    func end() {
        settling?.cancel()
        settling = nil
        shown = false
    }

    /// The shell read: its folder told where it is in front and differs from the last; a shell still running what was typed is
    /// read again once its output next goes quiet.
    private func read() {
        guard !reportsItself, let shell = reader.shell(of: session) else { return }
        guard shell.inFront else { return typed = true }
        guard shell.folder != last else { return }
        last = shell.folder
        onFolder(shell.folder)
    }
}
