import Foundation
import SailAPI
import SailKitTestSupport
import Testing

private let channel = "00000000-0000-7000-8000-000000000053"

private func served(_ name: String) throws -> SailClient {
    SailClient(transport: RecordedServer([try Exchange(name, in: "wire")]), token: "tok")
}

/// `name`'s answer with the first object of its `list` changed by `change`: a word a newer server may send.
private func served(_ name: String, first list: String, _ change: (inout [String: Any]) -> Void) throws -> SailClient {
    let exchange = try Exchange(name, in: "wire")
    var objects = try #require(try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any])[list] as? [[String: Any]] ?? []
    change(&objects[0])
    return SailClient(transport: RecordedServer([try exchange.altered(at: [list], to: objects)]), token: "tok")
}

/// The company's foundations Configure lists, as the server records them (its `ClientGoldensTest`): each read to what Configure says
/// of it, an empty list too, and a word a newer server may send kept as it came.
@Suite struct FoundationsTests {
    @Test func eachIsAPlainGet() {
        let requests = [Endpoint.routines.request, Endpoint.skills.request, Endpoint.integrations.request, Endpoint.runners.request]
        #expect(requests.map(\.route) == ["GET /v1/routines", "GET /v1/skills", "GET /v1/integrations", "GET /v1/runners"] && requests.allSatisfy { $0.body == nil })
    }

    /// The company's people, in the order of their names, each with their handle, their role and their passkeys; a role a newer
    /// server sends is kept as it came.
    @Test func thePeopleAreReadWithTheirHandleRoleAndPasskeys() async throws {
        #expect(Endpoint.people.request.route == "GET /v1/people")
        let (body, at) = try await served("people").read(.people)
        #expect(body.people.map(\.name) == ["Ada Lovelace", "Bob", "Carol"] && at == Cursor(0))
        #expect(body.people.first == CompanyPerson(id: "fde_00000000000000000000000000000001", name: "Ada Lovelace", handle: "ada", role: .known(.admin), passkeys: 2))
        #expect(body.people.map(\.role) == [.known(.admin), .known(.member), .unknown("viewer")])
    }

    /// The agents the company offers, by harness, each saying whether it asks first, which of the caller's channels offer it, and
    /// the caller's own sign-in status.
    @Test func theAgentsSayWhetherTheyAskFirstAndWhereTheyAreOffered() async throws {
        #expect(Endpoint.companyAgents.request.route == "GET /v1/company/agents")
        let (body, at) = try await served("company-agents").read(.companyAgents)
        #expect(at == Cursor(4) && body.agents == [
            CompanyAgent(id: "claude-code", name: "Claude Code", harness: "claude-code", asksFirst: true, channels: [channel, "00000000-0000-7000-8000-000000000054"], signedIn: false, signInFlow: .known(.pasteCode)),
            CompanyAgent(id: "codex", name: "Codex CLI", harness: "codex", asksFirst: false, channels: [channel], signedIn: false, signInFlow: .known(.deviceCode)),
        ])
        let signed = try await served("company-agents", first: "agents") {
            $0["signed_in"] = true
            $0["auth_source"] = "subscription"
        }.send(.companyAgents)
        #expect(signed.agents.first?.signedIn == true && signed.agents.first?.authSource == .known(.subscription))
    }

    @Test func routinesSayWhatWakesThemByTheirSchedule() async throws {
        let body = try await served("routines").send(.routines)
        #expect(body.routines.first == Routine(
            id: "00000000-0000-7000-8000-000000000055", name: "Chief of Staff", channelID: channel, trigger: .known(.schedule), schedule: "0 8 * * 1-5",
            timezone: "UTC", enabled: true, ownerID: "fde_00000000000000000000000000000001",
            description: "Weekday morning operational briefing covering open tasks, pending approvals, and active threads.", threadMode: .known(.newThread),
            nextRunAt: try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-12T08:00:00.000Z")
        ))
        #expect(body.routines.map(\.name) == ["Chief of Staff", "Morning Triage"])
        #expect(try await served("routines-empty").send(.routines).routines.isEmpty)
        let later = try await served("routines", first: "routines") { $0["trigger_kind"] = "on_merge" }.send(.routines)
        #expect(later.routines.first?.trigger == .unknown("on_merge"))
    }

    @Test func skillsSayWhetherEveryChannelTakesThem() async throws {
        let body = try await served("skills").send(.skills)
        #expect(body.skills == [Skill(
            id: "00000000-0000-7000-8000-000000000057", slug: "release-notes", name: "Release Notes",
            description: "Draft user-facing release notes from merged commits.", autoAttach: true,
            content: "# Release Notes\n\nSummarize user-visible changes concisely.", version: 1, updatedBy: "ada", updatedByName: "Ada Lovelace",
            updatedAt: try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z")
        )])
        #expect(try await served("skills-empty").send(.skills).skills.isEmpty)
    }

    @Test func integrationsSayHowTheyAreReachedAndNoSecret() async throws {
        let body = try await served("integrations").send(.integrations)
        #expect(body.integrations == [Integration(id: "00000000-0000-7000-8000-000000000058", slug: "github", name: "GitHub MCP", kind: .known(.mcpStdio), enabled: true)])
        #expect(try await served("integrations-empty").send(.integrations).integrations.isEmpty)
        let grpc = try await served("integrations", first: "integrations") { $0["kind"] = "mcp_grpc" }.send(.integrations)
        #expect(grpc.integrations.first?.kind == .unknown("mcp_grpc"))
    }

    @Test func runnersSayWhereAndHowFull() async throws {
        let body = try await served("runners").send(.runners)
        #expect(body.runners == [
            CompanyRunner(id: "run_00000000000070008000000000000001", name: "cloud-eu-1", kind: .known(.cloud), status: .known(.offline), activeComputers: 0, maxComputers: 16, os: "", arch: ""),
            CompanyRunner(id: "run_00000000000070008000000000000002", name: "ada-macbook", kind: .known(.mac), status: .known(.offline), activeComputers: 0, maxComputers: 2, os: "", arch: ""),
        ])
        #expect(try await served("runners-empty").send(.runners).runners.isEmpty)
        let told = try #require(try Goldens.object("wire/stream-runner-changed.json")["data"] as? [String: Any])
        let object = try JSONSerialization.data(withJSONObject: try #require(told["object"]))
        let runner = try SailJSON.decode(CompanyRunner.self, from: object, route: "runner.changed")
        #expect(runner == CompanyRunner(
            id: "run_00000000000070008000000000000001", name: "cloud-eu-1", kind: .known(.cloud), status: .known(.online), activeComputers: 1, maxComputers: 16,
            os: "linux", arch: "amd64", lastSeen: try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z")
        ))
    }

    /// `foundations.changed` names the kind that changed and which one (WIRE.md 4p); a kind a newer server sends is kept as it came.
    @Test func aFoundationsChangeNamesItsKind() throws {
        let decode = { (json: String) in try SailJSON.decode(FoundationChange.self, from: Data(json.utf8), route: "foundations.changed") }
        let recorded = try #require(try Goldens.object("wire/stream-foundations-changed.json")["data"] as? [String: Any])
        let object = try JSONSerialization.data(withJSONObject: try #require(recorded["object"]))
        #expect(try SailJSON.decode(FoundationChange.self, from: object, route: "foundations.changed") == FoundationChange(kind: .known(.skill), id: "00000000-0000-7000-8000-000000000057"))
        #expect(try decode(#"{"kind":"agent","id":"claude-code"}"#) == FoundationChange(kind: .known(.agent), id: "claude-code"))
        #expect(try decode(#"{"kind":"portal","id":"p1"}"#).kind == .unknown("portal"))
    }

    /// Section W (`W1`–`W8`): connector `foundations.changed`, `GET /v1/me/skills`, draining runner,
    /// `updated_by_name`, computer `ended`, and remote-runner `runner_name` on `computer.changed`.
    @Test func w1ToW8RecordedPhoneEngineeringViewsDecodeCleanly() async throws {
        let connFrame = try #require(try Goldens.object("wire/stream-foundations-changed-connector.json")["data"] as? [String: Any])
        let connObj = try JSONSerialization.data(withJSONObject: try #require(connFrame["object"]))
        #expect(try SailJSON.decode(FoundationChange.self, from: connObj, route: "foundations.changed") == FoundationChange(
            kind: .known(.connector), id: "00000000-0000-7000-8000-000000000162"
        ))

        let recordedAt = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-11T09:00:00.656Z")
        #expect(Endpoint.personalSkills.request.route == "GET /v1/me/skills")
        let emptySkills = try await SailClient(transport: RecordedServer([try Exchange("me-skills-empty", in: "wire")]), token: "tok").send(.personalSkills)
        #expect(emptySkills.skills.isEmpty)
        let mySkills = try await SailClient(transport: RecordedServer([try Exchange("me-skills", in: "wire")]), token: "tok").send(.personalSkills)
        #expect(mySkills.skills == [Skill(
            id: "00000000-0000-7000-8000-000000000163", slug: "pr-checklist", name: "PR Checklist",
            description: "Personal review checks before merging.", autoAttach: false,
            content: "Verify tests, query plans, and wire compatibility.", version: 1, updatedBy: "fde_00000000000000000000000000000002",
            updatedByName: "Bob", updatedAt: recordedAt
        )])

        let draining = try await SailClient(transport: RecordedServer([try Exchange("runners-draining", in: "wire")]), token: "tok").send(.runners)
        #expect(draining.runners == [CompanyRunner(
            id: "run_00000000000070008000000000000010", name: "cloud-eu-2", kind: .known(.cloud),
            status: .known(.draining), activeComputers: 2, maxComputers: 8, os: "linux", arch: "x86_64", lastSeen: recordedAt
        )])

        let endedExchange = try Exchange("thread-computer-ended", in: "wire")
        let ended = try await SailClient(transport: RecordedServer([endedExchange]), token: "tok").send(
            .threadComputer("00000000-0000-7000-8000-000000000169")
        )
        #expect(ended.ended == ThreadComputer.Ended(verb: "stop", reason: "An agent is working in this thread's computer: stop its turn first."))
        #expect(ended.runnerID == "run_00000000000070008000000000000011" && ended.runnerName == "studio-mini" && ended.runnerKind == "personal_mac")

        let changedFrame = try #require(try Goldens.object("wire/stream-computer-changed-remote-runner.json")["data"] as? [String: Any])
        let changedObj = try JSONSerialization.data(withJSONObject: try #require(changedFrame["object"]))
        let computer = try SailJSON.decode(ChannelThread.Computer.self, from: changedObj, route: "computer.changed")
        #expect(computer.runnerID == "run_00000000000070008000000000000011" && computer.runnerName == "studio-mini" && computer.runnerKind == "personal_mac")
    }

    /// Section Y (`Y5`): recorded `POST /v1/channels` refusals (`409 conflict` and `422 invalid_request`) decode cleanly.
    @Test func y5ChannelCreateRefusalsDecodeAsConflictAndInvalidRequest() async throws {
        let cases: [(name: String, channel: String, clientID: String, code: ErrorCode)] = [
            ("refusal-channel-create-taken", "app", "ch-app-dup", .conflict),
            ("refusal-channel-create-invalid", "Bad Name!", "ch-bad-name", .invalidRequest),
        ]
        for item in cases {
            let exchange = try Exchange(item.name, in: "wire-next")
            let client = SailClient(transport: RecordedServer([exchange]), token: "tok")
            do {
                _ = try await client.send(.createChannel(item.channel, clientID: ClientID(rawValue: item.clientID)))
                Issue.record("\(item.name) was not refused")
            } catch let SailError.refused(refusal) {
                #expect(refusal.code == .known(item.code) && !refusal.message.isEmpty)
            }
        }
    }
}
