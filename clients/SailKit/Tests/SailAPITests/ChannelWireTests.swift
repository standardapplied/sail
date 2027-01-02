import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private let channel = "00000000-0000-7000-8000-000000000001"
private let thread = "00000000-0000-7000-8000-000000000002"
private let (ada, bob) = ("fde_00000000000000000000000000000001", "fde_00000000000000000000000000000002")
private let instant = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z")) ?? .distantPast

private func recorded(_ name: String) throws -> Exchange {
    try Exchange(name, in: "wire")
}

private func served(_ exchange: Exchange) -> (RecordedServer, SailClient) {
    let server = RecordedServer([exchange])
    return (server, SailClient(transport: server, token: "tok"))
}

private func wrote(_ value: some Encodable) throws -> Data {
    try SailJSON.encode(value)
}

/// The call this client makes for each recorded exchange of the wire, by the golden's name, and
/// the answer it read written back as JSON: a key the answer holds and the model does not is a key
/// this does not write back.
private let turned = "00000000-0000-7000-8000-000000000009"
private let asked = "00000000-0000-7000-8000-000000000014"
private let agents = "00000000-0000-7000-8000-000000000008"
private let (tasked, waiting, board) = ("00000000-0000-7000-8000-000000000021", "00000000-0000-7000-8000-000000000020", "00000000-0000-7000-8000-000000000022")
private let (mentioned, waitsOnBob) = ("00000000-0000-7000-8000-000000000028", "00000000-0000-7000-8000-000000000030")
private let approval = "00000000-0000-7000-8000-000000000017"
/// The recorded threads of their own computers: started, failed, in a channel with no Environment, and of an owner at the cap; and
/// their channel.
private let (computing, failing, bare, capped) = (
    "00000000-0000-7000-8000-000000000032", "00000000-0000-7000-8000-000000000034", "00000000-0000-7000-8000-000000000035", "00000000-0000-7000-8000-000000000036"
)
private let computers = "00000000-0000-7000-8000-000000000033"
/// The recorded thread whose computer was stopped when its files were asked.
private let stopped = "00000000-0000-7000-8000-000000000037"
/// The recorded thread whose computer its owner stopped, looked at and deleted, and its channel.
private let (ended, endedIn) = ("00000000-0000-7000-8000-000000000041", "00000000-0000-7000-8000-000000000042")
/// The recorded thread whose computer runs the caller's terminal sessions, one of them titled.
private let sessioned = "00000000-0000-7000-8000-000000000046"
/// The thread a sign-in ticket names its computer by (WIRE.md 4u).
private let signingIn = "00000000-0000-7000-8000-000000000067"
/// The thread renamed and cleared (WIRE.md 4zi), and the company agent's desk the rename of which is refused.
private let (renamed, renamedDesk) = ("00000000-0000-7000-8000-000000000121", "00000000-0000-7000-8000-000000000123")
/// The recorded sign-ins the server drives (WIRE.md 4zk): Claude Code's, Codex's, one whose code the harness refused, one expired.
private let (guidedClaude, guidedCodex) = ("sflow_00000000000000000000000000000001", "sflow_00000000000000000000000000000003")
private let (guidedRefused, guidedExpired) = ("sflow_00000000000000000000000000000002", "sflow_00000000000000000000000000000005")
private let (guidedBusy, guidedSlow) = ("sflow_00000000000000000000000000000006", "sflow_00000000000000000000000000000007")
/// The channel whose members carry their sign-in to a harness (4zj, P4), and the one whose default company agent is paused (P2).
private let (harnessAuthed, pausedDefault) = ("00000000-0000-7000-8000-000000000129", "00000000-0000-7000-8000-000000000124")
/// The channel and thread the channel menu's writes were recorded on (I20).
private let (menued, menuThread) = ("00000000-0000-7000-8000-000000000059", "00000000-0000-7000-8000-000000000060")
/// The recorded channels of an Environment: one set up, one not.
private let (environed, unset) = ("00000000-0000-7000-8000-000000000038", "00000000-0000-7000-8000-000000000039")
/// What the recorded request `name` sent under `key`: a note or a person the recording chose, which a call sends back as recorded.
private func sent(_ name: String, _ key: String) throws -> String {
    try #require(try json(try recorded(name).requestBody)?[key] as? String)
}

/// What a route that answers nothing (a 204) wrote back: nothing.
private func answeredNothing(_: NoContent) -> Data {
    Data()
}

/// The credentials the recorded request `name` sent: the golden's placeholders, read from it so no credential is written here.
private func credentials(_ name: String) throws -> [String: String] {
    try #require(try json(try recorded(name).requestBody)?["credentials"] as? [String: String])
}

/// The state and code the recorded request `name` ended a sign-in with: the golden's placeholders, read from it.
private func completion(_ name: String) throws -> OAuthCompletion {
    OAuthCompletion(state: try sent(name, "state"), code: try sent(name, "code"))
}

/// The recorded connectors (WIRE.md AE5): the channel one was made in; the MCP server's, changed and deleted; the person's own; the
/// HTTP API tested; the Google Workspace one signed in to again.
private let connectedChannel = "00000000-0000-7000-8000-000000000094"
private let (mcpConnector, ownConnector) = ("00000000-0000-7000-8000-000000000214", "00000000-0000-7000-8000-000000000217")
private let (testedConnector, signedInConnector) = ("00000000-0000-7000-8000-000000000215", "00000000-0000-7000-8000-000000000216")

private let withWeb = EnvironmentChange(repositories: [.init(url: "https://github.com/acme/app.git", path: "app"), .init(url: "https://github.com/acme/web.git", path: "web")])
private let recordedSince = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-27T09:00:00.000Z")) ?? .distantPast
/// The routine whose quiet runs were recorded (WIRE.md 4v, K3g).
private let quietRoutine = "00000000-0000-7000-8000-000000000072"
private let tomorrow = (try? Date.ISO8601FormatStyle().parse("2026-11-12T09:00:00Z")) ?? .distantPast
/// The recorded thread whose workspace was listed, found in, kept, restored and diffed (WIRE.md 4zr W5, W6), and its checkpoint.
private let (kept, keptPoint) = ("00000000-0000-7000-8000-000000000164", "cp_00000000-0000-7000-8000-000000000165")
/// The recorded thread whose points were kept before an agent's turn and diffed against one (WIRE.md 4zt Y1, Y3), and that point.
private let (sinceKept, sincePoint) = ("00000000-0000-7000-8000-000000000177", "cp_00000000-0000-7000-8000-000000000179")
/// The recorded channel whose knowledge was written, read, searched and diffed (WIRE.md 4zu), and its file.
private let (knowing, knownFile) = ("00000000-0000-7000-8000-000000000182", "knw_00000000-0000-7000-8000-000000000183")
/// The recorded thread whose stop did nothing (W7), and the one whose computer runs on a remote runner (W8).
private let (stillRunning, remote) = ("00000000-0000-7000-8000-000000000169", "00000000-0000-7000-8000-000000000098")
/// The recorded company skill written, versioned, rolled back, attached and deleted (WIRE.md 4zzd AE4), its channel, and the person's own.
private let (skilled, skillChannel, mySkill) = ("00000000-0000-7000-8000-000000000212", "00000000-0000-7000-8000-000000000211", "00000000-0000-7000-8000-000000000213")

private let wireCalls: [String: @Sendable (SailClient) async throws -> Data] = [
    "me": { try wrote(try await $0.send(.me)) },
    "channel-created": { try wrote(try await $0.send(.createChannel("app", clientID: ClientID(rawValue: "ch-app")))) },
    "channel-read": { try wrote(try await $0.send(.readChannel(channel, upTo: Cursor(9)))) },
    "channel-members": { try wrote(try await $0.send(.members(channel: channel))) },
    "channel-candidates": { try wrote(try await $0.send(.candidates(channel: channel))) },
    "channel-member-added": { try wrote(try await $0.send(.addMember(bob, channel: channel))) },
    "channel-member-removed": { _ = try await $0.send(.removeMember(bob, channel: channel)); return Data() },
    "channel-threads": { try wrote(try await $0.send(.threads(channel: channel, limit: 50))) },
    "channel-threads-first-page": { try wrote(try await $0.send(.threads(channel: channel, limit: 1))) },
    "channel-threads-next-page": { try wrote(try await $0.send(.threads(channel: channel, before: "MzE", limit: 1))) },
    "running-paged": { try wrote(try await $0.send(.running(limit: 1))) },
    "search-all": { try wrote(try await $0.send(.search("Northwind"))) },
    "search-all-with-artifacts": { try wrote(try await $0.send(.search("Northwind", limit: 1))) },
    "search-messages-paged": { try wrote(try await $0.send(.search("Northwind", scope: .messages, limit: 1))) },
    "search-knowledge": { try wrote(try await $0.send(.search("Globex", scope: .knowledge))) },
    "thread": { try wrote(try await $0.send(.thread(thread))) },
    "thread-created": {
        try wrote(try await $0.send(.startThread(
            channel: channel, clientID: ClientID(rawValue: "th-1"), title: "Launch checklist", text: "Ready to ship.", visibility: .channel
        )))
    },
    "thread-participant-added": { try wrote(try await $0.send(.addParticipant(bob, thread: thread))) },
    "thread-participant-removed": { try wrote(try await $0.send(.removeParticipant(bob, thread: thread))) },
    "thread-read": { try wrote(try await $0.send(.readThread(thread, through: 1))) },
    "thread-turn-open": { try wrote(try await $0.send(.thread(turned))) },
    "thread-messages-turn": { try wrote(try await $0.send(.messages(thread: turned, limit: 50))) },
    "thread-messages-ask": { try wrote(try await $0.send(.messages(thread: asked, limit: 50))) },
    "thread-ask-open": { try wrote(try await $0.send(.thread(asked))) },
    "channel-threads-ask": { try wrote(try await $0.send(.threads(channel: agents, limit: 50))) },
    "thread-messages": { try wrote(try await $0.send(.messages(thread: thread, limit: 50))) },
    "message-posted": { try wrote(try await $0.send(.postMessage("Tests are green.", thread: thread, clientID: ClientID(rawValue: "msg-2"), when: .now))) },
    "message-refs-post": {
        let refs = [
            MessageRef(kind: .known(.thread), id: "00000000-0000-7000-8000-000000000112", label: "Review Q1 model"),
            MessageRef(kind: .known(.artifact), id: "art_q1_model", label: "q1-model.xlsx"),
        ]
        return try wrote(try await $0.send(.postMessage(
            "Cross-check against the baseline thread.", thread: "00000000-0000-7000-8000-000000000112", clientID: ClientID(rawValue: "r2-golden-post"),
            when: .afterThisStep, refs: refs
        )))
    },
    "message-refs-create-thread": {
        let refs = [
            MessageRef(kind: .known(.file), id: "src/App.java", label: "App.java"),
            MessageRef(kind: .known(.skill), id: "office-tools", label: "Office Tools"),
        ]
        return try wrote(try await $0.send(.startThread(
            channel: "00000000-0000-7000-8000-000000000111", clientID: ClientID(rawValue: "r2-golden-thread"), title: "Review Q1 model",
            text: "Please review the Q1 model and rollout spec.", visibility: .channel, refs: refs
        )))
    },
    "message-refs-list": { try wrote(try await $0.send(.messages(thread: "00000000-0000-7000-8000-000000000112"))) },
    "message-posted-again": { try wrote(try await $0.send(.postMessage("Tests are green.", thread: thread, clientID: ClientID(rawValue: "msg-2"), when: .now))) },
    "thread-computer": { try wrote(try await $0.send(.threadComputer(turned))) },
    "thread-computer-starting": { try wrote(try await $0.send(.threadComputer(computing))) },
    "thread-computer-failed": { try wrote(try await $0.send(.threadComputer(failing))) },
    "thread-computer-start": { try wrote(try await $0.send(.startComputer(computing))) },
    "thread-computer-start-again": { try wrote(try await $0.send(.startComputer(computing))) },
    "thread-computer-stop": { try wrote(try await $0.send(.stopComputer(ended))) },
    "thread-computer-holdings": { try wrote(try await $0.send(.computerHoldings(ended))) },
    "thread-computer-delete": { try wrote(try await $0.send(try .deleteComputer(ended, confirm: try sent("thread-computer-delete", "confirm")))) },
    "thread-terminal-ticket": { try wrote(try await $0.send(try .threadTerminalTicket(turned))) },
    "thread-computer-ended": { try wrote(try await $0.send(.threadComputer(stillRunning))) },
    "thread-computer-remote-runner": { try wrote(try await $0.send(.thread(remote))) },
    "thread-documents": { try wrote(try await $0.send(.documents(thread: kept))) },
    "thread-documents-search": { try wrote(try await $0.send(.documents(thread: kept, matching: "app", limit: 2))) },
    "thread-document-diff": { try wrote(try await $0.send(.documentDiff(thread: kept, path: "src/App.swift"))) },
    "thread-checkpoints": { try wrote(try await $0.send(.checkpoints(thread: kept))) },
    "thread-checkpoints-auto-agent": { try wrote(try await $0.send(.checkpoints(thread: sinceKept))) },
    "thread-documents-base-checkpoint": { try wrote(try await $0.send(.documents(thread: sinceKept, changedSince: sincePoint))) },
    "thread-checkpoint-created": { try wrote(try await $0.send(try .keepCheckpoint(thread: kept, label: try sent("thread-checkpoint-created", "label")))) },
    "thread-checkpoint-restored": { try wrote(try await $0.send(try .restoreCheckpoint(keptPoint, thread: kept))) },
    "thread-checkpoint-restored-interrupt": { try wrote(try await $0.send(try .restoreCheckpoint(keptPoint, thread: kept, interrupt: true))) },
    "thread-checkpoint-deleted": { try wrote(try await $0.send(.deleteCheckpoint(keptPoint, thread: kept))) },
    "channel-renamed": { try wrote(try await $0.send(try .renameChannel(menued, to: "platform"))) },
    "channel-read-all": { try wrote(try await $0.send(try .readEveryThread(of: menued))) },
    "channel-notifications": { try wrote(try await $0.send(try .notify(.needsYou, channel: menued))) },
    "channel-pinned": { try wrote(try await $0.send(try .pin(true, channel: menued))) },
    "channel-archived": { _ = try await $0.send(.archiveChannel(menued)); return Data() },
    "channel-left": { _ = try await $0.send(.leaveChannel(menued)); return Data() },
    "thread-renamed": { try wrote(try await $0.send(try .renameThread(renamed, to: "Launch checklist v2", clientID: ClientID(rawValue: "rename-1")))) },
    "thread-title-cleared": { try wrote(try await $0.send(try .renameThread(renamed, to: nil, clientID: ClientID(rawValue: "rename-2")))) },
    "thread-done": { try wrote(try await $0.send(.markDone(thread: menuThread))) },
    "thread-reopened": { try wrote(try await $0.send(.reopen(thread: menuThread))) },
    "thread-terminal-ticket-open": { try wrote(try await $0.send(try .threadTerminalTicket(sessioned, open: true))) },
    "agent-sign-in-ticket": { try wrote(try await $0.send(try .agentSignInTicket("claude-code"))) },
    "agent-sign-in-ticket-thread": { try wrote(try await $0.send(try .agentSignInTicket("claude-code", thread: signingIn))) },
    "agent-sign-in-start-claude": { try wrote(try await $0.send(try .startAgentSignIn("claude-code"))) },
    "agent-sign-in-start-codex": { try wrote(try await $0.send(try .startAgentSignIn("codex"))) },
    "agent-sign-in-start-antigravity": { try wrote(try await $0.send(try .startAgentSignIn("antigravity"))) },
    "agent-sign-in-status": { try wrote(try await $0.send(.agentSignIn("codex", id: guidedCodex))) },
    "agent-sign-in-code-completed": {
        try wrote(try await $0.send(try .submitAgentSignInCode("claude-code", id: guidedClaude, code: try sent("agent-sign-in-code-completed", "code"))))
    },
    "agent-sign-in-cancelled": { _ = try await $0.send(.cancelAgentSignIn("codex", id: guidedCodex)); return Data() },
    "company-agents-harness-auth": { try wrote(try await $0.send(.companyAgents)) },
    "channel-members-company-agent-auth": { try wrote(try await $0.send(.members(channel: harnessAuthed))) },
    "thread-created-paused-default-agent": {
        try wrote(try await $0.send(.startThread(
            channel: pausedDefault, clientID: ClientID(rawValue: "th-p2-paused-default"), title: "Morning triage", text: "Reviewing queue while agent is paused.",
            visibility: .channel
        )))
    },
    "thread-files-ticket": { try wrote(try await $0.send(.threadFilesTicket(turned))) },
    "thread-terminal-sessions": { try wrote(try await $0.send(.threadSessions(sessioned))) },
    "thread-terminal-sessions-stopped": { try wrote(try await $0.send(.threadSessions(sessioned))) },
    "thread-terminal-session-renamed": { try wrote(try await $0.send(try .titleSession("app-claude", thread: sessioned, title: "API server"))) },
    "terminals": { try wrote(try await $0.send(.terminals)) },
    "terminals-empty": { try wrote(try await $0.send(.terminals)) },
    "board": { try wrote(try await $0.send(.board(channel: board, limit: 1))) },
    "board-next-page": {
        try wrote(try await $0.send(.board(channel: board, before: "My4xNzk0Mzg3NjAwNjU2LjAwMDAwMDAwLTAwMDAtNzAwMC04MDAwLTAwMDAwMDAwMDAyMA", limit: 1)))
    },
    "tasks": { try wrote(try await $0.send(.tasks(limit: 2))) },
    "tasks-next-page": { try wrote(try await $0.send(.tasks(before: "dGFza3MuMy4xNzk0Mzg3NjAwNjU2LjAwMDAwMDAwLTAwMDAtNzAwMC04MDAwLTAwMDAwMDAwMDA1MQ", limit: 2))) },
    "people": { try wrote(try await $0.send(.people)) },
    "company-agents": { try wrote(try await $0.send(.companyAgents)) },
    "routines": { try wrote(try await $0.send(.routines)) },
    "routines-empty": { try wrote(try await $0.send(.routines)) },
    "routines-with-triggers-and-spend": { try wrote(try await $0.send(.routines)) },
    "routine-runs-quiet": { try wrote(try await $0.send(.runs(ofRoutine: quietRoutine, limit: 5))) },
    "routine-get": { try wrote(try await $0.send(.routine(RoutineGoldens.read))) },
    "routine-created": { try wrote(try await $0.send(try .createRoutine(RoutineGoldens.created))) },
    "routine-updated": { try wrote(try await $0.send(try .changeRoutine(RoutineGoldens.routine, RoutineGoldens.updated))) },
    "routine-deleted": { _ = try await $0.send(.deleteRoutine(RoutineGoldens.routine)); return Data() },
    "routine-triggers": { try wrote(try await $0.send(.triggers(ofRoutine: RoutineGoldens.routine))) },
    "routine-trigger-schedule-created": { try wrote(try await $0.send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.scheduled))) },
    "routine-trigger-event-created": { try wrote(try await $0.send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.evented))) },
    "routine-trigger-webhook-created": { try wrote(try await $0.send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.webhooked))) },
    "routine-trigger-manual-created": { try wrote(try await $0.send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.byHand))) },
    "routine-trigger-updated": { try wrote(try await $0.send(try .changeTrigger(RoutineGoldens.schedule, ofRoutine: RoutineGoldens.routine, RoutineGoldens.retimed))) },
    "routine-trigger-deleted": { _ = try await $0.send(.deleteTrigger(RoutineGoldens.manual, ofRoutine: RoutineGoldens.routine)); return Data() },
    "routine-grants": { try wrote(try await $0.send(.grants(ofRoutine: RoutineGoldens.granted))) },
    "routine-grant-knowledge-read": {
        try wrote(try await $0.send(try .grant(.knowledgeRead, in: "00000000-0000-7000-8000-000000000182", toRoutine: RoutineGoldens.knowing)))
    },
    "routine-grant-post-message": { try wrote(try await $0.send(try .grant(.postMessage, in: "00000000-0000-7000-8000-000000000198", toRoutine: RoutineGoldens.routine))) },
    "routine-grant-deleted": { _ = try await $0.send(.revokeGrant("00000000-0000-7000-8000-000000000079", ofRoutine: RoutineGoldens.granted)); return Data() },
    "me-server-paused-and-spend": { try wrote(try await $0.send(.me)) },
    "server-paused-and-spend": { try wrote(try await $0.send(try .changeServer(agentsPaused: true, dailyBudgetCents: 10000))) },
    "skills": { try wrote(try await $0.send(.skills)) },
    "skills-empty": { try wrote(try await $0.send(.skills)) },
    "me-skills": { try wrote(try await $0.send(.personalSkills)) },
    "me-skills-empty": { try wrote(try await $0.send(.personalSkills)) },
    "connectors-list": { try wrote(try await $0.send(.connectors)) },
    "runners": { try wrote(try await $0.send(.runners)) },
    "runners-empty": { try wrote(try await $0.send(.runners)) },
    "runners-draining": { try wrote(try await $0.send(.runners)) },
    "task-put": { try wrote(try await $0.send(try .changeTask(tasked, TaskChange(limit: .init(usd: 5, seconds: 3600))))) },
    "task-changed": { try wrote(try await $0.send(try .changeTask(tasked, TaskChange(stage: .inReview)))) },
    "task-claimed": { try wrote(try await $0.send(try .claimTask(tasked, clientID: ClientID(rawValue: "claim-1")))) },
    "task-claim-retried": { try wrote(try await $0.send(try .claimTask(tasked, clientID: ClientID(rawValue: "claim-1")))) },
    "task-released": { try wrote(try await $0.send(try .releaseClaim(tasked))) },
    "task-removed": { try wrote(try await $0.send(.removeTask(waiting))) },
    "inbox": { try wrote(try await $0.send(.inbox())) },
    "inbox-approval": { try wrote(try await $0.send(.inbox())) },
    "inbox-first-page": { try wrote(try await $0.send(.inbox(limit: 1))) },
    "inbox-next-page": { try wrote(try await $0.send(.inbox(before: "aW5ib3guMS4xNzk0Mzg3NjAwNjU2LjAwMDAwMDAwLTAwMDAtNzAwMC04MDAwLTAwMDAwMDAwMDAzMA", limit: 1))) },
    "inbox-snoozed": { try wrote(try await $0.send(try .snooze(item: mentioned, until: .instant(tomorrow)))) },
    "inbox-snoozed-next-reply": { try wrote(try await $0.send(try .snooze(item: waitsOnBob, until: .nextReply))) },
    "inbox-done": { try wrote(try await $0.send(.done(item: mentioned))) },
    "inbox-done-page": { try wrote(try await $0.send(.inbox(.done))) },
    "inbox-reopened": { try wrote(try await $0.send(.reopen(item: mentioned))) },
    "environment": { try wrote(try await $0.send(.environment(channel: environed))) },
    "environment-not-set-up": { try wrote(try await $0.send(.environment(channel: unset))) },
    "environment-put": { try wrote(try await $0.send(try .changeEnvironment(channel: environed, withWeb, tag: "9774e4831b84"))) },
    "environment-template-build": { try wrote(try await $0.send(try .template(.build, channel: environed))) },
    "environment-template-edit": { try wrote(try await $0.send(try .template(.edit, channel: environed))) },
    "environment-template-save": { try wrote(try await $0.send(try .template(.save(note: try sent("environment-template-save", "note")), channel: environed))) },
    "environment-template-discard": { try wrote(try await $0.send(try .template(.discard, channel: environed))) },
    "environment-template-take-over": { try wrote(try await $0.send(try .template(.takeOver(from: try sent("environment-template-take-over", "from")), channel: environed))) },
    "knowledge-list": { try wrote(try await $0.send(.knowledge(.channel(knowing)))) },
    "knowledge-list-depth1": { try wrote(try await $0.send(.knowledgeLevel(.company))) },
    "knowledge-list-depth1-prefix": { try wrote(try await $0.send(.knowledgeLevel(.company, prefix: "guides/"))) },
    "knowledge-counts": { try wrote(try await $0.send(.knowledgeCounts)) },
    "knowledge-file-renamed": { try wrote(try await $0.send(try .renameKnowledge(knownFile, to: "archive/decisions.md", expectedRevision: 3))) },
    "knowledge-file-deleted": { try wrote(try await $0.send(.deleteKnowledge(knownFile))) },
    "knowledge-file-appended-by-id": {
        let summary = try sent("knowledge-file-appended-by-id", "summary")
        return try wrote(try await $0.send(try .appendKnowledgeRows("knw_00000000-0000-7000-8000-000000000195", rows: [["2026-12-27", "Added by file id"]], summary: summary)))
    },
    "knowledge-file-read": { try wrote(try await $0.send(.knowledgeFile(knownFile))) },
    "knowledge-file-read-raw": { try wrote(try await $0.send(.exactKnowledgeFile(knownFile))) },
    "knowledge-file-created": {
        let content = try sent("knowledge-file-created", "content"), summary = try sent("knowledge-file-created", "summary")
        return try wrote(try await $0.send(try .writeKnowledge(.channel(knowing), path: "decisions.md", content: content, expectedRevision: 0, summary: summary)))
    },
    "knowledge-grep": { try wrote(try await $0.send(.knowledgeLines(holding: "SSO", context: 1))) },
    "knowledge-diff": { try wrote(try await $0.send(.knowledgeDiff(knownFile, from: 1, to: 2))) },
    "knowledge-diff-first": { try wrote(try await $0.send(.knowledgeDiff(knownFile, from: 0, to: 1))) },
    "knowledge-revisions": { try wrote(try await $0.send(.knowledgeRevisions(knownFile))) },
    "knowledge-revisions-with-agent": { try wrote(try await $0.send(.knowledgeRevisions("knw_00000000-0000-7000-8000-000000000193"))) },
    "knowledge-file-restored-trash": { try wrote(try await $0.send(try .restoreKnowledgeFromTrash(knownFile))) },
    "knowledge-file-restored-revision": { try wrote(try await $0.send(try .restoreKnowledge(knownFile, revision: 1, expectedRevision: 4))) },
    "environment-template-terminal-ticket": { try wrote(try await $0.send(try .templateTerminalTicket(channel: environed))) },
    "skill-created": {
        let made = SkillMade(slug: "release-checklist", name: "Release Checklist", description: "Pre-release verification steps.", content: try sent("skill-created", "content_md"), autoAttach: false)
        return try wrote(try await $0.send(try .createSkill(made, in: .company)))
    },
    "skill-updated": {
        let change = SkillChange(name: "Release Checklist v2", content: try sent("skill-updated", "content_md"))
        return try wrote(try await $0.send(try .changeSkill(skilled, change, in: .company)))
    },
    "skill-versions": { try wrote(try await $0.send(.skillVersions(skilled, in: .company))) },
    "skill-rolled-back": { try wrote(try await $0.send(try .rollBackSkill(skilled, to: 1, over: nil, in: .company))) },
    "skill-deleted": { _ = try await $0.send(.deleteSkill(skilled, in: .company)); return Data() },
    "me-skill-created": {
        let made = SkillMade(slug: "standup-notes", name: "Standup Notes", description: "My personal standup template.", content: try sent("me-skill-created", "content_md"), autoAttach: nil)
        return try wrote(try await $0.send(try .createSkill(made, in: .personal)))
    },
    "me-skill-updated": { try wrote(try await $0.send(try .changeSkill(mySkill, SkillChange(content: try sent("me-skill-updated", "content_md")), in: .personal))) },
    "me-skill-versions": { try wrote(try await $0.send(.skillVersions(mySkill, in: .personal))) },
    "me-skill-rolled-back": { try wrote(try await $0.send(try .rollBackSkill(mySkill, to: 1, over: nil, in: .personal))) },
    "me-skill-deleted": { _ = try await $0.send(.deleteSkill(mySkill, in: .personal)); return Data() },
    "channel-skill-attached": { try wrote(try await $0.send(.attachSkill(skilled, channel: skillChannel))) },
    "channel-skill-detached": { _ = try await $0.send(.detachSkill(skilled, channel: skillChannel)); return Data() },
    "channel-skills": { try wrote(try await $0.send(.channelSkills(skillChannel))) },
    "plugins-catalog": { try wrote(try await $0.send(.pluginCatalog)) },
    "me-connectors": { try wrote(try await $0.send(.personalConnectors)) },
    "connector-company-created": {
        let config = ConnectorConfig(allowedHosts: ["api.stripe.com"], authHeader: "Authorization", authScheme: "Bearer")
        let create = ConnectorCreate(slug: "stripe", name: "Company Stripe", provider: .httpAPI, config: config, credentials: try credentials("connector-company-created"), toolPolicies: ["request:write": .known(.askInbox)])
        return try wrote(try await $0.send(try .createConnector(create, personal: false)))
    },
    "connector-channel-created": {
        let create = ConnectorCreate(
            channel: connectedChannel, slug: "linear", name: "Ops Linear", provider: .httpAPI, config: ConnectorConfig(allowedHosts: ["api.linear.app"]),
            credentials: try credentials("connector-channel-created")
        )
        return try wrote(try await $0.send(try .createConnector(create, personal: false)))
    },
    "connector-personal-created": {
        let create = ConnectorCreate(slug: "github", name: "Bob GitHub", provider: .httpAPI, config: ConnectorConfig(allowedHosts: ["api.github.com"]), credentials: try credentials("connector-personal-created"))
        return try wrote(try await $0.send(try .createConnector(create, personal: true)))
    },
    "connector-mcp-created": {
        let create = ConnectorCreate(
            slug: "linear-mcp", name: "Linear MCP", provider: .customMCP, config: ConnectorConfig(url: "https://mcp.linear.app/sse"), credentials: try credentials("connector-mcp-created"),
            toolPolicies: ["create_*": .known(.askInbox), "list_*": .known(.auto)]
        )
        return try wrote(try await $0.send(try .createConnector(create, personal: false)))
    },
    "connector-updated": {
        let change = ConnectorChange(name: "Linear Issues MCP", toolPolicies: ["delete_*": .known(.deny), "list_*": .known(.auto)])
        return try wrote(try await $0.send(try .changeConnector(mcpConnector, change, personal: false)))
    },
    "me-connector-updated": {
        let change = ConnectorChange(name: "Bob Personal API", toolPolicies: ["request:read": .known(.auto)])
        return try wrote(try await $0.send(try .changeConnector(ownConnector, change, personal: true)))
    },
    "connector-deleted": { try answeredNothing(try await $0.send(.deleteConnector(mcpConnector, personal: false))) },
    "me-connector-deleted": { try answeredNothing(try await $0.send(.deleteConnector(ownConnector, personal: true))) },
    "connector-tested-ok": { try wrote(try await $0.send(.testConnector(testedConnector, personal: false))) },
    "connector-tested-failed": { try wrote(try await $0.send(.testConnector(testedConnector, personal: false))) },
    "connector-oauth-apps": { try wrote(try await $0.send(.oauthApps)) },
    "connector-oauth-apps-empty": { try wrote(try await $0.send(.oauthApps)) },
    "connector-oauth-app-put": {
        let change = OAuthAppChange(clientID: "sail-google-client-id", clientSecret: try sent("connector-oauth-app-put", "client_secret"), redirectBaseURL: "https://sail.example.com")
        return try wrote(try await $0.send(try .setOAuthApp(.googleWorkspace, change)))
    },
    "connector-oauth-app-deleted": { try answeredNothing(try await $0.send(.deleteOAuthApp(.googleWorkspace))) },
    "connector-oauth-start-native": {
        try wrote(try await $0.send(try .startOAuth(.new(.googleWorkspace, slug: "google-main", name: "Company Google Workspace"), personal: false)))
    },
    "connector-oauth-reauth-start-native": { try wrote(try await $0.send(try .startOAuth(.again(signedInConnector, provider: .googleWorkspace), personal: false))) },
    "me-connector-oauth-start-native": { try wrote(try await $0.send(try .startOAuth(.new(.googleWorkspace, slug: "my-google", name: "Bob Google"), personal: true))) },
    "connector-oauth-complete": { try wrote(try await $0.send(try .completeOAuth(try completion("connector-oauth-complete"), personal: false))) },
    "runners-with-local": { try wrote(try await $0.send(.runners)) },
    "runner-enrolled-cloud": { try wrote(try await $0.send(try .enrollRunner(RunnerEnroll(name: "hetzner-eu-2", kind: .cloud, maxComputers: 16)))) },
    "runner-enrolled-mac": { try wrote(try await $0.send(try .enrollRunner(RunnerEnroll(name: "Bob MacBook Pro", kind: .mac, maxComputers: 4)))) },
    "runner-deleted": { try answeredNothing(try await $0.send(.revokeRunner("run_00000000000070008000000000000010"))) },
    "template-created": {
        try wrote(try await $0.send(try .createTemplate(NewTemplate(
            slug: "backend", name: "Backend Services", description: "Shared Java + Postgres engineering environment.",
            repositories: [.init(url: "https://github.com/acme/backend.git", path: "backend")], computer: .init(cpu: 4, memory: "8GB", disk: "50GB")
        ))))
    },
    "template-detail": { try wrote(try await $0.send(.namedTemplate("backend"))) },
    "templates": { try wrote(try await $0.send(.templates)) },
    "channel-template-assigned": { try wrote(try await $0.send(try .assignTemplate("backend", channel: "00000000-0000-7000-8000-000000000196"))) },
]

/// The keys of a request's body that hold an instant, by the golden's name: compared as the instants they name, not as their text.
private let instants: [String: [String]] = ["inbox-snoozed": ["until"]]

/// The keys of a recorded request's body this client never sends, by the golden's name: a new thread's `agent`, as the agent a person
/// asks for is sent as a mention, and No agent is offered only where the channel has no default to opt out of (WIRE.md 4n).
private let unsent: [String: [String]] = ["message-refs-create-thread": ["agent"]]

/// The keys of a request's body this client sends that its recording, made before WIRE asked for them, does not hold, by the golden's
/// name (empty once all promoted recordings include their current request fields).
private let unrecorded: [String: [String]] = [:]

/// The keys of an answer this client does not keep, by the golden's name: a claim's token, as a person's claim is theirs by who they
/// are and the app writes to it without one.
private let unkept: [String: [String]] = [
    "task-claimed": ["claim_token"],
    "task-claim-retried": ["claim_token"],
    "skill-created": unkeptOfASkill,
    "skill-updated": unkeptOfASkill,
    "skill-rolled-back": unkeptOfASkill,
    "me-skill-created": unkeptOfASkill + ["scope", "person_id"],
    "me-skill-updated": unkeptOfASkill + ["scope", "person_id"],
    "me-skill-rolled-back": unkeptOfASkill + ["scope", "person_id"],
    "channel-skill-attached": unkeptOfASkill + ["attached_at", "attached_by", "created"],
    "connector-oauth-start-native": ["expires_in"],
    "connector-oauth-reauth-start-native": ["expires_in"],
    "me-connector-oauth-start-native": ["expires_in"],
    "routine-created": ["channel_name", "updated_by", "updated_by_name"],
    "routine-get": ["last_run", "daily_spent_cents", "channel_name", "updated_by", "updated_by_name"],
    "routine-updated": ["channel_name", "updated_by", "updated_by_name"],
    "routine-trigger-manual-created": ["prompt_override"],
    "channel-template-assigned": ["template_name"],
]

/// What a skill's page and form do not say of a skill a write answers: its Markdown's hash, who made it and when, and, attached, who
/// attached it and when (WIRE.md 4p, AE4).
private let unkeptOfASkill = ["content_sha256", "created_by", "created_at"]

/// The keys of each object of a list an answer holds that this client does not keep, by the golden's name: what Configure does not
/// say of a routine, a skill, a connector or a runner (WIRE.md 4o, 4p, 4x, 4y).
private let unkeptInEach: [String: (list: String, keys: [String])] = [
    "routines": ("routines", unkeptOfARoutine),
    "routines-with-triggers-and-spend": ("routines", unkeptOfARoutine),
    "skills": ("skills", unkeptOfASkill),
    "company-agents": ("company_agents", ["channel_name"]),
    "company-agents-harness-auth": ("company_agents", ["channel_name"]),
    "runners": ("runners", ["capabilities_json", "created_by", "created_at"]),
    "runners-draining": ("runners", ["capabilities_json", "created_by", "created_at"]),
    "runners-with-local": ("runners", ["capabilities_json"]),
    "plugins-catalog": ("plugins", ["installed_connectors"]),
    "me-skills": ("skills", ["content_sha256", "created_by", "created_at", "scope", "person_id"]),
    "channel-skills": ("skills", ["content_sha256", "created_by", "created_at", "attached_at", "attached_by"]),
    "routine-triggers": ("triggers", ["prompt_override"]),
]

/// The keys of an object inside an answer this client does not keep, by the golden's name and their paths: what Configure does not say
/// of an enrolled machine.
private let unkeptAt: [String: [[String]]] = [
    "runner-enrolled-cloud": [["runner", "capabilities_json"], ["runner", "created_by"], ["runner", "created_at"]],
    "runner-enrolled-mac": [["runner", "capabilities_json"], ["runner", "created_by"], ["runner", "created_at"]],
]

/// What neither Configure nor the Agents page says of a routine.
private let unkeptOfARoutine = [
    "slug", "prompt", "agent", "approval_policy", "budget_cents", "has_webhook_secret", "last_run_at", "created_by", "created_at", "updated_at",
    "channel_name", "updated_by", "updated_by_name",
]

/// What the server still records of a route this client no longer makes: the legacy `GET /v1/integrations`, which Connectors
/// replaced in both apps (GREENFIELD-UNIFICATION, Wave 1) and which the server deletes in its Slice C, these goldens with it.
private let retired: Set<String> = ["integrations", "integrations-empty"]

/// Every recorded answer carries a `Seq` header (S4 cleared `routine-runs-quiet`), but a native sign-in's start, which writes nothing
/// and is told by no stream (WIRE.md AE5: its state lives ten minutes in the server's memory).
private let unsequenced: Set<String> = ["connector-oauth-start-native", "connector-oauth-reauth-start-native", "me-connector-oauth-start-native"]

/// `exchange` with `keys` taken out of each object of its answer's `list`.
private func dropping(_ keys: [String], inEachOf list: String, from exchange: Exchange) throws -> Exchange {
    let objects = try #require(try json(exchange.body)?[list] as? [[String: Any]])
    return try exchange.altered(at: [list], to: objects.map { $0.filter { !keys.contains($0.key) } })
}

private let refusals: [String: (code: ErrorCode, call: @Sendable (SailClient) async throws -> Void)] = [
    "refusal-client-id-reused": (.conflict, { _ = try await $0.send(.postMessage("Different body.", thread: thread, clientID: ClientID(rawValue: "msg-2"), when: .now)) }),
    "refusal-channel-rename-taken": (.conflict, { _ = try await $0.send(try .renameChannel(menued, to: "taken")) }),
    "refusal-not-found": (.notFound, { _ = try await $0.send(.members(channel: channel)) }),
    "refusal-thread-computer-not-owner": (.forbidden, { _ = try await $0.send(.threadComputer(turned)) }),
    "refusal-computer-start-not-owner": (.forbidden, { _ = try await $0.send(.startComputer(computing)) }),
    "refusal-thread-files-not-owner": (.forbidden, { _ = try await $0.send(.threadFilesTicket(turned)) }),
    "refusal-thread-files-no-computer": (.conflict, { _ = try await $0.send(.threadFilesTicket(capped)) }),
    "refusal-thread-files-stopped": (.workspaceStopped, { _ = try await $0.send(.threadFilesTicket(stopped)) }),
    "refusal-computer-start-no-environment": (.conflict, { _ = try await $0.send(.startComputer(bare)) }),
    "refusal-computer-start-over-cap": (.conflict, { _ = try await $0.send(.startComputer(capped)) }),
    "refusal-computer-stop-not-owner": (.forbidden, { _ = try await $0.send(.stopComputer(ended)) }),
    "refusal-computer-delete-holds-work": (.workspaceHoldsWork, { _ = try await $0.send(try .deleteComputer(ended, confirm: nil)) }),
    "refusal-checkpoint-not-owner": (.forbidden, { _ = try await $0.send(.checkpoints(thread: kept)) }),
    "refusal-checkpoint-not-found": (.notFound, { _ = try await $0.send(.deleteCheckpoint("cp_missing", thread: kept)) }),
    "refusal-checkpoint-turn-open": (.turnOpen, { _ = try await $0.send(try .restoreCheckpoint(keptPoint, thread: kept)) }),
    "refusal-checkpoints-personal-mac": (.conflict, { _ = try await $0.send(.checkpoints(thread: sinceKept)) }),
    "refusal-channel-create-taken": (.conflict, { _ = try await $0.send(.createChannel("app", clientID: ClientID(rawValue: "ch-app-dup"))) }),
    "refusal-channel-create-invalid": (.invalidRequest, { _ = try await $0.send(.createChannel("Bad Name!", clientID: ClientID(rawValue: "ch-bad-name"))) }),
    "refusal-checkpoint-not-running": (.conflict, { _ = try await $0.send(try .keepCheckpoint(thread: kept, label: try sent("refusal-checkpoint-not-running", "label"))) }),
    "refusal-document-diff-too-large": (.requestTooLarge, { _ = try await $0.send(.documentDiff(thread: kept, path: "data/huge.txt")) }),
    "refusal-task-claimed": (.conflict, { _ = try await $0.send(try .claimTask(tasked, clientID: ClientID(rawValue: "claim-2"))) }),
    "refusal-task-move": (.conflict, { _ = try await $0.send(try .changeTask(tasked, TaskChange(stage: .inReview))) }),
    "refusal-inbox-not-yours": (.notFound, { _ = try await $0.send(.done(item: mentioned)) }),
    "refusal-inbox-done-ask": (.conflict, { _ = try await $0.send(.done(item: approval)) }),
    "refusal-inbox-reopen-ended": (.conflict, { _ = try await $0.send(.reopen(item: waitsOnBob)) }),
    "refusal-environment-stale": (.preconditionFailed, { _ = try await $0.send(try .changeEnvironment(channel: environed, withWeb, tag: "9774e4831b84")) }),
    "refusal-environment-invalid": (.invalidRequest, { _ = try await $0.send(try .changeEnvironment(channel: environed, withWeb, tag: "9774e4831b84")) }),
    "refusal-environment-not-yours": (.forbidden, { _ = try await $0.send(try .changeEnvironment(channel: environed, EnvironmentChange(repositories: []), tag: "9774e4831b84")) }),
    "refusal-template-not-admin": (.forbidden, { _ = try await $0.send(try .template(.build, channel: environed)) }),
    "refusal-template-someone-else": (.conflict, { _ = try await $0.send(try .template(.edit, channel: environed)) }),
    "refusal-template-not-editor": (.forbidden, { _ = try await $0.send(try .template(.save(note: try sent("refusal-template-not-editor", "note")), channel: environed)) }),
    "refusal-template-invalid-note": (.invalidRequest, { _ = try await $0.send(try .template(.save(note: try sent("refusal-template-invalid-note", "note")), channel: environed)) }),
    "refusal-template-no-edit": (.conflict, { _ = try await $0.send(try .templateTerminalTicket(channel: environed)) }),
    "refusal-terminals-forbidden": (.forbidden, { _ = try await $0.send(.terminals) }),
    "refusal-thread-rename-forbidden": (.forbidden, { _ = try await $0.send(try .renameThread(renamed, to: "Bob rename", clientID: ClientID(rawValue: "rename-3"))) }),
    "refusal-thread-rename-desk": (.conflict, { _ = try await $0.send(try .renameThread(renamedDesk, to: "Custom desk", clientID: ClientID(rawValue: "rename-5"))) }),
    "refusal-thread-rename-too-long": (.invalidRequest, {
        _ = try await $0.send(try .renameThread(renamed, to: try sent("refusal-thread-rename-too-long", "title"), clientID: ClientID(rawValue: "rename-4")))
    }),
    "knowledge-file-conflict": (.conflict, {
        _ = try await $0.send(try .writeKnowledge(.channel(knowing), path: "decisions.md", content: try sent("knowledge-file-conflict", "content"), expectedRevision: 1))
    }),
    "refusal-knowledge-protected": (.forbidden, {
        let content = try sent("refusal-knowledge-protected", "content")
        _ = try await $0.send(try .writeKnowledge(.company, path: "policies/refunds.md", content: content, expectedRevision: 0))
    }),
    "refusal-knowledge-restore-conflict": (.conflict, { _ = try await $0.send(try .restoreKnowledge(knownFile, revision: 1, expectedRevision: 1)) }),
    "refusal-knowledge-rename-stale-revision": (.conflict, {
        _ = try await $0.send(try .renameKnowledge("knw_00000000-0000-7000-8000-000000000193", to: "guides/renamed.md", expectedRevision: 99))
    }),
    "refusal-knowledge-rename-conflict": (.conflict, { _ = try await $0.send(try .renameKnowledge("knw_00000000-0000-7000-8000-000000000193", to: "handbook.md", expectedRevision: 1)) }),
    "refusal-routine-slug-taken": (.conflict, { _ = try await $0.send(try .createRoutine(RoutineGoldens.refused("morning-triage", name: "Duplicate", prompt: "Duplicate slug check."))) }),
    "refusal-routine-bad-cron": (.invalidRequest, {
        _ = try await $0.send(try .createRoutine(RoutineGoldens.refused("bad-cron", name: "Bad Cron", prompt: "Check.", trigger: .schedule, cron: "not-a-cron")))
    }),
    "refusal-routine-bad-budget": (.invalidRequest, { _ = try await $0.send(try .createRoutine(RoutineGoldens.refused("bad-budget", name: "Bad Budget", prompt: "Check.", budget: -50))) }),
    "refusal-routine-channel-not-member": (.notFound, {
        _ = try await $0.send(try .createRoutine(RoutineGoldens.refused("bob-sneak", name: "Bob Sneak", prompt: "Should be refused.", channel: "00000000-0000-7000-8000-000000000199")))
    }),
    "refusal-routine-not-owner": (.forbidden, { _ = try await $0.send(try .changeRoutine(RoutineGoldens.routine, RoutineGoldens.named("Bob Attempt"))) }),
    "refusal-routine-trigger-bad-cron": (.invalidRequest, { _ = try await $0.send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.badCron)) }),
    "refusal-routine-trigger-unknown-event": (.invalidRequest, { _ = try await $0.send(try .addTrigger(toRoutine: RoutineGoldens.routine, RoutineGoldens.unknownEvent)) }),
    "refusal-routine-grant-not-member": (.forbidden, {
        _ = try await $0.send(try .grant(.postMessage, in: "00000000-0000-7000-8000-000000000199", toRoutine: RoutineGoldens.refusedGrant))
    }),
    "refusal-agent-sign-in-not-owner": (.forbidden, { _ = try await $0.send(try .agentSignInTicket("claude-code", thread: signingIn)) }),
    "refusal-agent-sign-in-unknown": (.notFound, { _ = try await $0.send(try .agentSignInTicket("unknown-agent")) }),
    "refusal-agent-sign-in-code-malformed": (.invalidRequest, {
        _ = try await $0.send(try .submitAgentSignInCode("claude-code", id: guidedClaude, code: try sent("refusal-agent-sign-in-code-malformed", "code")))
    }),
    "refusal-agent-sign-in-code-refused": (.conflict, {
        _ = try await $0.send(try .submitAgentSignInCode("claude-code", id: guidedRefused, code: try sent("refusal-agent-sign-in-code-refused", "code")))
    }),
    "refusal-agent-sign-in-expired": (.conflict, {
        _ = try await $0.send(try .submitAgentSignInCode("claude-code", id: guidedExpired, code: try sent("refusal-agent-sign-in-expired", "code")))
    }),
    "refusal-agent-sign-in-code-busy": (.signInBusy, {
        _ = try await $0.send(try .submitAgentSignInCode("claude-code", id: guidedBusy, code: try sent("refusal-agent-sign-in-code-busy", "code")))
    }),
    "refusal-agent-sign-in-code-timed-out": (.signInTimedOut, {
        _ = try await $0.send(try .submitAgentSignInCode("claude-code", id: guidedSlow, code: try sent("refusal-agent-sign-in-code-timed-out", "code")))
    }),
    "refusal-connector-not-admin": (.forbiddenAdminOnly, {
        let create = ConnectorCreate(slug: "bob-org", name: "Bob Org", provider: .httpAPI, config: ConnectorConfig(allowedHosts: ["api.example.com"]), credentials: try credentials("refusal-connector-not-admin"))
        _ = try await $0.send(try .createConnector(create, personal: false))
    }),
    "refusal-skill-slug-taken": (.conflict, {
        let made = SkillMade(slug: "release-checklist", name: "Dup", description: nil, content: try sent("refusal-skill-slug-taken", "content_md"), autoAttach: false)
        _ = try await $0.send(try .createSkill(made, in: .company))
    }),
    "refusal-skill-not-admin": (.forbiddenAdminOnly, {
        let made = SkillMade(slug: "bob-company", name: "Bob Company", description: nil, content: try sent("refusal-skill-not-admin", "content_md"), autoAttach: false)
        _ = try await $0.send(try .createSkill(made, in: .company))
    }),
    "refusal-skill-content-too-large": (.invalidRequest, {
        let made = SkillMade(slug: "too-big", name: "Too Big", description: nil, content: try sent("refusal-skill-content-too-large", "content_md"), autoAttach: false)
        _ = try await $0.send(try .createSkill(made, in: .company))
    }),
    "refusal-connector-oauth-not-configured": (.notFound, { _ = try await $0.send(try .startOAuth(.new(.googleWorkspace), personal: false)) }),
    "refusal-connector-oauth-state-expired": (.notFound, { _ = try await $0.send(try .completeOAuth(try completion("refusal-connector-oauth-state-expired"), personal: false)) }),
    "refusal-connector-oauth-provider-refused": (.invalidRequest, { _ = try await $0.send(try .completeOAuth(try completion("refusal-connector-oauth-provider-refused"), personal: false)) }),
    "refusal-runner-enroll-not-admin": (.forbiddenAdminOnly, { _ = try await $0.send(try .enrollRunner(RunnerEnroll(name: "unauthorized-cloud", kind: .cloud))) }),
    "refusal-runner-delete-not-found": (.notFound, { _ = try await $0.send(.revokeRunner("run_00000000000070008000000000000099")) }),
]

private func the(_ thread: ChannelThread.Last, read: Int, participants: [String], activity: Int, channel unread: ChannelThread.ChannelUnread? = nil) -> ChannelThread {
    ChannelThread(
        id: "00000000-0000-7000-8000-000000000002", clientID: ClientID(rawValue: "th-1"), channelID: channel, title: "Launch checklist",
        visibility: .known(.channel), owner: ada, participants: participants, last: thread, activity: activity, lastReadSeq: read,
        computer: .init(kind: .known(.none), state: .known(.none)), createdAt: instant, direct: .known(.owner), channel: unread
    )
}

private let ready = ChannelThread.Last(seq: 1, author: ada, text: "Ready to ship.", at: instant)
private let green = ChannelThread.Last(seq: 2, author: ada, text: "Tests are green.", at: instant)
private let app = Channel(
    id: channel, name: "app", agentsPaused: false, unread: false, needsYou: false, notifications: .known(.all), pinned: false
)

private func message(_ seq: Int, _ text: String, clientID: String) -> ChannelMessage {
    ChannelMessage(
        id: "\(thread).\(seq)", clientID: ClientID(rawValue: clientID), threadID: thread, seq: seq, author: ada, at: instant,
        kind: .known(.text), text: text, event: seq == 1 ? 5 : 8
    )
}

@Suite struct ChannelWireTests {
    @Test func everyRecordedExampleOfTheWireIsOneThisClientMakes() throws {
        let exchanges = try Goldens.names(in: "wire").filter { !$0.hasPrefix(Goldens.streamFramePrefix) }
        #expect(Set(wireCalls.keys).union(refusals.keys) == Set(exchanges).subtracting(retired))
        #expect(retired.isSubset(of: Set(exchanges)), "a retired golden the server no longer records leaves this list")
    }

    /// Draft 11: every answer carries `Seq`, a command's too. The examples are recorded before the server sends it on
    /// a command's answer (server item S36), so this cannot pass until they are recorded again.
    @Test func everyRecordedAnswerCarriesItsSeqACommandsToo() throws {
        for name in wireCalls.keys.sorted() where !unsequenced.contains(name) {
            let exchange = try recorded(name)
            guard !exchange.body.isEmpty else { continue }
            #expect(exchange.headers["seq"] != nil, "\(name) has no Seq")
        }
    }

    @Test func nothingThisClientMakesIsLeftAmongTheExamplesItDoesNotKnowYet() throws {
        let waiting = Set(try Goldens.namesWaiting)
        #expect(waiting.isDisjoint(with: Set(wireCalls.keys).union(refusals.keys)), "\(waiting): a file the kit reads moves to wire/")
    }

    @Test(arguments: wireCalls.keys.sorted())
    func theClientSendsTheRecordedRequestAndReadsEveryKeyOfItsAnswer(name: String) async throws {
        let exchange = try recorded(name)
        let (server, client) = served(exchange)
        let call = try #require(wireCalls[name])
        let answer = try await call(client)
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method)
        #expect(request.path == exchange.path)
        #expect(request.headers["Authorization"] == "Bearer tok")
        let sentAsRecorded = without(unsent[name], in: try json(exchange.requestBody))
        #expect(try instantsRead(without(unrecorded[name], in: json(request.body)), at: instants[name]) == instantsRead(sentAsRecorded, at: instants[name]))
        #expect((200 ..< 300).contains(exchange.status))
        guard !exchange.body.isEmpty else { #expect(answer.isEmpty); return }
        let envelope = try #require(try json(exchange.body))
        #expect(envelope["schema_version"] as? Int == 1)
        var kept = try (unkept[name] ?? []).reduce(try exchange.altered(at: ["schema_version"], to: nil)) { try $0.altered(at: [$1], to: nil) }
        if let each = unkeptInEach[name] { kept = try dropping(each.keys, inEachOf: each.list, from: kept) }
        kept = try (unkeptAt[name] ?? []).reduce(kept) { (held: Exchange, path: [String]) throws -> Exchange in try held.altered(at: path.map { $0 as any JSONPathStep }, to: nil) }
        #expect(try json(answer) == json(kept.body), "\(name) holds a key this client drops")
    }

    @Test func aKeyTheModelDoesNotHoldIsSeenAsADifference() async throws {
        let grown = try recorded("thread-created").altered(at: ["pinned"], to: true)
        let (_, client) = served(grown)
        let read = try await wrote(client.send(.startThread(channel: channel, clientID: ClientID(rawValue: "th-1"), title: "t", text: "t")))
        #expect(try json(read) != json(try grown.altered(at: ["schema_version"], to: nil).body))
    }

    @Test(arguments: refusals.keys.sorted())
    func aRefusalIsTheServersOwnWords(name: String) async throws {
        let exchange = try recorded(name)
        let (_, client) = served(exchange)
        let expected = try #require(refusals[name])
        do {
            try await expected.call(client)
            Issue.record("\(name) was not refused")
        } catch let SailError.refused(refusal) {
            let said = try #require(try json(exchange.body)?["error"] as? [String: Any])
            #expect(refusal.code == .known(expected.code))
            #expect(refusal.message == said["message"] as? String)
            let fields = (said["field_errors"] as? [[String: String]] ?? []).map { FieldError(field: $0["field"] ?? "", message: $0["message"] ?? "", remedy: $0["remedy"]) }
            #expect(refusal.fieldErrors == fields)
        }
    }

    @Test func theCallersChannelsAndTheServerAreRead() async throws {
        let (_, client) = served(try recorded("me"))
        let (me, cursor) = try await client.read(.me)
        #expect(me == Me(
            person: .init(id: bob, name: "Bob", role: .known(.member)), server: .init(id: "00000000000000000000000000000001"),
            channels: [Channel(id: channel, name: "app", agentsPaused: false, unread: true, needsYou: false, notifications: .known(.all), pinned: false)],
            inboxOpen: 0, tasksOpen: 0, running: 0, inboxNeedsYou: 0, runningTurns: 0, unreadThreads: 1
        ))
        #expect(cursor == Cursor(8))
    }

    @Test func aMadeOrReadChannelIsTheChannel() async throws {
        for name in ["channel-created", "channel-read"] {
            let (_, client) = served(try recorded(name))
            let made = try await name == "channel-created"
                ? client.send(.createChannel("app", clientID: ClientID(rawValue: "ch-app")))
                : client.send(.readChannel(channel, upTo: Cursor(9)))
            #expect(made == (name == "channel-read"
                ? Channel(id: channel, name: "app", agentsPaused: false, unread: false, readUpTo: 9, needsYou: false, notifications: .known(.all), pinned: false)
                : app), "\(name)")
        }
    }

    @Test func theMembersAreReadWithTheCursorTheyAreTrueAt() async throws {
        let (_, client) = served(try recorded("channel-members"))
        let (members, cursor) = try await client.read(.members(channel: channel))
        #expect(members == MemberList(members: [
            Member(channelID: channel, kind: .known(.person), id: ada, name: "Ada Lovelace", handle: "ada", left: false),
            Member(channelID: channel, kind: .known(.person), id: bob, name: "Bob", handle: "bob", left: false),
        ]))
        #expect(cursor == Cursor(3))
    }

    @Test func thePeopleWhoCanBeAddedAreReadWithTheCursorTheyAreTrueAt() async throws {
        let (_, client) = served(try recorded("channel-candidates"))
        let (listed, cursor) = try await client.read(.candidates(channel: channel))
        #expect(listed == CandidateList(candidates: [Candidate(id: bob, name: "Bob", handle: "bob")]))
        #expect(cursor == Cursor(1))
    }

    @Test func anAddedMemberIsTheMember() async throws {
        let (_, client) = served(try recorded("channel-member-added"))
        let member = try await client.send(.addMember(bob, channel: channel))
        #expect(member == Member(channelID: channel, kind: .known(.person), id: bob, name: "Bob", handle: "bob", left: false))
    }

    @Test func aRemovedMemberAnswersNothing() async throws {
        let (_, client) = served(try recorded("channel-member-removed"))
        #expect(try await client.send(.removeMember(bob, channel: channel)) == NoContent())
    }

    @Test func aPageOfThreadsIsReadWithItsLastAndWhatTheCallerHasRead() async throws {
        let (_, client) = served(try recorded("channel-threads"))
        let (page, cursor) = try await client.read(.threads(channel: channel, limit: 50))
        #expect(page == ThreadPage(threads: [the(green, read: 0, participants: [ada, bob], activity: 8)]))
        #expect(try #require(page.threads.first).isUnread)
        #expect(cursor == Cursor(8))
    }

    @Test func aPageOfThreadsNamesThePageAfterItWhenThereIsOneAndTheNextIsAskedByIt() async throws {
        let (_, client) = served(try recorded("channel-threads").altered(at: ["next"], to: "t.9"))
        #expect(try await client.send(.threads(channel: channel, limit: 50)).next == "t.9")
        #expect(Endpoint.threads(channel: channel, before: "t.9", limit: 50).request.path == "/v1/channels/\(channel)/threads?before=t.9&limit=50")
        #expect(Endpoint.messages(thread: thread, beforeSeq: 2, limit: 50).request.path == "/v1/threads/\(thread)/messages?before_seq=2&limit=50")
    }

    @Test func aStartedThreadIsReadBeginningWithItsFirstMessageRead() async throws {
        let (_, client) = served(try recorded("thread-created"))
        let started = try await client.send(.startThread(
            channel: channel, clientID: ClientID(rawValue: "th-1"), title: "Launch checklist", text: "Ready to ship.", visibility: .channel
        ))
        #expect(started == the(ready, read: 1, participants: [ada], activity: 5, channel: .init(id: channel, unread: false)))
        #expect(!started.isUnread)
    }

    @Test func theParticipantsOfAThreadAreWhatTheAnswerSays() async throws {
        let (_, adding) = served(try recorded("thread-participant-added"))
        #expect(try await adding.send(.addParticipant(bob, thread: thread)) == the(ready, read: 1, participants: [ada, bob], activity: 5))
        let (_, removing) = served(try recorded("thread-participant-removed"))
        #expect(try await removing.send(.removeParticipant(bob, thread: thread)) == the(green, read: 2, participants: [ada], activity: 8))
    }

    /// A rename answers the thread as its read does, titled anew, with the cursor it is true at; cleared, it is untitled (`""`). A
    /// rename that names no client id sends none, and a cleared one sends `title` as null, the key the server requires.
    @Test func aRenamedThreadIsTheThreadTitledAnewAndAClearedOneIsUntitled() async throws {
        let (_, renaming) = served(try recorded("thread-renamed"))
        let (titled, at) = try await renaming.read(try .renameThread(renamed, to: "Launch checklist v2", clientID: ClientID(rawValue: "rename-1")))
        #expect(titled.id == renamed && titled.title == "Launch checklist v2" && titled.lastReadSeq == 1 && at == Cursor(7))
        let (_, clearing) = served(try recorded("thread-title-cleared"))
        let (cleared, clearedAt) = try await clearing.read(try .renameThread(renamed, to: nil, clientID: ClientID(rawValue: "rename-2")))
        #expect(cleared.title.isEmpty && clearedAt == Cursor(8))
        let bare = try Endpoint.renameThread(renamed, to: nil).request
        #expect(bare.method == .patch && bare.path == "/v1/threads/\(renamed)")
        #expect(try JSONSerialization.jsonObject(with: bare.body ?? Data()) as? NSDictionary == ["title": NSNull()])
    }

    @Test func aThreadReadThroughAMessageAnswersWhatIsLeftUnread() async throws {
        let (_, client) = served(try recorded("thread-read"))
        let read = try await client.send(.readThread(thread, through: 1))
        #expect(read.channel == .init(id: channel, unread: true))
        #expect(read.lastReadSeq == 1 && read.isUnread && read.participants == [ada, bob] && read.activity == 8)
    }

    @Test func aPageOfMessagesIsReadInTheOrderSentWithNoHoleInItsSeq() async throws {
        let (_, client) = served(try recorded("thread-messages"))
        let (page, cursor) = try await client.read(.messages(thread: thread, limit: 50))
        #expect(page == MessagePage(messages: [message(2, "Tests are green.", clientID: "msg-2"), message(1, "Ready to ship.", clientID: "th-1")], lastReadSeq: 0))
        let seqs = page.messages.map(\.seq)
        #expect(zip(seqs, seqs.dropFirst()).allSatisfy { $0 - $1 == 1 } && seqs.last == 1)
        #expect(cursor == Cursor(8))
    }

    @Test func aThreadReadMidTurnCarriesTheTurnWithItsWordsAndTheIndexOfTheNextFrame() async throws {
        let (_, client) = served(try recorded("thread-turn-open"))
        let (read, cursor) = try await client.read(.thread(turned))
        #expect(read.turn == .init(turnID: "\(turned).1", agent: "claude-code", since: read.turn?.since ?? .distantPast, doing: "Print probe-ok", words: "done", nextIndex: 1))
        #expect(read.computer == .init(kind: .known(.workspace), state: .known(.running), since: recordedSince))
        #expect(cursor == Cursor(13))
    }

    /// Its owner asks the thread which workspace its computer is, and for a ticket to its terminal by the thread alone: the
    /// server names the session and where it runs; anyone else is refused in words.
    @Test func theOwnerAsksTheThreadForItsComputerAndATerminalTicket() async throws {
        let (_, computerClient) = served(try recorded("thread-computer"))
        let (computer, at) = try await computerClient.read(.threadComputer(turned))
        #expect(computer.place == ThreadPlace(project: "acme", workspace: "try") && computer.kind == .known(.workspace) && at == Cursor(13))
        let (_, ticketClient) = served(try recorded("thread-terminal-ticket"))
        let ticket = try await ticketClient.send(try .threadTerminalTicket(turned))
        #expect(ticket.session == "app-shell" && ticket.start == .attach && ticket.place == ThreadPlace(project: "acme", workspace: "try"))
        #expect(ticket.terminal.ticket == "tkt-golden" && ticket.terminal.address == "127.0.0.1:7900")
        let (_, refusedClient) = served(try recorded("refusal-thread-computer-not-owner"))
        await #expect(throws: SailError.refused(Refusal(code: .known(.forbidden), message: "Only the thread's owner opens its Terminal and Files."))) {
            try await refusedClient.send(.threadComputer(turned))
        }
    }

    /// Its owner lists the thread's terminal sessions by the thread alone: each as the server writes it (ThreadComputers
    /// `toThreadSessionMap`; no golden is recorded yet), an agent's with its harness, a shell's agent null; a computer that does not
    /// run answers its state and none, and a state this app does not know is kept by its word.
    @Test func theOwnerListsTheThreadsTerminalSessions() async throws {
        let body: [String: Any] = [
            "computer": ["state": "running"], "schema_version": 1,
            "sessions": [
                [
                    "name": "app-90ee3572", "opener": "udaychandra", "attached": 0, "created_at": "2026-12-08T12:48:08.014Z",
                    "command": ["claude", "--permission-mode", "bypassPermissions"],
                    "agent": ["harness": "claude-code", "display": "Claude Code", "mode": "bypassPermissions", "login": "inside", "sign_in": false],
                ],
                ["name": "app-shell", "opener": "udaychandra", "attached": 1, "created_at": "2026-12-08T09:00:00.000Z", "command": ["bash", "-l"], "agent": NSNull()],
            ],
        ]
        let path = "/v1/threads/\(turned)/terminal/sessions"
        let (server, client) = served(Exchange(method: "GET", path: path, status: 200, body: try JSONSerialization.data(withJSONObject: body)))
        let listed = try await client.send(.threadSessions(turned))
        let opened = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-12-08T12:48:08.014Z")
        #expect(listed.computer.state == .known(.running) && listed.sessions.map(\.name) == ["app-90ee3572", "app-shell"])
        #expect(listed.sessions.first == ThreadSession(
            name: "app-90ee3572", opener: "udaychandra", attached: 0, createdAt: opened, command: ["claude", "--permission-mode", "bypassPermissions"],
            agent: RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "bypassPermissions", login: "inside")
        ))
        #expect(listed.sessions.last?.agent == nil && listed.sessions.last?.attached == 1)
        let request = try #require(await server.requests.first)
        #expect(request.method == .get && request.path == path && request.body == nil)
        for state in ["stopped", "gone"] {
            let quiet: [String: Any] = ["computer": ["state": state], "sessions": [Any](), "schema_version": 1]
            let (_, stoppedClient) = served(Exchange(method: "GET", path: path, status: 200, body: try JSONSerialization.data(withJSONObject: quiet)))
            let none = try await stoppedClient.send(.threadSessions(turned))
            #expect(none.computer.state.rawValue == state && none.sessions.isEmpty)
        }
    }

    /// Its owner asks the thread for a ticket to its files by the thread alone, with no body: the server says where its computer is;
    /// anyone else, a thread with no computer and a stopped one are refused in words, a stopped one as the host refuses a stopped
    /// workspace's files.
    @Test func theOwnerAsksTheThreadForAFilesTicket() async throws {
        let (server, client) = served(try recorded("thread-files-ticket"))
        let (ticket, at) = try await client.read(.threadFilesTicket(turned))
        #expect(ticket.place == ThreadPlace(project: "acme", workspace: "try") && ticket.terminal.ticket == "tkt-golden" && ticket.terminal.address == "127.0.0.1:7900")
        #expect(at == Cursor(13))
        let request = try #require(await server.requests.first)
        #expect(request.body == nil && request.path == "/v1/threads/\(turned)/files:ticket")
        let refused: [(String, String, ErrorCode, String)] = [
            ("refusal-thread-files-not-owner", turned, .forbidden, "Only this thread's owner opens its files. Ask them, or start a thread of your own."),
            ("refusal-thread-files-no-computer", capped, .conflict, "This thread has no computer yet: start it to open its files."),
            ("refusal-thread-files-stopped", stopped, .workspaceStopped, "This thread's computer is stopped: start it to open its files."),
        ]
        for (name, thread, code, words) in refused {
            let (_, refusedClient) = served(try recorded(name))
            await #expect(throws: SailError.refused(Refusal(code: .known(code), message: words)), "\(name)") { try await refusedClient.send(.threadFilesTicket(thread)) }
        }
    }

    /// Its owner starts the thread's computer: `202` as it begins, `200` with the same body when it is already starting, each with its
    /// `Seq`; while it starts, the owner's read of it says no template version yet, and once a start failed, why.
    @Test func theOwnerStartsTheThreadsComputerAndReadsWhyItFailed() async throws {
        let starting = ChannelThread.Computer(kind: .known(.workspace), state: .known(.starting), since: recordedSince)
        for name in ["thread-computer-start", "thread-computer-start-again"] {
            let (server, client) = served(try recorded(name))
            let (started, at) = try await client.read(.startComputer(computing))
            #expect(started == ComputerAnswer(threadID: computing, computer: starting) && at == Cursor(11), "\(name)")
            let request = try #require(await server.requests.first)
            #expect(request.body == nil && request.path == "/v1/threads/\(computing)/computer:start", "\(name)")
        }
        let (_, readingClient) = served(try recorded("thread-computer-starting"))
        let read = try await readingClient.send(.threadComputer(computing))
        #expect(read.state == .known(.starting) && read.since == recordedSince && read.templateVersion == nil && read.reason == nil)
        #expect(read.place == ThreadPlace(project: "acme", workspace: "t-00000032"))
        let (_, failedClient) = served(try recorded("thread-computer-failed"))
        let failed = try await failedClient.send(.threadComputer(failing))
        #expect(failed.state == .known(.failed) && failed.reason == "Incus could not clone the channel's template: the storage pool is full.")
        #expect(failed.place == ThreadPlace(project: "acme", workspace: "t-00000034"))
        let (_, sharedClient) = served(try recorded("thread-computer"))
        let shared = try await sharedClient.send(.threadComputer(turned))
        #expect(shared.since == recordedSince && shared.templateVersion == nil && shared.place == ThreadPlace(project: "acme", workspace: "try"))
    }

    /// Its owner stops the thread's computer, `202` with it as it stands, done off the request and told `stopped`; looks at what the
    /// stopped computer holds, each repository's work named and counted, one missing, and the word that confirms losing it; is refused
    /// a delete without that word, in words naming what it holds; and deletes it with the word, which the request sends.
    @Test func theOwnerStopsLooksAtAndDeletesTheThreadsComputer() async throws {
        let running = ChannelThread.Computer(kind: .known(.workspace), state: .known(.running), templateVersion: "v4", since: recordedSince)
        let stoppedComputer = ChannelThread.Computer(kind: .known(.workspace), state: .known(.stopped), templateVersion: "v4", since: recordedSince)
        let (stopServer, stopClient) = served(try recorded("thread-computer-stop"))
        let (stopping, stopAt) = try await stopClient.read(.stopComputer(ended))
        #expect(stopping == ComputerAnswer(threadID: ended, computer: running) && stopAt == Cursor(12))
        let stop = try #require(await stopServer.requests.first)
        #expect(stop.method == .post && stop.body == nil && stop.path == "/v1/threads/\(ended)/computer:stop")

        let (lookServer, lookClient) = served(try recorded("thread-computer-holdings"))
        let (looked, lookAt) = try await lookClient.read(.computerHoldings(ended))
        #expect(lookAt == Cursor(14))
        #expect(looked == ComputerHoldings(
            threadID: ended, computer: stoppedComputer, shared: false,
            repositories: [
                .init(
                    path: "workspace/app", uncommitted: .init(shown: ["src/upload.ts", "src/upload.test.ts"], count: 2),
                    untracked: .init(shown: ["notes.md"], count: 1), unpushed: .init(shown: ["4f2a9c1 Retry the upload on a 503"], count: 1)
                ),
                .init(path: "workspace/docs", missing: true),
            ],
            unread: nil, confirm: "3e4322307d4994c99db1a4a2b26c2767536778519f14f30d96c7431fc269b9c5"
        ))
        #expect(!looked.nothing)
        let look = try #require(await lookServer.requests.first)
        #expect(look.method == .get && look.path == "/v1/threads/\(ended)/computer/holdings")

        let (_, refusedClient) = served(try recorded("refusal-computer-delete-holds-work"))
        let words = "This thread's computer is not deleted: workspace/app holds 2 uncommitted changes, 1 untracked file and 1 unpushed commit;"
            + " workspace/docs is not in it. Delete computer in the thread shows what it holds and deletes it once you confirm."
        await #expect(throws: SailError.refused(Refusal(code: .known(.workspaceHoldsWork), message: words))) {
            try await refusedClient.send(try .deleteComputer(ended, confirm: nil))
        }

        let (deleteServer, deleteClient) = served(try recorded("thread-computer-delete"))
        let (deleting, deleteAt) = try await deleteClient.read(try .deleteComputer(ended, confirm: looked.confirm))
        #expect(deleting == ComputerAnswer(threadID: ended, computer: stoppedComputer) && deleteAt == Cursor(14))
        let delete = try #require(await deleteServer.requests.first)
        #expect(try json(delete.body)?["confirm"] as? String == looked.confirm && delete.path == "/v1/threads/\(ended)/computer:delete")
        let told = try #require(try Goldens.object("wire/stream-computer-changed-stopped.json")["data"] as? [String: Any])
        #expect(told["thread_id"] as? String == ended && told["channel_id"] as? String == endedIn)
        #expect((told["object"] as? [String: Any])?["state"] as? String == "stopped")
    }

    /// The cap's refusal names the titles of the owner's threads whose computers run, and sends them to one to stop it there.
    @Test func theCapsRefusalNamesTheRunningThreadsByTitle() async throws {
        let (_, client) = served(try recorded("refusal-computer-start-over-cap"))
        let words = "You have 4 computers running, in “Fix the flaky upload test”, “Docs for the release”, “Bump the SDK” and “Try Postgres 17”."
            + " Stop one in its thread first."
        await #expect(throws: SailError.refused(Refusal(code: .known(.conflict), message: words))) { try await client.send(.startComputer(capped)) }
    }

    /// A computer's change carries the computer as everyone who reads the thread is told it, never why it failed: each state, a
    /// template's version once it is known, and none when it is gone.
    @Test func aComputersChangeCarriesItsStateAndNeverWhyItFailed() throws {
        let told = try ["starting", "running", "failed", "none"].map { name in
            let data = try #require(try Goldens.object("wire/stream-computer-changed-\(name).json")["data"] as? [String: Any])
            let thread = name == "failed" ? failing : computing
            #expect(data["type"] as? String == "computer.changed" && data["thread_id"] as? String == thread && data["channel_id"] as? String == computers)
            let object = try #require(data["object"] as? [String: Any])
            #expect(object["reason"] == nil)
            return try SailJSON.decode(ChannelThread.Computer.self, from: JSONSerialization.data(withJSONObject: object), route: name)
        }
        #expect(told.map(\.state) == [.known(.starting), .known(.running), .known(.failed), .known(.none)])
        #expect(told.map(\.templateVersion) == [nil, "v4", nil, nil] && told.last?.kind == .known(.none) && told.last?.since == nil)
        #expect(told.dropLast().allSatisfy { $0.kind == .known(.workspace) && $0.since != nil })
    }

    /// Rule 16: a save makes another version of the channel's template current, and each thread's own computer is told it
    /// (`template_current`) beside the version it was cloned from, so the thread says "v2 · v3 is current" with no Environment.
    @Test func aComputerIsToldTheVersionASaveMadeCurrentBesideItsOwn() throws {
        let data = try #require(try Goldens.object("wire/stream-computer-changed-template-current.json")["data"] as? [String: Any])
        #expect(data["type"] as? String == "computer.changed")
        let object = try #require(data["object"] as? [String: Any])
        let computer = try SailJSON.decode(ChannelThread.Computer.self, from: JSONSerialization.data(withJSONObject: object), route: "template-current")
        #expect(computer.templateVersion == "v2" && computer.templateCurrent == "v3" && computer.state == .known(.running))
        #expect(computer.standing == .behind(own: "v2", current: "v3"))
    }

    @Test func aTurnsMessagesAreItsTextItsStepsAndItsNoteEachWithItsTurnAndAServerMadeClientID() async throws {
        let (_, client) = served(try recorded("thread-messages-turn"))
        let page = try await client.send(.messages(thread: turned, limit: 50))
        #expect(page.messages.map(\.kind) == [.known(.note), .known(.text), .known(.steps), .known(.text), .known(.text)])
        let steps = page.messages[2]
        #expect(steps.steps == .init(count: 1, seconds: 0) && steps.text == nil && steps.turnID == "\(turned).1")
        #expect(page.messages[3].turnID == "\(turned).1" && page.messages[3].author == "claude-code" && page.messages[3].clientID?.rawValue != "\(turned).1")
        #expect(page.messages[0].turnID == "\(turned).2" && page.messages[1].turnID == nil)
    }

    @Test func anAskIsPutToTheOwnerAndIsOpenAnsweredOrWithdrawnTheSameForEveryoneWhoReadsTheThread() async throws {
        let (_, client) = served(try recorded("thread-messages-ask"))
        let page = try await client.send(.messages(thread: asked, limit: 50))
        #expect(page.messages.map(\.kind) == [.known(.ask), .known(.answer), .known(.ask), .known(.text)])
        let withdrawn = try #require(page.messages[0].ask)
        #expect(withdrawn.withdrawn == "Claude Code no longer waits for this answer." && withdrawn.answered == nil)
        #expect(withdrawn.to == ada && withdrawn.options == [.known(.allow), .known(.deny)] && withdrawn.question == "Write current date into c.txt")
        #expect(page.messages[0].text == nil && page.messages[0].turnID == "\(asked).1" && page.messages[0].clientID != nil)
        let answered = try #require(page.messages[2].ask)
        #expect(answered.answered == .init(by: ada, decision: .known(.allow), answer: "\(asked).3") && answered.withdrawn == nil)
        #expect(page.messages[1].answer == .init(ask: "\(asked).2", decision: .known(.allow)) && page.messages[1].turnID == nil && page.messages[1].text == nil)
        #expect(page.messages[3].ask == nil && page.messages[3].answer == nil)
    }

    /// A thread says on its own object that an ask is open and whom it asks, in its channel's list and in its own read alike.
    @Test func aThreadWithAnOpenAskSaysWhichAskAndWhomItAsks() async throws {
        let open = ChannelThread.Ask(message: "\(asked).2", to: ada, by: "claude-code", summary: "Write current date into stamp.txt")
        let (_, listing) = served(try recorded("channel-threads-ask"))
        let page = try await listing.send(.threads(channel: agents, limit: 50))
        #expect(page.threads.map(\.id) == [asked, turned] && page.threads.map(\.ask) == [open, nil])
        let (_, reading) = served(try recorded("thread-ask-open"))
        let read = try await reading.send(.thread(asked))
        #expect(read.ask == open && read.turn?.turnID == "\(asked).1" && read.task == nil)
    }

    /// A thread on its channel's board carries its task as the server sends it: a limit only when one is set, a claimant and when
    /// the claim began only while one holds it, no `spent` and no `claim_lapses_at`; a stage this client does not know is kept.
    @Test func aThreadsTaskIsReadAsTheServerSendsItAndWrittenBackWhole() async throws {
        let task: [String: Any] = [
            "stage": "in_review", "stage_at": "2026-11-11T09:06:00.656Z", "needs": bob, "accountable": ada, "claimant": bob, "claimed_at": "2026-11-11T09:05:00.656Z", "waits_for": [thread],
        ]
        let exchange = try recorded("thread-ask-open").altered(at: ["task"], to: task)
        let read = try await served(exchange).1.send(.thread(asked))
        #expect(read.task == .init(
            stage: .known(.inReview), stageAt: instant.addingTimeInterval(360), needs: bob, accountable: ada, claimant: bob,
            claimedAt: instant.addingTimeInterval(300), waitsFor: [thread]
        ))
        #expect(read.task?.waitsOn == bob && read.task?.limit == nil)
        #expect(try json(wrote(read))?["task"] as? NSDictionary == task as NSDictionary)
        let nobody = try await served(try exchange.altered(at: ["task", "needs"], to: "nobody").altered(at: ["task", "stage"], to: "parked")).1.send(.thread(asked))
        #expect(nobody.task?.waitsOn == nil && nobody.task?.stage == .unknown("parked"))
    }

    @Test func anAsksRequestIsKeptAsTheServerSentItForTheCardAScreenDraws() async throws {
        let (_, client) = served(try recorded("thread-messages-ask"))
        let request = try #require(try await client.send(.messages(thread: asked, limit: 50)).messages[2].ask?.request)
        guard case let .object(fields) = request else { Issue.record("the request is not an object"); return }
        #expect(fields["type"] == .string("permission") && fields["kind"] == .string("command") && fields["always"] == .array([]))
        #expect(fields["clipped"] == .bool(false) && fields["call"] == .string("toolu_01C2VMe9ubaU1aFMnnUS5nxC"))
    }

    @Test func aTextThatWasCutAtTheLimitSaysSoAndOneThatWasNotSaysNothing() throws {
        let cut = ChannelMessage(id: "m", threadID: thread, seq: 1, author: "claude-code", at: instant, kind: .known(.text), text: "x", clipped: true, event: 1)
        let written = try #require(try JSONSerialization.jsonObject(with: wrote(cut)) as? [String: Any])
        #expect(written["clipped"] as? Bool == true)
        #expect(try SailJSON.decode(ChannelMessage.self, from: wrote(cut), route: "test").clipped == true)
        let whole = ChannelMessage(id: "m", threadID: thread, seq: 1, author: "claude-code", at: instant, kind: .known(.text), text: "x", event: 1)
        #expect(try SailJSON.decode(ChannelMessage.self, from: wrote(whole), route: "test").clipped == nil)
    }

    @Test func aPostedMessageIsTheSameMessageWhenItIsSentAgain() async throws {
        let sent = message(2, "Tests are green.", clientID: "msg-2")
        for name in ["message-posted", "message-posted-again"] {
            let (_, client) = served(try recorded(name))
            #expect(try await client.send(.postMessage("Tests are green.", thread: thread, clientID: ClientID(rawValue: "msg-2"), when: .now)).message == sent)
        }
    }

    @Test func aMessageSentAgainIsTheSameRequestAndWhenItWaitsForTheStepItSaysSo() throws {
        let id = ClientID()
        let first = try Endpoint.postMessage("hi", thread: thread, clientID: id, when: .afterThisStep).request
        #expect(first == (try Endpoint.postMessage("hi", thread: thread, clientID: id, when: .afterThisStep).request))
        #expect(try json(first.body) == ["client_id": id.rawValue, "text": "hi", "when": "after_this_step"])
    }

    /// The recorded post and new thread that name members and an agent (`wire-next/`): sent with `mentions` in the order given, and
    /// with no `mentions` key where they name no one.
    @Test func aPostAndANewThreadSendTheirMentionsInTheOrderGivenAndNoKeyForNone() throws {
        let post = try Exchange("message-posted-mentions", in: "wire-next"), start = try Exchange("thread-created-agent", in: "wire-next")
        let posted = try Endpoint.postMessage("Check the build with Bob.", thread: "00000000-0000-7000-8000-000000000007", clientID: ClientID(rawValue: "msg-mentions"), when: .now, mentions: [bob, "codex"]).request
        #expect(try posted.path == post.path && json(posted.body) == json(post.requestBody))
        let started = try Endpoint.startThread(
            channel: "00000000-0000-7000-8000-000000000005", clientID: ClientID(rawValue: "th-agent-1"), title: "Review build", text: "Take a look at the failing test.",
            visibility: .channel, mentions: ["claude-code"]
        ).request
        #expect(try started.path == start.path && json(started.body) == json(start.requestBody))
        #expect(try json(Endpoint.postMessage("hi", thread: thread, clientID: ClientID(rawValue: "m"), when: .now, mentions: []).request.body) == ["client_id": "m", "text": "hi", "when": "now"])
        #expect(try json(Endpoint.startThread(channel: channel, clientID: ClientID(rawValue: "t"), text: "hi", mentions: []).request.body) == ["client_id": "t", "text": "hi"])
    }

    /// A channel's default agent is set by its id and cleared by `null`, on the channel's own route (WIRE.md section 4n).
    @Test func aChannelsDefaultAgentIsSetByItsIdAndClearedByNull() throws {
        let set = try Endpoint.defaultAgent("codex", channel: channel).request, cleared = try Endpoint.defaultAgent(nil, channel: channel).request
        #expect(set.method == .patch && set.path == "/v1/channels/\(channel)" && cleared.path == set.path)
        #expect(try json(set.body) == ["default_agent": "codex"])
        #expect(String(data: cleared.body ?? Data(), encoding: .utf8) == #"{"default_agent":null}"#)
    }

    @Test func aNewClientIDIsOneTheServerTakesAndNeverTheSameTwice() {
        let (first, second) = (ClientID(), ClientID())
        #expect(first != second)
        #expect(first.rawValue.count <= 64 && first.rawValue.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
    }

    @Test func anAnswerWithNoCursorIsRefusedAsUnreadable() async throws {
        let (_, client) = served(try recorded("channel-members").withoutCursor)
        await #expect(throws: SailError.undecodable(Undecodable(route: "GET /v1/channels/\(channel)/members", field: "Seq", reason: "the header is missing or not a number"))) {
            _ = try await client.read(.members(channel: channel))
        }
    }

    @Test func aVisibilityThisClientDoesNotKnowIsKept() async throws {
        let (_, client) = served(try recorded("thread-created").altered(at: ["visibility"], to: "secret"))
        let started = try await client.send(.startThread(channel: channel, clientID: ClientID(rawValue: "th-1"), title: "t", text: "t"))
        #expect(started.visibility == .unknown("secret"))
    }

    @Test func aMemberKindAndAHarnessThisClientDoesNotKnowAreKept() async throws {
        let members = try recorded("channel-members")
        let known = try await send(members.altered(at: ["members", 0, "harness"], to: "codex").altered(at: ["members", 0, "for_person"], to: bob))
        #expect(known.members[0].harness == .known(.codex) && known.members[0].forPerson == bob && known.members[1].harness == nil)
        let newer = try await send(members.altered(at: ["members", 1, "kind"], to: "bot").altered(at: ["members", 1, "harness"], to: "gemini"))
        #expect(newer.members[1].kind == .unknown("bot") && newer.members[1].harness == .unknown("gemini"))
    }

    @Test func everyHarnessIsKnown() async throws {
        for harness in ["claude-code", "codex", "antigravity"] {
            let listed = try await send(try recorded("channel-members").altered(at: ["members", 0, "harness"], to: harness))
            #expect(listed.members[0].harness == .known(try #require(Member.Harness(rawValue: harness))), "\(harness)")
        }
    }

    @Test func aMessageKindThisClientDoesNotKnowIsKept() async throws {
        let (_, client) = served(try recorded("thread-messages").altered(at: ["messages", 0, "kind"], to: "poll"))
        #expect(try await client.send(.messages(thread: thread, limit: 50)).messages[0].kind == .unknown("poll"))
        for kind in ChannelMessage.Kind.allCases {
            let (_, client) = served(try recorded("thread-messages").altered(at: ["messages", 0, "kind"], to: kind.rawValue))
            #expect(try await client.send(.messages(thread: thread, limit: 50)).messages[0].kind == .known(kind))
        }
    }

    @Test func aComputerKindAndStateThisClientDoesNotKnowAreKept() async throws {
        let (_, client) = served(try recorded("thread-created").altered(at: ["computer"], to: ["kind": "vm", "state": "paused", "template_version": "3"]))
        let computer = try await client.send(.startThread(channel: channel, clientID: ClientID(rawValue: "th-1"), title: "t", text: "t")).computer
        #expect(computer == .init(kind: .unknown("vm"), state: .unknown("paused"), templateVersion: "3"))
    }

    private func send(_ exchange: Exchange) async throws -> MemberList {
        try await served(exchange).1.send(.members(channel: channel))
    }
}

/// `body` without `keys`, which the client does not send.
private func without(_ keys: [String]?, in body: NSDictionary?) -> NSDictionary? {
    guard let body, let keys else { return body }
    var kept = body as? [String: Any] ?? [:]
    for key in keys { kept[key] = nil }
    return kept as NSDictionary
}

/// `body` with the value at each of `keys` read as the instant it names, to the millisecond.
private func instantsRead(_ body: NSDictionary?, at keys: [String]?) throws -> NSDictionary? {
    guard let body, let keys else { return body }
    let read = try keys.reduce(into: body as? [String: Any] ?? [:]) { body, key in
        let text = try #require(body[key] as? String, "\(key) is not an instant")
        let date = try (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? Date.ISO8601FormatStyle().parse(text)
        body[key] = date.milliseconds
    }
    return read as NSDictionary
}

private extension Exchange {
    var withoutCursor: Exchange {
        Exchange(method: method, path: path, status: status, body: body)
    }
}
