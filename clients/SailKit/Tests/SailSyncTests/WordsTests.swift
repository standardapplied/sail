#if HAS_SQLITE
import Foundation
import SailAPI
import SailLocalCopy
@testable import SailSync
import Testing

private let turn = "turn-1"
let spokenThread = "00000000-0000-7000-8000-000000000009"

/// The recorded `words` frame, its `index` and `text` changed as a later frame of the turn's would be.
private func words(_ text: String? = nil, index: Int? = nil, turn name: String = turn) throws -> [UInt8] {
    try Wire.recorded("words") { data in
        if let text { data["text"] = text }
        if let index { data["index"] = index }
        data["turn_id"] = name
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct WordsTests {
    /// The copy holds the thread with `turn` open, as it does when the replay ends; the read that follows says nothing is said yet.
    private func listening(turn open: String? = turn) async throws -> Rig {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(id: spokenThread, last: 1, read: 1, turn: open), at: Cursor(0)) }
        if let open { rig.answer("GET", threadPath, try midTurn(words: "", next: 0, turn: open, seq: 1)) }
        await rig.listen()
        return rig
    }

    @Test func theRecordedWordsAreKeptInMemoryByThreadAndTurnAndTheNextFrameJoinsThem() async throws {
        let rig = try await listening()
        let told = Seen()
        rig.sync.onSpoken = { told.at.append($0) }
        await rig.hear(try words(), try words(" Done.", index: 1), try words(" Done.", index: 1))
        #expect(rig.sync.spoken(in: spokenThread) == [Spoken(turnID: turn, agent: "claude-code", text: "done Done.")])
        #expect(told.at == [spokenThread, spokenThread])
        #expect(rig.copy.messages(in: spokenThread).isEmpty && rig.copy.thread(spokenThread)?.value.last.seq == 1)
    }

    private var threadPath: String { "/v1/threads/\(spokenThread)" }

    /// The recorded read of a thread mid-turn, with the words and the next index the test says.
    private func midTurn(words: String?, next: Int?, turn name: String? = turn, seq: Int = 20) throws -> HTTPResponse {
        var body = try Wire.object("thread-turn-open")
        if let name {
            var open = try Wire.require(body["turn"] as? [String: Any], "turn")
            open["turn_id"] = name
            open["words"] = words
            open["next_index"] = next
            body["turn"] = open
        } else {
            body["turn"] = nil
        }
        return try Wire.answer(body, seq: seq)
    }

    /// The shared `thread.changed` that opens the turn, as the recorded example says it.
    private func turnOpened(_ id: Int, turn name: String = turn) throws -> [UInt8] {
        var object = try Wire.object("stream-thread-changed-turn-open")
        object["id"] = spokenThread
        object["channel_id"] = channelID
        object["last_read_seq"] = nil
        var open = try Wire.require(object["turn"] as? [String: Any], "turn")
        open["turn_id"] = name
        object["turn"] = open
        return Wire.change(id, "thread.changed", channel: channelID, thread: spokenThread, object: object)
    }

    @Test func aHoleInTheIndexHidesTheTurnAndAsksForTheThreadOnceWhoseAnswerSaysWhereTheWordsStand() async throws {
        let rig = try await listening()
        let base = rig.requested(threadPath)
        rig.hold { $0.path == threadPath }
        await rig.hear(try words(), try words("x", index: 3), try words("y", index: 4))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty)
        await rig.until { rig.server.held.count == 1 }
        #expect(rig.requested(threadPath) == base + 1)
        rig.server.release(try midTurn(words: "done Done", next: 3))
        await rig.quiet()
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["done Donexy"])
    }

    @Test func aTurnJoinedPastItsFirstFrameIsHiddenUntilTheThreadIsReadAndFramesBelowItsNextIndexAreAlreadyInIt() async throws {
        let rig = try await listening()
        rig.hold { $0.path == threadPath }
        await rig.hear(try words("middle", index: 4))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty)
        await rig.hear(try words("old", index: 2), try words("e", index: 5))
        await rig.until { rig.server.held.count == 1 }
        rig.server.release(try midTurn(words: "abcd", next: 4))
        await rig.quiet()
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["abcdmiddlee"], "the frame at index 4 is applied, the one below 4 is not")
        await rig.hear(try words("f", index: 6))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["abcdmiddleef"])
    }

    @Test func aThreadAnsweredWithNoTurnTakesWhatWasHeardOfAnyTurn() async throws {
        let rig = try await listening()
        var noTurn = try Wire.object("thread-turn-open")
        noTurn["turn"] = nil
        rig.answer("GET", threadPath, try Wire.answer(noTurn, seq: 22))
        await rig.hear(try words("a"))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["a"])
        await rig.hear(try words("x", index: 9))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty)
    }

    @Test func aTurnWhoseWordsTheServerNoLongerHoldsIsShownNoWords() async throws {
        let rig = try await listening()
        rig.answer("GET", threadPath, try midTurn(words: nil, next: nil))
        await rig.hear(try words("x", index: 2))
        await rig.quiet()
        #expect(rig.sync.spoken(in: spokenThread).isEmpty)
    }

    @Test func aThreadHeldWithATurnOpenIsReadForItsWordsWhenTheReplayEndsForTheServerNeverReplaysThem() async throws {
        let rig = Rig()
        rig.answer("GET", threadPath, try midTurn(words: "so far", next: 7))
        var open = try Wire.object("stream-thread-changed-turn-open")
        open["id"] = spokenThread
        open["last_read_seq"] = 1
        try rig.warm { try $0.put(try Wire.decode(ChannelThread.self, open), at: Cursor(0)) }
        await rig.listen()
        #expect(rig.copy.threadsWithOpenTurn() == [spokenThread])
        #expect(rig.requested(threadPath) == 1 && rig.sync.spoken(in: spokenThread).map(\.text) == ["so far"])
        await rig.hear(try words("!", index: 7))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["so far!"])
    }

    @Test func theEndOfATurnTheMessageOfItsTextThenTheThreadWithNoTurnLeavesNoWords() async throws {
        let rig = try await listening()
        await rig.hear(try words())
        var closed = try Wire.object("stream-thread-changed-turn-closed")
        closed["id"] = spokenThread
        closed["channel_id"] = channelID
        closed["last_read_seq"] = nil
        await rig.hear(rig.echo(ClientID(rawValue: "agent-msg"), seq: 2, id: 9, text: "done", thread: spokenThread, turn: turn, by: "claude-code"))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty)
        await rig.hear(Wire.change(10, "thread.changed", channel: channelID, thread: spokenThread, object: closed))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty && rig.copy.thread(spokenThread)?.value.turn == nil)
    }

    @Test func aThreadToldWithNoTurnTakesTheWordsOfAnyTurnItHeld() async throws {
        let rig = try await listening()
        await rig.hear(try words())
        var closed = try Wire.object("stream-thread-changed-turn-closed")
        closed["id"] = spokenThread
        await rig.hear(Wire.change(10, "thread.changed", channel: channelID, thread: spokenThread, object: closed))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty)
    }

    @Test func aMessageWhoseClientIDIsTheTurnsNameDoesNotReplaceItsWords() async throws {
        let rig = try await listening()
        await rig.hear(try words())
        await rig.hear(rig.echo(ClientID(rawValue: turn), seq: 2, id: 9, text: "Someone's.", thread: spokenThread))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["done"])
    }

    @Test func theMessageWhoseTurnIDIsTheTurnsNameReplacesItsWords() async throws {
        let rig = try await listening()
        await rig.hear(try words())
        await rig.hear(rig.echo(ClientID(rawValue: "agent-msg-1"), seq: 2, id: 9, text: "done Done.", thread: spokenThread, turn: turn))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty)
        #expect(rig.copy.thread(spokenThread)?.value.last.text == "done Done.")
    }

    @Test func onlyTheWordsOfTheTurnTheCopySaysIsOpenAreShown() async throws {
        let rig = try await listening()
        await rig.hear(try words("a"), try words("b", turn: "turn-2"))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["a"], "turn-2 is not open in the thread: its frame is of a turn that is over")
    }

    private func closed() throws -> [UInt8] {
        var closed = try Wire.object("stream-thread-changed-turn-closed")
        closed["id"] = spokenThread
        closed["channel_id"] = channelID
        closed["last_read_seq"] = nil
        return Wire.change(10, "thread.changed", channel: channelID, thread: spokenThread, object: closed)
    }

    @Test func aLastFrameThatComesAfterTheTurnsClosingChangesShowsNothing() async throws {
        let rig = try await listening()
        await rig.hear(rig.echo(ClientID(rawValue: "agent-msg"), seq: 2, id: 9, text: "done", thread: spokenThread, turn: turn, by: "claude-code"), try closed())
        await rig.hear(try words("done"))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty && rig.sync.lane.threads().isEmpty, "the server tells every change of a batch before its words")
        #expect(rig.copy.thread(spokenThread)?.value.turn == nil)
    }

    @Test func aReadAnsweredBeforeTheTurnEndedAndArrivingAfterBringsBackNothing() async throws {
        let rig = try await listening()
        rig.hold { $0.path == threadPath }
        await rig.hear(try words("a"), try words("x", index: 3))
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(rig.echo(ClientID(rawValue: "agent-msg"), seq: 2, id: 9, text: "abc", thread: spokenThread, turn: turn, by: "claude-code"), try closed())
        rig.server.release(try midTurn(words: "abc", next: 3, seq: 8))
        await rig.quiet()
        #expect(rig.sync.spoken(in: spokenThread).isEmpty && rig.copy.thread(spokenThread)?.value.turn == nil)
        #expect(rig.sync.lane.threads().isEmpty, "nothing is kept of a turn the copy says is over")
    }

    @Test func aFrameAfterTheTurnsTextMessageButBeforeItsClosingChangeIsNotTakenNorRead() async throws {
        let rig = try await listening()
        let base = rig.requested(threadPath)
        await rig.hear(try words("a"))
        await rig.hear(rig.echo(ClientID(rawValue: "agent-msg"), seq: 2, id: 9, text: "a", thread: spokenThread, turn: turn, by: "claude-code"))
        await rig.hear(try words("late", index: 4))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty && rig.requested(threadPath) == base)
    }

    @Test func aHelloOrResetThisAppCannotReadDropsTheWordsToo() async throws {
        let rig = try await listening()
        await rig.hear(try words("a"))
        rig.server.write(Wire.sse("reset", ["schema_version": 1, "nonsense": true]))
        await rig.until { rig.sync.status == .reconnecting(.closed) }
        #expect(rig.sync.spoken(in: spokenThread).isEmpty && rig.sync.lane.threads().isEmpty)
    }

    @Test func aReconnectKeepsTheWordsOfATurnTheCopyHoldsOpenAndTheReadThatFollowsJoinsOrReplacesThem() async throws {
        let rig = Rig()
        var open = try Wire.object("stream-thread-changed-turn-open")
        open["id"] = spokenThread
        open["last_read_seq"] = 1
        var turned = try Wire.require(open["turn"] as? [String: Any], "turn")
        turned["turn_id"] = turn
        open["turn"] = turned
        try rig.warm { try $0.put(try Wire.decode(ChannelThread.self, open), at: Cursor(0)) }
        rig.hold { $0.path == threadPath }
        await rig.listen()
        await rig.until { rig.server.held.count == 1 }
        rig.server.release(try midTurn(words: "", next: 0))
        await rig.quiet()
        await rig.hear(try words("a"), try words("b", index: 1))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["ab"])
        rig.server.drop()
        await rig.wait(.milliseconds(500))
        await rig.connect()
        await rig.until { rig.server.held.count == 1 }
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["ab"], "kept until the read answers")
        rig.server.release(try midTurn(words: "abcd", next: 4))
        await rig.quiet()
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["abcd"], "the answer is ahead of what was held")
    }

    @Test func anAnswerBehindWhatWasHeardSinceTheReadWasAskedLeavesWhatIsAheadAndTheNextFrameJoinsIt() async throws {
        let rig = try await listening()
        let base = rig.requested(threadPath)
        rig.hold { $0.path == threadPath }
        await rig.hear(try words("a"), try words("c", index: 2))
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(try words("b", index: 1), try words("d", index: 3))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["abcd"])
        rig.server.release(try midTurn(words: "abc", next: 3))
        await rig.quiet()
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["abcd"], "the answer was true before frame 3")
        await rig.hear(try words("e", index: 4))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["abcde"])
        #expect(rig.requested(threadPath) == base + 1, "the next frame is not a hole")
    }

    @Test func anOlderEventsTurnNeverTakesTheWordsOfTheTurnTheCopySays() async throws {
        let rig = try await listening()
        rig.hold { $0.path == threadPath }
        await rig.hear(try words("a"), try words("x", index: 3))
        await rig.until { rig.server.held.count == 1 }
        rig.server.release(try midTurn(words: "hello", next: 5, turn: "turn-2", seq: 50))
        await rig.quiet()
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["hello"] && rig.copy.thread(spokenThread)?.value.turn?.turnID == "turn-2")
        await rig.hear(try closed())
        #expect(rig.copy.thread(spokenThread)?.value.turn?.turnID == "turn-2", "the copy refuses the older change")
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["hello"], "and the lane takes nothing from an event the copy refused")
    }

    @Test func anAnswerThatLeavesAHoleBehindFramesHeardSinceIsAskedForOnceMore() async throws {
        let rig = try await listening()
        let base = rig.requested(threadPath)
        rig.hold { $0.path == threadPath }
        await rig.hear(try words("a"), try words("x", index: 3))
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(try words("y", index: 4), try words("z", index: 5))
        rig.server.release(try midTurn(words: "a", next: 1, seq: 20))
        await rig.until { rig.server.held.count == 1 }
        #expect(rig.requested(threadPath) == base + 2, "the answer is older than the frames that came after it: the thread is read again")
        rig.server.release(try midTurn(words: "abcdefg", next: 6, seq: 30))
        await rig.quiet()
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["abcdefg"])
    }

    @Test func aReadStoppedWhoseTransportStillAnswersWritesNothingAndSaysNothing() async throws {
        let rig = try await listening()
        rig.hold { $0.path == threadPath }
        await rig.hear(try words("a"), try words("x", index: 3))
        await rig.until { rig.server.held.count == 1 }
        let told = Seen()
        rig.sync.onSpoken = { told.at.append($0) }
        let before = rig.copy.thread(spokenThread)
        rig.sync.stop()
        rig.server.release(try midTurn(words: "abcdefg", next: 7, turn: "turn-2", seq: 99))
        await rig.settle()
        #expect(rig.copy.thread(spokenThread) == before && told.at.isEmpty)
    }

    @Test func aReadEndedWhoseTransportAnswersAnywayWritesNothingAndSaysNothing() async throws {
        let rig = try await listening()
        rig.server.ignoresCancellation = true
        rig.hold { $0.path == threadPath }
        await rig.hear(try words("a"), try words("x", index: 3))
        await rig.until { rig.server.held.count == 1 }
        let told = Seen()
        rig.sync.onSpoken = { told.at.append($0) }
        let before = rig.copy.thread(spokenThread)
        rig.sync.stop()
        rig.server.release(try midTurn(words: "abcdefg", next: 7, turn: "turn-2", seq: 99))
        await rig.untilReached { rig.server.held.isEmpty }
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(rig.copy.thread(spokenThread) == before && told.at.isEmpty, "a read told to end writes nothing though its answer came")
    }

    @Test func aFrameForAThreadTheCopyDoesNotHoldIsDroppedAndTheThreadIsReadAtOnceWhenItIsAddedMidTurn() async throws {
        let rig = Rig()
        try rig.warm()
        rig.answer("GET", threadPath, try midTurn(words: "so far", next: 7, seq: 20))
        await rig.listen()
        await rig.hear(try words("a"))
        #expect(rig.sync.lane.threads().isEmpty && rig.requested(threadPath) == 0, "the thread is not held: nothing is kept, nothing is read")
        var added = try Wire.object("stream-thread-changed-turn-open")
        added["id"] = spokenThread
        added["channel_id"] = channelID
        added["last_read_seq"] = nil
        var turned = try Wire.require(added["turn"] as? [String: Any], "turn")
        turned["turn_id"] = turn
        added["turn"] = turned
        await rig.hear(Wire.change(9, "thread.added", thread: spokenThread, object: added))
        #expect(rig.requested(threadPath) == 1, "held mid-turn: its words are read now, not when the next frame comes")
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["so far"])
    }

    @Test func aFrameThatWouldLeaveAHoleForAThreadTheCopyDoesNotHoldAsksForNoRead() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        await rig.hear(try words("x", index: 3))
        #expect(rig.requested(threadPath) == 0 && rig.sync.lane.threads().isEmpty, "a thread not held is not on a screen: no read for its words")
    }

    @Test func aTurnThatOpensWhileTheAppListensStartsAtIndexZeroAndIsNotRead() async throws {
        let rig = try await listening(turn: nil)
        var opened = try Wire.object("stream-thread-changed-turn-open")
        opened["id"] = spokenThread
        opened["last_read_seq"] = nil
        var turned = try Wire.require(opened["turn"] as? [String: Any], "turn")
        turned["turn_id"] = turn
        opened["turn"] = turned
        await rig.hear(Wire.change(9, "thread.changed", channel: channelID, thread: spokenThread, object: opened))
        #expect(rig.copy.thread(spokenThread)?.value.turn?.turnID == turn && rig.requested(threadPath) == 0)
        await rig.hear(try words("a"))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["a"] && rig.requested(threadPath) == 0)
    }

    @Test(arguments: ["steps", "note", "ask"])
    func onlyTheTurnsTextMessageReplacesItsWordsAMessageOfAnotherKindWithItsIdDoesNot(kind: String) async throws {
        let rig = try await listening()
        await rig.hear(try words("a"))
        var message: [String: Any] = ["id": "\(spokenThread).2", "client_id": "srv-1", "thread_id": spokenThread, "seq": 2, "author": "claude-code", "at": "2026-11-11T09:00:00.656Z", "kind": kind, "turn_id": turn, "event": 9]
        if kind == "steps" { message["steps"] = ["count": 1, "seconds": 0] } else { message["text"] = "x" }
        await rig.hear(Wire.change(9, "message.added", thread: spokenThread, object: message))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["a"], "\(kind)")
    }

    @Test func wordsAreNeverStoredSoAReopenedCopyHoldsNone() async throws {
        let rig = try await listening()
        await rig.hear(try words())
        rig.relaunch()
        #expect(rig.sync.spoken(in: spokenThread).isEmpty)
    }

    @Test func aResetOfAnotherChannelReadsNoThreadWhoseWordsAreKnown() async throws {
        let rig = try await listening()
        await rig.hear(try words("a", index: 0))
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["a"])
        let base = rig.requested(threadPath)
        await rig.hear(Wire.reset(["channel_id": "00000000-0000-7000-8000-0000000000ff"], cursor: 3))
        #expect(rig.requested(threadPath) == base, "the thread is outside the scope and its words are known: nothing is read")
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["a"])
    }

    @Test func aResetOfAllReadsTheThreadsWhoseTurnTheCopyHoldsOpenWhenTheyAreHeldAgain() async throws {
        let rig = try await listening()
        await rig.hear(try words("a", index: 0))
        rig.answer("GET", "/v1/me", try Wire.me(channels: [Wire.app], seq: 30))
        await rig.hear(Wire.reset(cursor: 30))
        #expect(rig.copy.thread(spokenThread) == nil && rig.sync.spoken(in: spokenThread).isEmpty && rig.sync.lane.threads().isEmpty)
    }

    @Test func anAnswerWithNoTurnStillAsksForTheReadThatFramesHeardSinceNeedWhenTheCopyHoldsTheTurnOpen() async throws {
        let rig = try await listening(turn: nil)
        rig.hold { $0.path == threadPath }
        rig.sync.read(.thread(spokenThread))
        await rig.until { rig.server.held.count == 1 }
        await rig.hear(try turnOpened(10))
        #expect(rig.copy.thread(spokenThread)?.value.turn?.turnID == turn)
        await rig.hear(try words("b", index: 1))
        rig.server.release(try midTurn(words: nil, next: nil, turn: nil, seq: 5))
        await rig.until { rig.requested(threadPath) == 2 }
        rig.server.release(try midTurn(words: "a", next: 1, seq: 11))
        await rig.quiet()
        #expect(rig.requested(threadPath) == 2, "the words have a hole: one read more, which settles them")
        #expect(rig.sync.spoken(in: spokenThread).map(\.text) == ["ab"])
    }

    @Test func aPageThatBringsTheTurnsTextWhileTheCopySaysTheTurnIsOpenShowsTheTextAndNotTheWords() async throws {
        let rig = try await listening()
        await rig.hear(try words("done", index: 0))
        let text: [String: Any] = [
            "id": "\(spokenThread).2", "client_id": "agent-msg", "thread_id": spokenThread, "seq": 2, "author": "claude-code",
            "at": "2026-11-11T09:00:00.656Z", "kind": "text", "text": "done", "event": 30, "turn_id": turn,
        ]
        let first: [String: Any] = [
            "id": "\(spokenThread).1", "client_id": "m1", "thread_id": spokenThread, "seq": 1, "author": ada,
            "at": "2026-11-11T09:00:00.656Z", "kind": "text", "text": "go", "event": 3,
        ]
        let told = Seen()
        rig.sync.onSpoken = { told.at.append($0) }
        rig.answer("GET", "\(threadPath)/messages?limit=50", try Wire.answer(["messages": [text, first], "last_read_seq": 1], seq: 30))
        rig.sync.open(thread: spokenThread)
        await rig.quiet()
        #expect(rig.copy.messages(in: spokenThread).contains { $0.turnID == turn && $0.text == "done" })
        #expect(rig.sync.spoken(in: spokenThread).isEmpty && told.at == [spokenThread], "the words give way to the text, and the screen is told")
        await rig.hear(try words("late", index: 1))
        #expect(rig.sync.spoken(in: spokenThread).isEmpty, "a frame of the turn after its text is taken by no one")
    }
}
#endif
