#if LOCAL_HOST
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
import SailTerminalWire
import Synchronization

/// What an app does with the host serving at the person's socket. A host that is this build's copy
/// (the same file, by device and inode) or that no Sail app made (a copy under the app's copies
/// folder, never a CLI install's) is used as it is. Another copy's is asked to become this build's,
/// with its sessions, when it can be (``HostHandover``) and no client is known to hold any of them,
/// so an update keeps every terminal whether or not it changed the terminal wire's version. One that
/// cannot be asked, a host from before the asking, is ended only when it holds nothing live, and used
/// while it does; with a client, nothing is ended.
public enum HostTakeover: Equatable, Sendable {
    /// Use it as it is: this build's, not a Sail app's, or one that cannot hand over and either holds
    /// a live session that no client has or could not be listed.
    case keep
    /// Another copy of Sail made it, it can hand over and no client is known to hold a session: ask
    /// it to become this build's copy. With no listing (another wire's host, which this build cannot
    /// ask) the host itself refuses when a client is attached.
    case handOver
    /// Another copy of Sail made it, it cannot hand over, nobody is looking at it and it holds
    /// nothing live: end it and start this build's.
    case end
    /// Another copy of Sail made it and a client holds a session: end nothing, say so.
    case refuse

    /// `sessions` is what the host lists, nil when it could not be listed; `handsOver`, whether it
    /// can be asked to become another binary (``HostHandover/offered(by:)``).
    public static func decide(serving executable: String, copy: String, copies: String, sessions: [SessionInfo]?, handsOver: Bool) -> HostTakeover {
        guard !sameFile(executable, copy), sailMade(executable, copies: copies) else { return .keep }
        guard let sessions else { return handsOver ? .handOver : .keep }
        guard sessions.allSatisfy({ $0.attached == 0 }) else { return .refuse }
        if handsOver { return .handOver }
        return sessions.contains { $0.live } ? .keep : .end
    }

    /// Whether two paths name one file: the same device and inode, however each is spelled.
    public static func sameFile(_ one: String, _ other: String) -> Bool {
        var first = stat(), second = stat()
        guard stat(one, &first) == 0, stat(other, &second) == 0 else { return false }
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// A host a Sail app made: a copy under `copies`.
    public static func sailMade(_ executable: String, copies: String) -> Bool {
        let path = URL(filePath: executable).resolvingSymlinksInPath().path
        let folder = URL(filePath: copies).resolvingSymlinksInPath().path
        return path.hasPrefix(folder + "/")
    }
}

/// Asking the terminal host of a person's machine to become another `sail` binary in place, keeping
/// its sessions (ARCHITECTURE.md, L5). The asking is the serving binary's own command, `session
/// handover`, which speaks to its own host on a socket beside the terminal's: no frame of the
/// terminal's wire, so it works between two versions of that wire.
public enum HostHandover {
    /// What the asking came to.
    public enum Answer: Equatable, Sendable {
        /// The host let go of its sessions and the system started the binary as the same process: it
        /// serves a moment later, once its socket answers.
        case handing
        /// The host's own sentence for why not, or why the asking could not be run or did not end.
        case refused(String)
    }

    /// Starts `executable` with `arguments` and its standard error where it is told.
    public typealias Spawning = @Sendable (_ executable: String, _ arguments: [String], _ errors: Spawn.Standard) throws(SpawnRefused) -> Int32

    /// How long an asking has to end. The host gives the binary 10 s to answer `--version` before it
    /// refuses, so an asking still unanswered after this is one whose host hangs.
    public static let deadline = Duration.seconds(30)

    /// Whether the host at `address` can be asked: it keeps the socket it is asked on, `new.sock`,
    /// beside the one it serves. A host from before the asking has none.
    public static func offered(by address: HostAddress) -> Bool {
        guard case let .unix(path) = address else { return false }
        var found = stat()
        return lstat(URL(filePath: path).deletingLastPathComponent().appending(path: "new.sock").path, &found) == 0 && found.st_mode & S_IFMT == S_IFSOCK
    }

    /// Runs `serving session handover copy`, the binary the host is asked through and the absolute
    /// path of the one it is to become, and waits for it to end, `limit` at most: an asking that has
    /// not ended by then is killed and said. Exit 0 is ``Answer/handing``; anything else is refused
    /// with the first line the command said on its standard error, the host's own sentence.
    public static func ask(
        _ serving: String, toBecome copy: String, within limit: Duration = deadline,
        spawn: @escaping Spawning = { executable, arguments, errors throws(SpawnRefused) in try Spawn.process(executable, arguments, errors: errors) }
    ) async -> Answer {
        guard let ends = Descriptors.pipe() else { return .refused("The terminal host could not be asked to hand over: no pipe for its answer (\(String(cString: strerror(errno)))).") }
        let started = Result { () throws(SpawnRefused) in try spawn(serving, ["session", "handover", copy], .descriptor(ends.write)) }
        Descriptors.close(ends.write, as: "HostHandover.ask, the command's end")
        guard case let .success(pid) = started else {
            Descriptors.close(ends.read, as: "HostHandover.ask, a command not started")
            return .refused("The terminal host could not be asked to hand over: \(serving) could not be run.")
        }
        let asking = Asking(pid)
        let late = Task {
            try await Task.sleep(for: limit)
            asking.stop()
        }
        let (said, status) = await withCheckedContinuation { answer in
            Thread { answer.resume(returning: (Self.read(ends.read), asking.ended())) }.start()
        }
        late.cancel()
        if status == 0 { return .handing }
        if asking.killed { return .refused("The terminal host did not answer within \(limit) of being asked to hand over.") }
        let sentence = said.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return .refused(sentence.isEmpty ? "The terminal host was not handed over: \(serving) session handover ended with status \(status) and said nothing." : sentence)
    }

    /// Everything written to `descriptor` until its writers have gone, then closes it.
    private static func read(_ descriptor: Int32) -> String {
        var said = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Foundation.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            said.append(contentsOf: buffer[..<count])
        }
        Descriptors.close(descriptor, as: "HostHandover.read")
        return String(decoding: said, as: UTF8.self)
    }

    /// The command that asks, a child of this process: waited for, and killed when it is late, only
    /// while it has not been waited for, so its pid is never signalled once another process may
    /// have it.
    private final class Asking: Sendable {
        private let state: Mutex<(pid: Int32?, killed: Bool)>

        init(_ pid: Int32) {
            state = Mutex((pid, false))
        }

        var killed: Bool {
            state.withLock { $0.killed }
        }

        func stop() {
            state.withLock { state in
                guard let pid = state.pid else { return }
                state.killed = true
                kill(pid, SIGKILL)
            }
        }

        /// Its exit status once it has ended, or 128 and its signal's number: seen ended without
        /// being collected first, so a kill never races the collecting.
        func ended() -> Int32 {
            guard let pid = state.withLock({ $0.pid }) else { return -1 }
            var seen = siginfo_t()
            while waitid(P_PID, id_t(pid), &seen, WEXITED | WNOWAIT) < 0, errno == EINTR {}
            return state.withLock { state in
                state.pid = nil
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0, errno == EINTR {}
                return status & 0x7F == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
            }
        }
    }
}

/// Ends a process and waits until it is gone, not merely silent: a host gives up its lock last, so
/// one started while the old one is still exiting finds the lock held.
public enum ProcessEnd {
    /// `SIGTERM`, then up to `within` for the process to exit; then `SIGKILL` and up to `within`
    /// again. Each signal is sent only while `pid` still runs `executable` (`runs` says what it runs
    /// now), so a pid reused by another process is never signalled. True when it is gone. A pid of 1
    /// or less names no single process (`kill` would signal a group, or every process of the
    /// account), so it is refused.
    public static func end(_ pid: Int32, running executable: String, runs: @Sendable (Int32) -> String?, within limit: Duration) async -> Bool {
        guard pid > 1 else { return false }
        guard let before = runs(pid), HostTakeover.sameFile(before, executable) else { return await exited(pid, within: .zero) }
        kill(pid, SIGTERM)
        if await exited(pid, within: limit) { return true }
        guard let now = runs(pid), HostTakeover.sameFile(now, executable) else { return await exited(pid, within: .zero) }
        kill(pid, SIGKILL)
        return await exited(pid, within: limit)
    }

    /// Whether `pid` has exited within `limit`.
    public static func exited(_ pid: Int32, within limit: Duration) async -> Bool {
        guard pid > 1 else { return false }
        let deadline = ContinuousClock.now + limit
        while kill(pid, 0) == 0 || errno != ESRCH {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
