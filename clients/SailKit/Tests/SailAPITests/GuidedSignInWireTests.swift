import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// Server-driven guided agent sign-in (WIRE.md §4zk, P6 and P8), decoded from the server's recorded
/// `wire/` goldens: Claude Code (`paste_code`), Codex (`device_code`), Antigravity (`paste_code`),
/// polling, code submission, retryable malformed code (`422`), refused/expired codes (`409 conflict`),
/// a code already being verified (`409 sign_in_busy`), a verification that timed out
/// (`504 sign_in_timed_out`), and cancellation (`204`).
@Suite struct GuidedSignInWireTests {
    @Test func startsClaudeCodexAndAntigravityFlowsAsRecorded() async throws {
        let claudeEx = try Exchange("agent-sign-in-start-claude", in: "wire")
        let claudeServer = RecordedServer([claudeEx])
        let (claude, claudeAt) = try await SailClient(transport: claudeServer, token: "tok").read(.startAgentSignIn("claude-code"))
        let claudeReq = try #require(await claudeServer.requests.first)
        #expect(claudeReq.method.rawValue == claudeEx.method && claudeReq.path == claudeEx.path)
        #expect(claudeAt == Cursor(8))
        #expect(claude.id == "sflow_00000000000000000000000000000001")
        #expect(claude.harness == "claude-code" && claude.state == .known(.awaitingCode))
        #expect(claude.codeRequired == true && claude.url?.hasPrefix("https://claude.ai/") == true)
        #expect(claude.codeHint?.contains("#") == true && claude.expiresAt != nil)

        let codexEx = try Exchange("agent-sign-in-start-codex", in: "wire")
        let codex = try await SailClient(transport: RecordedServer([codexEx]), token: "tok").send(.startAgentSignIn("codex"))
        #expect(codex.harness == "codex" && codex.state == .known(.awaitingBrowser))
        #expect(codex.codeRequired == false && codex.userCode == "KELM-Y7DXM")
        #expect(codex.url == "https://auth.openai.com/codex/device" && codex.hint != nil)

        let agyEx = try Exchange("agent-sign-in-start-antigravity", in: "wire")
        let agy = try await SailClient(transport: RecordedServer([agyEx]), token: "tok").send(.startAgentSignIn("antigravity"))
        #expect(agy.harness == "antigravity" && agy.state == .known(.awaitingCode))
        #expect(agy.codeRequired == true && agy.url?.hasPrefix("https://accounts.google.com/") == true)
    }

    @Test func pollsStatusSubmitsCodeAndCancelsAsRecorded() async throws {
        let statusEx = try Exchange("agent-sign-in-status", in: "wire")
        let statusServer = RecordedServer([statusEx])
        let status = try await SailClient(transport: statusServer, token: "tok")
            .send(.agentSignIn("codex", id: "sflow_00000000000000000000000000000003"))
        let statusReq = try #require(await statusServer.requests.first)
        #expect(statusReq.method.rawValue == statusEx.method && statusReq.path == statusEx.path)
        #expect(status.state == .known(.awaitingBrowser) && status.userCode == "KELM-Y7DXM")

        let doneEx = try Exchange("agent-sign-in-code-completed", in: "wire")
        let doneServer = RecordedServer([doneEx])
        let done = try await SailClient(transport: doneServer, token: "tok")
            .send(.submitAgentSignInCode("claude-code", id: "sflow_00000000000000000000000000000001", code: "validcode#validstate"))
        let doneReq = try #require(await doneServer.requests.first)
        #expect(doneReq.method.rawValue == doneEx.method && doneReq.path == doneEx.path)
        #expect(done.state == .known(.completed) && done.url == nil && done.expiresAt == nil)

        let cancelEx = try Exchange("agent-sign-in-cancelled", in: "wire")
        let cancelServer = RecordedServer([cancelEx])
        let (_, cancelAt) = try await SailClient(transport: cancelServer, token: "tok")
            .read(.cancelAgentSignIn("codex", id: "sflow_00000000000000000000000000000003"))
        let cancelReq = try #require(await cancelServer.requests.first)
        #expect(cancelReq.method.rawValue == cancelEx.method && cancelReq.path == cancelEx.path)
        #expect(cancelAt == Cursor(8))
    }

    @Test func malformedRefusedExpiredBusyAndTimedOutCodesDecodeServerRefusals() async throws {
        let cases: [(String, String, String, String, ErrorCode)] = [
            ("refusal-agent-sign-in-code-malformed", "wire", "sflow_00000000000000000000000000000001", "missing-hash", .invalidRequest),
            ("refusal-agent-sign-in-code-refused", "wire", "sflow_00000000000000000000000000000002", "badcode#badstate", .conflict),
            ("refusal-agent-sign-in-expired", "wire", "sflow_00000000000000000000000000000005", "latecode#latestate", .conflict),
            ("refusal-agent-sign-in-code-busy", "wire", "sflow_00000000000000000000000000000006", "second#code", .signInBusy),
            ("refusal-agent-sign-in-code-timed-out", "wire", "sflow_00000000000000000000000000000007", "silent#code", .signInTimedOut),
        ]
        for (golden, folder, id, code, expectedCode) in cases {
            let ex = try Exchange(golden, in: folder)
            let client = SailClient(transport: RecordedServer([ex]), token: "tok")
            do throws(SailError) {
                _ = try await client.send(.submitAgentSignInCode("claude-code", id: id, code: code))
                Issue.record("expected refusal for \(golden)")
            } catch let .refused(refusal) {
                #expect(refusal.code == .known(expectedCode), "\(golden)")
                #expect(!refusal.message.isEmpty, "\(golden)")
            } catch {
                Issue.record("unexpected error for \(golden): \(error)")
            }
        }
    }

    /// `agent_signed_out` notes carry `for_person` (U3) alongside `agent` and short guided copy (P9/U2),
    /// while older servers omitting `for_person` remain decodable and omit `for_person` on re-encode.
    @Test func signedOutNoteFrameCarriesAgentAndForPerson() throws {
        let data = try #require(try Goldens.object("wire-next/stream-message-added-signed-out.json")["data"] as? [String: Any])
        let objectDict = try #require(data["object"] as? [String: Any])
        let object = try JSONSerialization.data(withJSONObject: objectDict)
        let message = try SailJSON.decode(ChannelMessage.self, from: object, route: "stream-message-added-signed-out")
        #expect(message.signedOut == ChannelMessage.SignedOut(agent: "claude-code", forPerson: "fde_00000000000000000000000000000001"))
        #expect(message.text == "Claude Code is not signed in. Sign in, then send your next message.")

        var legacyDict = objectDict
        legacyDict.removeValue(forKey: "for_person")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyDict)
        let legacy = try SailJSON.decode(ChannelMessage.self, from: legacyData, route: "stream-message-added-signed-out-legacy")
        #expect(legacy.signedOut == ChannelMessage.SignedOut(agent: "claude-code", forPerson: nil))
        let reencoded = try #require(try JSONSerialization.jsonObject(with: SailJSON.encode(legacy)) as? [String: Any])
        #expect(reencoded["for_person"] == nil)
    }
}
