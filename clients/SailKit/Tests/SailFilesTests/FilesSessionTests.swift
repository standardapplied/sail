import Foundation
import SailAPI
@testable import SailFiles
import SailKitTestSupport
@testable import SailTerminal
import SailTerminalWire
import Synchronization
import Testing

/// A workspace's files connection against a played runner door: admitted through a files ticket,
/// every frame handed on, ended in the host's words when the workspace stops, tried again after a
/// drop with a new ticket, and never started when the API says the workspace is stopped.
@Suite(.timeLimit(.minutes(1))) struct FilesSessionTests {
    typealias Desk = RunnerTickets

    /// The events of `session` read into a list a test waits on.
    final class Heard: Sendable {
        private let events = Mutex<[FilesSession.Event]>([])
        private let changed = Alarm { _ in }

        init(_ session: FilesSession) {
            Task { for await event in session.events { self.heard(event) } }
        }

        private func heard(_ event: FilesSession.Event) {
            events.withLock { $0.append(event) }
            changed.ring()
        }

        var phases: [FilesSession.Phase] {
            events.withLock { $0.compactMap { if case let .phase(phase) = $0 { phase } else { nil } } }
        }

        var admissions: Int {
            events.withLock { $0.count { if case .admitted = $0 { true } else { false } } }
        }

        var frames: [Frame] {
            events.withLock { $0.compactMap { if case let .frame(frame) = $0 { frame } else { nil } } }
        }

        /// Whether `condition` came to hold before the test was cancelled, checked at each event.
        func until(_ condition: @Sendable () -> Bool) async -> Bool {
            while !condition() {
                guard !Task.isCancelled else { return false }
                await changed.wait(nil)
            }
            return true
        }
    }

    static let waits = ReconnectWaits(waits: [.seconds(1), .seconds(2)], patience: .seconds(3))

    /// A session on `desk` whose waits pass at once.
    static func session(_ desk: Desk) -> FilesSession {
        FilesSession(project: "harbor", workspace: "dock", door: .runner(desk), waits: waits, timeout: Patience.answer) { _ in try Task.checkCancellation() }
    }

    static func refusal(_ code: ErrorCode, _ message: String) -> Refusal {
        Refusal(code: .known(code), message: message)
    }

    /// The API's refusal of a files ticket as the server wrote it in the shared golden `name`.
    static func refusal(golden name: String) throws -> Refusal {
        let exchange = try Exchange(name)
        do throws(SailError) {
            _ = try Endpoint.terminalTicket(files: "harbor", workspace: "idle").decode(HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body))
        } catch let .refused(refusal) {
            return refusal
        } catch {
            throw error
        }
        throw NoRefusal(golden: name)
    }

    struct NoRefusal: Error {
        let golden: String
    }

    @Test func admittedItHandsOnTheListingsAndTicks() async throws {
        let door = try FakeRunnerDoor()
        door.setFolder(FileTree().root.shown, [FileTreeTests.file("README.md")])
        let desk = Desk(door)
        let session = Self.session(desk)
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.admissions == 1 }, "never admitted: \(heard.phases)")
        #expect(desk.requests == [.files(project: "harbor", workspace: "dock")])
        session.send([.filesList(id: 1, path: FileTree().root)])
        #expect(await heard.until { heard.frames.contains { if case .filesListing = $0 { true } else { false } } }, "no listing: \(heard.frames)")
        door.tickFiles()
        #expect(await heard.until { heard.frames.contains(.filesTick) }, "the tick was not handed on")
        #expect(heard.phases.prefix(2) == [.connecting, .connected])
    }

    /// A listing's pages are gathered and sorted once, off the main thread, by the connection's own
    /// reader: the tree is handed one whole listing in the order it shows.
    @Test func aListingIsHandedOnWholeAndSorted() async throws {
        let door = try FakeRunnerDoor()
        door.setFolder(FileTree().root.shown, (0 ..< 12_000).reversed().map { FileTreeTests.file("f\($0)") } + [FileTreeTests.folder("src")])
        let session = Self.session(Desk(door))
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.admissions == 1 })
        session.send([.filesList(id: 1, path: FileTree().root)])
        #expect(await heard.until { heard.frames.contains { if case .filesListing = $0 { true } else { false } } })
        let listings = heard.frames.compactMap { if case let .filesListing(listing) = $0 { listing } else { nil } }
        #expect(listings.count == 1 && listings[0].more == false && listings[0].entries.count == 12_001, "\(listings.map { ($0.entries.count, $0.more) })")
        #expect(listings.first?.entries.prefix(3).map(\.name) == ["src", "f0", "f1"], "not in the order the tree shows")
    }

    /// M1: a live connection whose watch falls silent is closed after its quiet limit, and the shared
    /// loop truly reconnects; until then, and after, nothing says it is reconnecting that is not.
    @Test func aSilentConnectionIsClosedAndReconnects() async throws {
        let door = try FakeRunnerDoor()
        let desk = Desk(door)
        let session = FilesSession(project: "harbor", workspace: "dock", door: .runner(desk), waits: Self.waits, timeout: Patience.answer, quiet: .milliseconds(1500)) { _ in try Task.checkCancellation() }
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.admissions == 1 })
        #expect(await heard.until { heard.frames.count { $0 == .filesTick } >= 3 } && heard.admissions == 1, "a ticking connection was closed")
        door.tick(false)
        #expect(await heard.until { heard.admissions == 2 }, "the silent connection was never closed and reconnected: \(heard.phases)")
        #expect(desk.requests.count == 2 && heard.phases.contains { if case .reconnecting = $0 { true } else { false } })
    }

    /// The cap on files connections as the API answers it, through the real client and its decoding: a 429 `rate_limited` is the
    /// refusal the session says as `.limited`, and is not tried again on its own.
    @Test func aTicketRefusedAs429RateLimitedByTheRealClientEndsLimited() async throws {
        let words = "You have 16 files connections open; close one to open another."
        let body = try JSONSerialization.data(withJSONObject: ["schema_version": 1, "error": ["code": "rate_limited", "message": words, "field_errors": [Any]()]] as [String: Any])
        let server = RecordedServer([Exchange(method: "POST", path: "/v1/terminal/tickets", status: 429, body: body)])
        let session = FilesSession(project: "harbor", workspace: "dock", door: .runner(SailClient(transport: server, token: "tok")), waits: Self.waits, timeout: Patience.answer) { _ in
            try Task.checkCancellation()
        }
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.phases.last == .limited(words) }, "\(heard.phases)")
        #expect(await server.requests.count == 1)
    }

    /// A files ticket the API refuses because the session ended is said in the line in the welcome's
    /// words, nothing of the server's, and nothing is tried again on its own.
    @Test(arguments: ["refusal-missing-bearer-token", "refusal-invalid-bearer-token"])
    func anEndedSessionIsSaidInTheWelcomesWords(_ golden: String) async throws {
        let ended = try Exchange(golden)
        let server = RecordedServer([Exchange(method: "POST", path: "/v1/terminal/tickets", status: ended.status, body: ended.body)])
        let session = FilesSession(project: "harbor", workspace: "dock", door: .runner(SailClient(transport: server, token: "tok")), waits: Self.waits, timeout: Patience.answer) { _ in
            try Task.checkCancellation()
        }
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.phases.last == .refused(SignIn.ended.lines) }, "\(heard.phases)")
        #expect(FilesLine.state(of: .refused(SignIn.ended.lines), workspace: "dock") == "Your sign-in ended. Your sessions on the runner kept running. Sign in again with your passkey.")
        #expect(await server.requests.count == 1)
    }

    /// #510's endings: a sweep that finds the workspace given to another ends it in its words; one
    /// connection over a cap is said with Try Again and not tried on its own; a handover's
    /// `terminal_unavailable` is a drop, tried again at once.
    @Test func eachEndingIsSaidOrTriedAsItDeserves() async throws {
        let door = try FakeRunnerDoor()
        let desk = Desk(door)
        let session = Self.session(desk)
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.admissions == 1 })
        door.endFiles(saying: "The runner's terminal host is restarting, which ends this connection to dock's files; connect again.", code: "terminal_unavailable")
        #expect(await heard.until { heard.admissions == 2 }, "a handover was not tried again: \(heard.phases)")
        door.endFiles(saying: "Workspace dock of harbor is now ana's.", code: "forbidden")
        #expect(await heard.until { heard.phases.last == .refused(["Workspace dock of harbor is now ana's."]) }, "\(heard.phases)")
        desk.refuse(Self.refusal(.rateLimited, "You have 16 files connections open; close one to open another."))
        session.reconnectNow()
        #expect(await heard.until { heard.phases.last == .limited("You have 16 files connections open; close one to open another.") }, "\(heard.phases)")
        #expect(desk.requests.count == 3, "a capped connection was asked for again on its own: \(desk.requests.count)")
    }

    /// The host ending an admitted connection as `rate_limited` is the cap, said in its words with
    /// Try Again, not tried again on its own.
    @Test func theHostsOwnRateLimitedEndingIsLimited() async throws {
        let door = try FakeRunnerDoor()
        let desk = Desk(door)
        let session = Self.session(desk)
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.admissions == 1 })
        door.endFiles(saying: "You have 16 files connections open; close one to open another.", code: "rate_limited")
        #expect(await heard.until { heard.phases.last == .limited("You have 16 files connections open; close one to open another.") }, "\(heard.phases)")
        #expect(desk.requests.count == 1, "a capped connection was asked for again on its own: \(desk.requests.count)")
    }

    /// The played door changes a name only where the host would: a create or a move into a folder
    /// that is not there is refused `not_found`, and onto a taken name `exists`, each in the host's
    /// words; a name free in a folder there is made.
    @Test func thePlayedDoorChangesANameOnlyWhereTheHostWould() async throws {
        let door = try FakeRunnerDoor()
        door.setFolder(FileTree().root.shown, [FileTreeTests.file("README.md")])
        let session = Self.session(Desk(door))
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.admissions == 1 })
        let root = FileTree().root.shown
        session.send([
            .filesCreate(id: 1, path: FileName(root + "/gone/notes.md"), folder: false),
            .filesMove(id: 2, from: FileName(root + "/README.md"), to: FileName(root + "/gone/README.md")),
            .filesCreate(id: 3, path: FileName(root + "/README.md"), folder: false),
            .filesCreate(id: 4, path: FileName(root + "/notes.md"), folder: false),
        ])
        #expect(await heard.until { heard.frames.count(where: Self.answersAChange) == 4 })
        #expect(heard.frames.filter(Self.answersAChange) == [
            .filesRefused(id: 1, kind: .known(.notFound), message: "The folder \(root)/gone is gone from dock, so \(root)/gone/notes.md was not made."),
            .filesRefused(id: 2, kind: .known(.notFound), message: "The folder \(root)/gone is gone from dock, so \(root)/gone/README.md was not made."),
            .filesRefused(id: 3, kind: .known(.exists), message: "README.md is already there."),
            .filesDone(id: 4),
        ])
    }

    static func answersAChange(_ frame: Frame) -> Bool {
        switch frame {
        case .filesDone, .filesRefused: true
        default: false
        }
    }

    @Test func aStopEndsItInTheHostsWordsAndNothingTriesAgain() async throws {
        let door = try FakeRunnerDoor()
        let desk = Desk(door)
        let session = Self.session(desk)
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.admissions == 1 })
        door.endFiles(saying: "Workspace dock of harbor is being stopped by ana.", code: "workspace_stopped")
        #expect(await heard.until { heard.phases.last == .stopped("Workspace dock of harbor is being stopped by ana.") }, "\(heard.phases)")
        #expect(desk.requests.count == 1 && heard.admissions == 1, "a stopped workspace was tried again")
    }

    @Test func aDropIsTriedAgainWithANewTicket() async throws {
        let door = try FakeRunnerDoor()
        let desk = Desk(door)
        let session = Self.session(desk)
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.admissions == 1 })
        door.dropFiles()
        #expect(await heard.until { heard.admissions == 2 }, "the drop was not ridden out: \(heard.phases)")
        #expect(desk.requests.count == 2 && heard.phases.contains { if case .reconnecting = $0 { true } else { false } })
    }

    @Test func aStoppedWorkspaceIsNeverStartedByLooking() async throws {
        let door = try FakeRunnerDoor()
        let desk = Desk(door)
        let stopped = try Self.refusal(golden: "refusal-workspace-stopped")
        desk.refuse(stopped)
        let session = Self.session(desk)
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.phases.last == .stopped("Workspace idle of harbor is stopped, and reading its files does not start it.") }, "\(heard.phases)")
        #expect(desk.requests.count == 1, "a stopped workspace was asked for again")
        desk.refuse(nil)
        session.reconnectNow()
        #expect(await heard.until { heard.admissions == 1 }, "Start, then trying again, did not connect")
    }

    @Test func pastItsPatienceItStopsTryingUntilAsked() async throws {
        let door = try FakeRunnerDoor()
        let desk = Desk(door)
        desk.refuse(Self.refusal(.terminalUnavailable, "The runner's terminal host is busy."))
        let session = Self.session(desk)
        let heard = Heard(session)
        session.start()
        defer { session.close() }
        #expect(await heard.until { heard.phases.contains { if case .unreachable = $0 { true } else { false } } }, "\(heard.phases)")
        #expect(desk.requests.count == 3, "not one attempt and one per wait before it stopped: \(desk.requests.count)")
        desk.refuse(nil)
        session.reconnectNow()
        #expect(await heard.until { heard.admissions == 1 })
    }
}
