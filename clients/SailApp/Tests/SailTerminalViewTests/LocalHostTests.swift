import Darwin
import Foundation
import SailKitTestSupport
@testable import SailShell
import SailTerminal
import SailTerminalWire
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1))) struct LocalHostTests {
    init() {
        ExitWatch.install()
    }

    /// A bundled host that refuses to start is told in its own words, as soon as it exits, not as
    /// "did not answer" once its time to answer is over: the sentence said is which of the two it was.
    @Test func aHostThatRefusesToStartIsToldInItsOwnWords() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-host-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appending(path: "sail")
        try "#!/bin/sh\necho 'pty-host: starting' >&2\necho 'pty-host: refused: the folder is open to others' >&2\nexit 3\n"
            .write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let address = try HostAddress.local(home: folder.path)
        // 45 s only ends a hang: a host waited for past its exit is said as not answering.
        let host = LocalHost(
            binary: binary.path, address: address, log: folder.appending(path: "host.log").path, copies: folder.appending(path: "copies"),
            startLimit: .seconds(45)
        )
        do {
            try await host.ensureServing()
            Issue.record("a host that exits at once was taken as serving")
        } catch {
            #expect(error.description.contains("stopped as it started, saying: pty-host: refused: the folder is open to others"), "\(error)")
        }
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "host.log").path)[.posixPermissions] as? Int
        #expect(mode == 0o600, "the host's log is its owner's alone")
    }

    /// R2-M1: a host this app started that is killed (a crash) is started again; one stopped by
    /// SIGTERM, whoever sent it, is not, and the sentence its panes say is recorded.
    @Test func aKilledHostIsStartedAgainAndAStoppedOneIsNotAndSaysSo() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-stop-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appending(path: "sail")
        try "#!/bin/sh\nexec tail -f /dev/null\n".write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let host = LocalHost(
            binary: binary.path, address: try HostAddress.local(home: folder.path), log: folder.appending(path: "host.log").path,
            copies: folder.appending(path: "copies"), shortestLife: .zero
        )
        try await Self.stopping(host) {
            try host.start(binary.path)
            let first = try #require(host.startedPID)
            kill(first, SIGKILL)
            #expect(await Self.until { host.startedPID.map { $0 != first } ?? false }, "a killed host was not started again")
            #expect(host.endedBy == nil)
            let second = try #require(host.startedPID)
            kill(second, SIGTERM)
            #expect(await Self.until { host.endedBy != nil }, "a stopped host said nothing")
            #expect(host.endedBy == LocalHost.stoppedSentence)
            #expect(host.startedPID == nil, "a stopped host was started again")
            #expect(kill(second, 0) == -1, "the stopped host still runs")
        }
    }

    /// A host already started is not started over: a second would be the only one remembered, and
    /// the first neither watched as this app's nor ever stopped by it.
    @Test func aHostThatRunsIsNotStartedASecondTime() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-once-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appending(path: "sail")
        try "#!/bin/sh\nexec tail -f /dev/null\n".write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let host = LocalHost(
            binary: binary.path, address: try HostAddress.local(home: folder.path), log: folder.appending(path: "host.log").path,
            copies: folder.appending(path: "copies")
        )
        try await Self.stopping(host) {
            try host.start(binary.path)
            let first = try #require(host.startedPID)
            try host.start(binary.path)
            #expect(host.startedPID == first, "a second host was started beside the first")
        }
    }

    /// The real host stops in its own time on `SIGTERM` and then exits with status 143, which is a
    /// stop as much as dying of the signal is: it is not started again, and its panes say so. The
    /// stand-in is one process that holds `SIGTERM` blocked until it waits for it: a shell that
    /// traps it and kills a child it put in the background loses the signal, and leaves the child
    /// running, when it arrives before the child has become that program.
    @Test func aHostThatExitsWith143OnSIGTERMWasStoppedAndIsNotStartedAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-term-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appending(path: "sail")
        let ready = folder.appending(path: "ready").path
        let script = """
        #!/usr/bin/perl
        use POSIX;
        $SIG{TERM} = sub { exit 143 };
        sigprocmask(SIG_BLOCK, POSIX::SigSet->new(SIGTERM)) or exit 1;
        open(my $ready, '>', '\(ready)') or exit 1;
        sigsuspend(POSIX::SigSet->new);

        """
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let host = LocalHost(
            binary: binary.path, address: try HostAddress.local(home: folder.path), log: folder.appending(path: "host.log").path,
            copies: folder.appending(path: "copies"), shortestLife: .zero
        )
        try await Self.stopping(host) {
            try host.start(binary.path)
            let pid = try #require(host.startedPID)
            #expect(await Self.until { FileManager.default.fileExists(atPath: ready) }, "the host never set its handler")
            kill(pid, SIGTERM)
            #expect(await Self.until { host.endedBy != nil }, "a host that exited with 143 said nothing")
            #expect(host.endedBy == LocalHost.stoppedSentence)
            #expect(host.startedPID == nil, "a stopped host was started again")
        }
        #expect(LocalHost.stoppedByTerm(143 << 8) && LocalHost.stoppedByTerm(SIGTERM))
        #expect(!LocalHost.stoppedByTerm(0) && !LocalHost.stoppedByTerm(1 << 8) && !LocalHost.stoppedByTerm(SIGKILL))
    }

    /// A host that exits with status 0 (it leaves by itself when idle) is not started again and
    /// says nothing; the script would stay running if it were started a second time.
    @Test func aHostThatExitsByItselfIsNotStartedAgainAndSaysNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-idle-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appending(path: "sail")
        let ran = folder.appending(path: "ran").path
        try "#!/bin/sh\n[ ! -e '\(ran)' ] || exec tail -f /dev/null\ntouch '\(ran)'\nexit 0\n".write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let host = LocalHost(
            binary: binary.path, address: try HostAddress.local(home: folder.path), log: folder.appending(path: "host.log").path,
            copies: folder.appending(path: "copies"), shortestLife: .zero
        )
        try await Self.stopping(host) {
            try host.start(binary.path)
            #expect(await Self.until { host.startedPID == nil }, "a host that exited with status 0 was started again")
            #expect(FileManager.default.fileExists(atPath: ran))
            #expect(host.endedBy == nil)
        }
    }

    /// R2-M1: a host that comes to serve while this build's own is starting, from another
    /// executable, is said and not taken, and nothing is ended.
    @Test func anotherHostServingOnceOursStartedIsSaid() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-race-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appending(path: "sail")
        try "#!/bin/sh\nexec tail -f /dev/null\n".write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let path = folder.appending(path: "h.sock").path
        let host = LocalHost(
            binary: binary.path, address: .unix(path: path), log: folder.appending(path: "host.log").path,
            copies: folder.appending(path: "copies"), shortestLife: .seconds(60)
        )
        try await Self.stopping(host) {
            let serving = Task { () -> ShellError? in
                do throws(ShellError) {
                    try await host.ensureServing()
                    return nil
                } catch {
                    return error
                }
            }
            #expect(await Self.until { host.startedPID != nil }, "this build's host was not started")
            let stop = try Self.answeringHost(at: path)
            defer { stop() }
            #expect(await serving.value == .host(LocalHost.startedElsewhere))
            #expect(host.startedPID != nil, "nothing is ended: this build's own host still runs")
        }
    }

    /// Runs `body`, then stops whatever `host` still runs and waits until it has exited and been
    /// collected, however `body` ended.
    static func stopping(_ host: LocalHost, after body: () async throws -> Void) async throws {
        let outcome: Result<Void, any Error>
        do {
            try await body()
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        if let pid = host.startedPID {
            kill(pid, SIGTERM)
            #expect(await until { kill(pid, 0) == -1 }, "the stand-in host outlived its test")
        }
        try outcome.get()
    }

    /// A host in this process at `path` that admits any client and lists no session, as another
    /// program's would; the closure returned stops it.
    static func answeringHost(at path: String) throws -> @Sendable () -> Void {
        let listener = try HeldListener.unix(path)
        let stopped = Flag()
        Thread {
            defer {
                listener.close()
                unlink(path)
            }
            while !stopped.raised.load(ordering: .relaxed) {
                let client: Int32
                switch listener.next() {
                case let .connection(accepted): client = accepted
                case .nothing: continue
                case .failed, .closed: return
                }
                answer(client)
                close(client)
            }
        }.start()
        return { stopped.raised.store(true, ordering: .relaxed) }
    }

    private final class Flag: Sendable {
        let raised = Atomic(false)
    }

    /// The host's side of one connection: its magic, a welcome to the hello, what `sessions` answers
    /// in one page to each listing, until the client closes. A client already gone (``LocalHost/servingProcess()``
    /// connects only to learn the pid) is not written to: XNU refuses a socket option on a socket
    /// shut down both ways, so without `SO_NOSIGPIPE` the write would raise SIGPIPE in the test.
    static func answer(_ client: Int32, listing sessions: () -> [SessionInfo] = { [] }) {
        var on: Int32 = 1
        guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return }
        let say = { (bytes: [UInt8]) in _ = bytes.withUnsafeBytes { write(client, $0.baseAddress, $0.count) } }
        say(Handshake.magic)
        var reader = FrameReader()
        var magicLeft = Handshake.magic.count
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { return }
            let skipped = min(magicLeft, count)
            magicLeft -= skipped
            guard let frames = try? reader.read(buffer[skipped ..< count]) else { return }
            for frame in frames {
                switch frame {
                case .hello: if let bytes = try? FrameCodec.encode(.welcome(hostBootID: "another")) { say(bytes) }
                case .listSessions: if let bytes = try? FrameCodec.encode(.sessions(SessionPage(sessions: sessions(), next: ""))) { say(bytes) }
                default: break
                }
            }
        }
    }

    /// The in-use sentence says how many of the host's terminals a client holds, never a session's
    /// own name, so it stays true for one, several, or a CLI's `sail session attach`.
    @Test func theInUseSentenceSaysHowManyTerminalsAreHeld() {
        #expect(LocalHost.inUse(attached: 1) == "Another program is using this Mac's terminals, attached to one of them. Close it, then try again.")
        #expect(LocalHost.inUse(attached: 3) == "Another program is using this Mac's terminals, attached to 3 of them. Close it, then try again.")
    }

    /// Waits, at most 10 s, until `condition` holds.
    static func until(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
        }
        return true
    }

    /// P4: the host runs from a copy named for its checksum, outside any app bundle, so none is kept
    /// busy: the copy is the bundled binary's bytes, `0700`; it is reused while it matches, made
    /// again when it was changed, and a new build's binary gets a copy of its own.
    @Test func theHostRunsFromACopyNamedForItsChecksum() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-copy-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appending(path: "Sail.app/Contents/Helpers/sail")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho \"ran $0\" >&2\nexit 3\n".write(to: binary, atomically: true, encoding: .utf8)
        let copies = folder.appending(path: "copies")
        let copy = try LocalHost.installed(binary.path, under: copies)
        #expect(!copy.contains("Sail.app"))
        #expect(try Data(contentsOf: URL(filePath: copy)) == Data(contentsOf: binary))
        #expect(try FileManager.default.attributesOfItem(atPath: copy)[.posixPermissions] as? Int == 0o700)
        #expect(try LocalHost.installed(binary.path, under: copies) == copy)
        try "tampered".write(toFile: copy, atomically: true, encoding: .utf8)
        #expect(try LocalHost.installed(binary.path, under: copies) == copy)
        #expect(try Data(contentsOf: URL(filePath: copy)) == Data(contentsOf: binary), "a changed copy is made again")
        let host = LocalHost(binary: binary.path, address: try HostAddress.local(home: folder.path), log: folder.appending(path: "host.log").path, copies: copies)
        do {
            try await host.ensureServing()
            Issue.record("a host that exits at once was taken as serving")
        } catch {
            #expect(error.description.contains("ran \(copy)"), "the host ran from \(error.description), not \(copy)")
        }
        try "#!/bin/sh\nexit 4\n".write(to: binary, atomically: true, encoding: .utf8)
        let newer = try LocalHost.installed(binary.path, under: copies)
        #expect(newer != copy && FileManager.default.fileExists(atPath: copy))
        try "half".write(toFile: newer + ".1.staged", atomically: true, encoding: .utf8)
        LocalHost.prune(copies, keeping: newer)
        #expect(!FileManager.default.fileExists(atPath: copy), "an older build's copy is removed")
        #expect(FileManager.default.fileExists(atPath: newer))
        #expect(try FileManager.default.contentsOfDirectory(atPath: URL(filePath: newer).deletingLastPathComponent().path) == ["sail"], "a staged file is removed")
    }

    /// A stand-in at the person's socket, played by a listener in this test, and a host of this
    /// build that would say if it were started: whatever the stand-in does, `ensureServing`'s
    /// error and whether this build's host ran are answered.
    /// `taken` counts the connections it had taken by the answer: each look at who holds the socket
    /// is one, so waiting for that holder to change shows as many.
    static func standIn(_ answer: @escaping @Sendable (Int32) -> Void) async throws -> (said: String, started: Bool, taken: Int) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-other-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = folder.appending(path: "started")
        let binary = folder.appending(path: "sail")
        try "#!/bin/sh\ntouch '\(started.path)'\nexit 3\n".write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let address = try HostAddress.local(home: folder.path)
        guard case let .unix(path) = address else { throw CancellationError() }
        try FileManager.default.createDirectory(atPath: URL(filePath: path).deletingLastPathComponent().path, withIntermediateDirectories: true)
        let listener = try HeldListener.unix(path)
        defer { listener.close() }
        let taken = LocalHostHandoverTests.Count()
        Thread {
            while true {
                let client: Int32
                switch listener.next() {
                case let .connection(accepted): client = accepted
                case .nothing: continue
                case .failed, .closed: return
                }
                _ = taken.next()
                var one: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                answer(client)
            }
        }.start()
        let host = LocalHost(binary: binary.path, address: address, log: folder.appending(path: "host.log").path, copies: folder.appending(path: "copies"))
        var said = "nothing: it was taken as serving"
        do {
            try await host.ensureServing()
        } catch {
            said = error.description
        }
        return (said, host.startedPID != nil || FileManager.default.fileExists(atPath: started.path), taken.reached)
    }

    /// What answers at the person's socket with another protocol's magic, read from the client
    /// first as Sail's host reads it, is said once as another version's host, with the command
    /// that ends it, and no host of this build is started beside it to lose the socket's lock.
    @Test func anotherVersionsHostIsSaidWithItsRemedyAndNothingIsStarted() async throws {
        let found = try await Self.standIn { client in
            var theirs = [UInt8](repeating: 0, count: 8)
            if theirs.withUnsafeMutableBytes({ recv(client, $0.baseAddress, $0.count, MSG_WAITALL) }) == 8 {
                _ = Array("SAILPTY3".utf8).withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
            }
            close(client)
        }
        #expect(found.said == LocalHost.otherVersion(pid: getpid()))
        #expect(found.taken <= 3 && !found.started, "said on \(found.taken) connections, not at once, or a host of this build was started beside it")
    }

    /// A peer that writes another magic and hangs up before the client's own arrives is still said
    /// as another version, never as nothing having answered. Later connections, the one that asks
    /// the peer's pid among them, are held until the client hangs up: macOS answers `LOCAL_PEERPID`
    /// only while the socket is connected, so a stand-in that closed them at once raced the ask.
    @Test func anotherVersionsHostThatHangsUpAtOnceIsStillSaid() async throws {
        let first = Mutex(true)
        let found = try await Self.standIn { client in
            if first.withLock({ was in defer { was = false }; return was }) {
                _ = Array("SAILPTY3".utf8).withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
            } else {
                var byte: UInt8 = 0
                while recv(client, &byte, 1, 0) > 0 {}
            }
            close(client)
        }
        #expect(found.said == LocalHost.otherVersion(pid: getpid()))
        #expect(!found.started)
    }

    /// What takes the connection and says nothing is said as a host not answering, with how to end
    /// it; no host of this build is started to lose the lock to it.
    @Test func aHostThatTakesTheConnectionAndSaysNothingIsSaidNotRaced() async throws {
        let held = Mutex<[Int32]>([])
        let found = try await Self.standIn { client in held.withLock { $0.append(client) } }
        held.withLock { $0.forEach { close($0) } }
        #expect(found.said == LocalHost.notAnswering(pid: getpid()))
        #expect(found.taken <= 2 && !found.started, "said on \(found.taken) connections, not after one probe, or something was started")
    }

    /// The process serving at a socket is found by its pid and its executable: here, this test's own.
    @Test func theProcessServingAtASocketIsFound() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "sail-peer-\(UUID().uuidString.prefix(8)).sock").path
        let listener = try HeldListener.unix(path)
        defer {
            listener.close()
            unlink(path)
        }
        let host = LocalHost(binary: nil, address: .unix(path: path), log: path + ".log", copies: URL(filePath: path + ".copies"))
        let serving = try #require(host.servingProcess())
        #expect(serving.pid == getpid())
        var own = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        #expect(proc_pidpath(getpid(), &own, UInt32(own.count)) > 0)
        #expect(serving.executable == String(cString: own))
        #expect(LocalHost(binary: nil, address: .unix(path: path + ".none"), log: path + ".log", copies: URL(filePath: path)).servingProcess() == nil)
    }
}
