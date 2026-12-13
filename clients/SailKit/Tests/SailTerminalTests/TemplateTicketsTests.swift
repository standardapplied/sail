import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailTerminal
import Testing

/// The tickets of the terminal into a channel's template (``TemplateTickets``): the first handed once, every other asked of the
/// channel only while the edit is this person's to type in and they are still the one signed in, counted request by request.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TemplateTicketsTests {
    static let channel = "00000000-0000-7000-8000-000000000038"
    static let asks = "POST /v1/channels/\(channel)/environment/template/terminal:ticket"
    static let first = TerminalTicket(ticket: "first", address: "127.0.0.1:7900", expiresAt: Date(timeIntervalSince1970: 1_800_000_000))

    /// Who is signed in and whether the Environment held offers them the template's terminal, as a test changes them.
    final class Held: @unchecked Sendable {
        var handle: String? = "grace"
        var editing = true
    }

    /// Tickets of the channel's template for Grace, over `desk`, opened on `first`.
    static func tickets(_ desk: StreamDesk, _ held: Held = Held()) -> TemplateTickets {
        let client = SailClient(transport: desk, token: "tok")
        return TemplateTickets(channel: channel, handle: "grace", first: first, editing: { held.editing }, current: { held.handle.map { ($0, client) } })
    }

    static func requests(_ desk: StreamDesk) -> [String] {
        desk.requests.withLock { $0 }
    }

    /// The first ticket is handed to the first ask alone, asking nothing; a reconnect after it asks the channel for one to the
    /// session it holds, and Open Again for one to a new session, once each.
    @Test func theFirstIsHandedOnceAndEachAskAfterItNamesTheSessionOrOpensOne() async throws {
        let desk = StreamDesk(), tickets = Self.tickets(desk)
        #expect(try await tickets.ticket(for: .attach(session: "tmpl-shell")) == Self.first && Self.requests(desk).isEmpty)
        for (request, body) in [(TicketRequest.attach(session: "tmpl-shell"), #"{"session":"tmpl-shell"}"#), (.open(project: "app", workspace: "-tmpl"), #"{"open":true}"#)] {
            let asking = Task { try await tickets.ticket(for: request) }
            let asked = try #require(await desk.asked.next())
            #expect(asked.line == Self.asks && String(decoding: asked.request.body ?? Data(), as: UTF8.self) == body)
            let answer = try Wire.answer("environment-template-terminal-ticket", seq: 9)
            asked.answer(answer)
            #expect(try await asking.value == (try Endpoint.templateTerminalTicket(channel: Self.channel).decode(answer).terminal))
        }
        #expect(Self.requests(desk) == [Self.asks, Self.asks])
    }

    /// A template has no files door: a files ticket is refused in the kit's words, asks nothing, and does not take the first.
    @Test func aFilesTicketIsRefusedAndTakesNoFirst() async throws {
        let desk = StreamDesk(), tickets = Self.tickets(desk)
        await #expect(throws: SailError.refused(TemplateTickets.noFiles)) { try await tickets.ticket(for: .files(project: "app", workspace: "-tmpl")) }
        #expect(try await tickets.ticket(for: .open(project: "app", workspace: "-tmpl")) == Self.first && Self.requests(desk).isEmpty)
    }

    /// Once the Environment held says the edit is not this person's to type in (saved, discarded, taken over, or a verb under way),
    /// no ticket is asked: the ask is refused in the kit's words; and it is asked again once the edit is theirs.
    @Test func noTicketIsAskedOnceTheEditIsNotTheirsToTypeIn() async throws {
        let desk = StreamDesk(), held = Held(), tickets = Self.tickets(desk, held)
        _ = try await tickets.ticket(for: .attach(session: "tmpl-shell"))
        held.editing = false
        await #expect(throws: SailError.refused(TemplateTickets.notEditing)) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        #expect(Self.requests(desk).isEmpty)
        held.editing = true
        let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        try #require(await desk.asked.next()).answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
        _ = try await asking.value
        #expect(Self.requests(desk) == [Self.asks])
    }

    /// Signed out, or as another person, nothing is asked: the ask is refused for a sign-in, whatever the Environment says.
    @Test func noOneElseAsks() async throws {
        let desk = StreamDesk(), held = Held(), tickets = Self.tickets(desk, held)
        _ = try await tickets.ticket(for: .attach(session: "tmpl-shell"))
        held.handle = "hedy"
        await #expect(throws: SailError.signIn(.another(owner: "grace", signedIn: "hedy"))) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        held.handle = nil
        await #expect(throws: SailError.signIn(.signedOut)) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        #expect(Self.requests(desk).isEmpty)
    }

    /// The server's own refusal of a ticket is said as it came.
    @Test func aRefusalOfTheServersIsSaidInItsWords() async throws {
        let desk = StreamDesk(), tickets = Self.tickets(desk)
        _ = try await tickets.ticket(for: .attach(session: "tmpl-shell"))
        let asking = Task { try await tickets.ticket(for: .open(project: "app", workspace: "-tmpl")) }
        try #require(await desk.asked.next()).answer(try Wire.answer("refusal-template-no-edit", seq: 0))
        await #expect(throws: SailError.refused(Refusal(code: .known(.conflict), message: "This channel's template has no edit open: Edit opens one."))) { try await asking.value }
    }

    static let grace = "fde_00000000000000000000000000000003", hedy = "fde_00000000000000000000000000000004"
    static let since = Date(timeIntervalSince1970: 1_800_000_000)
    static let reads = "GET /v1/channels/\(channel)/environment"

    /// Whether the store's stream is live with no gap and holds the Environment at a cursor, as a test changes it.
    final class Stream {
        var current = true
    }

    /// The channel's Environment, its template's edit in `phase` by `by` (none, with no phase), read by one who edits it or not.
    static func environment(_ phase: EditPhase?, by: String = grace, leftAt: Date? = nil, edits: Bool = true) -> ChannelEnvironment {
        let editing = phase.map { ChannelEnvironment.Template.Editing(by: by, since: since, phase: .known($0), leftAt: leftAt) }
        return ChannelEnvironment(
            channelID: channel, setUp: true, template: .init(state: .known(.ready), version: "v5", editing: editing), tag: "t",
            may: .init(change: true, setUp: false, template: edits)
        )
    }

    /// The server's answer to a read of the Environment by one who edits its template, its edit in `phase` by `by` since `since`,
    /// left alone then when `left`.
    static func read(_ phase: String, by: String = grace, left: Bool = false) throws -> HTTPResponse {
        try Wire.answer("environment", seq: 9) { body in
            var template = body["template"] as? [String: Any] ?? [:]
            let at = "2027-01-15T08:00:00.000Z"
            template["editing"] = ["by": by, "phase": phase, "since": at].merging(left ? ["left_at": at] : [:]) { $1 }
            (body["template"], body["may"]) = (template, ["change": true, "set_up": false, "template": true])
        }
    }

    /// Tickets of the channel's template for Grace over `desk`, opened on `first` and its first handed, with the watch they wait on,
    /// told `told` as Grace.
    static func watched(
        _ desk: StreamDesk, told: ChannelEnvironment? = environment(.open), stream: Stream = Stream(), held: Held = Held()
    ) async throws -> (TemplateTickets, TemplateWatch) {
        let client = SailClient(transport: desk, token: "tok"), watch = TemplateWatch(current: { stream.current })
        watch.tell(told, me: grace)
        let tickets = TemplateTickets(channel: channel, handle: "grace", first: first, watch: watch, current: { held.handle.map { ($0, client) } })
        #expect(try await tickets.ticket(for: .attach(session: "tmpl-shell")) == first)
        return (tickets, watch)
    }

    /// The first ticket is handed at once whatever the Environment, asking nothing; and what is refused without a watch is refused
    /// with one before anything is waited for: a files ticket, and an ask by no one or by another person.
    @Test func withAWatchTheFirstIsHandedAndNoOneElseNorFilesWaits() async throws {
        let desk = StreamDesk(), stream = Stream(), held = Held()
        stream.current = false
        let (tickets, watch) = try await Self.watched(desk, told: nil, stream: stream, held: held)
        #expect(await ended(desk) { try await tickets.ticket(for: .files(project: "app", workspace: "-tmpl")) } == .refused(TemplateTickets.noFiles))
        held.handle = "hedy"
        await #expect(throws: SailError.signIn(.another(owner: "grace", signedIn: "hedy"))) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        held.handle = nil
        await #expect(throws: SailError.signIn(.signedOut)) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        #expect(!watch.waits && Self.requests(desk).isEmpty)
    }

    /// A reconnect while the Environment held is not the server's word as it stands asks nothing: it waits, through a telling that
    /// leaves it so, until it is told current, then asks one, to the session it holds.
    @Test func aReconnectWaitsUntilTheEnvironmentIsCurrentThenAsksOne() async throws {
        let desk = StreamDesk(), stream = Stream()
        stream.current = false
        let (tickets, watch) = try await Self.watched(desk, stream: stream)
        let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        try #require(await waited { watch.waits }, "the ask never waited")
        watch.tell(Self.environment(.open), me: Self.grace)
        #expect(watch.waits && Self.requests(desk).isEmpty)
        stream.current = true
        watch.tell(nil, me: Self.grace)
        #expect(watch.waits && Self.requests(desk).isEmpty, "a store that holds no Environment tells nothing current")
        watch.tell(Self.environment(.open), me: Self.grace)
        let asked = try #require(await desk.asked.next())
        #expect(asked.line == Self.asks && String(decoding: asked.request.body ?? Data(), as: UTF8.self) == #"{"session":"tmpl-shell"}"#)
        asked.answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
        _ = try await asking.value
        #expect(!watch.waits && Self.requests(desk) == [Self.asks])
    }

    /// A reconnect that waited is refused, asking nothing, when what it is told current says the template stopped meanwhile.
    @Test func aReconnectThatWaitedIsRefusedWhenItIsToldTheTemplateStopped() async throws {
        let desk = StreamDesk(), stream = Stream()
        stream.current = false
        let (tickets, watch) = try await Self.watched(desk, stream: stream)
        let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        try #require(await waited { watch.waits }, "the ask never waited")
        stream.current = true
        watch.tell(Self.environment(.stopped, leftAt: Self.since), me: Self.grace)
        #expect(await ended(desk) { try await asking.value } == .refused(TemplateTickets.stopped))
        #expect(Self.requests(desk).isEmpty)
    }

    /// Told current, a template that stopped is never started by a reconnect nor by Open Again asked with no press: each is refused
    /// in the kit's words for it and asks nothing; told running again, a reconnect asks one.
    @Test func aStoppedTemplateIsNotStartedByAReconnect() async throws {
        let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk, told: Self.environment(.stopped, leftAt: Self.since))
        for request in [TicketRequest.attach(session: "tmpl-shell"), .open(project: "app", workspace: "-tmpl")] {
            #expect(await ended(desk) { try await tickets.ticket(for: request) } == .refused(TemplateTickets.stopped))
        }
        #expect(Self.requests(desk).isEmpty)
        watch.tell(Self.environment(.open), me: Self.grace)
        let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        try #require(await desk.asked.next()).answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
        _ = try await asking.value
        #expect(Self.requests(desk) == [Self.asks])
    }

    /// Told an edit that is not this person's to type in (someone else's, a verb under way on theirs, none, one they may no longer
    /// edit, or with no one signed in to the store), a reconnect is refused as the edit not theirs, and asks nothing.
    @Test func anEditNotTheirsToTypeInIsRefused() async throws {
        let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk)
        let told: [(ChannelEnvironment, String?)] = [
            (Self.environment(.open, by: Self.hedy), Self.grace), (Self.environment(.stopped, by: Self.hedy), Self.grace), (Self.environment(.saving), Self.grace),
            (Self.environment(nil), Self.grace), (Self.environment(.open, edits: false), Self.grace), (Self.environment(.open), nil),
        ]
        for (environment, me) in told {
            watch.tell(environment, me: me)
            #expect(await ended(desk) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) } == .refused(TemplateTickets.notEditing))
        }
        #expect(Self.requests(desk).isEmpty)
    }

    /// A press on a template that stopped lets exactly one ticket be asked for it, which starts it: the next ask on the same word
    /// is refused again.
    @Test func aPressOnAStoppedTemplateAsksExactlyOne() async throws {
        let stopped = Self.environment(.stopped, leftAt: Self.since)
        let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk, told: stopped)
        watch.press()
        watch.tell(stopped, me: Self.grace)
        let asking = Task { try await tickets.ticket(for: .open(project: "app", workspace: "-tmpl")) }
        let asked = try #require(await desk.asked.next())
        #expect(asked.line == Self.asks && String(decoding: asked.request.body ?? Data(), as: UTF8.self) == #"{"open":true}"#)
        asked.answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
        _ = try await asking.value
        #expect(await ended(desk) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) } == .refused(TemplateTickets.stopped))
        #expect(Self.requests(desk) == [Self.asks])
    }

    /// A press made while the Environment held is not the server's word (a stale "open" after a wake) is for the edit it was made
    /// on: told current that the same edit stopped, the press stands, and one ticket is asked for it; told current another edit,
    /// it is let go.
    @Test func aPressOnAWordNotYetCurrentStandsForTheSameEditOnceTheServersWordComes() async throws {
        let desk = StreamDesk(), stream = Stream()
        stream.current = false
        let (tickets, watch) = try await Self.watched(desk, stream: stream)
        watch.press()
        stream.current = true
        watch.tell(Self.environment(.stopped, leftAt: Self.since), me: Self.grace)
        let asking = Task { try await tickets.ticket(for: .open(project: "app", workspace: "-tmpl")) }
        try #require(await desk.asked.next()).answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
        _ = try await asking.value
        #expect(Self.requests(desk) == [Self.asks])

        stream.current = false
        watch.tell(Self.environment(.open), me: Self.grace)
        watch.press()
        stream.current = true
        watch.tell(Self.environment(.stopped, by: Self.hedy, leftAt: Self.since), me: Self.grace)
        watch.tell(Self.environment(.stopped, leftAt: Self.since), me: Self.grace)
        #expect(await ended(desk) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) } == .refused(TemplateTickets.stopped))
        #expect(Self.requests(desk) == [Self.asks], "a press for an edit the server's word did not tell is let go")
    }

    /// A press is for the stopped edit it was made on: once the Environment tells another (it ran and stopped again, or was left
    /// alone later), a reconnect is refused; and a press on an edit that runs, or is someone else's, lets nothing be asked of it
    /// stopped.
    @Test func aPressIsForTheStoppedEditItWasMadeOnAlone() async throws {
        let stopped = Self.environment(.stopped, leftAt: Self.since), later = Self.environment(.stopped, leftAt: Self.since.addingTimeInterval(7200))
        let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk, told: stopped)
        let refused = { #expect(await ended(desk) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) } == .refused(TemplateTickets.stopped)) }
        watch.press()
        watch.tell(later, me: Self.grace)
        await refused()
        watch.tell(stopped, me: Self.grace)
        watch.press()
        watch.tell(Self.environment(.open), me: Self.grace)
        watch.tell(stopped, me: Self.grace)
        await refused()
        watch.tell(Self.environment(.open), me: Self.grace)
        watch.press()
        watch.tell(stopped, me: Self.grace)
        await refused()
        watch.tell(Self.environment(.stopped, by: Self.hedy, leftAt: Self.since), me: Self.grace)
        watch.press()
        watch.tell(stopped, me: Self.grace)
        await refused()
        #expect(Self.requests(desk).isEmpty)
    }

    /// A press before a wake is for the stopped edit the read after it says too: one ticket is asked for it, and the next ask is
    /// refused; a read that says another stopped edit refuses the reconnect, the press being for the one it was made on.
    @Test func aPressLetsTheReadAfterAWakeStartThatEditOnce() async throws {
        let stopped = Self.environment(.stopped, leftAt: Self.since)
        let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk, told: stopped)
        watch.press()
        watch.reached()
        let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        try #require(await desk.asked.next()).answer(try Self.read("stopped", left: true))
        try #require(await desk.asked.next()).answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
        _ = try await asking.value
        #expect(await ended(desk) { try await tickets.ticket(for: .attach(session: "tmpl-shell")) } == .refused(TemplateTickets.stopped))
        #expect(Self.requests(desk) == [Self.reads, Self.asks])
        watch.press()
        watch.reached()
        let again = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        try #require(await desk.asked.next()).answer(try Self.read("stopped"))
        #expect(await ended(desk) { try await again.value } == .refused(TemplateTickets.stopped))
        #expect(Self.requests(desk) == [Self.reads, Self.asks, Self.reads])
    }

    /// Once the Mac woke or reached its network again, the store's word may be stale with nothing to say so: the Environment is
    /// read first and the ticket asked once it reads the edit this person's and running, two requests; the next reconnect asks its
    /// ticket alone.
    @Test func afterAWakeTheEnvironmentIsReadBeforeTheTicket() async throws {
        let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk)
        watch.reached()
        for expected in [[Self.reads, Self.asks], [Self.reads, Self.asks, Self.asks]] {
            let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
            if expected.count == 2 {
                let read = try #require(await desk.asked.next())
                #expect(read.line == Self.reads && Self.requests(desk) == [Self.reads], "nothing is asked until the read answers")
                read.answer(try Self.read("open"))
            }
            try #require(await desk.asked.next()).answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
            _ = try await asking.value
            #expect(Self.requests(desk) == expected)
        }
    }

    /// After a wake, held running, a read that says the template stopped, or the edit someone else's, refuses the reconnect: the
    /// one request is the read, which starts nothing. A read that fails is the reconnect's failure, and the next reads again.
    @Test func afterAWakeAReadThatSaysStoppedOrNotTheirsRefuses() async throws {
        for (answer, refusal) in [(try Self.read("stopped"), TemplateTickets.stopped), (try Self.read("open", by: Self.hedy), TemplateTickets.notEditing)] {
            let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk)
            watch.reached()
            let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
            try #require(await desk.asked.next()).answer(answer)
            #expect(await ended(desk) { try await asking.value } == .refused(refusal))
            #expect(Self.requests(desk) == [Self.reads])
        }
        let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk)
        watch.reached()
        let failing = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        try #require(await desk.asked.next()).reply(.failure(.unreachable("gone")))
        #expect(await ended(desk) { try await failing.value } == .unreachable("gone"))
        let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        try #require(await desk.asked.next()).answer(try Self.read("stopped"))
        #expect(await ended(desk) { try await asking.value } == .refused(TemplateTickets.stopped))
        #expect(Self.requests(desk) == [Self.reads, Self.reads])
    }

    /// A stop told while the Environment is being read after a wake refuses the reconnect, though the read, begun before it, says
    /// the template runs.
    @Test func aStopToldDuringTheReadRefuses() async throws {
        let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk)
        watch.reached()
        let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        let read = try #require(await desk.asked.next())
        watch.tell(Self.environment(.stopped, leftAt: Self.since), me: Self.grace)
        read.answer(try Self.read("open"))
        #expect(await ended(desk) { try await asking.value } == .refused(TemplateTickets.stopped))
        #expect(Self.requests(desk) == [Self.reads])
    }

    /// A wake while the Environment is being read is not answered by that read, which began before it: the next ask reads again.
    @Test func aWakeDuringAReadIsAnsweredByTheNextRead() async throws {
        let desk = StreamDesk(), (tickets, watch) = try await Self.watched(desk)
        watch.reached()
        for _ in 1 ... 2 {
            let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
            let read = try #require(await desk.asked.next())
            watch.reached()
            read.answer(try Self.read("open"))
            try #require(await desk.asked.next()).answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
            _ = try await asking.value
        }
        #expect(Self.requests(desk) == [Self.reads, Self.asks, Self.reads, Self.asks], "the wake during the first read was taken as read")
    }

    /// A wait let go, its task cancelled, ends and asks nothing.
    @Test func aWaitLetGoEndsAndAsksNothing() async throws {
        let desk = StreamDesk(), stream = Stream()
        stream.current = false
        let (tickets, watch) = try await Self.watched(desk, stream: stream)
        let asking = Task { try await tickets.ticket(for: .attach(session: "tmpl-shell")) }
        try #require(await waited { watch.waits }, "the ask never waited")
        asking.cancel()
        await #expect(throws: SailError.unsendable("The template let go of its terminal.")) { try await asking.value }
        #expect(await waited { !watch.waits } && Self.requests(desk).isEmpty)
    }

    /// The error an ask that makes no request ends with. A request it makes all the same is answered as not sent, so the ask ends
    /// with that and its test fails at once, where it would else wait for an answer no one gives.
    private func ended(_ desk: StreamDesk, _ ask: @escaping @Sendable () async throws -> TerminalTicket) async -> SailError? {
        let stray = Task { await desk.asked.next()?.reply(.failure(.unsendable("a request was made"))) }
        defer { stray.cancel() }
        do {
            _ = try await ask()
            return nil
        } catch {
            return error as? SailError
        }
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
