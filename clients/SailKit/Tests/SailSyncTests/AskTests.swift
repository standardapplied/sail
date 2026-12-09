#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

private let asked = "00000000-0000-7000-8000-000000000014"

private func frame(_ name: String) throws -> [UInt8] {
    try Wire.recorded(name) { $0["channel_id"] = channelID }
}

private func said(_ seq: Int, _ text: String) -> ChannelMessage {
    ChannelMessage(id: "\(asked).\(seq)", threadID: asked, seq: seq, author: ada, at: .now, kind: .known(.text), text: text, event: 20)
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct AskTests {
    private func listening(holding messages: Bool = true) async throws -> Rig {
        let rig = Rig()
        try rig.warm { writer in
            try writer.put(try recordedThread(id: asked, last: 1, read: 1), at: Cursor(20))
            if messages { try writer.put(MessagePage(messages: [said(1, "go")], lastReadSeq: 1), in: asked, at: Cursor(21)) }
        }
        await rig.listen()
        return rig
    }

    private func ask(in rig: Rig) throws -> ChannelMessage.Ask {
        try #require(rig.copy.messages(in: asked).first { $0.kind == .known(.ask) }?.ask)
    }

    @Test func anAskIsStoredWithItsQuestionOptionsAndRequestAndTheTurnItCameIn() async throws {
        let rig = try await listening()
        await rig.hear(try frame("message-added-ask"))
        let held = try #require(rig.copy.messages(in: asked).last)
        #expect(held.kind == .known(.ask) && held.seq == 2 && held.text == nil && held.turnID == "\(asked).1")
        let ask = try #require(held.ask)
        #expect(ask.to == ada && ask.question == "Write current date into stamp.txt" && ask.options == [.known(.allow), .known(.deny)])
        #expect(ask.answered == nil && ask.withdrawn == nil)
        guard case let .object(request) = ask.request else { Issue.record("the request is not an object"); return }
        #expect(request["type"] == .string("permission") && request["id"] == .string(ask.requestID))
        #expect(rig.copy.thread(asked)?.value.last.seq == 2)
    }

    @Test func anAnswerIsAMessageOfTheThreadAndTheAskThenChangesToAnsweredWithoutMovingTheThreadsLine() async throws {
        let rig = try await listening()
        await rig.hear(try frame("message-added-ask"), try frame("message-added-answer"))
        let before = try #require(rig.copy.thread(asked)?.value)
        #expect(before.last.seq == 3 && rig.copy.messages(in: asked).last?.answer == .init(ask: "\(asked).2", decision: .known(.allow)))
        await rig.hear(try frame("message-changed-answered"))
        let ask = try ask(in: rig)
        #expect(ask.answered == .init(by: ada, decision: .known(.allow), answer: "\(asked).3") && ask.withdrawn == nil)
        let after = try #require(rig.copy.thread(asked)?.value)
        #expect(after.last == before.last && after.activity == before.activity, "a message.changed moves neither last nor activity")
    }

    @Test func aTextThatWasCutIsHeldAsCut() async throws {
        let rig = try await listening()
        await rig.hear(try Wire.recorded("message-added-agent-text") { data in
            data["channel_id"] = channelID
            data["thread_id"] = asked
            var object = data["object"] as? [String: Any] ?? [:]
            object["thread_id"] = asked
            object["id"] = "\(asked).2"
            object["seq"] = 2
            object["clipped"] = true
            data["object"] = object
        })
        #expect(rig.copy.messages(in: asked).last?.clipped == true && rig.copy.messages(in: asked).first?.clipped == nil)
    }

    @Test func aWithdrawnAskKeepsSaysWhyAndItsRequest() async throws {
        let rig = try await listening()
        await rig.hear(try frame("message-added-ask"), try Wire.recorded("message-changed-withdrawn") { data in
            data["channel_id"] = channelID
            guard var object = data["object"] as? [String: Any] else { return }
            object["id"] = "\(asked).2"
            object["seq"] = 2
            data["object"] = object
        })
        let ask = try ask(in: rig)
        #expect(ask.withdrawn == "Claude Code no longer waits for this answer." && ask.answered == nil && ask.question == "Write current date into c.txt")
    }

    @Test func anAskStaysAsItWasToldWhenAnOlderPageOfTheThreadComesAfterItsChange() async throws {
        let rig = try await listening()
        await rig.hear(try frame("message-added-ask"), try frame("message-added-answer"), try frame("message-changed-answered"))
        let page = MessagePage(messages: [said(1, "go"), try Wire.decode(ChannelMessage.self, try Wire.object("stream-message-added-ask"))], lastReadSeq: 1)
        try rig.copy.write { try $0.put(page, in: asked, at: Cursor(22)) }
        #expect(try ask(in: rig).answered != nil, "the page was true before the answer")
    }

    @Test func aChangeOfAMessageNotHeldIsPlacedWhenAPageBringsItAndAnOlderPageDoesNotUndoIt() async throws {
        let rig = try await listening(holding: false)
        await rig.hear(try frame("message-added-ask"), try frame("message-added-answer"), try frame("message-changed-answered"))
        #expect(rig.copy.messages(in: asked).isEmpty, "a lone message is no page of the thread")
        let older = MessagePage(messages: [said(1, "go"), try Wire.decode(ChannelMessage.self, try Wire.object("stream-message-added-ask"))], lastReadSeq: 1)
        try rig.copy.write { try $0.put(older, in: asked, at: Cursor(22)) }
        #expect(rig.copy.messages(in: asked).allSatisfy { $0.ask?.answered == nil }, "a page older than what was told of the thread is not written")
        let current = try Wire.decode(MessagePage.self, try Wire.object("thread-messages-ask"))
        try rig.copy.write { try $0.put(current, in: asked, at: Cursor(28)) }
        #expect(rig.copy.messages(in: asked).map(\.seq) == [1, 2, 3, 4])
        #expect(try ask(in: rig).answered?.answer == "\(asked).3")
        #expect(rig.copy.messages(in: asked).last?.ask?.withdrawn != nil)
    }

    @Test func anAsksOpenTurnKeepsItsWordsAndOnlyTheTurnsTextReplacesThem() async throws {
        let rig = try await listening()
        try rig.copy.write { try $0.put(try recordedThread(id: asked, last: 1, read: 1, turn: "\(asked).1"), at: Cursor(22)) }
        await rig.hear(try Wire.recorded("words") { data in
            data["thread_id"] = asked
            data["turn_id"] = "\(asked).1"
            data["index"] = 0
            data["text"] = "May I?"
        })
        #expect(rig.sync.spoken(in: asked).map(\.text) == ["May I?"])
        await rig.hear(try frame("message-added-ask"))
        #expect(rig.sync.spoken(in: asked).map(\.text) == ["May I?"], "an ask carries the turn's id and replaces nothing")
    }
}
#endif
