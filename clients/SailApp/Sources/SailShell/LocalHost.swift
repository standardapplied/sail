import CryptoKit
import Darwin
import Foundation
import os
import SailTerminal
import Synchronization

private let hostLog = Logger(subsystem: "sh.standardapplied.sail", category: "terminal-host")

/// This Mac's own terminal host for its local terminals: the one already answering at the person's
/// socket, or else the bundled `sail _pty-host --local`, started in a session of its own so it
/// outlives the app. It runs from a copy of the
/// bundled binary under Application Support, named for its checksum, so no running host keeps an
/// app bundle busy (P4). Another Sail app's host is asked to become this build's copy in place, with
/// its terminals (``HostHandover``), before any client of this app attaches. One that refuses and
/// serves on in this build's wire is treated as a host from before that asking, its sentence
/// logged, so no refusal stands between the person and terminals that work; one of another wire
/// that refuses is said as it says it, since this build cannot talk to it. A host from before the
/// asking is ended only on four facts (the design note's rule): it is not this build's copy, a Sail app made it, no client holds
/// any of its sessions, and none of them is live; with a live session it is used as it is, and with
/// a client, nothing is ended and the person is told what holds it. A host the app started
/// that then dies is started again at once, unless it died within ``shortestLife`` of starting or
/// was stopped (`SIGTERM`, by whoever sent it), which is recorded in ``endedBy`` for its panes. Its
/// standard error goes to a file only its owner reads, so when it refuses to start, its own last
/// sentence is what the person is told; the host appends to it, and the file is emptied each time
/// the app finds the host serving, so it holds at most what one run of the app saw.
public final class LocalHost: Sendable {
    public static let startDeadline = Duration.seconds(15)
    /// How long another copy's host is given to exit once asked to stop, and again once killed.
    static let endDeadline = Duration.seconds(10)
    /// How long between two looks at whether a host being started answers.
    static let startPoll = Duration.milliseconds(100)

    public static let startedElsewhere = "Another program started this Mac's terminal service while Sail was starting it. Close it, then try again."
    public static let stoppedSentence = "This Mac's terminal service was stopped, and with it these terminals."

    /// What answers at the socket speaks another version of Sail's terminal protocol and cannot be
    /// asked to hand over: this build cannot talk to it, and a host of its own would only lose the
    /// socket's lock to it. Ending it is the person's, with `kill` and the pid serving there when it
    /// is known.
    public static func otherVersion(pid: pid_t?) -> String {
        "This Mac's terminals are run by another version of Sail, which this one cannot talk to. End it in Terminal with \(ending(pid)), then try again."
    }

    /// What answers at the socket took the connection and then said nothing in time: a host of its
    /// own would only lose the socket's lock to it, so it is said, with how to end it.
    public static func notAnswering(pid: pid_t?) -> String {
        "This Mac's terminal service is not answering. End it in Terminal with \(ending(pid)), then try again."
    }

    /// The command that ends it, which the words that say it offer to copy.
    public static func ending(_ pid: pid_t?) -> String {
        pid.map { "kill \($0)" } ?? #"pkill -f "_pty-host --local""#
    }

    /// What holds another copy's host: how many of its terminals have a client. The host does not
    /// tell whose client it is (another copy of Sail, or a `sail session attach`), and its session
    /// names are its own, never shown to the person.
    public static func inUse(attached: Int) -> String {
        "Another program is using this Mac's terminals, attached to \(attached == 1 ? "one of them" : "\(attached) of them"). Close it, then try again."
    }

    public let address: HostAddress
    private let binary: String?
    private let log: String
    private let copies: URL
    private let shortestLife: Duration
    private let startLimit: Duration
    private let runs: @Sendable (pid_t) -> String?
    private let child = Mutex<pid_t?>(nil)
    private let stopped = Mutex<String?>(nil)
    private let kept = Mutex<(pid: pid_t, executable: String)?>(nil)

    public convenience init(binary: String?) throws(TerminalError) {
        try self.init(
            binary: binary, address: HostAddress.local(), log: FileManager.default.temporaryDirectory.appending(path: "sail-terminal-host.log").path,
            copies: URL.applicationSupportDirectory.appending(path: "Sail/Host")
        )
    }

    /// `startLimit` is how long a host started, or handed over, has to answer; `runs` says what
    /// executable a pid runs.
    init(
        binary: String?, address: HostAddress, log: String, copies: URL, shortestLife: Duration = .seconds(2),
        startLimit: Duration = LocalHost.startDeadline, runs: @escaping @Sendable (pid_t) -> String? = LocalHost.executable(of:)
    ) {
        self.address = address
        self.binary = binary
        self.log = log
        self.copies = copies
        self.shortestLife = shortestLife
        self.startLimit = startLimit
        self.runs = runs
    }

    /// The pid of the host the app started, nil when it found one serving.
    public var startedPID: pid_t? {
        child.withLock { $0 }
    }

    /// What ended the host this app started, when something stopped it.
    public var endedBy: String? {
        stopped.withLock { $0 }
    }

    /// What `ensureServing` tells no one: a value, as a public default argument must name (``WallClock/sleep`` says why).
    public static let saysNothing: @Sendable (String) async -> Void = { _ in }

    /// Returns once a host answers: the one serving, as the design note's rule leaves it (used, handed
    /// over to this build's copy, or ended), or else this build's, started from its copy. That the
    /// copy could not be made and the host already serving is used is passed to `say`.
    public func ensureServing(telling say: @escaping @Sendable (String) async -> Void = LocalHost.saysNothing) async throws(ShellError) {
        var copy: String?
        var copyFailure: ShellError?
        if let binary {
            do {
                copy = try Self.installed(binary, under: copies)
            } catch {
                copyFailure = error
            }
        }
        switch await probe() {
        case .none:
            break
        case .silent:
            let pid = servingProcess()?.pid
            throw .host(Self.notAnswering(pid: pid), command: Self.ending(pid))
        case .otherVersion:
            guard let copy, try await takeOver(keeping: copy, spoken: false) == .handedOver else {
                let pid = servingProcess()?.pid
                throw .host(Self.otherVersion(pid: pid), command: Self.ending(pid))
            }
            _ = truncate(log, 0)
            return
        case .serving:
            guard let copy else {
                if let copyFailure { await say("This build of Sail could not copy this Mac's terminal service (\(copyFailure)), so what already runs them is used.") }
                _ = truncate(log, 0)
                return
            }
            let taken = try await takeOver(keeping: copy, spoken: true)
            if taken == .used, serves(copy) { Self.prune(copies, keeping: copy) }
            if taken != .ended {
                _ = truncate(log, 0)
                return
            }
        }
        guard let copy else { throw copyFailure ?? .host("Nothing runs this Mac's terminals, and this build of Sail has nothing to start them with.") }
        stopped.withLock { $0 = nil }
        try start(copy)
        let deadline = ContinuousClock.now + startLimit
        while ContinuousClock.now < deadline {
            if await answers() {
                guard serves(copy) else { throw .host(Self.startedElsewhere) }
                Self.prune(copies, keeping: copy)
                return
            }
            guard startedPID != nil else {
                if await answers(), !serves(copy) { throw .host(Self.startedElsewhere) }
                throw .host("this Mac's terminal service stopped as it started\(said)")
            }
            try? await Task.sleep(for: Self.startPoll)
        }
        throw .host("this Mac's terminal service did not answer within \(startLimit)\(said)")
    }

    /// What became of the host serving now.
    private enum Taken {
        case used, handedOver, ended
    }

    /// Does with the host serving now what the rule says (``HostTakeover``), `spoken` when it speaks
    /// this build's wire and so can be listed, and `asking` unless it has just refused to hand over.
    /// Nothing is said when the host is used, handed over or ended, which it is only when nothing
    /// of it is live. With a client on any of its sessions, nothing is ended, and what holds it is
    /// thrown (``inUse(attached:)``). A host already decided on is not asked about again: the
    /// clients it has by then are this app's own.
    private func takeOver(keeping copy: String, spoken: Bool, asking: Bool = true) async throws(ShellError) -> Taken {
        guard let serving = servingProcess(), !isKept(serving) else { return .used }
        let sessions = spoken ? try? await SessionListing.sessions(at: address, timeout: 1) : nil
        let rule = HostTakeover.decide(
            serving: serving.executable, copy: copy, copies: copies.path, sessions: sessions, handsOver: asking && HostHandover.offered(by: address)
        )
        switch rule {
        case .keep:
            if sessions != nil { kept.withLock { $0 = serving } }
            return .used
        case .refuse:
            throw .host(Self.inUse(attached: (sessions ?? []).filter { $0.attached > 0 }.count))
        case .handOver:
            guard let refusal = try await handOver(serving.executable, to: copy) else { return .handedOver }
            hostLog.notice("this Mac's terminal host was not handed over and is decided on as one that cannot be: \(refusal, privacy: .public)")
            return try await takeOver(keeping: copy, spoken: true, asking: false)
        case .end:
            guard await ProcessEnd.end(serving.pid, running: serving.executable, runs: runs, within: Self.endDeadline) else {
                throw .host("what another copy of Sail runs this Mac's terminals with (pid \(serving.pid)) did not stop when asked to")
            }
            return .ended
        }
    }

    /// Asks the host `serving` is to become this build's copy, with its sessions, and returns nil
    /// once the copy answers at the socket, waited for as a host being started is; so too when the
    /// asking was refused and the copy serves all the same, another launch's asking having been
    /// answered first. A host that refused and serves on in this build's wire is the caller's to
    /// decide on again: its own sentence is returned. Otherwise that sentence is thrown as the host
    /// said it, and nothing is ended or started: a host of another wire cannot be talked to, and one
    /// that went away may be coming back. No copy is pruned here: that waits for a later call, when
    /// the sessions the host carried have been listed and attached to.
    private func handOver(_ serving: String, to copy: String) async throws(ShellError) -> String? {
        let answer = await HostHandover.ask(serving, toBecome: copy)
        let found = await answering(within: startLimit)
        if found != .none, serves(copy) { return nil }
        switch answer {
        case .handing:
            throw .host("this Mac's terminal service did not answer as this build's within \(startLimit) of being handed over\(said)")
        case let .refused(sentence):
            guard found == .serving else { throw .host(sentence) }
            return sentence
        }
    }

    /// What answers at the socket once a host does, in either wire's words, waited for at most
    /// `limit`, or none: a host becoming another binary leaves its socket for a moment.
    private func answering(within limit: Duration) async -> Probe {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            let found = await probe()
            if found == .serving || found == .otherVersion { return found }
            try? await Task.sleep(for: Self.startPoll)
        }
        return .none
    }

    private func isKept(_ serving: (pid: pid_t, executable: String)) -> Bool {
        kept.withLock { $0.map { $0.pid == serving.pid && $0.executable == serving.executable } ?? false }
    }

    /// The process serving at the socket now: its pid and its executable.
    public func servingProcess() -> (pid: pid_t, executable: String)? {
        guard let pid = address.listenerPID(), let executable = runs(pid) else { return nil }
        return (pid, executable)
    }

    private func serves(_ copy: String) -> Bool {
        servingProcess().map { HostTakeover.sameFile($0.executable, copy) } ?? false
    }

    /// The host's last line on standard error, as a clause: ", saying …", or nothing.
    private var said: String {
        let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
        guard let line = text.split(whereSeparator: \.isNewline).last.map({ $0.trimmingCharacters(in: .whitespaces) }), !line.isEmpty else {
            return ""
        }
        return ", saying: \(line.prefix(300))"
    }

    /// The bundled host copied to `folder`/<first 16 hex digits of its SHA-256>/sail, `0700`,
    /// unless a copy there already has the bundled binary's checksum: written whole to a staging
    /// name, then renamed, so no host ever runs a half-written copy.
    static func installed(_ binary: String, under folder: URL) throws(ShellError) -> String {
        let bytes: Data
        do {
            bytes = try Data(contentsOf: URL(filePath: binary), options: .mappedIfSafe)
        } catch {
            throw .host("what this build runs this Mac's terminals with, \(binary), cannot be read: \(error.localizedDescription)")
        }
        let digest = Self.digest(bytes)
        let place = folder.appending(path: String(digest.prefix(16)))
        let copy = place.appending(path: "sail")
        if let held = try? Data(contentsOf: copy, options: .mappedIfSafe), Self.digest(held) == digest {
            return copy.path
        }
        let staged = place.appending(path: "sail.\(getpid()).staged")
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try bytes.write(to: staged)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staged.path)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw .host("this Mac's terminal service could not be copied to \(place.path): \(error.localizedDescription)")
        }
        guard rename(staged.path, copy.path) == 0 else {
            throw .host("this Mac's terminal service could not be copied to \(copy.path): \(String(cString: strerror(errno)))")
        }
        return copy.path
    }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// The executable `pid` runs, as the kernel names it.
    static func executable(of pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return String(cString: path)
    }

    /// Every copy under `copies` but `copy`, and any staging file left beside it. Called only while
    /// this build's copy serves the socket, so no host runs from what it removes.
    static func prune(_ copies: URL, keeping copy: String) {
        let kept = URL(filePath: copy).deletingLastPathComponent().lastPathComponent
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? [] where folder != kept {
            try? FileManager.default.removeItem(at: copies.appending(path: folder))
        }
        let place = URL(filePath: copy).deletingLastPathComponent()
        for file in (try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? [] where file.hasSuffix(".staged") {
            try? FileManager.default.removeItem(at: place.appending(path: file))
        }
    }

    /// Kills the host the app started, as a crash would; it is started again.
    public func crash() {
        guard let pid = startedPID else { return }
        kill(pid, SIGKILL)
    }

    private func answers() async -> Bool {
        await probe() == .serving
    }

    /// What answers at the socket: a host this build can talk to, one whose magic is another
    /// protocol's, one that took the connection and said nothing within the second, or none.
    private func probe() async -> Probe {
        do throws(TerminalError) {
            _ = try await SessionListing.sessions(at: address, timeout: 1)
            return .serving
        } catch {
            switch error {
            case .otherProtocol: return .otherVersion
            case .timedOut, .closed: return .silent
            default: return .none
            }
        }
    }

    private enum Probe {
        case none, serving, otherVersion, silent
    }

    /// Starts a host from `binary`, unless the one this app started still runs: callers that ask
    /// at once (two panes, or one beside a restart) start one, so none goes untracked.
    func start(_ binary: String) throws(ShellError) {
        try child.withLock { current throws(ShellError) in
            guard current == nil else { return }
            let pid: pid_t
            do {
                pid = try Spawn.process(binary, ["_pty-host", "--local"], errors: .file(log), newSession: true)
            } catch {
                throw .host("\(binary) could not be started: \(error)")
            }
            current = pid
            watch(pid, binary: binary, since: ContinuousClock.now)
        }
    }

    /// Whether a wait status is a host stopped by `SIGTERM`: the real host stops in its own time and
    /// then exits with the signal's number over 128 (143); a process with no handler dies of the signal.
    static func stoppedByTerm(_ status: Int32) -> Bool {
        status == SIGTERM || status == (0x80 | SIGTERM) << 8
    }

    /// Waits for the host to exit on a thread of its own, and starts it again if it lived long
    /// enough to have served and was not stopped: a `SIGTERM` (another copy of Sail, Activity
    /// Monitor's Quit, a `kill`) is recorded for the panes to say, never fought. A host that exits
    /// with status 0 has nothing left to hold (it leaves by itself after five idle minutes): it is
    /// not started again, and nothing is said.
    private func watch(_ pid: pid_t, binary: String, since started: ContinuousClock.Instant) {
        Thread { [self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            let ours = child.withLock { current -> Bool in
                guard current == pid else { return false }
                current = nil
                return true
            }
            guard ours else { return }
            if Self.stoppedByTerm(status) {
                stopped.withLock { $0 = Self.stoppedSentence }
                return
            }
            guard status != 0, ContinuousClock.now - started >= shortestLife else { return }
            try? start(binary)
        }.start()
    }
}
