#if LOCAL_HOST
import Foundation
import SailKitTestSupport
import SailTerminal
import SailTerminalWire
import Testing

/// The design note's rule for another copy's host, with and without the asking, and ending one
/// (review 1, M1 and M2).
@Suite(.timeLimit(.minutes(1))) struct HostTakeoverTests {
    static func session(attached: Int32, live: Bool = true) -> SessionInfo {
        SessionInfo(name: "s", instanceID: "i", live: live, attached: attached, writerFDE: "", room: "", command: [])
    }

    /// The copies a decision is taken between: this build's, the same file by another path, another
    /// build's under the copies folder, one inside an app bundle and a CLI install's.
    struct Copies {
        let root = FileManager.default.temporaryDirectory.appending(path: "takeover-\(UUID().uuidString.prefix(8))")
        let copy: String, spelled: String, older: String, bundled: String, cli: String

        init() throws {
            let root = root
            func file(_ path: String) throws -> String {
                let url = root.appending(path: path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x\(path)".utf8).write(to: url)
                return url.path
            }
            copy = try file("Sail/Host/aaaa/sail")
            older = try file("Sail/Host/bbbb/sail")
            bundled = try file("Old/Sail.app/Contents/Helpers/sail")
            cli = try file("usr/local/bin/sail")
            spelled = root.appending(path: "linked").path
            try FileManager.default.createSymbolicLink(atPath: spelled, withDestinationPath: copy)
        }

        func decide(_ serving: String, _ sessions: [SessionInfo]?, handsOver: Bool) -> HostTakeover {
            HostTakeover.decide(serving: serving, copy: copy, copies: root.appending(path: "Sail/Host").path, sessions: sessions, handsOver: handsOver)
        }
    }

    static let idle = [session(attached: 0, live: false), session(attached: 0, live: false)]
    static let live = [session(attached: 0, live: false), session(attached: 0)]
    static let held = [session(attached: 0), session(attached: 1)]

    /// A host from before the asking, which cannot hand over. Ours (the same file however it is
    /// spelled), a CLI install's, one run from inside an app bundle, or one whose sessions could not
    /// be listed: kept. Another copy's under the copies folder: ended only when no session is live
    /// and nobody is attached, kept while one is live with no client, refused when a client holds
    /// one.
    @Test func onlyAnotherCopysHostThatHoldsNothingIsEnded() throws {
        let copies = try Copies()
        defer { try? FileManager.default.removeItem(at: copies.root) }
        let decide = { (serving: String, sessions: [SessionInfo]?) in copies.decide(serving, sessions, handsOver: false) }
        #expect(decide(copies.copy, Self.idle) == .keep)
        #expect(decide(copies.spelled, Self.idle) == .keep, "the same file by another path is this build's")
        #expect(decide(copies.cli, Self.idle) == .keep, "a CLI install's host is never ended")
        #expect(decide(copies.older, Self.idle) == .end)
        #expect(decide(copies.older, []) == .end, "a host with no session holds nothing")
        #expect(decide(copies.older, Self.live) == .keep, "one live session is enough to keep it")
        #expect(decide(copies.older, [Self.session(attached: 0), Self.session(attached: 0)]) == .keep, "live and with no client, it is used, not ended")
        #expect(decide(copies.bundled, []) == .keep, "a host run from inside an app bundle is no copy a Sail app made")
        #expect(decide(copies.older, Self.held) == .refuse)
        #expect(decide(copies.older, nil) == .keep, "with no listing nothing is known, so nothing is ended")
        #expect(!HostTakeover.sameFile(copies.copy, copies.older))
    }

    /// A host that can hand over. Ours, a CLI install's and one inside an app bundle are used as
    /// they are, never asked. Another copy's is asked to become this build's whatever it holds, a
    /// live session, none or only ended ones, and when it could not be listed (another wire's
    /// host), since it refuses by itself with a client; one a client is seen to hold is not asked.
    @Test func anotherCopysHostThatCanHandOverIsAskedUnlessAClientHoldsIt() throws {
        let copies = try Copies()
        defer { try? FileManager.default.removeItem(at: copies.root) }
        let decide = { (serving: String, sessions: [SessionInfo]?) in copies.decide(serving, sessions, handsOver: true) }
        #expect(decide(copies.copy, Self.live) == .keep)
        #expect(decide(copies.copy, nil) == .keep)
        #expect(decide(copies.spelled, Self.live) == .keep, "the same file by another path is this build's")
        #expect(decide(copies.cli, Self.live) == .keep, "a CLI install's host is never asked")
        #expect(decide(copies.cli, nil) == .keep)
        #expect(decide(copies.bundled, []) == .keep, "a host run from inside an app bundle is no copy a Sail app made")
        #expect(decide(copies.older, Self.live) == .handOver, "a live session crosses with its host")
        #expect(decide(copies.older, Self.idle) == .handOver, "a host that holds nothing live is asked too, not ended")
        #expect(decide(copies.older, []) == .handOver)
        #expect(decide(copies.older, nil) == .handOver, "another wire's host cannot be listed, and is asked through its own binary")
        #expect(decide(copies.older, Self.held) == .refuse, "a client is seen on it, so it is not asked")
    }

    /// M1: an ended process is waited for until it is gone, not merely silent. One that ignores
    /// SIGTERM is killed, only while its pid still runs the same executable; no pid of 1 or less is
    /// ever signalled. Each is reaped by a thread of its parent, as another app reaps its host.
    @Test func anEndedProcessIsWaitedForUntilItIsGone() async throws {
        let runs = { @Sendable (_: Int32) -> String? in "/bin/sh" }
        let polite = try Self.spawn("exec tail -f /dev/null")
        #expect(await ProcessEnd.end(polite, running: "/bin/sh", runs: runs, within: .seconds(10)))
        #expect(Self.gone(polite), "end returned before the process was gone")
        let stubborn = try Self.spawn("trap '' TERM; exec tail -f /dev/null")
        #expect(await ProcessEnd.end(stubborn, running: "/bin/sh", runs: runs, within: .milliseconds(300)), "one that ignored SIGTERM was killed")
        #expect(Self.gone(stubborn))
        let other = try Self.spawn("trap '' TERM; exec tail -f /dev/null")
        let elsewhere = { @Sendable (_: Int32) -> String? in "/bin/ls" }
        #expect(!(await ProcessEnd.end(other, running: "/bin/sh", runs: elsewhere, within: .milliseconds(300))))
        #expect(kill(other, 0) == 0, "a pid that no longer runs the same executable is not killed")
        kill(other, SIGKILL)
        #expect(await ProcessEnd.exited(other, within: .seconds(10)))
        let untouched = try Self.spawn("exec tail -f /dev/null")
        #expect(!(await ProcessEnd.end(untouched, running: "/bin/sh", runs: elsewhere, within: .milliseconds(300))))
        #expect(kill(untouched, 0) == 0, "a pid that runs another executable is not even asked to stop")
        kill(untouched, SIGKILL)
        #expect(await ProcessEnd.exited(untouched, within: .seconds(10)))
        for pid: Int32 in [-1, 0, 1] {
            #expect(!(await ProcessEnd.end(pid, running: "/bin/sh", runs: runs, within: .milliseconds(10))))
        }
    }

    static func gone(_ pid: Int32) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    /// `/bin/sh -c script`, a child of this test, reaped the moment it exits by a thread that waits.
    /// It is waited for until it runs `tail`, for as long as the suite's time limit allows.
    static func spawn(_ script: String) throws -> Int32 {
        let pid = try TestSpawn.process("/bin/sh", ["-c", script])
        Thread {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        }.start()
        while !(executable(of: pid)?.hasSuffix("/tail") ?? false) {
            try #require(!Task.isCancelled, "the shell never became tail")
            sched_yield()
        }
        return pid
    }

    /// What `pid` runs now: its executable, as the kernel names it.
    static func executable(of pid: Int32) -> String? {
        #if canImport(Darwin)
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : nil
        #else
        return try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")
        #endif
    }
}
#endif
