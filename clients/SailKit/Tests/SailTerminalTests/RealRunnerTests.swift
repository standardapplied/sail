import Foundation
import SailAPI
import SailFiles
@testable import SailTerminal
import SailTerminalWire
import SailVT
import SailWorkbench
@testable import sail_term_probe
import Synchronization
import Testing

/// A real runner's terminal door, through real tickets from its API: `SAIL_API` names the API on
/// the private address, `SAIL_TOKEN` a member FDE's token and `SAIL_OTHER_TOKEN` another FDE's.
/// The session under test opens in `SAIL_PROJECT`'s container through an open ticket; where no
/// project can run (no Incus), `SAIL_BOX_SOCKET` names the box's unix socket instead, and the
/// session opens there as the box's own person, in a folder, to be attached through tickets.
/// `SAIL_WORKSPACE` names a workspace of the project, made by the token's person, for the app's own
/// Create. Skipped without `SAIL_API`; CI's `terminal-e2e` sets it.
@Suite(.serialized, .timeLimit(.minutes(3)), .enabled(if: RealRunner.api != nil))
struct RealRunnerTests {
    /// Scenario 2.
    @Test(.enabled(if: RealRunner.project != nil && RealRunner.environment["SAIL_BOX_SOCKET"] == nil))
    func anOpenTicketOpensASessionInTheProjectsContainer() async throws {
        let runner = try RealRunner()
        let (session, watch) = try await runner.ours()
        "echo hi-$((6*7))\r".forEach { session.send(.typing($0)) }
        try await watch.until("echoed") { try session.screen.text().contains("\nhi-42") }
        session.close()
    }

    /// The field failure of 0.71.0: the Create the app sends for a workspace tab, made by the one
    /// function the app calls (it names no folder), opens in the workspace's own directory and
    /// echoes a line, as a person pressing Open meets it.
    @Test(.enabled(if: RealRunner.project != nil && RealRunner.workspace != nil))
    func theAppsOwnCreateForAWorkspaceTabOpensInTheWorkspaceAndEchoes() async throws {
        let runner = try RealRunner()
        let place = Place.workspace(project: try #require(RealRunner.project), name: try #require(RealRunner.workspace))
        let create = place.sessionCreate(session: place.newSessionName, size: TerminalSize(columns: 100, rows: 30))
        #expect(create.workingDirectory == "", "the app names no folder for a workspace tab")
        let session = TerminalSession(open: create, door: .runner(runner.counter), screen: try screen(columns: 100, rows: 30))
        let watch = Watch(session)
        session.start()
        try await watch.attached()
        "echo app-$((6*7)) $PWD\r".forEach { session.send(.typing($0)) }
        try await watch.until("echoed in the workspace") {
            try session.screen.text().contains("\napp-42 /home/dev/workspace")
        }
        session.close()
    }

    /// V5c: a channel named for the project, linked to it by Set Up as a person who may configure it links it (V5a1: a channel's
    /// project is stored, never found by its name), its Environment then read with the real template ready at a version; a thread
    /// of the token's person in it, its own computer started (`computer:start`, a
    /// clone of the project's template, which the workspace made before proves is built) and read until it runs; then one
    /// `files:ticket`, by the thread alone, opens a files connection through the thread's tickets that lists the workspace's folder,
    /// and the other person, who is no member of the channel, is told the thread is not found.
    @Test(.enabled(if: RealRunner.project != nil && RealRunner.workspace != nil))
    func aThreadsFilesTicketListsItsOwnComputersWorkspace() async throws {
        let runner = try RealRunner(), project = try #require(RealRunner.project), run = UUID().uuidString.prefix(8).lowercased()
        let channel = try await runner.client.send(try .createChannel(project, clientID: ClientID(rawValue: "e2e-files-\(run)")))
        let bare = try await runner.client.send(.environment(channel: channel.id))
        #expect(!bare.setUp && bare.may?.setUp == true, "a channel made over HTTP is linked to no project until one who may configure it sets it up")
        let linked = try await runner.client.send(try .changeEnvironment(channel: channel.id, EnvironmentChange(), tag: bare.tag))
        #expect(linked.setUp, "Set Up links the project of the channel's name, its definition left as it is")
        var environment = try await runner.client.send(.environment(channel: channel.id))
        for _ in 0 ..< 30 where environment.template == nil {
            try await Task.sleep(for: .seconds(1))
            environment = try await runner.client.send(.environment(channel: channel.id))
        }
        #expect(environment.setUp && environment.computer == .init(cpu: 2, memory: "2GB", disk: "10GB"))
        let template = try #require(environment.template, "the box reads the template off the request, then tells it")
        #expect(template.state == .known(.ready) && template.version != nil, "the template workspace `try` was made from: \(template)")
        let thread = try await runner.client.send(try .startThread(channel: channel.id, clientID: ClientID(rawValue: "e2e-files-\(run)"), text: "Files, please."))
        _ = try await runner.client.send(.startComputer(thread.id))
        var computer = try await runner.client.send(.thread(thread.id)).computer
        for _ in 0 ..< 150 where computer.state != .known(.running) && computer.state != .known(.failed) {
            try await Task.sleep(for: .seconds(1))
            computer = try await runner.client.send(.thread(thread.id)).computer
        }
        try #require(computer.state == .known(.running), "the thread's computer is \(computer.state) after 150 reads")
        let first = try await runner.client.send(.threadFilesTicket(thread.id))
        let watch = await ComputerWatch(current: { true })
        await watch.tell(computer)
        let tickets = ThreadTickets(thread: thread.id, handle: "ada", first: first.terminal, files: true, watch: watch, current: { ("ada", runner.client) })
        let session = FilesSession(project: first.place.project, workspace: first.place.workspace, door: .runner(tickets))
        session.start()
        var listed: FileListing?
        for await event in session.events {
            switch event {
            case .admitted: session.send([.filesList(id: 1, path: FileName("/home/dev/workspace"))])
            case let .frame(.filesListing(listing)) where listing.id == 1: listed = listing
            case let .phase(phase) where ![.connecting, .connected].contains(phase): Issue.record("the files connection \(phase)")
            default: break
            }
            if listed != nil || Task.isCancelled { break }
        }
        session.close()
        #expect(listed != nil && first.place.project == project)
        await #expect(throws: SailError.refused(Refusal(code: .known(.notFound), message: "Thread not found."))) {
            try await runner.other.send(.threadFilesTicket(thread.id))
        }
    }

    /// Scenario 3: a ticket is spent by its first presentation; the second is not welcomed and
    /// leaves the session alone.
    @Test func aSpentTicketIsRefusedAndTouchesNoSession() async throws {
        let runner = try RealRunner()
        let (session, watch) = try await runner.ours()
        let ticket = try await runner.client.ticket(for: .attach(session: session.state.session))
        try await present(ticket)
        await #expect(throws: TerminalError.self) { try await present(ticket) }
        "echo still-here\r".forEach { session.send(.typing($0)) }
        try await watch.until("echoed") { try session.screen.text().contains("\nstill-here") }
        #expect(session.state.phase == .attached)
        session.close()
    }

    /// Scenario 4: a ticket older than its life is refused. The host's clock cannot be moved from
    /// here, so this waits for the ticket's own expiry; it asks an open ticket, which needs the
    /// project only in the catalog, so CI runs it while the project's container is still being
    /// made.
    @Test(.enabled(if: RealRunner.project != nil))
    func aTicketOlderThanThirtySecondsIsRefused() async throws {
        let runner = try RealRunner()
        let ticket = try await runner.client.ticket(for: .open(project: try #require(RealRunner.project), workspace: ""))
        try await Task.sleep(for: .seconds(max(0, ticket.expiresAt.timeIntervalSinceNow) + 2))
        await #expect(throws: TerminalError.self) { try await present(ticket) }
    }

    /// Scenarios 5 and 6: a dropped connection asks a new attach ticket, attaches and replays the
    /// same screen; the unfocused view reports focus lost to a program that asked.
    @Test func aDropAsksANewTicketAndReplaysTheSameScreen() async throws {
        let runner = try RealRunner()
        let (session, watch) = try await runner.ours()
        "printf 'mark-%s\\033[?1004h\\n' $((6*7)); cat -v\r".forEach { session.send(.typing($0)) }
        try await watch.until("started cat") { try session.screen.text().contains("\nmark-42") }
        let before = try session.screen.text()
        let asked = runner.counter.count
        session.setFocused(false)
        session.dropConnection()
        try await watch.until("reattached") { runner.counter.count > asked && session.state.phase == .attached }
        try await watch.until("showed the focus-lost report") { try session.screen.text().contains("^[[O") }
        #expect(try session.screen.text().hasPrefix(before.split(separator: "\n").dropLast().joined(separator: "\n")))
        #expect(runner.counter.last == .attach(session: session.state.session))
        session.close()
    }

    /// Scenario 8.
    @Test func anAttachToAnotherFDEsSessionIsRefusedInTheHostsSentence() async throws {
        let runner = try RealRunner()
        let (session, _) = try await runner.ours()
        let name = session.state.session
        let theirs = TerminalSession(attach: name, write: true, door: .runner(runner.other), screen: try screen())
        let watch = Watch(theirs)
        theirs.start()
        let words = "There is no session '\(name)' on this box that you may attach."
        try await watch.until("the API's refusal of the ticket, in the host's sentence") {
            if case let .ended(.ticketRefused(refusal)) = theirs.state.phase { refusal.message == words } else { false }
        }
        session.close()
    }

    /// Closing a runner tab ends its session at the host, through an attach ticket of its own
    /// attached as the writer; an observer's Kill is refused in the door's words first, and the
    /// ended session is not attached again.
    @Test func aClosedTabEndsItsSessionAtTheHostAndAnObserverEndsNone() async throws {
        let runner = try RealRunner()
        let (session, _) = try await runner.ours()
        let name = session.state.session
        let observed = try await runner.client.ticket(for: .attach(session: name))
        let observerRefused = try await onThread { () throws -> HostRefusal? in
            let connection = try Connection.connect(to: try HostAddress(ticketAddress: observed.address), timeout: 10)
            defer { connection.close() }
            _ = try connection.admit(token: observed.ticket)
            try connection.send(.attach(session: name, write: false))
            try connection.send(.kill(session: name))
            while let frame = try connection.next() {
                if case let .refused(refusal) = frame { return refusal }
            }
            return nil
        }
        #expect(
            observerRefused?.message
                == "This connection does not hold the terminal's keyboard, so it was not ended; someone else may hold it.",
            "an observer's Kill of its own session is refused, the door saying why")
        session.close()
        #expect(await Door.runner(runner.client).end(name) == .ended)
        do {
            _ = try await runner.client.ticket(for: .attach(session: name))
            Issue.record("a ticket was issued to attach to the ended session")
        } catch let .refused(refusal) {
            #expect(refusal.message == "There is no session '\(name)' on this box that you may attach.")
        }
    }

    /// A drop of 64 MiB from this machine through a files ticket lands whole in the workspace while
    /// this process's resident memory grows by under 16 MiB at its peak: the client holds a few
    /// chunks of a drop, never the drop. The peak is the kernel's own, reset first, so no sample can
    /// miss it; the runner is another process. This client hashes in pure Swift and never deflates,
    /// as SailKit does on Linux.
    @Test(.enabled(if: RealRunner.project != nil && RealRunner.workspace != nil))
    func aDropOf64MiBLandsWholeWhileTheClientsMemoryGrowsUnder16MiB() async throws {
        let runner = try RealRunner()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drop-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = "p6-" + UUID().uuidString.prefix(8).lowercased() + ".bin"
        let path = folder.appendingPathComponent(name).path
        #expect(FileManager.default.createFile(atPath: path, contents: nil))
        let file = try #require(FileHandle(forWritingAtPath: path))
        var mebibyte = (0 ..< 1 << 20).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        for index in 0 ..< 64 {
            mebibyte[0] = UInt8(index)
            try file.write(contentsOf: mebibyte)
        }
        try file.close()
        let request = DropRequest(
            project: try #require(RealRunner.project), workspace: try #require(RealRunner.workspace), folder: "/home/dev/workspace", place: "workspace",
            sources: [path]
        )
        let drop = FileDrop(request, door: .runner(runner.counter), on: .mac)
        let before = try Resident.resetPeak()
        let started = ContinuousClock.now
        let outcome = await drop.run()
        let grown = try Resident.peak() - before
        print("drop of 64 MiB through the runner: \(outcome) in \(ContinuousClock.now - started); resident peak grew \(grown >> 10) KiB")
        #expect(outcome == .landed(names: [FileName(name)], skipped: 0))
        #expect(grown < 16 << 20, "the client's resident memory grew \(grown >> 10) KiB at its peak during the drop")
    }
}

/// Presents `ticket` on a connection of its own, and closes it once welcomed.
func present(_ ticket: TerminalTicket) async throws {
    let address = try HostAddress(ticketAddress: ticket.address)
    try await onThread {
        let connection = try Connection.connect(to: address, timeout: 10)
        defer { connection.close() }
        _ = try connection.admit(token: ticket.ticket)
    }
}

/// The runner the suite reaches, and the session it opens there for each test.
struct RealRunner {
    static let environment = ProcessInfo.processInfo.environment
    static let api = environment["SAIL_API"].flatMap(URL.init(string:))
    static let project = environment["SAIL_PROJECT"]
    static let workspace = environment["SAIL_WORKSPACE"]

    let client: SailClient
    let other: SailClient
    let counter: CountingTickets

    init() throws {
        guard let api = Self.api, let token = Self.environment["SAIL_TOKEN"], let otherToken = Self.environment["SAIL_OTHER_TOKEN"] else {
            throw HostError("SAIL_API, SAIL_TOKEN and SAIL_OTHER_TOKEN name the runner")
        }
        client = SailClient(transport: URLSessionTransport(base: api), token: token)
        other = SailClient(transport: URLSessionTransport(base: api), token: otherToken)
        counter = CountingTickets(client)
    }

    /// A session of this FDE's on the runner, attached through tickets.
    func ours() async throws -> (TerminalSession, Watch) {
        let name = "test-" + UUID().uuidString.prefix(8).lowercased()
        let size = TerminalSize(columns: 100, rows: 30)
        if let project = Self.project, Self.environment["SAIL_BOX_SOCKET"] == nil {
            let create = SessionCreate(session: name, command: [], workingDirectory: "/tmp", project: project, room: "", size: size)
            let session = TerminalSession(open: create, door: .runner(counter), screen: try screen(columns: 100, rows: 30))
            let watch = Watch(session)
            session.start()
            try await watch.attached()
            return (session, watch)
        }
        guard let socket = Self.environment["SAIL_BOX_SOCKET"] else { throw HostError("SAIL_PROJECT or SAIL_BOX_SOCKET names where a session opens") }
        let create = SessionCreate(session: name, command: [], workingDirectory: "/tmp", project: "", room: "", size: size)
        let opener = TerminalSession(open: create, door: .local(.unix(path: socket)), screen: try screen(columns: 100, rows: 30))
        let opened = Watch(opener)
        opener.start()
        try await opened.attached()
        opener.detach()
        try await opened.phase(.detached)
        let session = TerminalSession(attach: name, write: true, door: .runner(counter), screen: try screen(columns: 100, rows: 30))
        let watch = Watch(session)
        session.start()
        try await watch.attached()
        return (session, watch)
    }
}

/// This process's resident memory as the kernel counts it (`/proc/self/status`), in bytes: its peak
/// since the last reset, and the reset (`/proc/self/clear_refs`), which answers what is resident.
enum Resident {
    static func resetPeak() throws -> Int {
        guard let peak = FileHandle(forWritingAtPath: "/proc/self/clear_refs") else {
            throw HostError("/proc/self/clear_refs could not be opened: the peak is read on Linux")
        }
        try peak.write(contentsOf: Data("5".utf8))
        try peak.close()
        return try field("VmRSS")
    }

    static func peak() throws -> Int {
        try field("VmHWM")
    }

    private static func field(_ name: String) throws -> Int {
        let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
        let line = status.split(separator: "\n").first { $0.hasPrefix(name + ":") }
        guard let kibibytes = line?.split(whereSeparator: { $0 == " " || $0 == "\t" }).dropFirst().first.flatMap({ Int($0) }) else {
            throw HostError("/proc/self/status says no \(name)")
        }
        return kibibytes << 10
    }
}

/// A ticket source that counts what it was asked, around the real one.
final class CountingTickets: TicketSource {
    private let source: any TicketSource
    private let asked = Mutex<[TicketRequest]>([])

    init(_ source: any TicketSource) {
        self.source = source
    }

    var count: Int {
        asked.withLock { $0.count }
    }

    var last: TicketRequest? {
        asked.withLock { $0.last }
    }

    func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        asked.withLock { $0.append(request) }
        return try await source.ticket(for: request)
    }
}
