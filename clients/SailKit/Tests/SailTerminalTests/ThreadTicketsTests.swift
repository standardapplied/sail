import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailTerminal
import Testing

/// A thread's tickets, asked by the thread alone (``ThreadTickets``), and the computer they wait on (``ComputerWatch``): the first
/// handed once to an ask of its kind, every other asked of the server only once the computer runs, counted request by request.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ThreadTicketsTests {
    static let thread = "00000000-0000-7000-8000-000000000009"
    static let files = "POST /v1/threads/\(thread)/files:ticket", computer = "GET /v1/threads/\(thread)/computer"
    static let open = "POST /v1/threads/\(thread)/terminal:ticket"
    static let at = Date(timeIntervalSince1970: 1_800_000_000)
    static let first = TerminalTicket(ticket: "first", address: "127.0.0.1:7900", expiresAt: at)

    /// Who is signed in, as a test changes it.
    final class Signed: @unchecked Sendable {
        var handle: String? = "ada"
    }

    /// Tickets of the thread for Ada, over `desk`, opened on `first` of the kind `files` says, their computer told `state`.
    static func tickets(
        _ desk: StreamDesk, files: Bool = true, state: ChannelThread.Computer.State = .running, current: Bool = true, signed: Signed = Signed()
    ) -> (ThreadTickets, ComputerWatch) {
        let watch = ComputerWatch(current: { current }), client = SailClient(transport: desk, token: "tok")
        watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(state), since: at))
        let tickets = ThreadTickets(thread: thread, handle: "ada", first: first, files: files, watch: watch, current: { signed.handle.map { ($0, client) } })
        return (tickets, watch)
    }

    /// The server's answer to a files ticket, in workspace `workspace` of `acme`, as `ticket`.
    static func answer(_ asked: StreamDesk.Asked, ticket: String, workspace: String = "try") throws {
        let body: [String: Any] = [
            "ticket": ticket, "address": "127.0.0.1:7900", "expires_at": "2030-01-01T00:00:00.000Z", "place": ["project": "acme", "workspace": workspace],
            "schema_version": 1,
        ]
        asked.answer(HTTPResponse(status: 201, headers: ["Seq": "9"], body: try JSONSerialization.data(withJSONObject: body)))
    }

    static func requests(_ desk: StreamDesk) -> [String] {
        desk.requests.withLock { $0 }
    }

    /// The first ticket is handed to the first files ask alone, asking nothing; every files ask after it (a reconnect, an upload, a
    /// download) asks the thread for one, by the thread alone and with no body, once each.
    @Test func theFirstIsHandedOnceAndEachAskAfterItAsksTheThreadOnce() async throws {
        let desk = StreamDesk(), (tickets, _) = Self.tickets(desk)
        let handed = try await tickets.ticket(for: .files(project: "acme", workspace: "try"))
        #expect(handed == Self.first && Self.requests(desk).isEmpty)
        for count in 1 ... 2 {
            let asking = Task { try await tickets.ticket(for: .files(project: "acme", workspace: "try")) }
            let asked = try #require(await desk.asked.next())
            #expect(asked.line == Self.files && asked.request.body == nil)
            try Self.answer(asked, ticket: "t-\(count)")
            #expect(try await asking.value.ticket == "t-\(count)")
        }
        #expect(Self.requests(desk) == [Self.files, Self.files])
    }

    /// A terminal's first is never handed to a files ask, nor a files' first to a terminal's: each asks the thread for its own.
    @Test func aFirstOfOneKindIsNeverHandedToTheOther() async throws {
        let desk = StreamDesk(), (tickets, _) = Self.tickets(desk, files: false)
        let asking = Task { try await tickets.ticket(for: .files(project: "acme", workspace: "try")) }
        try Self.answer(try #require(await desk.asked.next()), ticket: "files")
        #expect(try await asking.value.ticket == "files")
        #expect(try await tickets.ticket(for: .open(project: "acme", workspace: "try")) == Self.first)
        #expect(Self.requests(desk) == [Self.files])
    }

    /// No files ticket is asked while the computer does not run: the ask waits, asking nothing, until the store tells it running
    /// since later, then asks one.
    @Test func noTicketIsAskedWhileTheComputerDoesNotRun() async throws {
        let desk = StreamDesk(), (tickets, watch) = Self.tickets(desk, state: .stopped)
        _ = try await tickets.ticket(for: .files(project: "acme", workspace: "try"))
        let asking = Task { try await tickets.ticket(for: .files(project: "acme", workspace: "try")) }
        try #require(await waited { watch.waits }, "the ask never waited")
        #expect(Self.requests(desk).isEmpty)
        watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(.starting), since: Self.at.addingTimeInterval(30)))
        #expect(watch.waits && Self.requests(desk).isEmpty)
        watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), since: Self.at.addingTimeInterval(60)))
        try Self.answer(try #require(await desk.asked.next()), ticket: "after")
        #expect(try await asking.value.ticket == "after" && Self.requests(desk) == [Self.files])
    }

    /// Held running while the stream is not live with no gap, the computer is read first, and a files ticket asked once it reads
    /// running: two requests.
    @Test func afterAGapTheComputerIsReadBeforeTheTicket() async throws {
        let desk = StreamDesk(), (tickets, _) = Self.tickets(desk, current: false)
        _ = try await tickets.ticket(for: .files(project: "acme", workspace: "try"))
        let asking = Task { try await tickets.ticket(for: .files(project: "acme", workspace: "try")) }
        try #require(await desk.asked.next()).answer(try Wire.answer("thread-computer", seq: 9))
        try Self.answer(try #require(await desk.asked.next()), ticket: "read")
        #expect(try await asking.value.ticket == "read" && Self.requests(desk) == [Self.computer, Self.files])
    }

    /// Told nothing of the computer (a thread the store does not hold, as Terminals shows a Cloud session's), an ask reads the
    /// computer itself before any wait, never waiting in silence for a word that may not come, and asks its ticket once it reads
    /// running: two requests.
    @Test func toldNothingTheComputerIsReadBeforeAnyWait() async throws {
        let desk = StreamDesk(), watch = ComputerWatch(current: { true }), client = SailClient(transport: desk, token: "tok")
        let tickets = ThreadTickets(thread: Self.thread, handle: "ada", first: Self.first, files: true, watch: watch, current: { ("ada", client) })
        _ = try await tickets.ticket(for: .files(project: "acme", workspace: "try"))
        let asking = Task { try await tickets.ticket(for: .files(project: "acme", workspace: "try")) }
        try #require(await desk.asked.next()).answer(try Wire.answer("thread-computer", seq: 9))
        try Self.answer(try #require(await desk.asked.next()), ticket: "read")
        #expect(try await asking.value.ticket == "read" && Self.requests(desk) == [Self.computer, Self.files])
    }

    /// Signed out, or as another person, nothing is asked: the ask is refused for a sign-in.
    @Test func noOneElseAsks() async throws {
        let desk = StreamDesk(), signed = Signed(), (tickets, _) = Self.tickets(desk, signed: signed)
        _ = try await tickets.ticket(for: .files(project: "acme", workspace: "try"))
        signed.handle = "bob"
        await #expect(throws: SailError.signIn(.another(owner: "ada", signedIn: "bob"))) { try await tickets.ticket(for: .files(project: "acme", workspace: "try")) }
        signed.handle = nil
        await #expect(throws: SailError.signIn(.signedOut)) { try await tickets.ticket(for: .files(project: "acme", workspace: "try")) }
        #expect(Self.requests(desk).isEmpty)
        #expect(SignIn.another(owner: "ada", signedIn: "bob").lines == ["This terminal is ada's, and bob is signed in.", "Sign in as ada to reach it."])
        #expect(SailError.signIn(.signedOut).route == nil, "the client's own condition, never a server's answer")
    }

    /// A files ticket answered for another place than the one asked (the computer made again) is refused, never used.
    @Test func aTicketForAnotherPlaceIsRefused() async throws {
        let desk = StreamDesk(), (tickets, _) = Self.tickets(desk)
        _ = try await tickets.ticket(for: .files(project: "acme", workspace: "try"))
        let asking = Task { try await tickets.ticket(for: .files(project: "acme", workspace: "try")) }
        try Self.answer(try #require(await desk.asked.next()), ticket: "elsewhere", workspace: "t-00000009")
        await #expect(throws: SailError.refused(ThreadTickets.moved)) { try await asking.value }
    }

    /// A terminal's tickets after its first: a reconnect's to the session it holds, Open Again's to a new one.
    @Test func aTerminalsTicketsAfterItsFirstNameTheSessionOrOpenOne() async throws {
        let desk = StreamDesk(), (tickets, _) = Self.tickets(desk, files: false)
        _ = try await tickets.ticket(for: .attach(session: "app-shell"))
        for (request, body) in [(TicketRequest.attach(session: "app-shell"), #"{"session":"app-shell"}"#), (.open(project: "acme", workspace: "try"), #"{"open":true}"#)] {
            let asking = Task { try await tickets.ticket(for: request) }
            let asked = try #require(await desk.asked.next())
            #expect(asked.line == Self.open && String(decoding: asked.request.body ?? Data(), as: UTF8.self) == body)
            asked.answer(try Wire.answer("thread-terminal-ticket", seq: 9))
            #expect(try await asking.value.ticket == "tkt-golden")
        }
    }

    /// A computer told running to an ask waiting for it has that ask go on, and rings no session as well, which would have a failure
    /// of that ticket ask again at once; told running with no ask waiting, it rings one.
    @Test func aRunningToldToAWaitingAskRingsNoSessionAsWell() async throws {
        let watch = ComputerWatch(current: { true }), client = SailClient(transport: StreamDesk(), token: "tok")
        watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(.starting), since: Self.at))
        let waiting = Task { try await watch.runs(Self.thread, client: client) }
        try #require(await waited { watch.waits }, "the ask never waited")
        let rings = watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), since: Self.at.addingTimeInterval(60)))
        try await waiting.value
        #expect(!rings && !watch.waits)
        watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(.stopped), since: Self.at.addingTimeInterval(120)))
        #expect(watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), since: Self.at.addingTimeInterval(180))))
    }

    /// A wake while the computer is being read is not answered by that read, which began before it: the next ask reads again.
    @Test func aWakeDuringAReadIsAnsweredByTheNextRead() async throws {
        let desk = StreamDesk(), watch = ComputerWatch(current: { true }), client = SailClient(transport: desk, token: "tok")
        watch.tell(ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), since: Self.at))
        watch.reached()
        let first = Task { try await watch.runs(Self.thread, client: client) }
        let read = try #require(await desk.asked.next())
        #expect(read.line == Self.computer)
        watch.reached()
        read.answer(try Wire.answer("thread-computer", seq: 23))
        try await first.value
        let second = Task { try await watch.runs(Self.thread, client: client) }
        try #require(await desk.asked.next()).answer(try Wire.answer("thread-computer", seq: 23))
        try await second.value
        #expect(Self.requests(desk) == [Self.computer, Self.computer], "the wake during the first read was taken as read")
    }

    /// A wait let go, its task cancelled, ends and asks nothing.
    @Test func aWaitLetGoEndsAndAsksNothing() async throws {
        let desk = StreamDesk(), (tickets, watch) = Self.tickets(desk, state: .stopped)
        _ = try await tickets.ticket(for: .files(project: "acme", workspace: "try"))
        let asking = Task { try await tickets.ticket(for: .files(project: "acme", workspace: "try")) }
        try #require(await waited { watch.waits }, "the ask never waited")
        asking.cancel()
        await #expect(throws: SailError.self) { try await asking.value }
        #expect(await waited { !watch.waits } && Self.requests(desk).isEmpty)
    }

    /// Whether `condition` came to hold, the main actor let run between looks, within the suite's own time limit.
    private func waited(_ condition: @MainActor () -> Bool) async -> Bool {
        while !condition() {
            guard !Task.isCancelled else { return false }
            await Task.yield()
        }
        return true
    }
}
