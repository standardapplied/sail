import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// A company agent's ask for leave and a routine's wake, as the recorded wire carries them (`wire-next/`, WIRE.md section 4v, K3a
/// and K3f): every field of `approval` read where the server sent it, and the trigger of a wake read off its note.
@Suite struct ApprovalWireTests {
    /// The recorded answer `name`'s body, as JSON.
    private func body(_ name: String) throws -> [String: Any] {
        let exchange = try Goldens.object("wire-next/\(name).json")
        return try #require((exchange["response"] as? [String: Any])?["body"] as? [String: Any])
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ object: Any) throws -> Value {
        try SailJSON.decode(type, from: JSONSerialization.data(withJSONObject: object), route: "test")
    }

    /// The approval of the recorded inbox item `name`.
    private func inboxApproval(_ name: String) throws -> Approval {
        let item = try #require((try body(name)["items"] as? [[String: Any]])?.first)
        return try decode(Approval.self, try #require(item["approval"]))
    }

    @Test func aPlanCarriesEachThreadItWouldStartWithItsChannelAndAgent() throws {
        let approval = try inboxApproval("inbox-approval-spawn-plan")
        #expect(approval.action == .known(.spawnPlan) && approval.agent == "claude-code")
        #expect(approval.routineID == "00000000-0000-7000-8000-000000000072" && approval.routineName == "Chief of Staff")
        #expect(approval.spawnPlan == [
            Approval.Planned(channelID: "00000000-0000-7000-8000-000000000071", channelName: "acme", title: "Verify staging deploy", agent: "claude-code"),
            Approval.Planned(channelID: "00000000-0000-7000-8000-000000000074", channelName: "sales", title: "Draft renewal summary", agent: "codex"),
        ])
        #expect(approval.text == nil && approval.alwaysAllowScope == nil && approval.targetThreadID == nil)
    }

    @Test func aPostCarriesWhereItGoesItsWholeTextAndTheGrantOffered() throws {
        let approval = try inboxApproval("inbox-approval-post-message")
        #expect(approval == Approval(
            action: .known(.postMessage), agent: "claude-code", routineID: "00000000-0000-7000-8000-000000000072", routineName: "Chief of Staff",
            targetChannelID: "00000000-0000-7000-8000-000000000074", targetChannelName: "sales", targetThreadID: "00000000-0000-7000-8000-000000000075",
            targetThreadTitle: "Northwind renewal", text: "Heads up: Northwind legal redlines are ready for sign-off before Friday.",
            mentions: ["fde_00000000000000000000000000000002"], spawnPlan: nil,
            alwaysAllowScope: Approval.Scope(kind: "channel_outbound_post", channelID: "00000000-0000-7000-8000-000000000074", channelName: "sales")
        ))
    }

    @Test func anAskMessageCarriesItsApprovalAndTheWakeBeforeItSaysWhatWokeIt() throws {
        let page = try decode(MessagePage.self, try body("thread-messages-routine-woke-and-ask"))
        let ask = try #require(page.messages.first { $0.kind == .known(.ask) }?.ask)
        #expect(ask.approval == (try inboxApproval("inbox-approval-post-message")))
        #expect(ask.options == [.known(.allow), .known(.allowAlways), .known(.deny)])
        let note = try #require(page.messages.first { $0.kind == .known(.note) })
        #expect(note.woke == ChannelMessage.Woke(trigger: .known(.schedule), label: "weekdays 08:30"))
        #expect(note.spawned == nil && note.text == "Woke on schedule, weekdays 08:30")
        #expect(page.messages.first { $0.kind == .known(.ask) }?.woke == nil)
    }

    /// An answer that allows always, or that edits the draft first, is read as an answer of its decision; the edited text itself is not
    /// read (the card does not offer Edit first).
    @Test(arguments: [("ask-answered-allow-always", ChatDecision.allowAlways), ("ask-answered-edited-text", .allow)])
    func anAnswerToAnApprovalIsReadByItsDecision(name: String, decision: ChatDecision) throws {
        let message = try decode(ChannelMessage.self, try body(name))
        #expect(message.kind == .known(.answer) && message.answer?.decision == .known(decision))
    }

    @Test func anActionThisClientDoesNotKnowIsKeptByItsWordAndAWakeAndAnApprovalSurviveTheirOwnEncoding() throws {
        let unknown = try decode(Approval.self, ["action": "send_fax", "agent": "codex"])
        #expect(unknown.action == .unknown("send_fax") && unknown.agent == "codex" && unknown.spawnPlan == nil)
        let note = ChannelMessage(
            id: "t.1", threadID: "t", seq: 1, author: "claude-code", at: Date(timeIntervalSince1970: 0), kind: .known(.note), text: "Woke",
            woke: .init(trigger: .known(.event), label: "a new thread in # sales")
        )
        let read = try decode(ChannelMessage.self, try JSONSerialization.jsonObject(with: SailJSON.encode(note)))
        #expect(read.woke == note.woke && read.reason == "routine_woke")
        let asked = try decode(Approval.self, try JSONSerialization.jsonObject(with: SailJSON.encode(try inboxApproval("inbox-approval-spawn-plan"))))
        #expect(asked == (try inboxApproval("inbox-approval-spawn-plan")))
    }
}
