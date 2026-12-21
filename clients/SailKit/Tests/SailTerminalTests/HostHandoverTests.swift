#if LOCAL_HOST
import Foundation
import SailKitTestSupport
import SailTerminal
import Testing

/// Asking a host to become another binary, through stand-ins for the serving binary: scripts that
/// answer `session handover` as the real command does, by their exit status and one sentence.
@Suite(.timeLimit(.minutes(1))) struct HostHandoverTests {
    static let spawn: HostHandover.Spawning = { executable, arguments, errors throws(SpawnRefused) in
        try TestSpawn.process(executable, arguments, errors: errors)
    }

    /// A folder of this test's, and in it a stand-in binary that runs `script`.
    struct StandIn {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handover-\(UUID().uuidString.prefix(8))")
        let binary: String

        init(_ script: String) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            binary = folder.appending(path: "sail").path
            try "#!/bin/sh\n\(script)\n".write(toFile: binary, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary)
        }

        func file(_ name: String) -> String {
            folder.appending(path: name).path
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// The asking is the serving binary's own `session handover` with the copy's path and nothing
    /// else, and its exit 0 is the host handing over.
    @Test func theServingBinaryIsRunWithTheCopysPathAloneAndExitZeroIsHanding() async throws {
        let standIn = try StandIn(#"printf '%s\n' "$#" "$@" > "$(dirname "$0")/asked""#)
        defer { standIn.remove() }
        let copy = standIn.file("copies/aaaa/sail")
        #expect(await HostHandover.ask(standIn.binary, toBecome: copy, spawn: Self.spawn) == .handing)
        #expect(try String(contentsOfFile: standIn.file("asked"), encoding: .utf8) == "3\nsession\nhandover\n\(copy)\n")
    }

    /// Exit 1 is the host's refusal, in its own sentence as it wrote it; of any other failure, its
    /// first line; and one that said nothing is named by its status.
    @Test func aRefusalIsTheHostsOwnSentence() async throws {
        let sentence = "A client is attached to a terminal of this host, so it is not handed over: close that client first."
        let refusing = try StandIn("echo '\(sentence)' >&2\nexit 1")
        defer { refusing.remove() }
        #expect(await HostHandover.ask(refusing.binary, toBecome: "/copy", spawn: Self.spawn) == .refused(sentence))
        let unknowing = try StandIn("echo \"Unmatched arguments from index 1: 'handover', '/copy'\" >&2\necho 'Usage: sail session [COMMAND]' >&2\nexit 2")
        defer { unknowing.remove() }
        #expect(await HostHandover.ask(unknowing.binary, toBecome: "/copy", spawn: Self.spawn) == .refused("Unmatched arguments from index 1: 'handover', '/copy'"))
        let silent = try StandIn("exit 3")
        defer { silent.remove() }
        #expect(await HostHandover.ask(silent.binary, toBecome: "/copy", spawn: Self.spawn)
            == .refused("The terminal host was not handed over: \(silent.binary) session handover ended with status 3 and said nothing."))
    }

    /// A serving binary that cannot be run is said, and nothing is waited for.
    @Test func aBinaryThatCannotBeRunIsSaid() async throws {
        let missing = FileManager.default.temporaryDirectory.appending(path: "handover-none-\(UUID().uuidString.prefix(8))/sail").path
        #expect(await HostHandover.ask(missing, toBecome: "/copy", spawn: Self.spawn) == .refused("The terminal host could not be asked to hand over: \(missing) could not be run."))
    }

    /// An asking that has not ended within its limit is killed and said, and what it wrote before is
    /// not taken for the host's answer. The stand-in never ends by itself and holds the pipe its
    /// answer is read from, so that the asking returns at all is the stand-in ended and collected.
    @Test func anAskingThatDoesNotEndIsKilledAndSaid() async throws {
        let standIn = try StandIn("echo 'half an answer' >&2\nexec tail -f /dev/null")
        defer { standIn.remove() }
        let limit = Duration.milliseconds(500)
        #expect(await HostHandover.ask(standIn.binary, toBecome: "/copy", within: limit, spawn: Self.spawn)
            == .refused("The terminal host did not answer within \(limit) of being asked to hand over."))
    }

    /// A host can be asked when it keeps its asking socket beside the one it serves: a socket named
    /// `new.sock`, not a file of that name, and never over TCP.
    @Test func aHostIsAskedOnlyWhenItKeepsItsAskingSocket() throws {
        let standIn = try StandIn("exit 0")
        defer { standIn.remove() }
        let address = HostAddress.unix(path: standIn.file("pty.sock"))
        #expect(!HostHandover.offered(by: address), "a host from before the asking has no such socket")
        try Data().write(to: URL(filePath: standIn.file("new.sock")))
        #expect(!HostHandover.offered(by: address), "a file of that name is no socket")
        try FileManager.default.removeItem(atPath: standIn.file("new.sock"))
        let listener = try HeldListener.unix(standIn.file("new.sock"))
        defer { listener.close() }
        #expect(HostHandover.offered(by: address))
        #expect(!HostHandover.offered(by: .tcp(host: "127.0.0.1", port: 1)))
    }
}
#endif
