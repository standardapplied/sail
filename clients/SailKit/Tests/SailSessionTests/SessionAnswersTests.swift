import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// A command's answer moves no cursor: an event below its `Seq` heard after it is still applied, and one that would take back what
/// the answer set is not.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionAnswersTests {
    /// Another person's message, stored before mine, is heard after my post's answer: it joins in its place, and my post's own event
    /// then makes no second row.
    @Test func aMessageHeardAfterAPostsAnswerWithALowerIDIsStillApplied() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Ready."))
        try await bench.asked("POST /v1/threads/\(threadID)/messages").answer(try Wire.answer("message-posted", seq: 9) { posted in
            posted["client_id"] = id.rawValue
            posted["seq"] = 4
            posted["id"] = "\(threadID).4"
            posted["event"] = 9
            posted["text"] = "Ready."
        })
        await bench.until { bench.store.pending.isEmpty }
        stream.write(try Wire.frame("message-added", id: 8) { line(&$0, seq: 3, event: 8, text: "Wait.", clientID: "msg-ada-3") })
        await bench.until { bench.store.messages.count == 4 }
        #expect(bench.store.messages.map(\.text) == ["Ready to ship.", "Tests are green.", "Wait.", "Ready."])
        stream.write(try Wire.frame("message-added", id: 9) { line(&$0, seq: 4, event: 9, text: "Ready.", clientID: id.rawValue) })
        await bench.until { bench.store.cursor == Cursor(9) }
        #expect(bench.store.messages.map(\.seq) == [1, 2, 3, 4] && bench.store.thread?.last.seq == 4)
    }

    /// A stop's answer holds the thread as of its `Seq`: a change of the thread below it, heard after, does not take it back; one above
    /// it does change it.
    @Test func aThreadChangeBelowAStopsAnswerHeardAfterItDoesNotTakeItBack() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn", at: 9)
        bench.store.interrupt()
        try await bench.asked("POST /v1/threads/\(turnThread):interrupt").answer(try Wire.answer("thread-interrupted", in: "wire-next", seq: 12) {
            $0["title"] = "Stopping"
        })
        await bench.until { bench.store.thread?.title == "Stopping" }
        stream.write(try Wire.frame("thread-changed-turn-open", id: 11) { titled(&$0, "Old") })
        await bench.until { bench.store.cursor == Cursor(11) }
        #expect(bench.store.thread?.title == "Stopping")
        stream.write(try Wire.frame("thread-changed-turn-open", id: 13) { titled(&$0, "New") })
        await bench.until { bench.store.thread?.title == "New" }
    }

    /// A stop on its way says so, and a second press asks nothing more until the server answers; refused, Stop may be pressed
    /// again.
    @Test func aStopOnItsWayIsAskedOnceAndSaysSoUntilItIsAnswered() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn", at: 9)
        bench.store.interrupt()
        let stop = try await bench.asked("POST /v1/threads/\(turnThread):interrupt")
        #expect(bench.store.threadScreen(now: .now)?.composer.stopping == true)
        bench.store.interrupt()
        stop.reply(.failure(.unexpected(route: "POST /v1/threads/{t}:interrupt", status: 503)))
        await bench.until { bench.store.threadScreen(now: .now)?.composer.stopping == false }
        bench.store.interrupt()
        try await bench.asked("POST /v1/threads/\(turnThread):interrupt").answer(try Wire.answer("thread-interrupted", in: "wire-next", seq: 12))
        await bench.until { bench.store.threadScreen(now: .now)?.composer.stopping == false && bench.store.running == 1 }
        #expect(bench.desk.requests.withLock { $0.count { $0.hasSuffix(":interrupt") } } == 2)
    }

    /// A channel read's answer says the channel is read; the person's own change of it below that, heard after, does not un-read it.
    @Test func aChannelChangeBelowAReadsAnswerHeardAfterItDoesNotUnreadIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: true)
        bench.store.read(channel: channelID, upTo: Cursor(8))
        try await bench.asked("POST /v1/channels/\(channelID):read").answer(try Wire.answer("channel-read", seq: 9))
        await bench.until { bench.store.me?.channels.first?.unread == false }
        stream.write(try Wire.frame("channel-changed", id: 7) { unread(&$0) })
        await bench.until { bench.store.cursor == Cursor(7) }
        #expect(bench.store.me?.channels.first?.unread == false)
        stream.write(try Wire.frame("channel-changed", id: 10) { unread(&$0) })
        await bench.until { bench.store.me?.channels.first?.unread == true }
    }

    /// WIRE.md 4c: the same client id and body again answers the same message, so an answer pressed again after a failure is sent as
    /// it was; another answer is another press.
    @Test func anAnswerPressedAgainIsSentUnderTheSameClientIDAndAnotherUnderANewOne() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await openAsk(bench)
        var sent: [[String: AnyHashable]] = []
        for answer in [ChatAnswer.allow, .allow, .deny(nil)] {
            bench.store.answer(ask: theAsk, with: answer)
            let asked = try #require(await bench.desk.asked.next())
            sent.append(try object(asked.request.body))
            asked.reply(.failure(.unreachable("gone")))
            await bench.until { bench.store.answering.isEmpty }
        }
        #expect(sent[0] == sent[1] && sent[1]["client_id"] != sent[2]["client_id"] && sent[2]["decision"] == AnyHashable("deny"))
    }
}

private func line(_ frame: inout [String: Any], seq: Int, event: Int, text: String, clientID: String) {
    var message = frame["object"] as? [String: Any] ?? [:]
    message["seq"] = seq
    message["id"] = "\(threadID).\(seq)"
    message["text"] = text
    message["client_id"] = clientID
    message["event"] = event
    frame["object"] = message
}

private func titled(_ frame: inout [String: Any], _ title: String) {
    var thread = frame["object"] as? [String: Any] ?? [:]
    thread["title"] = title
    frame["object"] = thread
}

private func unread(_ frame: inout [String: Any]) {
    var channel = frame["object"] as? [String: Any] ?? [:]
    channel["unread"] = true
    frame["object"] = channel
}
