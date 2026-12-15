import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The exchanges the server still records whose routes this client no longer calls: the workspaces, projects-as-pages,
/// project templates, sessions and session chat the app had before channels were its one shell, and the rooms, specs,
/// messages, attention and change feed only the iPhone app read. Their goldens stay, recorded by the server's own tests,
/// until the server's routes go.
let exchangesOfRoutesGone: Set<String> = [
    "attention",
    "board-rooms",
    "board-specs",
    "changes",
    "chat-ended",
    "chat-items",
    "chat-items-after",
    "chat-items-answered",
    "chat-items-attached",
    "chat-items-ended",
    "chat-items-listed-ended",
    "chat-items-listed-error",
    "chat-items-listed-needs-you",
    "chat-items-listed-working",
    "chat-items-listed-your-turn",
    "chat-items-model",
    "chat-items-self-started",
    "chat-items-sent-again",
    "chat-message-again",
    "chat-message-attached",
    "chat-message-queued",
    "chat-message-sent",
    "chat-message-sent-again",
    "chat-message-sent-as",
    "chat-mode-kept",
    "chat-mode-set",
    "chat-model-set",
    "chat-not-stopping",
    "chat-opened",
    "chat-opened-on-model",
    "chat-plan-approved",
    "chat-question-answered",
    "chat-request-allowed",
    "chat-request-allowed-always",
    "chat-request-denied",
    "chat-stopping",
    "message-posted",
    "message-reply",
    "messages",
    "preferences",
    "preferences-set",
    "project-created",
    "project-definition",
    "projects",
    "projects-none",
    "refusal-bad-request",
    "refusal-chat-after-invalid",
    "refusal-chat-always-not-offered",
    "refusal-chat-always-not-offered-redirect",
    "refusal-chat-answer-ended",
    "refusal-chat-answer-invalid",
    "refusal-chat-answer-not-a-choice",
    "refusal-chat-answer-not-taken",
    "refusal-chat-attachment-not-uploaded",
    "refusal-chat-client-id-invalid",
    "refusal-chat-client-id-taken",
    "refusal-chat-end-not-found",
    "refusal-chat-ended",
    "refusal-chat-inside-invalid",
    "refusal-chat-interrupt-not-yours",
    "refusal-chat-invalid-id",
    "refusal-chat-launch-failed",
    "refusal-chat-login-not-stored",
    "refusal-chat-message-not-found",
    "refusal-chat-mode-not-a-chat-mode",
    "refusal-chat-mode-not-offered",
    "refusal-chat-mode-not-yours",
    "refusal-chat-mode-turn-open",
    "refusal-chat-model-not-listed",
    "refusal-chat-not-found",
    "refusal-chat-not-your-workspace",
    "refusal-chat-request-answered",
    "refusal-chat-request-not-found",
    "refusal-chat-request-not-yours",
    "refusal-chat-request-withdrawn",
    "refusal-conflict-thread-computer-start",
    "refusal-conflict-workspace-exists",
    "refusal-forbidden-not-assignee",
    "refusal-forbidden-not-assignee-agents",
    "refusal-invalid-request-preferences-field",
    "refusal-invalid-request-preferences-value",
    "refusal-project-name-invalid",
    "refusal-project-name-taken",
    "refusal-project-repos-same-path",
    "refusal-project-section-repos-same-path",
    "refusal-read-only-credential",
    "refusal-read-only-credential-workspace",
    "refusal-resync-required",
    "refusal-room-not-found",
    "refusal-spec-not-found",
    "refusal-template-2d-login-not-stored",
    "refusal-template-2d-no-resources",
    "refusal-template-2d-runner-not-ready",
    "refusal-template-admin-only",
    "refusal-template-node",
    "refusal-template-read-only",
    "refusal-workspace-holds-work",
    "room",
    "room-bare",
    "rooms",
    "spec",
    "spec-bare",
    "specs",
    "template-2c-missing",
    "template-2d-missing",
    "template-2e-building",
    "template-2f-building",
    "template-2f-joined",
    "template-2g-built",
    "template-2g-current",
    "template-2h-cut-pending",
    "template-2h-failed",
    "template-2h-interrupted",
    "workspace-agents",
    "workspace-agents-dock",
    "workspace-agents-dock-antigravity",
    "workspace-agents-dock-no-login",
    "workspace-agents-dock-no-terminal-door",
    "workspace-agents-dock-not-installed",
    "workspace-agents-dock-quick",
    "workspace-agents-dock-signed-in",
    "workspace-agents-dock-signed-out",
    "workspace-agents-dock-unanswered",
    "workspace-agents-not-yours",
    "workspace-agents-owner-gone",
    "workspace-agents-pier",
    "workspace-agents-pier-owner-gone",
    "workspace-agents-quay",
    "workspace-agents-stopped-no-login",
    "workspace-create",
    "workspace-delete",
    "workspace-start",
    "workspace-stop",
    "workspaces",
    "workspaces-made",
    "workspaces-none",
    "workspaces-thread",
    "workspaces-thread-other",
    "workspaces-three",
]

/// The call this client makes for each recorded exchange, by the golden's name.
let calls: [String: @Sendable (SailClient) async throws -> Void] = [
    "whoami": { _ = try await $0.send(.whoami) },
    "refusal-missing-bearer-token": { _ = try await $0.send(.whoami) },
    "refusal-invalid-bearer-token": { _ = try await $0.send(.whoami) },
    "refusal-not-found": { _ = try await $0.send(Endpoint<Whoami>(.get, ["v1", "nowhere"])) },
    "terminal-ticket": { _ = try await $0.send(.terminalTicket(open: "harbor")) },
    "terminal-ticket-workspace": { _ = try await $0.send(.terminalTicket(open: "harbor", workspace: "dock")) },
    "terminal-ticket-files": { _ = try await $0.send(.terminalTicket(files: "harbor", workspace: "dock")) },
    "refusal-workspace-stopped": { _ = try await $0.send(.terminalTicket(files: "harbor", workspace: "idle")) },
    "workspace-sessions": { _ = try await $0.send(.sessions(workspace: "dock", project: "harbor")) },
    "refusal-not-found-session": { _ = try await $0.send(.terminalTicket(attach: "app-gone")) },
    "workspace-sessions-not-theirs": { _ = try await $0.send(.sessions(workspace: "dock", project: "harbor")) },
    "workspace-sessions-chats": { _ = try await $0.send(.sessions(workspace: "dock", project: "harbor")) },
    "workspace-sessions-no-terminal-door": { _ = try await $0.send(.sessions(workspace: "dock", project: "harbor")) },
    "refusal-not-found-workspace": { _ = try await $0.send(.sessions(workspace: "gone", project: "harbor")) },
    "refusal-project-not-in-catalog-sessions": { _ = try await $0.send(.sessions(workspace: "dock", project: "harbor")) },
    "logins": { _ = try await $0.send(.logins) },
    "logins-no-default": { _ = try await $0.send(.logins) },
    "logins-with-a-default": { _ = try await $0.send(.logins) },
    "login-stored": { _ = try await $0.send(.storeLogin(goldenKey, kind: "api-key", harness: "claude-code", name: "default")) },
    "login-replaced": { _ = try await $0.send(.storeLogin(goldenKey, kind: "api-key", harness: "claude-code", name: "default")) },
    "login-stored-beside-the-default": { _ = try await $0.send(.storeLogin(goldenKey, kind: "api-key", harness: "claude-code", name: "work")) },
    "login-used": { _ = try await $0.send(.useLogin(harness: "claude-code", name: "work")) },
    "refusal-not-found-login": { _ = try await $0.send(.useLogin(harness: "claude-code", name: "work")) },
    "refusal-invalid-request-login-empty": { _ = try await $0.send(.storeLogin("   ", kind: "api-key", harness: "claude-code", name: "default")) },
    "refusal-invalid-request-login-lines": { _ = try await $0.send(.storeLogin(goldenKey + "\n" + goldenKey, kind: "api-key", harness: "claude-code", name: "default")) },
    "refusal-invalid-request-login-long": { _ = try await $0.send(.storeLogin(String(repeating: "k", count: 16 * 1024 + 1), kind: "api-key", harness: "claude-code", name: "default")) },
    "refusal-invalid-request-login-characters": { _ = try await $0.send(.storeLogin("sk-ant-api03 golden fake key", kind: "api-key", harness: "claude-code", name: "default")) },
    "refusal-invalid-request-login-name": { _ = try await $0.send(.storeLogin(goldenKey, kind: "api-key", harness: "claude-code", name: "Work")) },
    "login-removed": { _ = try await $0.send(.removeLogin(harness: "claude-code", name: "default")) },
    "agents": { _ = try await $0.send(.knownAgents) },
    "passkeys": { _ = try await $0.send(.passkeys) },
    "passkey-removed": { _ = try await $0.send(.removePasskey("Z29sZGVuIGNyZWRlbnRpYWxfaWQgMjQ")) },
    "refusal-conflict-passkey-current": { _ = try await $0.send(.removePasskey("Z29sZGVuIGNyZWRlbnRpYWxfaWQgNg")) },
    "refusal-conflict-passkey-last": { _ = try await $0.send(.removePasskey("Z29sZGVuIGNyZWRlbnRpYWxfaWQgNg")) },
    "refusal-forbidden-passkey-no-passkey-session": { _ = try await $0.send(.removePasskey("Z29sZGVuIGNyZWRlbnRpYWxfaWQgNg")) },
    "refusal-not-found-passkey-not-yours": { _ = try await $0.send(.removePasskey("Z29sZGVuIGNyZWRlbnRpYWxfaWQgMTU")) },
]

/// The obvious fake the server's goldens store as a login's value.
let goldenKey = "sk-ant-api03-golden-fake-key"


/// What `call` answers when the server is the one that recorded `name`, and the request it sent.
func answer<Response>(
    _ name: String, _ call: (SailClient) async throws -> Response
) async throws -> (Result<Response, SailError>, HTTPRequest?) {
    let server = RecordedServer([try Exchange(name)])
    let client = SailClient(transport: server, token: "tok")
    do {
        let response = try await call(client)
        return (.success(response), await server.requests.first)
    } catch let error as SailError {
        return (.failure(error), await server.requests.first)
    }
}

@Suite struct GoldenRoutesTests {
    @Test func everyRecordedExchangeIsOneThisClientMakes() throws {
        #expect(Set(calls.keys).union(exchangesOfRoutesGone).union(refusalsOfRoutesNotYetCalled).union(answersOfRoutesNotYetCalled).union(passkeyExchanges).union(reachExchanges)
            == Set(try Goldens.names(in: "http")))
    }

    @Test(arguments: calls.keys.sorted())
    func theClientSendsTheRecordedRequestAndReadsItsAnswer(name: String) async throws {
        let exchange = try Exchange(name)
        let (result, sent) = try await answer(name) { client in try await calls[name]?(client) }
        let request = try #require(sent)
        #expect(request.method.rawValue == exchange.method)
        #expect(request.path == exchange.path)
        #expect(request.headers["Authorization"] == "Bearer tok")
        #expect(try json(request.body) == json(exchange.requestBody))
        switch result {
        case .success:
            #expect((200 ..< 300).contains(exchange.status))
        case .failure(.signIn(.ended)):
            #expect(["refusal-missing-bearer-token", "refusal-invalid-bearer-token"].contains(name), "\(name) ended the session")
        case let .failure(.refused(refusal)):
            #expect(exchange.status >= 400)
            let named = "refusal-" + refusal.code.rawValue.replacingOccurrences(of: "_", with: "-")
            #expect(name == named || name.hasPrefix(named + "-"), "\(name) is named for another code than \(named)")
        case let .failure(error):
            Issue.record("\(name): \(error)")
        }
    }

    @Test func whoamiReadsTheCallersHandleRoleAndCapabilities() async throws {
        let whoami = try Endpoint.whoami.decode(response(try Exchange("whoami")))
        #expect(whoami.fde == "uday")
        #expect(whoami.name == "uday")
        #expect(whoami.displayName == "Uday")
        #expect(whoami.email == "uday@example.com")
        #expect(whoami.role == .known(.admin))
        #expect(whoami.capabilities == [.known(.read), .known(.write), .known(.admin), .known(.build)])
    }

    @Test func aTerminalTicketReadsTheTicketWhereToPresentItAndWhenItLapses() throws {
        let ticket = try Endpoint.terminalTicket(open: "harbor").decode(response(try Exchange("terminal-ticket")))
        #expect(ticket.ticket == "tkt_harbor")
        #expect(ticket.address == "100.64.0.7:7072")
        #expect(ticket.expiresAt.milliseconds == Goldens.pinnedMilliseconds + 30_000)
    }

    @Test func aWorkspaceTicketNamesItsWorkspace() throws {
        let ticket = try Endpoint.terminalTicket(open: "harbor", workspace: "dock")
            .decode(response(try Exchange("terminal-ticket-workspace")))
        #expect(ticket.ticket == "tkt_harbor")
    }

    @Test func aFilesTicketReadsAsATicketForItsWorkspace() throws {
        let ticket = try Endpoint.terminalTicket(files: "harbor", workspace: "dock")
            .decode(response(try Exchange("terminal-ticket-files")))
        #expect(ticket.ticket == "tkt_harbor")
        #expect(ticket.address == "100.64.0.7:7072")
    }

    /// A files ticket for a stopped workspace is refused by its code, its remedy the start command,
    /// typed, never an HTTP call: nothing is started by looking.
    @Test func aFilesTicketForAStoppedWorkspaceIsRefusedWithTheStartAsACommand() async throws {
        let (result, _) = try await answer("refusal-workspace-stopped") { client in
            try await client.send(.terminalTicket(files: "harbor", workspace: "idle"))
        }
        guard case let .failure(.refused(refusal)) = result else { Issue.record("not refused: \(result)"); return }
        #expect(refusal.code == .known(.workspaceStopped))
        #expect(refusal.message == "Workspace idle of harbor is stopped, and reading its files does not start it.")
        #expect(refusal.remedy.contains(.command(run: .known(.sail), verb: "project workspace start", args: ["harbor", "idle"])))
    }

    /// A workspace's terminal sessions as the runner's host lists them for the caller, newest first:
    /// one live with its keyboard held, one its workspace's stop ended, in the stop's words; another
    /// person lists nothing of the owner's.
    @Test func aWorkspacesSessionsAreReadAsListed() throws {
        let sessions = Endpoint.sessions(workspace: "dock", project: "harbor")
        let listed = try sessions.decode(response(try Exchange("workspace-sessions")))
        #expect(listed == RunnerSessions(sessions: [
            RunnerSession(
                name: "app-1f2e3d4c", live: true, attached: 1, writer: "uday", opener: "uday", command: ["claude"],
                agent: RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "default", login: "stored"),
                createdAt: Date(timeIntervalSince1970: 1_763_460_000), endedReason: nil
            ),
            RunnerSession(
                name: "app-5a6b7c8d", live: false, attached: 0, writer: "", opener: "uday", command: [],
                createdAt: Date(timeIntervalSince1970: 1_763_456_400),
                endedReason: "Workspace dock of harbor was stopped by ana."
            ),
        ]))
        #expect(try sessions.decode(response(try Exchange("workspace-sessions-not-theirs"))) == RunnerSessions(sessions: []))
        #expect(try SailJSON.decode(RunnerSessions.self, from: SailJSON.encode(listed), route: "sessions") == listed)
    }

    /// The caller's chats, newest first, one in each of the six states, the first ended; each one
    /// a message was sent in is titled by it, the ended one and the idle one not.
    static let chats: [ChatRow] = zip(["16", "17", "18", "19", "20", "21"], ChatState.allCases.reversed()).enumerated().map { index, row in
        ChatRow(
            name: "00000000-0000-7000-8000-0000000000\(row.0)", live: row.1 != .ended, state: .known(row.1), opener: "uday",
            agent: RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "default", login: "stored"),
            createdAt: (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:0\(6 - index).656Z")) ?? .distantPast,
            title: [.ended, .idle].contains(row.1) ? nil : "hi"
        )
    }

    /// Scenarios 1 and 3: a listing reads each row by its form, the chats beside the terminals,
    /// every one of the six states, and a person's live terminals as they were; on a box with no
    /// terminal door, chats alone. It is written back as it was read.
    @Test func aListingReadsItsChatsBesideItsTerminals() throws {
        let sessions = Endpoint.sessions(workspace: "dock", project: "harbor")
        let terminals = try sessions.decode(response(try Exchange("workspace-sessions")))
        let listed = try sessions.decode(response(try Exchange("workspace-sessions-chats")))
        #expect(listed == RunnerSessions(sessions: terminals.sessions, chats: Self.chats))
        #expect(Set(listed.chats.map(\.state)) == Set(ChatState.allCases.map(Open.known)))
        #expect(listed.live(for: "uday") == terminals.live(for: "uday"))
        #expect(listed.live(for: "uday").map(\.name) == ["app-1f2e3d4c"])
        let chatsAlone = try sessions.decode(response(try Exchange("workspace-sessions-no-terminal-door")))
        #expect(chatsAlone == RunnerSessions(sessions: [], chats: Self.chats))
        #expect(try SailJSON.decode(RunnerSessions.self, from: SailJSON.encode(listed), route: "sessions") == listed)
    }

    /// Scenario 2: a row with no form fails the listing, naming it.
    @Test func aRowWithNoFormFailsTheListing() throws {
        for (golden, row) in [("workspace-sessions", 0), ("workspace-sessions-chats", 0), ("workspace-sessions-chats", 6)] {
            let formless = try Exchange(golden).altered(at: ["sessions", row, "form"], to: nil)
            expectUndecodable(route: "GET /v1/projects/harbor/workspaces/dock/sessions", field: "sessions[\(row)].form") {
                try Endpoint.sessions(workspace: "dock", project: "harbor").decode(response(formless))
            }
        }
    }

    /// A row of a form this app does not know is kept apart, by its form, and is no terminal or
    /// chat; a chat with no `title` reads as untitled; a state this app does not know is kept.
    @Test func aListingKeepsAnUnknownFormApartAndReadsATitle() throws {
        let sessions = Endpoint.sessions(workspace: "dock", project: "harbor")
        let golden = try Exchange("workspace-sessions-chats")
        let drydock = try golden.altered(at: ["sessions", 6, "form"], to: "drydock")
        let listed = try sessions.decode(response(drydock))
        #expect(listed.otherForms == ["drydock"])
        #expect(listed.sessions.map(\.name) == ["app-5a6b7c8d"] && listed.chats.count == 6)
        #expect(try SailJSON.decode(RunnerSessions.self, from: SailJSON.encode(listed), route: "sessions") == listed)
        #expect(listed.chats.map(\.title) == [nil, "hi", "hi", "hi", "hi", nil])
        let newer = try sessions.decode(response(try golden.altered(at: ["sessions", 1, "state"], to: "compacting")))
        #expect(newer.chats[1].state == .unknown("compacting"))
    }

    @Test func aFieldTheClientDoesNotKnowIsIgnored() throws {
        let exchange = try Exchange("passkeys")
        let grown = try exchange.altered(at: ["ferry_schedule"], to: ["hourly", "nightly"])
        let member = try exchange.altered(at: ["passkeys", 0, "berth"], to: 4)
        let passkeys = try Endpoint.passkeys.decode(response(exchange))
        #expect(try Endpoint.passkeys.decode(response(grown)) == passkeys)
        #expect(try Endpoint.passkeys.decode(response(member)) == passkeys)
    }

    @Test func aWordAClientDoesNotKnowIsKeptAsUnknown() throws {
        let whoami = try Exchange("whoami").altered(at: ["capabilities", 1], to: "steer")
        #expect(try Endpoint.whoami.decode(response(whoami)).capabilities[1] == .unknown("steer"))
        let role = try Exchange("whoami").altered(at: ["role"], to: "harbormaster")
        #expect(try Endpoint.whoami.decode(response(role)).role == .unknown("harbormaster"))
    }

    @Test func aMissingRequiredFieldNamesTheRouteAndTheField() throws {
        let passkeys = try Exchange("passkeys").altered(at: ["passkeys", 0, "id"], to: nil)
        #expect(throws: SailError.undecodable(Undecodable(
            route: "GET /v1/passkeys", field: "passkeys[0].id", reason: "it is missing"
        ))) { try Endpoint.passkeys.decode(response(passkeys)) }
    }

    @Test func aFieldOfTheWrongShapeNamesTheRouteAndTheField() throws {
        let passkeys = try Exchange("passkeys").altered(at: ["passkeys", 1, "created_at"], to: "yesterday")
        #expect(throws: SailError.undecodable(Undecodable(
            route: "GET /v1/passkeys", field: "passkeys[1].created_at",
            reason: "'yesterday' is not an ISO-8601 instant"
        ))) { try Endpoint.passkeys.decode(response(passkeys)) }
        let whoami = try Exchange("whoami").altered(at: ["capabilities"], to: "all")
        expectUndecodable(route: "GET /v1/whoami", field: "capabilities") {
            try Endpoint.whoami.decode(response(whoami))
        }
        let nulled = try Exchange("passkeys").altered(at: ["passkeys", 0, "label"], to: NSNull())
        #expect(throws: SailError.undecodable(Undecodable(
            route: "GET /v1/passkeys", field: "passkeys[0].label", reason: "it is null"
        ))) { try Endpoint.passkeys.decode(response(nulled)) }
    }

    @Test func anAnswerThatIsNotJSONIsUndecodableAsAWhole() {
        expectUndecodable(route: "GET /v1/whoami", field: "(body)") {
            try Endpoint.whoami.decode(HTTPResponse(status: 200, body: Data("<html>".utf8)))
        }
    }

    @Test func anAnswerItsModelRefusesForItsOwnReasonIsUndecodableAsAWhole() {
        struct Unwilling: Decodable {
            init(from decoder: any Decoder) throws {
                throw CancellationError()
            }
        }
        #expect(throws: SailError.undecodable(Undecodable(route: "GET /v1/whoami", field: "(body)", reason: "CancellationError()"))) {
            try SailJSON.decode(Unwilling.self, from: Data("{}".utf8), route: "GET /v1/whoami")
        }
    }

    @Test func aRefusalThatNamesNoFieldErrorsKeepsItsWords() throws {
        let bare = try Exchange("refusal-not-found-login").altered(at: ["error", "field_errors"], to: nil)
        #expect(throws: SailError.refused(Refusal(code: .known(.notFound), message: "No Claude Code login named 'work' is stored."))) {
            try Endpoint.useLogin(harness: "claude-code", name: "work").decode(response(bare))
        }
    }

    @Test func aRefusalKeepsItsCodeMessageAndFix() async throws {
        let (result, _) = try await answer("refusal-conflict-passkey-last") { client in
            try await client.send(.removePasskey("Z29sZGVuIGNyZWRlbnRpYWxfaWQgNg"))
        }
        #expect(throws: SailError.refused(Refusal(
            code: .known(.conflict),
            message: "This is your only passkey, so removing it would leave you no way to sign in.",
            action: "Enroll another passkey with a ticket from your admin, then remove this one.",
            remedy: []
        ))) { try result.get() }
    }

    @Test func aRefusalWhoseFixNamesACommandKeepsItAsWordsAndAsTheCommand() throws {
        #expect(throws: SailError.refused(Refusal(
            code: .known(.projectNotCreated),
            message: "Project 'harbor' has no container on this box.",
            action: "Create it: project apply harbor",
            remedy: [.words("Create it: "), .command(run: .known(.sail), verb: "project apply", args: ["harbor"])]
        ))) { try Endpoint.whoami.decode(response(try Exchange("refusal-project-not-created"))) }
        #expect(throws: SailError.refused(Refusal(
            code: .known(.notFound),
            message: "Project 'harbor' was not found.",
            action: "Ask an admin on main for the project: fde grant <handle> <project>.",
            remedy: [
                .words("Ask an admin on main for the project: "),
                .command(run: .known(.sail), verb: "fde grant", args: ["<handle>", "<project>"]),
                .words("."),
            ]
        ))) { try Endpoint.whoami.decode(response(try Exchange("refusal-out-of-scope"))) }
    }

    @Test func aRefusalKeepsWhatItIsAboutFieldByField() throws {
        #expect(throws: SailError.refused(Refusal(
            code: .known(.runOnOtherNode),
            message: "Run run-2 executed on ada; its logs live there, not on this box.",
            fieldErrors: [
                FieldError(field: "node", message: "ada"), FieldError(field: "spec", message: "harbor-docks"),
                FieldError(field: "project", message: "harbor"),
            ]
        ))) { try Endpoint.whoami.decode(response(try Exchange("refusal-run-on-other-node"))) }
    }

    @Test func aRefusalWithAnUnknownCodeOrRunnerKeepsTheRawWord() throws {
        let refused = try Exchange("refusal-project-not-created")
            .altered(at: ["error", "code"], to: "berth_taken")
            .altered(at: ["error", "remedy", 1, "run"], to: "harbormaster")
        #expect(throws: SailError.refused(Refusal(
            code: .unknown("berth_taken"),
            message: "Project 'harbor' has no container on this box.",
            action: "Create it: project apply harbor",
            remedy: [.words("Create it: "), .command(run: .unknown("harbormaster"), verb: "project apply", args: ["harbor"])]
        ))) { try Endpoint.whoami.decode(response(refused)) }
    }

    @Test func aTransportThatCannotReachTheServerSaysSo() async throws {
        let (result, _) = try await answer("whoami") { client in try await client.send(.passkeys) }
        #expect(throws: SailError.unreachable("no golden answers GET /v1/passkeys")) { try result.get() }
    }

    @Test func aFailedAnswerWithNoRefusalKeepsItsStatus() throws {
        #expect(throws: SailError.unexpected(route: "GET /v1/whoami", status: 503)) {
            try Endpoint.whoami.decode(HTTPResponse(status: 503, body: Data()))
        }
    }
}

/// Refusals the server writes for routes this client does not call yet; each still decodes.
let refusalsOfRoutesNotYetCalled: Set<String> = [
    "refusal-out-of-scope", "refusal-project-not-created", "refusal-run-on-other-node",
]

/// The answers of routes this client does not call yet, recorded for the apps that will.
let answersOfRoutesNotYetCalled: Set<String> = [
    "spec-measures", "specs-measures",
]

/// That `decode` fails naming `route` and `field`, in whatever words the platform's decoder gives.
func expectUndecodable(
    route: String, field: String, sourceLocation: SourceLocation = #_sourceLocation,
    _ decode: () throws -> some Any
) {
    do {
        let decoded = try decode()
        Issue.record("decoded \(decoded)", sourceLocation: sourceLocation)
    } catch let SailError.undecodable(undecodable) {
        #expect(undecodable.route == route, sourceLocation: sourceLocation)
        #expect(undecodable.field == field, sourceLocation: sourceLocation)
    } catch {
        Issue.record("\(error)", sourceLocation: sourceLocation)
    }
}

func response(_ exchange: Exchange) -> HTTPResponse {
    HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
}

func json(_ data: Data?) throws -> NSDictionary? {
    try data.map { try JSONSerialization.jsonObject(with: $0) as? NSDictionary } ?? nil
}
