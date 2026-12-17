import Darwin
import Foundation

/// A shell of this Mac's terminals as the system says it now: its folder, nil where the system does not say; and the arguments of
/// the program in front of its terminal, nil while the shell itself is (or its terminal says none is), its first two (the program
/// and what it runs) where another is, none where the system does not say whose they are.
struct ShellNow: Equatable {
    let folder: String?
    let front: [String]?
}

/// Where a shell of this Mac's terminals is and what runs in front of it, as the system says it: what follows a terminal's folder
/// when its shell sends no report of its own (OSC 7), and the program its row shows.
@MainActor
protocol ShellReading: AnyObject {
    /// Session `session`'s shell as it stands now; nil where the system does not say.
    func shell(of session: String) -> ShellNow?
}

/// This Mac's shells as the system holds them, read with no help from the shell and never touched: only read. This Mac's terminal
/// host runs each session's program under a child of its own that holds the session's terminal, one of whose arguments is the
/// session's `<name>.exit` file (the host's `SessionFiles`); the program it runs, the shell, is that child's child. Its folder is
/// read as the system holds it (`PROC_PIDVNODEPATHINFO`), and it is in front while its terminal's foreground process group is its
/// own (or the terminal says none): a command it runs, which may change folder for itself (`make -C`), is never taken for the
/// shell, and is read as that group's leader's arguments (`KERN_PROCARGS2`). Which child holds which session is found once and
/// kept while its arguments still name the session.
@MainActor
final class SystemShells: ShellReading {
    private var holders: [String: pid_t] = [:]

    func shell(of session: String) -> ShellNow? {
        guard let holder = holder(of: session), let shell = Self.children(of: holder).first else { return nil }
        let front = Self.foreground(of: shell).flatMap { $0 == shell ? nil : $0 }
        return ShellNow(folder: Self.folder(of: shell), front: front.map { Self.arguments(of: $0).map { Array($0.prefix(2)) } ?? [] })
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

    /// The arguments `pid` was started with, its name as it was started first; nil where the system does not say (another
    /// account's process, or one gone).
    static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return nil }
        return arguments(in: Array(bytes.prefix(size)))
    }

    /// The arguments `KERN_PROCARGS2` holds: their count, the executable's path and the NULs after it, then each argument ending
    /// in a NUL (one may be empty), its name first, then the environment, which is not read. Nil where it holds fewer than its count.
    static func arguments(in bytes: [UInt8]) -> [String]? {
        let head = MemoryLayout<Int32>.size
        guard bytes.count > head else { return nil }
        let count = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard count > 0 else { return nil }
        var at = bytes[head...].firstIndex(of: 0) ?? bytes.count
        while at < bytes.count, bytes[at] == 0 {
            at += 1
        }
        var arguments: [String] = []
        while arguments.count < count, at < bytes.count {
            let end = bytes[at...].firstIndex(of: 0) ?? bytes.count
            arguments.append(String(decoding: bytes[at ..< end], as: UTF8.self))
            at = end + 1
        }
        return arguments.count == count ? arguments : nil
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

/// When a terminal of this Mac's has its shell read from the system (``ShellReading``): what runs in front of it, for its row, and
/// its folder, where the shell sends no report of its own. Both are read as it comes into sight and once its output goes quiet after
/// the person typed or pasted, or after the shell marked a prompt or a command (OSC 133). What runs in front is read too once output
/// goes quiet with nothing typed, in sight or out of it (a program that ended by itself), after a longer quiet and once a burst,
/// never on a timer: a terminal out of sight and idle is never read. Its folder is never read out of sight, and never again once
/// its shell reports its folder itself, which wins. Only a shell in front has its folder taken: one still running what was typed
/// is read again at its next quiet output. A folder read that is the one last told is not told again; what runs in front is told
/// each read. A shell inside the shell (`bash` typed at `zsh`) is never in front, so only its own OSC 7 is followed.
/// Its waits are on a clock a test may hold.
@MainActor
final class ShellWatch {
    /// How long output stays quiet after typing before the shell is read: past a prompt drawn after a command.
    static let settle = Duration.milliseconds(250)
    /// How long output stays quiet with nothing typed, or out of sight, before what runs in front is read.
    static let quiet = Duration.seconds(1)

    /// How it waits for output to go quiet.
    var wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// Told a folder read that differs from the last.
    var onFolder: @MainActor (String) -> Void = { _ in }
    /// Told each read of what runs in front: its arguments (``ShellNow/front``), nil while the shell is.
    var onProgram: @MainActor ([String]?) -> Void = { _ in }

    private let session: String
    private let reader: any ShellReading
    private var typed = false
    private var shown = false
    private var reportsItself = false
    private var last: String?
    private var settling: Task<Void, Never>?
    /// How much output it heard: a quiet wait ends only once none came during it.
    private var heard = 0

    /// Whether it waits for output to go quiet now.
    var waits: Bool {
        settling != nil
    }

    init(session: String, reader: any ShellReading) {
        self.session = session
        self.reader = reader
    }

    /// The person typed into the terminal.
    func typedIn() {
        typed = true
    }

    /// The shell marked a prompt, a command's start or its end: read once output settles, as after typing.
    func marked() {
        typed = true
        output()
    }

    /// Output reached the terminal: in sight after typing, the shell is read once it has been quiet for ``settle``; else what
    /// runs in front, once it has been quiet for ``quiet``, a wait under way left to run.
    func output() {
        heard += 1
        if typed, shown {
            settling?.cancel()
            settling = settled()
        } else if settling == nil {
            settling = quieted()
        }
    }

    /// It came into sight, or went out of it: in sight, it is read now; out of it, nothing waits.
    func shows(_ now: Bool) {
        guard now != shown else { return }
        shown = now
        guard now else {
            settling?.cancel()
            settling = nil
            return
        }
        read(folder: true)
    }

    /// Its shell reported its folder itself: its folder is read from the system no more.
    func reported() {
        reportsItself = true
    }

    /// It is let go: nothing waits.
    func end() {
        settling?.cancel()
        settling = nil
        shown = false
    }

    private func settled() -> Task<Void, Never> {
        let wait = wait
        return Task { [weak self] in
            do {
                try await wait(Self.settle)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            settling = nil
            typed = false
            read(folder: true)
        }
    }

    private func quieted() -> Task<Void, Never> {
        let wait = wait
        return Task { [weak self] in
            var seen: Int?
            while let heard = self?.heard, heard != seen {
                seen = heard
                do {
                    try await wait(Self.quiet)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            settling = nil
            read(folder: false)
        }
    }

    /// The shell read: what runs in front told; and, `folder` asked and the shell reporting none itself, its folder told where it
    /// is in front and differs from the last, a shell still running what was typed read again once its output next goes quiet.
    private func read(folder: Bool) {
        guard let now = reader.shell(of: session) else { return }
        onProgram(now.front)
        guard folder, !reportsItself, let found = now.folder else { return }
        guard now.front == nil else { return typed = true }
        guard found != last else { return }
        last = found
        onFolder(found)
    }
}
