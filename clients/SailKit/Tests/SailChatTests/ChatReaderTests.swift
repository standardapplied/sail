import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import Synchronization
import Testing

let five = "00000000-0000-7000-8000-000000000005"
let six = "00000000-0000-7000-8000-000000000006"

/// The waits a reader asked for, each passed at once: the test's clock.
final class Waits: Sendable {
    private let asked = Mutex<[Duration]>([])

    var all: [Duration] { asked.withLock { $0 } }

    @Sendable func pause(_ wait: Duration) async throws {
        asked.withLock { $0.append(wait) }
    }
}

final class Tally: Sendable {
    private let told = Mutex(0)

    var count: Int { told.withLock { $0 } }

    @Sendable func tell() {
        told.withLock { $0 += 1 }
    }
}

/// A desk whose next calls fail as an unreachable server's do, as many as the test says.
final class Flaky: Transport, Sendable {
    private let desk: ChatDesk
    private let failing = Mutex(0)

    init(_ desk: ChatDesk, failing count: Int = 0) {
        self.desk = desk
        fail(count)
    }

    func fail(_ count: Int) {
        failing.withLock { $0 = count }
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let fails = failing.withLock { failing in
            defer { failing = max(0, failing - 1) }
            return failing > 0
        }
        if fails { throw .unreachable("the network went away") }
        return try await desk.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await desk.open(request)
    }
}

/// A desk whose answer, or failure, comes back to a reader cancelled meanwhile: the tab closed
/// just as the read came back.
final class LateAnswer: Transport, Sendable {
    private let desk: ChatDesk
    private let failing: Bool

    init(_ desk: ChatDesk, failing: Bool) {
        self.desk = desk
        self.failing = failing
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let response = try await desk.send(request)
        withUnsafeCurrentTask { $0?.cancel() }
        if failing { throw .unreachable("the network went away") }
        return response
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await desk.open(request)
    }
}

func client(_ transport: any Transport, ended: Tally = Tally()) -> SailClient {
    SailClient(transport: transport, token: "sess_k3", ended: ended.tell)
}

/// The seqs each read of the desk asked after, in order.
func afters(_ desk: ChatDesk) -> [Int64] {
    desk.requests.compactMap { $0.path.split(separator: "?after=").dropFirst().first.flatMap { Int64($0) } }
}

/// Takes reads into `model` until it has taken `seq`, every seq read recorded in `seen`.
func take(_ reads: inout AsyncStream<ChatRead>.Iterator, into model: inout ChatModel, to seq: Int64, seen: inout [Int64]) async {
    while model.last < seq, let read = await reads.next() {
        if case let .page(page) = read { seen += page.items.map(\.seq) }
        model.take(read)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ChatReaderTests {
    /// The reader asks from the last seq it took, at once after an empty answer, and only reads;
    /// the model it feeds is taken on the main actor while the read is held off it.
    @MainActor @Test func aReaderAsksFromTheLastSeqItTookAndOnlyReads() async throws {
        let desk = try ChatDesk("chat-items"), waits = Waits()
        let readers = ChatReaders(pause: waits.pause)
        readers.signedIn(client(desk))
        var reads = readers.follow(five, after: 0).makeAsyncIterator()
        var model = ChatModel()
        model.take(try #require(await reads.next()))
        #expect(model.last == 5 && model.state == .yourTurn)
        await desk.holding(1)
        try desk.append("text", to: five)
        model.take(try #require(await reads.next()))
        #expect(model.last == 6)
        await desk.holding(1)
        desk.boundPasses()
        await desk.holding(1)
        #expect(afters(desk) == [0, 5, 6, 6])
        #expect(desk.requests.allSatisfy { $0.method == .get })
        #expect(waits.all.isEmpty)
    }

    /// Scenario 4: the server restarts mid-turn. The reader says it, waits, asks from its seq;
    /// the cut's told, withdrawn and interrupted arrive; the card closes; the person's turn, with
    /// the composer usable; no item is lost or read twice.
    @Test func aRestartMidTurnLosesNothingAndRepeatsNothing() async throws {
        let desk = try ChatDesk("chat-items"), waits = Waits()
        let readers = ChatReaders(pause: waits.pause)
        readers.signedIn(client(desk))
        var reads = readers.follow(five, after: 0).makeAsyncIterator()
        var model = ChatModel(), seen: [Int64] = []
        try desk.append("message", to: five, ["text": "fix the berths"])
        try desk.append("permission", to: five)
        try desk.append("text", to: five)
        await take(&reads, into: &model, to: 8, seen: &seen)
        #expect(model.state == .needsYou)
        await desk.holding(1)
        desk.restart()
        let trouble = try #require(await reads.next())
        #expect(trouble == .trouble(.unreachable("the chat server restarted")))
        model.take(trouble)
        #expect(model.trouble != nil)
        await desk.holding(1)
        #expect(waits.all == [.seconds(1)] && afters(desk).last == 8)
        desk.boundPasses()
        model.take(try #require(await reads.next()))
        #expect(model.trouble == nil && model.last == 8)
        await desk.holding(1)
        try desk.append("told", to: five)
        try desk.append("withdrawn", to: five, ["id": "req-2"])
        try desk.append("interrupted", to: five)
        await take(&reads, into: &model, to: 11, seen: &seen)
        #expect(seen == Array(1 ... 11))
        #expect(model.trouble == nil && model.state == .yourTurn && model.held.isEmpty)
        #expect(model.composer == Composer(verb: .send, stop: nil, changesMode: true))
        let card = try #require(model.rows.firstIndex { $0.id == 7 })
        #expect(model.request(at: card)?.closed == .withdrawn)
        #expect(model.rows.suffix(2).map(\.kind) == [.note(.told("Sail restarted, so the turn stopped.")), .note(.stopped)])
    }

    /// The wait after a failure doubles to its ceiling, and the next answer starts it again.
    @Test func backoffDoublesToItsCeilingAndAnAnswerResetsIt() async throws {
        let desk = try ChatDesk("chat-items"), waits = Waits(), flaky = Flaky(desk, failing: 7)
        let readers = ChatReaders(pause: waits.pause)
        readers.signedIn(client(flaky))
        let reads = readers.follow(five, after: 0)
        await desk.holding(1)
        #expect(waits.all == [1, 2, 4, 8, 16, 30, 30].map { .seconds($0) })
        flaky.fail(2)
        try desk.append("text", to: five)
        await desk.holding(1)
        #expect(waits.all == [1, 2, 4, 8, 16, 30, 30, 1, 2].map { .seconds($0) })
        #expect(afters(desk) == [0, 5, 6])
        _ = reads
    }

    /// Scenario 10: a chat ended on another Mac: the page that says so is taken, and the reader
    /// asks nothing more; the composer closes.
    @Test func anEndedChatStopsItsReaderOnceThePageIsTaken() async throws {
        let desk = try ChatDesk("chat-items")
        let readers = ChatReaders(pause: Waits().pause)
        readers.signedIn(client(desk))
        var reads = readers.follow(five, after: 0).makeAsyncIterator()
        var model = ChatModel()
        model.take(try #require(await reads.next()))
        await desk.holding(1)
        desk.end(five)
        model.take(try #require(await reads.next()))
        #expect(await reads.next() == nil)
        #expect(model.ended && model.state == .ended)
        #expect(model.composer == Composer(verb: nil, stop: nil, changesMode: false))
        #expect(desk.requests.count == 2 && readers.following.isEmpty)
    }

    /// A chat erased, or not this person's, is said once in the server's words, and not asked again.
    @Test func aChatGoneIsSaidOnceAndItsReaderStops() async throws {
        let desk = try ChatDesk("chat-items")
        let readers = ChatReaders(pause: Waits().pause)
        readers.signedIn(client(desk))
        var reads = readers.follow(five, after: 0).makeAsyncIterator()
        _ = await reads.next()
        await desk.holding(1)
        desk.erase(five)
        guard case let .gone(refusal)? = await reads.next() else {
            Issue.record("the reader did not say the chat is gone")
            return
        }
        #expect(refusal.message == "There is no chat \(five) of yours here.")
        #expect(await reads.next() == nil)
        #expect(desk.requests.count == 2)
    }

    /// Scenario 9: the sign-in ends during a held read: told once, through the client, and the
    /// reader stops rather than asking again.
    @Test func anEndedSignInMidReadIsToldOnceAndItsReaderStops() async throws {
        let desk = try ChatDesk("chat-items"), ended = Tally(), waits = Waits()
        let readers = ChatReaders(pause: waits.pause)
        readers.signedIn(client(desk, ended: ended))
        var reads = readers.follow(five, after: 0).makeAsyncIterator()
        _ = await reads.next()
        await desk.holding(1)
        desk.signOut()
        #expect(await reads.next() == nil)
        #expect(ended.count == 1 && desk.requests.count == 2 && waits.all.isEmpty)
        #expect(readers.following.isEmpty)
    }

    /// Whoever signs in next, every reader made before is cancelled with its held read, and none
    /// reads while no one is signed in.
    @Test func aChangeOfWhoIsSignedInCancelsEveryReader() async throws {
        let desk = try ChatDesk("chat-items", "chat-items-answered")
        let readers = ChatReaders(pause: Waits().pause)
        readers.signedIn(client(desk))
        var first = readers.follow(five, after: 0).makeAsyncIterator()
        var second = readers.follow(six, after: 0).makeAsyncIterator()
        _ = await first.next()
        _ = await second.next()
        await desk.holding(2)
        readers.signedIn(client(desk))
        #expect(await first.next() == nil)
        #expect(await second.next() == nil)
        #expect(desk.held == 0 && readers.following.isEmpty)
        readers.signedIn(nil)
        let asked = desk.requests.count
        var none = readers.follow(five, after: 0).makeAsyncIterator()
        #expect(await none.next() == nil)
        #expect(desk.requests.count == asked)
    }

    /// A tab closed ends its reader and the read it holds at once, as does stopping it.
    @Test func closingATabCancelsItsRead() async throws {
        let desk = try ChatDesk("chat-items", "chat-items-answered")
        let readers = ChatReaders(pause: Waits().pause)
        readers.signedIn(client(desk))
        let view = Task { () throws in
            for await _ in readers.follow(five, after: 0) {}
        }
        await desk.holding(1)
        view.cancel()
        try await view.awaited
        #expect(desk.held == 0 && readers.following.isEmpty)
        var reads = readers.follow(six, after: 0).makeAsyncIterator()
        _ = await reads.next()
        await desk.holding(1)
        readers.stop(six)
        #expect(await reads.next() == nil)
        #expect(desk.held == 0 && readers.following.isEmpty)
    }

    /// A reader cancelled while its read came back hands nothing on, page or trouble, and asks
    /// nothing more.
    @Test(arguments: [false, true]) func aCancelledReadersLateAnswerIsDropped(failing: Bool) async throws {
        let desk = try ChatDesk("chat-items"), handed = Tally(), waits = Waits()
        let reader = ChatReader(five, on: client(LateAnswer(desk, failing: failing)), pause: waits.pause)
        await Task { await reader.read(after: 0) { _ in handed.tell() } }.value
        #expect(handed.count == 0 && desk.requests.count == 1 && waits.all.isEmpty)
    }

    /// Following a chat again cancels its earlier reader: one reader per chat, so its pages
    /// arrive in one order.
    @Test func aChatHasOneReader() async throws {
        let desk = try ChatDesk("chat-items")
        let readers = ChatReaders(pause: Waits().pause)
        readers.signedIn(client(desk))
        var earlier = readers.follow(five, after: 0).makeAsyncIterator()
        _ = await earlier.next()
        await desk.holding(1)
        var later = readers.follow(five, after: 5).makeAsyncIterator()
        #expect(await earlier.next() == nil)
        await desk.holding(1)
        #expect(desk.held == 1 && readers.following == [five])
        try desk.append("text", to: five)
        guard case let .page(page)? = await later.next() else {
            Issue.record("the later reader read nothing")
            return
        }
        #expect(page.items.map(\.seq) == [6])
    }
}
