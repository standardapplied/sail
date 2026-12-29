import Foundation
import Observation
import SailAPI
import SailKitTestSupport
import Testing
@testable import SailPanels

/// A sign-in the server drives (WIRE.md 4zk), as the app holds it apart from its sheet: started, its code pasted and refused in the
/// server's words with the field kept, sent and done; a code entered on the page and asked about only while its sheet shows and the
/// app is in front; read again as the app comes back; cancelled as its sheet goes; an answer that lands late changing nothing; a
/// code whose sending was not confirmed read again before it is sent again; its time running out; and forgotten at sign-out. The
/// server's answers are its recorded ones. The page, the codes and the flow's id are credentials: no assertion here prints one.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct GuidedSignInTests {
    private static let claudeFlow = "sflow_00000000000000000000000000000001"
    private static let codexFlow = "sflow_00000000000000000000000000000003"

    private func model(_ server: GuidedServer, now: @escaping @MainActor () -> Date = { Date(timeIntervalSince1970: 0) }) -> GuidedSignIns {
        let client = SailClient(transport: server, token: "t")
        return GuidedSignIns(client: { client }, now: now)
    }

    private func paste(_ signIns: GuidedSignIns, _ harness: String = "claude-code") -> GuidedFlow.Paste? {
        if case let .pasting(paste)? = signIns.flow(of: harness)?.stage { paste } else { nil }
    }

    private func ended(_ signIns: GuidedSignIns, _ harness: String = "claude-code") -> String? {
        if case let .ended(words)? = signIns.flow(of: harness)?.stage { words } else { nil }
    }

    @Test func aCodeIsPastedRefusedWithTheFieldKeptThenTakenAndTheSheetGoes() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .golden("refusal-agent-sign-in-code-malformed"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .golden("agent-sign-in-code-completed"))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        #expect(signIns.shown == GuidedShown(harness: "claude-code", host: .app))
        #expect(signIns.flow(of: "claude-code")?.stage == .starting)
        await signIns.settle()
        let first = try #require(paste(signIns))
        #expect(first.codeHint?.contains("#") == true && first.said == nil && signIns.flow(of: "claude-code")?.url != nil)
        #expect(signIns.flow(of: "claude-code")?.opened == false)
        #expect(!signIns.sends("claude-code"), "nothing typed, nothing to send")

        signIns.openedPage(of: "claude-code")
        signIns.type("missing-hash", in: "claude-code")
        signIns.submit("claude-code")
        #expect(paste(signIns)?.sending == true)
        await signIns.settle()
        let refused = try #require(paste(signIns))
        #expect(refused.said == .refused("That doesn't look like the full code. Copy all of it, including the # in the middle."))
        #expect(signIns.flow(of: "claude-code")?.code == "missing-hash", "the field keeps what was typed")
        #expect(signIns.flow(of: "claude-code")?.opened == true)

        signIns.type("validcode#validstate", in: "claude-code")
        #expect(paste(signIns)?.said == nil, "typing again lets the refusal go")
        signIns.submit("claude-code")
        await signIns.settle()
        #expect(signIns.flow(of: "claude-code") == nil && signIns.shown == nil, "done: forgotten, and the sheet goes by itself")
        #expect(signIns.finished == 1, "a sign-in done is counted, once")
        let sent = await server.sent
        #expect(sent == ["POST /v1/agents/claude-code/sign-in", "POST code", "POST code"])
        #expect(await server.codes.elementsEqual(["missing-hash", "validcode#validstate"]), "each code sent once, as typed")
    }

    @Test func aStartTheServerFindsDoneClosesAtOnce() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-code-completed", status: 200))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        #expect(signIns.shown == nil && signIns.flows.isEmpty)
    }

    @Test func aCodeEnteredOnThePageIsAskedAboutOnlyWhileShownAndInFrontAndOnceAsTheAppComesBack() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        for _ in 0 ..< 3 { try await server.answer(.get, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-status")) }
        try await server.answer(.get, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-code-completed", status: 200))
        let signIns = model(server)
        signIns.start("codex", named: "Codex CLI", thread: nil, host: SignInHost("people"))
        #expect(!signIns.polls, "nothing to ask about while its page is on its way")
        await signIns.settle()
        guard case let .approving(device)? = signIns.flow(of: "codex")?.stage else {
            Issue.record("no code to enter")
            return
        }
        #expect(device.userCode == "KELM-Y7DXM" && device.hint != nil)
        #expect(signIns.polls)

        signIns.tick()
        #expect(!signIns.polls, "one read at a time")
        signIns.tick()
        await signIns.settle()
        #expect(await server.reads == 1)

        signIns.front(false)
        #expect(!signIns.polls, "never in the background")
        signIns.tick()
        await signIns.settle()
        #expect(await server.reads == 1)

        signIns.front(true)
        await signIns.settle()
        #expect(await server.reads == 2, "read once, at once, as the app comes back")
        #expect(signIns.polls)

        signIns.tick()
        await signIns.settle()
        signIns.tick()
        await signIns.settle()
        #expect(await server.reads == 4)
        #expect(signIns.flows.isEmpty && signIns.shown == nil, "approved: the sheet goes")
        signIns.tick()
        await signIns.settle()
        #expect(await server.reads == 4, "no sheet, nothing asked")
    }

    @Test func comingBackReadsTheFlowAndSaysWhereItStands() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.get, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)", .golden("refusal-agent-sign-in-session-gone", status: 404))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.openedPage(of: "claude-code")
        signIns.front(false)
        #expect(signIns.flow(of: "claude-code") != nil, "going to the browser keeps it")
        signIns.front(true)
        await signIns.settle()
        #expect(ended(signIns) == GuidedSignInWords.gone)
        #expect(signIns.shown != nil, "the sheet stays, saying so, with a sign-in afresh")
        #expect(signIns.flow(of: "claude-code")?.url == nil && signIns.flow(of: "claude-code")?.code.isEmpty == true)
    }

    @Test func puttingTheSheetAwayCancelsTheFlowAtTheServer() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.delete, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-cancelled"))
        let signIns = model(server)
        signIns.start("codex", named: "Codex CLI", thread: nil, host: .app)
        await signIns.settle()
        signIns.leave("codex")
        #expect(signIns.flows.isEmpty && signIns.shown == nil)
        #expect(signIns.finished == 0, "a sign-in left is not one done")
        await signIns.settle()
        #expect(await server.sent == ["POST /v1/agents/codex/sign-in", "DELETE /v1/agents/codex/sign-in/\(Self.codexFlow)"])
    }

    @Test func aStartAnsweredAfterTheSheetWentShowsNothingAndIsCancelled() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .held("agent-sign-in-start-codex"))
        try await server.answer(.delete, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-cancelled"))
        let signIns = model(server)
        signIns.start("codex", named: "Codex CLI", thread: nil, host: .app)
        #expect(await server.until { $0.waiting == 1 })
        signIns.leave("codex")
        #expect(await server.sent == ["POST /v1/agents/codex/sign-in"], "nothing to cancel before the server names it")
        await server.release()
        await signIns.settle()
        #expect(signIns.flows.isEmpty && signIns.shown == nil, "the late answer shows nothing")
        #expect(await server.sent.last == "DELETE /v1/agents/codex/sign-in/\(Self.codexFlow)", "the flow it opened is cancelled")
    }

    @Test func aReadAnsweredAfterTheSheetWentChangesNothingAndCancelsNothingMore() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.get, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .held("agent-sign-in-code-completed", status: 200))
        try await server.answer(.delete, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-cancelled"))
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        let signIns = model(server)
        signIns.start("codex", named: "Codex CLI", thread: nil, host: .app)
        await signIns.settle()
        signIns.tick()
        #expect(await server.until { $0.waiting == 1 })
        signIns.leave("codex")
        _ = await server.until { $0.sent.count == 3 }
        signIns.start("codex", named: "Codex CLI", thread: nil, host: .app)
        _ = await server.until { $0.sent.count == 4 }
        await server.release()
        await signIns.settle()
        #expect(signIns.shown != nil, "the old read's done does not close the new sheet")
        if case .approving? = signIns.flow(of: "codex")?.stage {} else { Issue.record("the new flow stands where its own start put it") }
        #expect(await server.sent.filter { $0.hasPrefix("DELETE") }.count == 1)
    }

    /// An older server's answer to a code the harness did not check in time (`503 terminal_unavailable` in words, before P8's
    /// `504 sign_in_timed_out`), and a bare `504`, as a proxy in front of it answers: both said unconfirmed in Sail's words.
    nonisolated static let timeouts: [GuidedServer.Reply] = [
        .refusal(503, "terminal_unavailable", "Timed out waiting for Claude Code to verify the code. Try again."), .status(504),
    ]

    @Test(arguments: timeouts)
    func aCodeWhoseSendingWasNotConfirmedIsReadAgainBeforeItIsSentAgain(timeout: GuidedServer.Reply) async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", timeout)
        try await server.answer(.get, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)", .golden("agent-sign-in-start-claude", status: 200))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .golden("agent-sign-in-code-completed"))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("validcode#validstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        #expect(paste(signIns)?.said == .unconfirmed)
        #expect(!signIns.sends("claude-code"), "never sent again by itself, nor by Submit")
        signIns.submit("claude-code")
        await signIns.settle()
        #expect(await server.sent == ["POST /v1/agents/claude-code/sign-in", "POST code"])
        signIns.tryAgain("claude-code")
        await signIns.settle()
        #expect(await server.sent == ["POST /v1/agents/claude-code/sign-in", "POST code", "GET /v1/agents/claude-code/sign-in/\(Self.claudeFlow)", "POST code"])
        #expect(signIns.flows.isEmpty && signIns.shown == nil)
    }

    @Test func aReadAfterAnUnconfirmedSendingThatFindsItDoneSendsNothingMore() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .fail(.unreachable("the network dropped")))
        try await server.answer(.get, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)", .golden("agent-sign-in-code-completed", status: 200))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("validcode#validstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        signIns.tryAgain("claude-code")
        await signIns.settle()
        #expect(signIns.flows.isEmpty && signIns.shown == nil)
        #expect(await server.sent.filter { $0 == "POST code" }.count == 1)
    }

    @Test func aCodeTheHarnessRefusedEndsTheSignInAndStartAgainAsksAfresh() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .golden("refusal-agent-sign-in-code-refused"))
        try await server.answer(.get, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)", .over("failed", Self.refusedWords))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("badcode#badstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        #expect(ended(signIns) == Self.refusedWords, "the flow read first, then over in the server's words")
        #expect(await server.sent.contains("GET /v1/agents/claude-code/sign-in/\(Self.claudeFlow)"))
        #expect(signIns.flow(of: "claude-code")?.code.isEmpty == true, "the code is let go")
        signIns.startAgain("claude-code")
        #expect(signIns.flow(of: "claude-code")?.stage == .starting)
        await signIns.settle()
        #expect(paste(signIns) != nil)
    }

    @Test func itsTimeRunningOutIsReadAgainAndSaidExpiredWhereTheServerCannotBeAsked() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.get, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)", .fail(.unreachable("the network dropped")))
        var now = try #require(ISO8601DateFormatter().date(from: "2026-11-27T09:14:00Z"))
        let signIns = model(server, now: { now })
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        #expect(signIns.endsAt != nil)
        signIns.expiryPassed()
        await signIns.settle()
        #expect(await server.reads == 0, "not yet")
        now = now.addingTimeInterval(61)
        signIns.expiryPassed()
        await signIns.settle()
        #expect(await server.reads == 1)
        #expect(ended(signIns) == GuidedSignInWords.expired && signIns.endsAt == nil)
    }

    @Test func anExpiredFlowSaysTheServersWords() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .golden("refusal-agent-sign-in-expired"))
        try await server.answer(.get, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)", .over("expired", "This sign-in expired after 15 minutes. Start a new sign-in."))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("latecode#latestate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        #expect(ended(signIns) == "This sign-in expired after 15 minutes. Start a new sign-in.")
    }

    @Test func signingOutForgetsEveryFlowAndDropsWhatIsOnItsWay() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .held("agent-sign-in-start-claude"))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        #expect(await server.until { $0.waiting == 1 })
        signIns.endAll()
        #expect(signIns.flows.isEmpty && signIns.shown == nil)
        await server.release()
        await signIns.settle()
        #expect(signIns.flows.isEmpty && signIns.shown == nil)
        #expect(await server.sent == ["POST /v1/agents/claude-code/sign-in"], "nothing cancelled for the person signed out")
    }

    @Test func signInPressedAgainShowsTheSameFlow() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        let signIns = model(server)
        signIns.start("codex", named: "Codex CLI", thread: nil, host: .app)
        await signIns.settle()
        signIns.start("codex", named: "Codex CLI", thread: "t", host: SignInHost("people"))
        await signIns.settle()
        #expect(await server.sent == ["POST /v1/agents/codex/sign-in"])
        #expect(signIns.shown == GuidedShown(harness: "codex", host: SignInHost("people")))
    }

    @Test func aFlowSaysWhereItStandsAndNoneOfItsCredentials() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        let signIns = model(server)
        signIns.start("codex", named: "Codex CLI", thread: nil, host: .app)
        await signIns.settle()
        let flow = try #require(signIns.flow(of: "codex"))
        var dumped = ""
        dump(flow, to: &dumped)
        dump(flow.stage, to: &dumped)
        let parts = String(describing: flow.stage) + String(reflecting: flow.stage) + Mirror(reflecting: flow.stage).children.map { "\($0.value)" }.joined()
        let said = String(describing: flow) + String(reflecting: flow) + dumped + parts
        #expect(said.contains("approving"))
        #expect(!said.contains("KELM") && !said.contains("https") && !said.contains("sflow"), "no credential in what a flow says of itself")
    }

    static let refusedWords = "Couldn't log in: That code wasn't accepted. It may be incomplete, expired, already used, or from an earlier sign-in attempt. Sign in again to get a new code."

    /// An older server's `409 conflict` "already being verified" (before P8's `sign_in_busy`): not an error to show; the flow is read
    /// at once, and then until it says how the code went.
    @Test func aCodeAlreadyBeingCheckedIsReadUntilTheFlowSaysHowItWent() async throws {
        let server = try GuidedServer()
        let read = "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)"
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, read + "/code", .refusal(409, "conflict", "A code is already being verified for this sign-in."))
        try await server.answer(.get, read, .golden("agent-sign-in-start-claude", status: 200))
        try await server.answer(.get, read, .golden("agent-sign-in-code-completed", status: 200))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("validcode#validstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        #expect(paste(signIns)?.said == .checking && paste(signIns)?.busy == true, "checking, no error")
        #expect(signIns.polls && !signIns.sends("claude-code"))
        signIns.tick()
        await signIns.settle()
        #expect(signIns.flows.isEmpty && signIns.shown == nil)
        #expect(await server.sent.filter { $0 == "POST code" }.count == 1)
    }

    /// `409 sign_in_busy` (`wire/refusal-agent-sign-in-code-busy`): the server is still verifying a code of the flow. Said checking,
    /// nothing sent again and nothing read at once; read as the sheet's clock ticks, only while the app is in front; still asked for
    /// a code meanwhile, it stays checking, never said failed or unconfirmed, until the server says it is done.
    @Test func aCodeTheServerIsStillVerifyingIsCheckingUntilItIsDoneAndNeverSaidFailed() async throws {
        let server = try GuidedServer()
        let read = "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)"
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, read + "/code", .golden("refusal-agent-sign-in-code-busy"))
        try await server.answer(.get, read, .golden("agent-sign-in-start-claude", status: 200))
        try await server.answer(.get, read, .golden("agent-sign-in-code-completed", status: 200))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("validcode#validstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        #expect(paste(signIns)?.said == .checking && paste(signIns)?.busy == true, "checking, no error")
        #expect(await server.reads == 0, "no read at once: the clock asks")
        #expect(signIns.polls && !signIns.sends("claude-code"))
        signIns.front(false)
        #expect(!signIns.polls)
        signIns.tick()
        await signIns.settle()
        #expect(await server.reads == 0, "never asked in the background")
        signIns.front(true)
        await signIns.settle()
        #expect(await server.reads == 1, "read as the app comes back")
        #expect(paste(signIns)?.said == .checking && ended(signIns) == nil, "still asked for a code: still checking, never failed")
        signIns.tick()
        await signIns.settle()
        #expect(signIns.flows.isEmpty && signIns.shown == nil, "done: the sheet goes")
        #expect(await server.sent.filter { $0 == "POST code" }.count == 1, "never sent again")
    }

    /// `504 sign_in_timed_out` (`wire/refusal-agent-sign-in-code-timed-out`): unconfirmed in the server's own words; Try again reads
    /// the flow before it sends the code again, and the words go with the next sending.
    @Test func aCodeTheHarnessWasSlowToVerifyIsUnconfirmedInTheServersWordsAndReadFirst() async throws {
        let server = try GuidedServer()
        let read = "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)"
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, read + "/code", .golden("refusal-agent-sign-in-code-timed-out"))
        try await server.answer(.get, read, .golden("agent-sign-in-start-claude", status: 200))
        try await server.answer(.post, read + "/code", .held("agent-sign-in-code-completed"))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("validcode#validstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        #expect(paste(signIns)?.said == .unconfirmed && !signIns.polls && !signIns.sends("claude-code"))
        #expect(paste(signIns)?.unconfirmedWords == "Timed out waiting for Claude Code to verify the code. Try again.")
        signIns.tryAgain("claude-code")
        #expect(await server.until { $0.waiting == 1 })
        #expect(await server.sent == ["POST /v1/agents/claude-code/sign-in", "POST code", "GET \(read)", "POST code"], "read before sent again")
        #expect(paste(signIns)?.sending == true && paste(signIns)?.why == nil, "the server's words go with the next sending")
        await server.release()
        await signIns.settle()
        #expect(signIns.flows.isEmpty)
    }

    /// Typing a code, a read on its way and its answer change nothing a row reads (``GuidedSignIns/held``), on every platform; a
    /// sign-in held or let go does.
    @Test func typingACodeOrAskingAboutItTellsNoRow() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.get, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-status"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.delete, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-cancelled"))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        signIns.start("codex", named: "Codex", thread: nil, host: .app)
        await signIns.settle()
        let told = Told()
        withObservationTracking {
            _ = signIns.held
            _ = signIns.holds("codex")
        } onChange: { told.tell() }
        signIns.type("abc", in: "claude-code")
        signIns.tick()
        await signIns.settle()
        #expect(told.count == 0, "typing and a read tell no row")
        signIns.leave("codex")
        #expect(told.count == 1, "let go: a row is told")
        await signIns.settle()
    }

    @Test func aCodeStillAskedForAfterItsChecksIsSaidUnconfirmed() async throws {
        let server = try GuidedServer()
        let read = "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)"
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, read + "/code", .refusal(409, "conflict", "A code is already being verified for this sign-in."))
        for _ in 0 ..< GuidedSignIns.checksBeforeAsking { try await server.answer(.get, read, .golden("agent-sign-in-start-claude", status: 200)) }
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("validcode#validstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        for _ in 1 ..< GuidedSignIns.checksBeforeAsking {
            signIns.tick()
            await signIns.settle()
        }
        #expect(paste(signIns)?.said == .unconfirmed && !signIns.polls)
        #expect(await server.reads == GuidedSignIns.checksBeforeAsking)
    }

    @Test func aLateReadNeverRevivesAFlowEndedMeanwhile() async throws {
        let server = try GuidedServer()
        let read = "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)"
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.get, read, .held("agent-sign-in-start-claude", status: 200))
        try await server.answer(.post, read + "/code", .golden("refusal-agent-sign-in-session-gone", status: 404))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.front(false)
        signIns.front(true)
        #expect(await server.until { $0.waiting == 1 })
        signIns.type("validcode#validstate", in: "claude-code")
        signIns.submit("claude-code")
        _ = await server.until { $0.sent.count == 3 }
        _ = await Support.until { ended(signIns) != nil }
        await server.release()
        await signIns.settle()
        #expect(ended(signIns) == GuidedSignInWords.gone, "still over")
        #expect(!signIns.sends("claude-code"))
    }

    @Test func theAgentsListSayingSignedInClosesTheSheetAndAGoneFlowThenIsDone() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.get, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)", .golden("refusal-agent-sign-in-session-gone", status: 404))
        var signedIn: Set<String> = []
        let client = SailClient(transport: server, token: "t")
        let signIns = GuidedSignIns(client: { client }, signedIn: { signedIn.contains($0) })
        signIns.start("codex", named: "Codex CLI", thread: nil, host: .app)
        await signIns.settle()
        signIns.signedIn(to: "codex")
        #expect(signIns.flows.isEmpty && signIns.shown == nil, "agent_auth.changed: done")
        #expect(signIns.finished == 1)
        signIns.signedIn(to: "codex")
        #expect(signIns.finished == 1, "said again with no sign-in held, nothing is counted")
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signedIn.insert("claude-code")
        signIns.front(false)
        signIns.front(true)
        await signIns.settle()
        #expect(signIns.flows.isEmpty && signIns.shown == nil, "gone while signed in: done, not ended")
        #expect(signIns.finished == 2)
        #expect(await server.sent.allSatisfy { !$0.hasPrefix("DELETE") })
    }

    @Test func aPageButHttpsIsNeverOfferedAndTheFlowIsCancelled() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .page("javascript:alert(1)"))
        try await server.answer(.delete, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)", .golden("agent-sign-in-cancelled"))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        #expect(ended(signIns) == GuidedSignInWords.unopenable && signIns.flow(of: "claude-code")?.url == nil)
        #expect(await server.sent.last == "DELETE /v1/agents/claude-code/sign-in/\(Self.claudeFlow)")
    }

    @Test func nothingIsMarkedBusyWhereNoRequestCouldGo() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .status(504))
        var reachable = true
        let client = SailClient(transport: server, token: "t")
        let signIns = GuidedSignIns(client: { reachable ? client : nil })
        signIns.start("codex", named: "Codex CLI", thread: nil, host: .app)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("validcode#validstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        reachable = false
        signIns.tryAgain("claude-code")
        #expect(paste(signIns)?.sending == false && paste(signIns)?.said == .unconfirmed)
        signIns.start("codex", named: "Codex CLI", thread: nil, host: .app)
        signIns.tick()
        #expect(signIns.polls, "no read marked on its way")
        reachable = true
        signIns.leave("claude-code")
        await signIns.settle()
        let sent = await server.sent.count
        reachable = false
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        #expect(signIns.flow(of: "claude-code") == nil && signIns.shown?.harness == "codex", "no flow held, no sheet, where nothing was sent")
        #expect(await server.sent.count == sent)
    }

    @Test func aSheetThatWentWithoutBeingPutAwayLeavesItsFlow() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/codex/sign-in", .golden("agent-sign-in-start-codex"))
        try await server.answer(.delete, "/v1/agents/codex/sign-in/\(Self.codexFlow)", .golden("agent-sign-in-cancelled"))
        let signIns = model(server)
        let people = SignInHost("people")
        signIns.start("codex", named: "Codex CLI", thread: nil, host: people)
        await signIns.settle()
        signIns.disappeared("codex", from: .app)
        #expect(signIns.flow(of: "codex") != nil, "another host's sheet: nothing")
        signIns.disappeared("codex", from: people)
        await signIns.settle()
        #expect(signIns.flows.isEmpty && signIns.shown == nil)
        #expect(await server.sent.last == "DELETE /v1/agents/codex/sign-in/\(Self.codexFlow)")
    }
}

/// Counts the times what a row reads was told it changed.
@MainActor
final class Told {
    private(set) var count = 0

    nonisolated func tell() {
        MainActor.assumeIsolated { count += 1 }
    }
}
