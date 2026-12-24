import Foundation
import SailAPI
import SailKitTestSupport
import Testing
@testable import SailPhoneTerminals
@testable import SailTouchChat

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

    @Test func aCodeWhoseSendingWasNotConfirmedIsReadAgainBeforeItIsSentAgain() async throws {
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        try await server.answer(.post, "/v1/agents/claude-code/sign-in/\(Self.claudeFlow)/code", .status(504))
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
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        let signIns = model(server)
        signIns.start("claude-code", named: "Claude Code", thread: nil, host: .app)
        await signIns.settle()
        signIns.type("badcode#badstate", in: "claude-code")
        signIns.submit("claude-code")
        await signIns.settle()
        let words = try #require(ended(signIns))
        #expect(words.hasPrefix("Couldn't log in: That code wasn't accepted."))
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
        let said = String(describing: try #require(signIns.flow(of: "codex"))) + String(reflecting: try #require(signIns.flow(of: "codex")))
        #expect(said.contains("approving"))
        #expect(!said.contains("KELM") && !said.contains("https") && !said.contains("sflow"), "no credential in what a flow says of itself")
    }

    // MARK: The one door

    @Test func onlyAHarnessTheServerDrivesIsSignedInToOnASheet() async throws {
        let (bench, _) = await Bench.make([])
        let server = try GuidedServer()
        try await server.answer(.post, "/v1/agents/claude-code/sign-in", .golden("agent-sign-in-start-claude"))
        let flows: [String: Open<CompanyAgent.SignInFlow>] = [
            "claude-code": .known(.pasteCode), "codex": .known(.deviceCode), "agy": .known(.terminal), "future": .unknown("qr_code"),
        ]
        let doors = SignInDoors(terminals: bench.hub, guided: model(server)) { flows[$0] }
        #expect(doors.guides("claude-code") && doors.guides("codex"))
        #expect(!doors.guides("agy") && !doors.guides("future") && !doors.guides("unlisted"))

        doors.signIn(to: "claude-code", named: "Claude Code", thread: nil, host: .app, still: { true }) {}
        #expect(doors.guided?.shown?.harness == "claude-code" && bench.links.signIns.isEmpty, "a sheet, never a terminal")
        #expect(doors.standing(of: "claude-code", in: nil) == .open)
        for harness in ["agy", "future", "unlisted"] {
            doors.signIn(to: harness, named: harness, thread: nil, host: .app, still: { true }) {}
            #expect(await Wait.until { bench.links.signIns.last?.harness == harness }, "a terminal for \(harness)")
        }
        #expect(doors.guided?.flow(of: "agy") == nil && doors.guided?.flow(of: "future") == nil)
        await doors.guided?.settle()
    }
}

/// The server as a test plays it for sign-ins: each request, by its method and path, answered in order with what the test queued,
/// a recorded golden at its status (or another status; `wire/`, else `wire-next/`, where the reattach's refusals stay), a failure, or a golden held until the test lets it go. It keeps what was
/// asked; a code sent is kept apart and its route named "POST code", so nothing that prints the routes prints it.
actor GuidedServer: Transport {
    enum Reply: Sendable {
        case golden(String, status: Int? = nil)
        case held(String, status: Int? = nil)
        case status(Int)
        case fail(SailError)
    }

    private var replies: [String: [Reply]] = [:]
    private(set) var sent: [String] = []
    private(set) var codes: [String] = []
    private(set) var reads = 0
    private var held: [CheckedContinuation<Void, Never>] = []

    init() throws {}

    var waiting: Int {
        held.count
    }

    func answer(_ method: HTTPMethod, _ path: String, _ reply: Reply) throws {
        replies["\(method.rawValue) \(path)", default: []].append(reply)
    }

    /// Whether what `condition` asks of the server holds within five seconds.
    func until(_ condition: @Sendable (isolated GuidedServer) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(self) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    func release() {
        for wait in held { wait.resume() }
        held = []
    }

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let route = "\(request.method.rawValue) \(request.path)"
        if request.path.hasSuffix("/code") {
            sent.append("POST code")
            let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
            codes.append(body?["code"] ?? "")
        } else {
            sent.append(route)
        }
        if request.method == .get { reads += 1 }
        guard var queue = replies[route], !queue.isEmpty else { throw .unreachable("no answer queued") }
        let reply = queue.removeFirst()
        replies[route] = queue
        switch reply {
        case let .golden(name, status):
            return try Self.response(name, status: status)
        case let .held(name, status):
            await withCheckedContinuation { (wait: CheckedContinuation<Void, Never>) in held.append(wait) }
            return try Self.response(name, status: status)
        case let .status(status):
            return HTTPResponse(status: status, body: Data())
        case let .fail(error):
            throw error
        }
    }

    func open(_: HTTPRequest) throws(SailError) -> HTTPStream {
        throw .unreachable("no stream")
    }

    private static func response(_ name: String, status: Int?) throws(SailError) -> HTTPResponse {
        do {
            let exchange = try (try? Exchange(name, in: "wire")) ?? Exchange(name, in: "wire-next")
            return HTTPResponse(status: status ?? exchange.status, headers: exchange.headers, body: exchange.body)
        } catch {
            throw .unreachable("no golden \(name)")
        }
    }
}
