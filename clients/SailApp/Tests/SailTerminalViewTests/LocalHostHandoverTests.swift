import Darwin
import Foundation
import SailKitTestSupport
@testable import SailShell
import SailTerminal
import SailTerminalWire
import Synchronization
import Testing

/// Another copy's host at the person's socket and what `ensureServing` does with it (the design
/// note's rule, with the handover): the host is a listener in this test, said to run a stand-in
/// binary under the copies folder, a script that answers `session handover` as it is told to.
@Suite(.timeLimit(.minutes(1))) struct LocalHostHandoverTests {
    init() {
        ExitWatch.install()
    }

    static let live = SessionInfo(name: "kept", instanceID: "i", live: true, attached: 0, writerFDE: "", room: "", command: [])
    static let held = SessionInfo(name: "held", instanceID: "j", live: true, attached: 1, writerFDE: "", room: "", command: [])
    static let attached = "A client is attached to a terminal of this host, so it is not handed over: close that client first."

    /// A count two threads share.
    final class Count: Sendable {
        private let value = Atomic(0)

        var reached: Int {
            value.load(ordering: .acquiring)
        }

        func next() -> Int {
            value.add(1, ordering: .acquiringAndReleasing).newValue
        }
    }

    /// What the other copy's host does besides answering.
    struct Manner: Sendable {
        /// Another wire's magic until it is handed over.
        var otherWire = false
        /// It keeps its asking socket.
        var asks = true
        /// What it lists once it has been asked, when that differs.
        var onceAsked: [SessionInfo]?
        /// Once asked it takes each connection and hangs up, as no host.
        var silentOnceAsked = false
    }

    /// The other copy's host and this build's app beside it. Its binary runs `asked`, after writing
    /// what it was run with to ``asking``; `touch "$handed"` in it is the host becoming this build's
    /// copy, which the listener is then said to run. It speaks this build's wire and lists
    /// `sessions`, but for its `manner`. The listener is this test's own process, which must never
    /// be ended: each time it is asked what that process runs, it names a new copy of the other
    /// binary, a file of its own, so ``ProcessEnd``, which signals a pid only while it still runs
    /// the same file, signals nothing however the host is decided on. A host that is to be ended
    /// is a child of the test (``EndableHost``).
    final class OtherCopy: Sendable {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-handover-\(UUID().uuidString.prefix(8))")
        let host: LocalHost
        let copy: String
        let older: String
        private let listener: HeldListener
        private let asks: HeldListener?

        init(asked script: String, sessions: [SessionInfo] = [], manner: Manner = Manner(), startLimit: Duration = LocalHost.startDeadline) throws {
            let copies = folder.appending(path: "copies"), bundled = folder.appending(path: "Sail.app/sail")
            let handed = folder.appending(path: "handed").path, old = copies.appending(path: "other-build/sail")
            for place in [copies, bundled.deletingLastPathComponent(), old.deletingLastPathComponent()] {
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            }
            try "#!/bin/sh\ntouch '\(folder.path)/started'\nexit 3\n".write(to: bundled, atomically: true, encoding: .utf8)
            try "#!/bin/sh\nhanded='\(handed)'\nprintf '%s\\n' \"$#\" \"$@\" > '\(folder.path)/asking'\n\(script)\n".write(to: old, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: old.path)
            let copy = try LocalHost.installed(bundled.path, under: copies)
            let address = try HostAddress.local(home: folder.path)
            guard case let .unix(path) = address else { throw CancellationError() }
            try FileManager.default.createDirectory(atPath: URL(filePath: path).deletingLastPathComponent().path, withIntermediateDirectories: true)
            let listener = try HeldListener.unix(path)
            let asking = folder.appending(path: "asking").path
            let named = Count()
            self.asks = manner.asks ? try HeldListener.unix(URL(filePath: path).deletingLastPathComponent().appending(path: "new.sock").path) : nil
            self.listener = listener
            self.copy = copy
            older = old.path
            host = LocalHost(
                binary: bundled.path, address: address, log: folder.appending(path: "host.log").path, copies: copies, startLimit: startLimit
            ) { [older] _ in
                if FileManager.default.fileExists(atPath: handed) { return copy }
                let another = older + "-\(named.next())"
                return (try? FileManager.default.copyItem(atPath: older, toPath: another)) == nil ? nil : another
            }
            Thread {
                while true {
                    let client: Int32
                    switch listener.next() {
                    case let .connection(accepted): client = accepted
                    case .nothing: continue
                    case .failed, .closed: return
                    }
                    let asked = FileManager.default.fileExists(atPath: asking)
                    if manner.otherWire, !FileManager.default.fileExists(atPath: handed) {
                        Self.anotherWire(client)
                    } else if !(asked && manner.silentOnceAsked) {
                        LocalHostTests.answer(client) { FileManager.default.fileExists(atPath: asking) ? manner.onceAsked ?? sessions : sessions }
                    }
                    close(client)
                }
            }.start()
        }

        /// Another wire's host: its own magic once the client's has been read, to a client that
        /// stays; one that only asks who listens is held until it hangs up.
        private static func anotherWire(_ client: Int32) {
            var one: Int32 = 1
            guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return }
            var theirs = [UInt8](repeating: 0, count: 8)
            guard theirs.withUnsafeMutableBytes({ recv(client, $0.baseAddress, $0.count, MSG_WAITALL) }) == 8 else { return }
            _ = Array("SAILPTY3".utf8).withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
        }

        /// What the other copy's binary was run with, an argument a line after their count; nil
        /// when it was never run.
        var asking: String? {
            try? String(contentsOfFile: folder.appending(path: "asking").path, encoding: .utf8)
        }

        /// Whether the listener is still said to run the other copy's binary, in one copy or another.
        var servesTheOtherCopy: Bool {
            host.servingProcess()?.executable.hasPrefix(older) ?? false
        }

        /// Whether this build started a host of its own beside it.
        var started: Bool {
            host.startedPID != nil || FileManager.default.fileExists(atPath: folder.appending(path: "started").path)
        }

        /// What `ensureServing` threw, nil when it returned.
        func served() async -> ShellError? {
            do throws(ShellError) {
                try await host.ensureServing()
                return nil
            } catch {
                return error
            }
        }

        func end() {
            listener.close()
            asks?.close()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Another copy's host that holds a live session and no client is asked, through its own binary
    /// with this build's copy and nothing else, to become that copy; nothing is said, ended or
    /// started, and the other copy is pruned only by a later call, not as the host is handed over.
    @Test func anotherCopysHostIsAskedToBecomeThisBuildsAndNothingIsEndedOrStarted() async throws {
        let other = try OtherCopy(asked: #"touch "$handed""#, sessions: [Self.live])
        defer { other.end() }
        #expect(await other.served() == nil)
        #expect(other.asking == "3\nsession\nhandover\n\(other.copy)\n")
        #expect(!other.started, "this build started a host beside the one handed over")
        #expect(other.host.servingProcess()?.executable == other.copy)
        #expect(FileManager.default.fileExists(atPath: other.older), "the other copy was pruned as the host was handed over")
        #expect(await other.served() == nil)
        #expect(other.asking == "3\nsession\nhandover\n\(other.copy)\n", "a host that is this build's copy is not asked again")
        #expect(!FileManager.default.fileExists(atPath: other.older), "the other copy is pruned once this build's serves")
    }

    /// A host that holds nothing live and can hand over is asked too, never ended.
    @Test func anotherCopysHostThatHoldsNothingIsHandedOverNotEnded() async throws {
        let other = try OtherCopy(asked: #"touch "$handed""#)
        defer { other.end() }
        #expect(await other.served() == nil)
        #expect(other.asking != nil && !other.started)
    }

    static let refusing = "echo \"'/copy --version' ended with exit 1, so the terminal host stays.\" >&2\nexit 1"

    /// A host that refuses and serves on in this build's wire is decided on as one from before the
    /// asking: with a live session and no client it is used, at once and without a word, so the
    /// person keeps their terminals; it is not asked again, and the copy it runs from is kept. The
    /// host is a child of this test, one process running one binary as a real host is, so that it
    /// is remembered as decided on.
    @Test func aHostThatRefusesAndHoldsALiveSessionIsUsedAndNotAskedAgain() async throws {
        let other = try EndableHost(asked: Self.refusing, sessions: [Self.live])
        defer { other.remove() }
        #expect(await LocalHostTests.until { other.host.address.listenerPID() == other.pid }, "the child never listened")
        #expect(await other.served() == nil)
        // Looked at, listed, looked at once after its refusal and listed again: waiting for it to become the copy would look many times.
        #expect(other.connections <= 4, "a host that answers as it was was waited for, over \(other.connections) connections")
        #expect(other.asked && !other.started && !other.ended)
        try FileManager.default.removeItem(at: other.folder.appending(path: "asking"))
        #expect(await other.served() == nil)
        #expect(!other.asked, "a host decided on was asked again")
        #expect(!other.started && !other.ended && other.host.servingProcess()?.pid == other.pid)
        #expect(FileManager.default.fileExists(atPath: other.older), "the copy a host in use runs from was pruned")
    }

    /// A host that refuses for the client that attached as it was asked: nothing is ended, and what
    /// holds it is said in the app's own sentence, as of a host from before the asking.
    @Test func aHostThatRefusesWithAClientByThenSaysWhatHoldsIt() async throws {
        let other = try OtherCopy(asked: "echo '\(Self.attached)' >&2\nexit 1", sessions: [Self.live], manner: Manner(onceAsked: [Self.live, Self.held]))
        defer { other.end() }
        #expect(await other.served() == .host(LocalHost.inUse(attached: 1)))
        #expect(other.asking != nil && !other.started)
    }

    /// A host that refuses and holds nothing live is ended, as one from before the asking is, and
    /// this build's is started in its place. The host is a child of this test, so it is ended for
    /// real, by the app, and collected here.
    @Test func aHostThatRefusesAndHoldsNothingLiveIsEndedAndThisBuildsIsStarted() async throws {
        let other = try EndableHost(asked: Self.refusing)
        defer { other.remove() }
        #expect(await LocalHostTests.until { other.host.address.listenerPID() == other.pid }, "the child never listened")
        #expect(await other.served() == .host("this Mac's terminal service stopped as it started"), "this build's stand-in host exits as it starts")
        #expect(other.asked, "the host was never asked")
        #expect(other.ended, "the host that refused and held nothing was not ended")
        #expect(other.started, "this build's host was not started in its place")
    }

    /// Another copy's host that may be ended: `nc`, a child of this test, listening at the person's
    /// socket and said to run the other copy's binary, with the host's side of each connection
    /// played here through its pipes (its magic, a welcome, its sessions listed). It is collected by
    /// its pid the moment it exits, and killed by that pid when the test ends first.
    final class EndableHost: Sendable {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-endable-\(UUID().uuidString.prefix(8))")
        let host: LocalHost
        let pid: pid_t
        let older: String
        private let asks: HeldListener
        private let exits = Count()
        private let spoken = Count()
        private let reply: Int32

        var ended: Bool {
            exits.reached > 0
        }

        /// How many connections have begun to speak to it: each is counted before it is answered.
        var connections: Int {
            spoken.reached
        }

        /// Whether the other copy's binary was run to ask.
        var asked: Bool {
            FileManager.default.fileExists(atPath: folder.appending(path: "asking").path)
        }

        /// Whether this build started a host of its own.
        var started: Bool {
            host.startedPID != nil || FileManager.default.fileExists(atPath: folder.appending(path: "started").path)
        }

        /// What `ensureServing` threw, nil when it returned.
        func served() async -> ShellError? {
            do throws(ShellError) {
                try await host.ensureServing()
                return nil
            } catch {
                return error
            }
        }

        init(asked script: String, sessions: [SessionInfo] = []) throws {
            let copies = folder.appending(path: "copies"), bundled = folder.appending(path: "Sail.app/sail"), old = copies.appending(path: "other-build/sail")
            for place in [bundled.deletingLastPathComponent(), old.deletingLastPathComponent()] {
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            }
            try "#!/bin/sh\ntouch '\(folder.path)/started'\nexit 3\n".write(to: bundled, atomically: true, encoding: .utf8)
            try "#!/bin/sh\ntouch '\(folder.path)/asking'\n\(script)\n".write(to: old, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: old.path)
            let address = try HostAddress.local(home: folder.path)
            guard case let .unix(path) = address else { throw CancellationError() }
            try FileManager.default.createDirectory(atPath: URL(filePath: path).deletingLastPathComponent().path, withIntermediateDirectories: true)
            asks = try HeldListener.unix(URL(filePath: path).deletingLastPathComponent().appending(path: "new.sock").path)
            var said: [Int32] = [-1, -1], heard: [Int32] = [-1, -1]
            guard pipe(&said) == 0, pipe(&heard) == 0 else { throw CancellationError() }
            let child = try TestSpawn.process("/usr/bin/nc", ["-lkU", path], input: .descriptor(said[0]), output: .descriptor(heard[1]))
            close(said[0])
            close(heard[1])
            _ = fcntl(said[1], F_SETNOSIGPIPE, 1)
            pid = child
            reply = said[1]
            let older = old.path
            self.older = older
            host = LocalHost(binary: bundled.path, address: address, log: folder.appending(path: "host.log").path, copies: copies) { asked in
                asked == child ? older : LocalHost.executable(of: asked)
            }
            Thread { [exits] in
                var status: Int32 = 0
                while waitpid(child, &status, 0) < 0, errno == EINTR {}
                _ = exits.next()
            }.start()
            let hearing = heard[0], reply = reply
            Thread { [spoken] in Self.answer(hearing, on: reply, listing: sessions, counting: spoken) }.start()
        }

        /// The host's side of every connection `nc` takes, one after another: each begins with the
        /// client's magic, answered with this build's, and its frames follow until the next one's.
        /// What a client that has gone left unread before the next magic is answered to nobody.
        private static func answer(_ hearing: Int32, on reply: Int32, listing sessions: [SessionInfo], counting spoken: Count) {
            let say = { (bytes: [UInt8]) in _ = bytes.withUnsafeBytes { write(reply, $0.baseAddress, $0.count) } }
            var reader = FrameReader()
            var heard: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(hearing, &buffer, buffer.count)
                guard count > 0 else { break }
                heard += buffer[..<count]
                while let magic = heard.firstRange(of: Handshake.magic) {
                    reader = FrameReader()
                    _ = spoken.next()
                    say(Handshake.magic)
                    heard.removeSubrange(..<magic.upperBound)
                }
                let begun = (1 ..< Handshake.magic.count).reversed().first { heard.suffix($0).elementsEqual(Handshake.magic.prefix($0)) } ?? 0
                let frames = (try? reader.read(heard.dropLast(begun))) ?? []
                heard.removeFirst(heard.count - begun)
                for frame in frames {
                    switch frame {
                    case .hello: if let bytes = try? FrameCodec.encode(.welcome(hostBootID: "another")) { say(bytes) }
                    case .listSessions: if let bytes = try? FrameCodec.encode(.sessions(SessionPage(sessions: sessions, next: ""))) { say(bytes) }
                    default: break
                    }
                }
            }
            close(hearing)
        }

        func remove() {
            if !ended { kill(pid, SIGKILL) }
            close(reply)
            asks.close()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// A host that said it was handing over and then never answers as this build's copy is said,
    /// once the time a started host has is up, and no host is started beside whatever holds the lock.
    @Test func aHostHandedOverThatNeverAnswersIsSaid() async throws {
        let limit = Duration.milliseconds(300)
        let other = try OtherCopy(asked: "exit 0", sessions: [Self.live], manner: Manner(silentOnceAsked: true), startLimit: limit)
        defer { other.end() }
        #expect(await other.served() == .host("this Mac's terminal service did not answer as this build's within \(limit) of being handed over"))
        #expect(!other.started)
    }

    /// Two launches of one build ask at once and the host answers the other: this one's asking
    /// fails, yet this build's copy serves, so nothing is said.
    @Test func aRefusalWhileThisBuildsCopyComesToServeAllTheSameSaysNothing() async throws {
        let other = try OtherCopy(asked: #"touch "$handed""# + "\necho 'The terminal host at /new.sock went away without an answer.' >&2\nexit 1", sessions: [Self.live])
        defer { other.end() }
        #expect(await other.served() == nil)
        #expect(!other.started)
    }

    /// A client seen on the other copy's host: it is not asked, nothing is ended, and what holds it
    /// is said, as before the asking.
    @Test func aHostAClientHoldsIsNotAskedAndWhatHoldsItIsSaid() async throws {
        let other = try OtherCopy(asked: "exit 0", sessions: [Self.live, Self.held])
        defer { other.end() }
        #expect(await other.served() == .host(LocalHost.inUse(attached: 1)))
        #expect(other.asking == nil && !other.started)
    }

    /// A host from before the asking, with a live session and no client, is used as it is: not
    /// asked, not ended, and no host is started beside it.
    @Test func aHostFromBeforeTheAskingThatHoldsALiveSessionIsUsed() async throws {
        let other = try OtherCopy(asked: "exit 0", sessions: [Self.live], manner: Manner(asks: false))
        defer { other.end() }
        #expect(await other.served() == nil)
        #expect(other.asking == nil && !other.started)
        #expect(other.servesTheOtherCopy)
        #expect(FileManager.default.fileExists(atPath: other.older), "the copy a host in use runs from was pruned")
    }

    /// Another wire's host cannot be listed, and is asked all the same, through its own binary: once
    /// it has become this build's copy it speaks this build's wire, and nothing is said.
    @Test func anotherVersionsHostIsHandedOverThroughItsOwnBinary() async throws {
        let other = try OtherCopy(asked: #"touch "$handed""#, manner: Manner(otherWire: true))
        defer { other.end() }
        #expect(await other.served() == nil)
        #expect(other.asking == "3\nsession\nhandover\n\(other.copy)\n")
        #expect(!other.started)
    }

    /// Another wire's host that refuses, here for the client it has, says so in its own sentence;
    /// the person is not told to end it.
    @Test func anotherVersionsHostThatRefusesSaysWhyInItsOwnSentence() async throws {
        let other = try OtherCopy(asked: "echo '\(Self.attached)' >&2\nexit 1", manner: Manner(otherWire: true))
        defer { other.end() }
        #expect(await other.served() == .host(Self.attached))
        #expect(!other.started)
    }

    /// Another wire's host from before the asking is said as before, with the command that ends it:
    /// it is not asked, and nothing is started.
    @Test func anotherVersionsHostFromBeforeTheAskingIsSaidWithItsRemedy() async throws {
        let other = try OtherCopy(asked: "exit 0", manner: Manner(otherWire: true, asks: false))
        defer { other.end() }
        #expect(await other.served() == .host(LocalHost.otherVersion(pid: getpid()), command: LocalHost.ending(getpid())))
        #expect(other.asking == nil && !other.started)
    }
}
