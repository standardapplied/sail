import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailTerminal
import SailTouchChat
import Testing
@testable import SailPhoneTerminals

/// A sign-in to a harness, asked from a row (WIRE.md 4u): one at a time by harness; its terminal held, started and shown where the
/// person's terminals are, called by its harness; refused in the server's words (the recorded refusals), or not answered, which asking
/// again may mend. The ticket is a credential: no test here names it or prints it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SignInTests {
    private static let signIn = CloudTerminalsModel.id(thread: TerminalsHub.signInPlace, session: "signin-00000001")

    /// A sign-in of Claude Code asked from People and agents and answered, its page shown where `still`.
    private func asked(_ bench: Bench, still: Bool = true) async -> (shown: [String], told: Int) {
        var shown: [String] = [], told = 0
        bench.hub.showsTerminal = { shown.append($0) }
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: nil, still: { still }) { told += 1 }
        _ = await Wait.until { bench.hub.standing(of: "claude-code", in: nil) == .open }
        return (shown, told)
    }

    @Test func aSignInIsAskedOnceItsTerminalHeldStartedAndShownAndTheRowTold() async throws {
        let (bench, _) = await Bench.make([])
        var shown: [String] = [], opened = 0
        bench.hub.showsTerminal = { shown.append($0) }
        bench.links.gated = true
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: nil, still: { true }) { opened += 1 }
        #expect(bench.hub.standing(of: "claude-code", in: nil) == .asking)
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: Bench.thread, still: { true }) { opened += 1 }
        #expect(await Wait.until { bench.links.waits == 1 })
        #expect(bench.links.signIns.count == 1, "one sign-in of a harness at a time, wherever it is asked")
        bench.links.answer(0, nil)
        #expect(await Wait.until { opened == 1 })
        #expect(shown == [Self.signIn] && bench.hub.standing(of: "claude-code", in: nil) == .open)
        #expect(bench.hub.standing(of: "claude-code", in: Bench.thread) == .open, "every place offers the way back to it")
        #expect(bench.hub.entries[Self.signIn] == .held && bench.hub.title(of: Self.signIn) == "Sign in to Claude Code")
        #expect(bench.links.link("signin-00000001")?.calls == ["start"])
        bench.hub.open(Self.signIn)
        #expect(bench.links.link("signin-00000001")?.calls == ["start", "shown:true"], "its page shows the session held, never attached again")
        #expect(bench.links.attached.isEmpty)
    }

    /// While a sign-in is open its row and note return to it: Open, never a second session.
    @Test func whileOneIsOpenAskingAgainReturnsToItAndOpensNoOther() async {
        let (bench, _) = await Bench.make([])
        _ = await asked(bench)
        var shown: [String] = [], opened = 0
        bench.hub.showsTerminal = { shown.append($0) }
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: Bench.thread, still: { true }) { opened += 1 }
        #expect(shown == [Self.signIn] && opened == 1 && bench.links.signIns.count == 1)
    }

    /// A late answer does not take the person from where they went: the sign-in is held, open, its row the way to it.
    @Test func aLateAnswerForAPlaceNoLongerShownOpensItButShowsNothing() async {
        let (bench, _) = await Bench.make([])
        let answer = await asked(bench, still: false)
        #expect(answer.shown.isEmpty && answer.told == 0)
        #expect(bench.hub.entries[Self.signIn] == .held && bench.hub.standing(of: "claude-code", in: nil) == .open)
    }

    @Test func aSignInFromANoteNamesItsThread() async {
        let (bench, _) = await Bench.make([])
        bench.hub.signIn(to: "codex", named: "Codex", thread: Bench.thread, still: { true }) {}
        #expect(await Wait.until { bench.hub.standing(of: "codex", in: Bench.thread) == .open })
        #expect(bench.links.signIns.map(\.thread) == [Bench.thread] && bench.links.signIns.map(\.harness) == ["codex"])
        #expect(bench.hub.entries[CloudTerminalsModel.id(thread: Bench.thread, session: "signin-00000001")] == .held)
    }

    @Test func aRefusalIsSaidWhereItWasAskedAndANoAnswerSaysSoAndEitherIsAskedAgain() async {
        let (bench, _) = await Bench.make([])
        var opened = 0
        let words = "Only the thread's owner opens its Terminal and Files."
        bench.links.refuse = .refused(Refusal(code: .known(.forbidden), message: words))
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: Bench.thread, still: { true }) { opened += 1 }
        #expect(await Wait.until { bench.hub.standing(of: "claude-code", in: Bench.thread) != .asking })
        #expect(bench.hub.standing(of: "claude-code", in: Bench.thread) == .refused(words))
        #expect(bench.hub.standing(of: "claude-code", in: nil) == nil, "People and agents asked nothing: it says nothing")
        #expect(bench.hub.standing(of: "claude-code", in: "another") == nil, "another thread's note says nothing")
        bench.links.refuse = .unreachable("The server did not answer.")
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: Bench.thread, still: { true }) { opened += 1 }
        #expect(bench.hub.standing(of: "claude-code", in: Bench.thread) == .asking, "a new ask clears what was said")
        #expect(await Wait.until { bench.hub.standing(of: "claude-code", in: Bench.thread) != .asking })
        if case .unanswered? = bench.hub.standing(of: "claude-code", in: Bench.thread) {} else { Issue.record("no answer is said as none") }
        bench.links.refuse = nil
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: Bench.thread, still: { true }) { opened += 1 }
        #expect(await Wait.until { opened == 1 })
        #expect(bench.hub.standing(of: "claude-code", in: Bench.thread) == .open && bench.links.signIns.count == 3)
    }

    /// What was refused goes once the agents' list says the person is signed in, and on sign-out.
    @Test func whatWasRefusedGoesOnceSignedInAndOnSignOut() async {
        let (bench, _) = await Bench.make([])
        bench.links.refuse = .refused(Refusal(code: .known(.forbidden), message: "No."))
        bench.hub.signIn(to: "codex", named: "Codex", thread: nil, still: { true }) {}
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: Bench.thread, still: { true }) {}
        #expect(await Wait.until { bench.hub.signInAsks.values.allSatisfy { $0 != .asking } && bench.hub.signInAsks.count == 2 })
        bench.hub.signedIn(CompanyAgents(agents: [
            CompanyAgent(id: "claude-code", name: "Claude Code", harness: "claude-code", asksFirst: true, channels: [], signedIn: true),
            CompanyAgent(id: "codex", name: "Codex", harness: "codex", asksFirst: true, channels: [], signedIn: false),
        ]))
        #expect(bench.hub.standing(of: "claude-code", in: Bench.thread) == nil && bench.hub.standing(of: "codex", in: nil) == .refused("No."))
        bench.hub.endAll()
        #expect(bench.hub.signInAsks.isEmpty)
    }

    /// An answer to a sign-in asked before the person signed out is dropped: one person's sign-in is never shown to the next.
    @Test func anAnswerAfterSignOutIsDroppedUnseen() async throws {
        let (bench, _) = await Bench.make([])
        var shown: [String] = []
        bench.hub.showsTerminal = { shown.append($0) }
        bench.links.gated = true
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: nil, still: { true }) {}
        #expect(await Wait.until { bench.links.waits == 1 })
        bench.hub.endAll()
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: nil, still: { true }) {}
        #expect(await Wait.until { bench.links.waits == 2 })
        bench.links.answer(0, nil)
        #expect(await Wait.until { bench.links.made["signin-00000001"]?.first?.calls.isEmpty == false }, "the late answer's link was never dealt with")
        let late = try #require(bench.links.made["signin-00000001"]?.first)
        #expect(late.calls == ["detach"] && shown.isEmpty, "let go unseen")
        #expect(bench.hub.standing(of: "claude-code", in: nil) == .asking, "the new person's ask still stands")
    }

    @Test func noOneSignedInAsksNothing() async {
        let (bench, _) = await Bench.make([], signedIn: false)
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: nil, still: { true }) {}
        #expect(bench.hub.standing(of: "claude-code", in: nil) == nil && bench.links.signIns.isEmpty)
    }

    // MARK: Away, lost, ended

    /// Signing in takes the person away: an open sign-in is kept past the app's absence and held alive for the time the system grants,
    /// given back as the app comes back or the time runs out; every other session is let go as before.
    @Test func anOpenSignInIsKeptAndHeldAliveWhileTheAppIsAway() async throws {
        let holds = Holds()
        let (bench, _) = await Bench.make(["a"], awayFor: .milliseconds(20), holds: holds)
        await bench.open("a")
        _ = await asked(bench)
        bench.hub.appLeftTheFront()
        #expect(holds.begun == 1)
        bench.hub.appLeftTheFront()
        #expect(holds.begun == 1, "one hold at a time")
        let shell = try #require(bench.links.link("a")), signIn = try #require(bench.links.link("signin-00000001"))
        #expect(await Wait.until { shell.calls.contains("detach") })
        #expect(!signIn.calls.contains("detach") && bench.hub.entries[Self.signIn] == .held, "the sign-in is kept")
        bench.hub.appCameBack()
        #expect(holds.ended == [1] && signIn.calls.contains("reconnect"))
        bench.hub.appLeftTheFront()
        holds.expire(2)
        #expect(holds.ended == [1, 2], "its time ran out: given back")
        bench.hub.memoryIsShort()
        #expect(!signIn.calls.contains("detach"), "nor let go when memory is short")
    }

    @Test func noSignInOpenHoldsNothingAway() async {
        let holds = Holds()
        let (bench, _) = await Bench.make(["a"], holds: holds)
        bench.hub.appLeftTheFront()
        #expect(holds.begun == 0)
    }

    /// A connection lost (a reconnect finding no ticket to the sign-in) is said lost, never ended: its page offers a sign-in afresh,
    /// the row no longer says it is open, and the page asks it again in its place.
    @Test func aLostSignInSaysSoAndIsAskedAfreshFromItsPage() async throws {
        let (bench, _) = await Bench.make([])
        _ = await asked(bench)
        let link = try #require(bench.links.link("signin-00000001"))
        link.phase(is: .ended(.ticketRefused(SignInTickets.lost)))
        #expect(await Wait.until { bench.hub.lostSignIns[Self.signIn] != nil })
        #expect(bench.hub.phase(of: Self.signIn) == .closed, "its page says it, not the connection's card")
        #expect(bench.hub.standing(of: "claude-code", in: nil) == nil, "Sign in again from the row")
        bench.hub.open(Self.signIn)
        #expect(bench.hub.entries[Self.signIn] == .held, "never said ended")
        var shown: [String] = []
        bench.hub.showsTerminal = { shown.append($0) }
        bench.links.nextSignIn = "signin-00000002"
        bench.hub.signInAgain(Self.signIn, still: { true })
        #expect(await Wait.until { shown == [CloudTerminalsModel.id(thread: TerminalsHub.signInPlace, session: "signin-00000002")] })
        #expect(bench.hub.lostSignIns.isEmpty && link.calls.contains("detach"))
    }

    /// The person ends a sign-in from its page: its session ended at the host through its own connection, gone from the hub, its page
    /// going back; one that ends by itself leaves once no page shows it.
    @Test func aSignInEndedFromItsPageOrByItselfLeavesTheHub() async throws {
        let (bench, _) = await Bench.make([])
        _ = await asked(bench)
        let link = try #require(bench.links.link("signin-00000001"))
        link.phase(is: .attached)
        _ = await Wait.until { bench.hub.phase(of: Self.signIn) == .live }
        #expect(await bench.hub.close(Self.signIn) == .closed)
        #expect(link.calls.contains("end") && link.calls.contains("detach"))
        #expect(bench.hub.over.contains(Self.signIn) && bench.hub.signIns.isEmpty && bench.hub.entries[Self.signIn] == nil)

        bench.links.nextSignIn = "signin-00000003"
        bench.hub.signIn(to: "codex", named: "Codex", thread: nil, still: { true }) {}
        let ended = CloudTerminalsModel.id(thread: TerminalsHub.signInPlace, session: "signin-00000003")
        #expect(await Wait.until { bench.hub.standing(of: "codex", in: nil) == .open })
        try #require(bench.links.link("signin-00000003")).phase(is: .ended(.ended("exited(0)")))
        #expect(await Wait.until { bench.hub.signIns.isEmpty && bench.hub.entries[ended] == nil }, "signed in: it leaves, no page showing it")
    }

    // MARK: The wire

    private func live(_ exchanges: [Exchange]) -> (LiveTerminalLinks, RecordedServer, Reach) {
        let server = RecordedServer(exchanges)
        let reach = Reach(handle: "sam", client: SailClient(transport: server, token: "t"))
        return (LiveTerminalLinks(current: { reach }), server, reach)
    }

    /// The recorded sign-in ticket, asked as the server recorded it (with no thread, and from a note with its thread): the session it
    /// names is opened, not yet started, which presenting the ticket waits for.
    @Test(arguments: [("agent-sign-in-ticket", nil, "signin-00000001"), ("agent-sign-in-ticket-thread", "00000000-0000-7000-8000-000000000067", "signin-00000002")])
    func theRecordedTicketIsAskedAsRecordedAndOpensItsSession(name: String, thread: String?, session: String) async throws {
        let exchange = try Exchange(name, in: "wire")
        let (links, server, reach) = live([exchange])
        let made = try await links.signIn(to: "claude-code", thread: thread, reach: reach)
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
        let sent = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? NSDictionary
        let recorded = try JSONSerialization.jsonObject(with: exchange.requestBody ?? Data()) as? NSDictionary
        #expect(sent == recorded)
        #expect(made.session == session)
        made.link.detach()
    }

    @Test(arguments: [
        ("refusal-agent-sign-in-not-owner", "claude-code", "00000000-0000-7000-8000-000000000067", "Only the thread's owner opens its Terminal and Files."),
        ("refusal-agent-sign-in-unknown", "unknown-agent", nil, "No agent named 'unknown-agent'."),
    ])
    func theRecordedRefusalsAreSaidInTheServersWords(name: String, harness: String, thread: String?, words: String) async throws {
        let (links, _, reach) = live([try Exchange(name, in: "wire")])
        let hub = TerminalsHub(links: links, reach: { reach }, holds: Holds())
        hub.signIn(to: harness, named: "Claude Code", thread: thread, still: { true }) {}
        #expect(await Wait.until { hub.standing(of: harness, in: thread) != .asking })
        #expect(hub.standing(of: harness, in: thread) == .refused(words))
    }

    /// A sign-in's ticket is presented once: a connection that dropped asks no other, as none reaches the sign-in open (WIRE.md 4u).
    @Test func aSignInsTicketIsPresentedOnceAndAReconnectIsToldToSignInAgain() async throws {
        let first = TerminalTicket(ticket: "t", address: "127.0.0.1:7900", expiresAt: .distantFuture)
        let tickets = SignInTickets(first)
        let given = try await tickets.ticket(for: .open(project: "acme", workspace: "try"))
        let same = given == first
        #expect(same, "the ticket it was opened with")
        await #expect(throws: SailError.refused(SignInTickets.lost)) { try await tickets.ticket(for: .attach(session: "signin-00000001")) }
    }
}
