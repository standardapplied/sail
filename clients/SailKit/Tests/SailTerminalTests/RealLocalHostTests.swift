#if LOCAL_HOST
import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailTerminal
import SailTerminalWire
import SailVT
@testable import sail_term_probe
import Testing

/// The real `sail` terminal host of this machine: the scenarios run against `sail _pty-host
/// --local` started from `SAIL_BINARY`, in this account's home. `SAIL_LOCAL_SOCKET` and
/// `SAIL_LOCAL_FOLDER` name the socket and the folder when the host runs where the account's own
/// home and folders are not (a container, on a box whose home the host refuses). Skipped without
/// `SAIL_BINARY`; CI sets it.
@Suite(.serialized, .timeLimit(.minutes(2)), .enabled(if: RealLocalHost.binary != nil))
struct RealLocalHostTests {
    /// Scenario 1.
    @Test func aSessionOpensInItsFolderWithTheLoginShell() async throws {
        try await RealLocalHost.with { host in
            let (session, watch) = try host.open()
            try await watch.attached()
            "pwd\r".forEach { session.send(.typing($0)) }
            try await watch.until("showed its folder") { try session.screen.text().contains("\n\(host.folder)") }
            #expect(try await SessionListing.sessions(at: host.address, timeout: Patience.answer).contains { $0.name == session.state.session && $0.live })
            session.close()
        }
    }

    /// Scenario 7.
    @Test func aHostThatCrashedAndStartedAgainEndsTheSessionAsTheHostRestarted() async throws {
        try await RealLocalHost.with { host in
            let (session, watch) = try host.open()
            try await watch.attached()
            host.process.crash()
            try await host.process.start()
            try await watch.phase(.ended(.hostRestarted))
        }
    }

    /// Scenario 9: a host that is not there fails 5 tries; the parked session tries at once on
    /// reconnectNow, and finds the host that replaced it.
    @Test func aHostThatIsGoneParksTheSessionAndReconnectNowTriesAtOnce() async throws {
        try await RealLocalHost.with { host in
            let naps = Naps()
            let (session, watch) = try host.open(sleep: naps.sleep)
            try await watch.attached()
            host.process.crash()
            try await watch.until("parked") {
                if case .parked = session.state.phase { return true }
                return false
            }
            #expect(naps.durations == TerminalSession.retryWaits)
            try await host.process.start()
            session.reconnectNow()
            try await watch.phase(.ended(.hostRestarted))
            #expect(naps.durations == TerminalSession.retryWaits)
        }
    }

    /// Scenario 10.
    @Test func keysTypedWhileReconnectingAreDroppedAndCounted() async throws {
        try await RealLocalHost.with { host in
            let timeline = Timeline()
            let (session, watch) = try host.open(command: ["cat"], sleep: timeline.sleep)
            try await watch.attached()
            session.dropConnection()
            try await watch.phase(.reconnecting(attempt: 1))
            "abc".forEach { session.send(.typing($0)) }
            #expect(session.state.droppedInputs == 3)
            try await timeline.until(held: [TerminalSession.retryWaits[0]])
            timeline.passAll()
            try await watch.attached()
            "z\r".forEach { session.send(.typing($0)) }
            try await watch.until("echoed z") { try session.screen.text().contains("z") }
            #expect(try !session.screen.text().contains("abc"))
            #expect(session.state.droppedInputs == 3)
            session.close()
        }
    }

    /// Scenarios 5 and 6 on this machine's host: a drop reattaches and replays the same screen, and
    /// an unfocused view tells a program that asked for focus reports that it lost focus. The
    /// report's echo may reach the screen before the drop does, so the screen is read only once
    /// the replay that follows the drop has finished: the report alone says nothing of it.
    @Test func aDropReattachesToTheSameScreenAndReportsFocusLost() async throws {
        try await RealLocalHost.with { host in
            let (session, watch) = try host.open(command: ["sh", "-c", "printf 'focus\\033[?1004h\\n'; exec cat -v"])
            try await watch.attached()
            try await watch.until("started cat") { try session.screen.text().contains("focus") }
            let before = try session.screen.text(), replays = session.replays
            session.setFocused(false)
            session.dropConnection()
            try await watch.phase(.reconnecting(attempt: 1))
            try await watch.attached()
            try await watch.until("replayed the screen") { session.replays > replays }
            try await watch.until("showed the focus-lost report") { try session.screen.text().contains("^[[O") }
            let after = try session.screen.text()
            #expect(after.hasPrefix(before), "the screen reads \(after.debugDescription) after the replay and read \(before.debugDescription) before the drop")
            session.close()
        }
    }

    /// The handover (ARCHITECTURE.md, L5) as an updated app asks for it: a shell prints a marker and
    /// its pid and its client leaves; asked through its own binary, the host becomes another copy
    /// of it in place, the same process with the same boot id listing the same session; a client
    /// that attaches then has the marker replayed and finds the same shell.
    @Test(.enabled(if: RealLocalHost.asksItsOwn)) func aHostHandedOverToAnotherCopyKeepsItsShellAndReplaysWhatItPrinted() async throws {
        try await RealLocalHost.with { host in
            let copy = try RealLocalHost.copy()
            defer { RealLocalHost.remove(copy) }
            let (first, watch) = try host.open()
            try await watch.attached()
            "echo c29-$((40+2)); echo shell-$$-is\r".forEach { first.send(.typing($0)) }
            try await watch.until("printed its marker and its pid") { try first.screen.text().contains("c29-42") && Self.number(after: "shell-", in: first.screen.text()) != nil }
            let shell = try #require(Self.number(after: "shell-", in: try first.screen.text()))
            let name = first.state.session, boot = try #require(first.state.hostBootID), pid = try #require(host.address.listenerPID())
            first.detach()
            try await watch.phase(.detached)
            try await Self.until { try await host.sessions().allSatisfy { $0.attached == 0 } }
            let before = try await host.sessions()
            #expect(HostHandover.offered(by: host.address))
            #expect(await HostHandover.ask(host.binary, toBecome: copy, spawn: HostHandoverTests.spawn) == .handing)
            try await Self.until { (try? await host.sessions()) != nil && host.runs(copy) }
            #expect(host.address.listenerPID() == pid, "the host is the same process")
            let after = try await host.sessions()
            #expect(after.map { [$0.name, $0.instanceID, "\($0.live)"] } == before.map { [$0.name, $0.instanceID, "\($0.live)"] })
            #expect(after.contains { $0.name == name && $0.live })
            let second = TerminalSession(
                attach: name, write: true, door: .local(host.address), screen: try screen(columns: 100, rows: 30), timeout: Patience.answer,
                stableAfter: .zero, sleep: { try await Task.sleep(for: $0) }
            )
            let again = Watch(second)
            second.start()
            try await again.attached()
            try await again.text("c29-42")
            #expect(second.state.hostBootID == boot, "a client reads the host handed over as the one it knew")
            "echo again-$$-is\r".forEach { second.send(.typing($0)) }
            try await again.until("printed its pid again") { try Self.number(after: "again-", in: second.screen.text()) != nil }
            #expect(Self.number(after: "again-", in: try second.screen.text()) == shell, "the shell is the one that was running")
            second.close()
        }
    }

    /// With a client attached nothing changes: the rule refuses before asking, and a host asked all
    /// the same refuses in its own sentence, stays the process and the binary it was, and goes on
    /// serving the client it has, which was never cut: a client cut attaches again and is replayed
    /// to again. The host replays to every attach, the opener's too, after it says it is attached,
    /// so the replays are counted from the opening one, once it has ended.
    @Test(.enabled(if: RealLocalHost.asksItsOwn)) func aHostWithAClientAttachedIsNotHandedOverAndServesOn() async throws {
        try await RealLocalHost.with { host in
            let copy = try RealLocalHost.copy()
            defer { RealLocalHost.remove(copy) }
            let (session, watch) = try host.open(command: ["cat"])
            try await watch.attached()
            try await watch.until("had its opening replay") { session.replays > 0 }
            let boot = try #require(session.state.hostBootID), pid = try #require(host.address.listenerPID()), replays = session.replays
            let above = URL(filePath: host.binary).deletingLastPathComponent().deletingLastPathComponent().path
            let rule = HostTakeover.decide(
                serving: host.binary, copy: copy, copies: above, sessions: try await host.sessions(), handsOver: HostHandover.offered(by: host.address)
            )
            #expect(rule == .refuse)
            #expect(await HostHandover.ask(host.binary, toBecome: copy, spawn: HostHandoverTests.spawn)
                == .refused("A client is attached to a terminal of this host, so it is not handed over: close that client first."))
            #expect(host.address.listenerPID() == pid)
            #expect(host.runs(host.binary) && !host.runs(copy))
            "still-here\r".forEach { session.send(.typing($0)) }
            try await watch.text("still-here")
            #expect(session.state.phase == .attached && session.replays == replays, "its client was cut")
            #expect(session.state.hostBootID == boot)
            session.close()
        }
    }

    /// The digits that follow `prefix` and are followed by `-is`: a number a shell printed, never
    /// the command typed to print it, which holds `$$` there.
    static func number(after prefix: String, in text: String) -> String? {
        for part in text.components(separatedBy: prefix).dropFirst() {
            let digits = part.prefix { $0.isNumber }
            if !digits.isEmpty, part.dropFirst(digits.count).hasPrefix("-is") { return String(digits) }
        }
        return nil
    }

    /// Waits until `holds`, asking the host each time: the suite's time limit is its bound.
    static func until(_ holds: () async throws -> Bool) async throws {
        while try await !holds() {
            try Task.checkCancellation()
            await Task.yield()
        }
    }
}

/// A real local host for one test, stopped when the test ends.
struct RealLocalHost {
    static let binary = ProcessInfo.processInfo.environment["SAIL_BINARY"]
    /// Whether a test may ask the host through its binary, which finds its own host where the
    /// account's home is: not when the host runs elsewhere (`SAIL_LOCAL_SOCKET`).
    static let asksItsOwn = binary != nil && ProcessInfo.processInfo.environment["SAIL_LOCAL_SOCKET"] == nil

    /// A host started as every process a test starts (``TestSpawn``).
    static let spawn: LocalHostProcess.Spawning = { executable, arguments, errors throws(SpawnRefused) in
        try TestSpawn.process(executable, arguments, errors: errors)
    }

    let binary: String
    let process: LocalHostProcess
    let address: HostAddress
    let folder: String

    static func with(_ body: (RealLocalHost) async throws -> Void) async throws {
        guard let binary else { throw HostError("SAIL_BINARY names no sail binary") }
        let environment = ProcessInfo.processInfo.environment
        let process = LocalHostProcess(binary: binary, spawn: spawn)
        try await process.start()
        defer { process.stop() }
        let folder = try environment["SAIL_LOCAL_FOLDER"] ?? physical(FileManager.default.temporaryDirectory.path)
        let address = try environment["SAIL_LOCAL_SOCKET"].map { HostAddress.unix(path: $0) } ?? HostAddress.local()
        try await body(RealLocalHost(binary: binary, process: process, address: address, folder: folder))
    }

    /// Another copy of the binary, in a folder of its own that only this account may write, as an
    /// app keeps the copy its host runs from.
    static func copy() throws -> String {
        guard let binary else { throw HostError("SAIL_BINARY names no sail binary") }
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-copy-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let copy = try physical(folder.path) + "/sail"
        try FileManager.default.copyItem(atPath: binary, toPath: copy)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: copy)
        return copy
    }

    static func remove(_ copy: String) {
        try? FileManager.default.removeItem(atPath: URL(filePath: copy).deletingLastPathComponent().path)
    }

    func sessions() async throws -> [SessionInfo] {
        try await SessionListing.sessions(at: address, timeout: Patience.answer)
    }

    /// Whether the process listening at the socket now runs `executable`.
    func runs(_ executable: String) -> Bool {
        address.listenerPID().flatMap { HostTakeoverTests.executable(of: $0) }.map { HostTakeover.sameFile($0, executable) } ?? false
    }

    /// `path` with every link resolved, as a shell's `pwd` prints it (Foundation's own resolving
    /// keeps `/var` for `/private/var`).
    private static func physical(_ path: String) throws -> String {
        guard let resolved = realpath(path, nil) else { throw HostError("\(path) does not resolve") }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    func open(
        command: [String] = [], sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) throws -> (TerminalSession, Watch) {
        let create = SessionCreate(
            session: "test-" + UUID().uuidString.prefix(8).lowercased(), command: command, workingDirectory: folder, project: "",
            room: "", size: TerminalSize(columns: 100, rows: 30)
        )
        let session = TerminalSession(
            open: create, door: .local(address), screen: try screen(columns: 100, rows: 30), timeout: Patience.answer, stableAfter: .zero,
            sleep: sleep
        )
        let watch = Watch(session)
        session.start()
        return (session, watch)
    }
}
#endif
