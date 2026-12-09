#if HAS_SQLITE
import Foundation
import SailAPI
import SailEvents
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

let app = Channel(id: channelID, name: "app", agentsPaused: false, unread: false)

/// A thread of the recorded `thread` example, made the way a test needs.
func recordedThread(id: String = sharedThread, last seq: Int = 1, read: Int? = 1, author: String = ada, turn: String? = nil) throws -> ChannelThread {
    var object = try Wire.object("thread")
    if let turn { object["turn"] = ["turn_id": turn, "agent": "claude-code", "since": "2026-11-11T09:00:00.656Z"] }
    var last = try Wire.require(object["last"] as? [String: Any], "thread")
    last["seq"] = seq
    last["author"] = author
    object["last"] = last
    object["id"] = id
    object["activity"] = nil
    object["last_read_seq"] = read
    return try Wire.decode(ChannelThread.self, object)
}

extension Rig {
    /// The copy holds the person and `channels`, true at `cursor`, and the server answers `GET /v1/me` the same.
    func warm(_ channels: [Channel] = [app], at cursor: Int = 0, then more: (Writer) throws -> Void = { _ in }) throws {
        let me = Me(person: .init(id: person, name: "Ada"), server: .init(id: serverID), channels: channels, inboxOpen: 0)
        try copy.write { writer in
            try writer.put(me, at: Cursor(cursor))
            try more(writer)
        }
        let wire = channels.map { ["id": $0.id, "name": $0.name, "agents_paused": $0.agentsPaused, "unread": $0.unread ?? false] as [String: Any] }
        answer("GET", "/v1/me", try Wire.me(person: person, channels: wire, seq: cursor))
    }

    /// The engine is started, connected and has read what it reads at `hello`.
    func listen() async {
        sync.start()
        await connect()
        await quiet()
    }

    func hear(_ frames: [UInt8]...) async {
        for frame in frames { server.write(frame) }
        await quiet()
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct StreamExamplesTests {
    @Test func aChannelAddedIsPutAtItsCursor() async throws {
        let rig = Rig()
        try rig.warm([])
        await rig.listen()
        await rig.hear(try Wire.recorded("channel-added"))
        let held = try #require(rig.copy.channel(channelID))
        #expect(held.value == app)
        #expect(held.cursor == Cursor(1))
    }

    @Test func aChannelChangedThatSaysUnreadFalseIsAReadOfTheChannel() async throws {
        let rig = Rig()
        let unread = Channel(id: channelID, name: "app", agentsPaused: false, unread: true)
        try rig.warm([unread], at: 5) { try $0.put(try recordedThread(last: 2, read: 0), at: Cursor(5)) }
        await rig.listen()
        #expect(rig.copy.channel(channelID)?.value.unread == true)
        await rig.hear(try Wire.recorded("channel-changed"))
        #expect(rig.copy.channel(channelID)?.value.unread == false)
        #expect(rig.copy.thread(sharedThread)?.value.isUnread == false)
    }

    @Test func aMessageToldAtACursorBeforeTheReadOfItsChannelDoesNotTurnTheChannelUnreadAgain() async throws {
        let rig = Rig()
        let unread = Channel(id: channelID, name: "app", agentsPaused: false, unread: true)
        try rig.warm([unread], at: 5) { try $0.put(try recordedThread(last: 2, read: 0), at: Cursor(5)) }
        await rig.listen()
        var read = try Wire.object("stream-channel-changed")
        read["unread"] = false
        read["read_up_to"] = 10
        await rig.hear(Wire.change(10, "channel.changed", object: read))
        #expect(rig.copy.channel(channelID)?.value.unread == false)
        await rig.hear(rig.echo(ClientID(rawValue: "theirs"), seq: 3, id: 8, text: "older than the read", by: bob))
        #expect(rig.copy.channel(channelID)?.value.unread == false, "told at 8, the channel was read at 10")
        await rig.hear(rig.echo(ClientID(rawValue: "theirs-2"), seq: 4, id: 11, text: "after the read", by: bob))
        #expect(rig.copy.channel(channelID)?.value.unread == true)
    }

    @Test func aChannelChangedThatSaysWhereThePersonsMarkStandsReadsWhatWasToldUpToItAndNothingAfter() async throws {
        let rig = Rig()
        let unread = Channel(id: channelID, name: "app", agentsPaused: false, unread: true)
        try rig.warm([unread], at: 5) { try $0.put(try recordedThread(last: 2, read: 0), at: Cursor(5)) }
        await rig.listen()
        var read = try Wire.object("stream-channel-changed")
        read["unread"] = true
        read["read_up_to"] = 5
        await rig.hear(Wire.change(10, "channel.changed", object: read))
        #expect(rig.copy.thread(sharedThread)?.value.isUnread == false, "told at 5, read up to 5")
        #expect(rig.copy.channel(channelID)?.value.unread == true, "something newer is unread")
        await rig.hear(rig.echo(ClientID(rawValue: "theirs"), seq: 3, id: 11, text: "after", by: bob))
        #expect(rig.copy.thread(sharedThread)?.value.isUnread == true)
    }

    @Test func aPersonalChannelChangedWithNoReadUpToIsAFrameThisAppCannotReadAndIsSaid() async throws {
        let rig = Rig()
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: true)], at: 5)
        await rig.listen()
        let told = Seen()
        rig.sync.onUnreadable = { told.fields.append($0.field) }
        var read = try Wire.object("stream-channel-changed")
        read["read_up_to"] = nil
        await rig.hear(Wire.change(10, "channel.changed", object: read))
        #expect(told.fields.count == 1 && rig.copy.channel(channelID)?.value.unread == true)
    }

    @Test func aChannelChangedWithNoUnreadIsSharedAndLeavesWhatThePersonHasRead() async throws {
        let rig = Rig()
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: true)], at: 5)
        await rig.listen()
        await rig.hear(try Wire.recorded("channel-changed") { data in
            var object = data["object"] as? [String: Any] ?? [:]
            object["unread"] = nil
            object["name"] = "renamed"
            data["object"] = object
        })
        #expect(rig.copy.channel(channelID)?.value == Channel(id: channelID, name: "renamed", agentsPaused: false, unread: true))
    }

    @Test func aChannelRemovedTakesTheChannelAndItsThreads() async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(), at: Cursor(0)) }
        await rig.listen()
        #expect(rig.copy.thread(sharedThread) != nil)
        await rig.hear(try Wire.recorded("channel-removed"))
        #expect(rig.copy.channel(channelID) == nil)
        #expect(rig.copy.thread(sharedThread) == nil)
    }

    @Test func aHelloOfTheServerTheCopyHoldsStoresNothingAndTheStreamIsLive() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        #expect(rig.sync.status == .live)
        #expect(rig.copy.channel(channelID)?.value == app)
        #expect(rig.server.opened.map(\.path) == ["/v1/stream?after=0"])
        #expect(rig.server.opened.first?.headers["Accept"] == "text/event-stream")
    }

    @Test func aMemberAddedAndChangedArePut() async throws {
        let rig = Rig()
        let lovelace = Member(channelID: channelID, kind: .known(.person), id: ada, name: "Ada Lovelace", left: false)
        try rig.warm { _ = try $0.put(MemberList(members: [lovelace]), in: channelID, at: Cursor(0)) }
        await rig.listen()
        await rig.hear(try Wire.recorded("member-added"))
        #expect(rig.copy.members(of: channelID)?.value.map(\.id).sorted() == [ada, bob])
        await rig.hear(try Wire.recorded("member-changed"))
        #expect(rig.copy.members(of: channelID)?.value.first { $0.id == bob }?.left == true)
    }

    @Test func aMessageAddedMovesItsThreadsLineAndRaisesItsActivityToTheEventsCursor() async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(last: 0, read: 0, author: bob), at: Cursor(0)) }
        await rig.listen()
        await rig.hear(try Wire.recorded("message-added"))
        let held = try #require(rig.copy.thread(sharedThread)?.value)
        #expect(held.last.seq == 1 && held.last.text == "Ready to ship." && held.activity == 5)
    }

    @Test func aMessageAddedToAThreadNotHeldInAHeldListAsksForTheThreadOnce() async throws {
        let rig = Rig(serving: ["thread"])
        try rig.warm { _ = try $0.put(ThreadPage(threads: []), in: channelID, after: nil, at: Cursor(0)) }
        await rig.listen()
        await rig.hear(try Wire.recorded("message-added"))
        #expect(rig.requested("/v1/threads/\(sharedThread)") == 1)
        #expect(rig.copy.wantedThreads(in: channelID).isEmpty == false || rig.copy.thread(sharedThread) != nil)
        #expect(rig.copy.thread(sharedThread)?.value.title == "Launch checklist")
    }

    @Test func aStreamResetOfAllDropsWhatIsHeldAndReadsThePersonAgainAfterItsCursor() async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(), at: Cursor(0)) }
        await rig.listen()
        rig.answer("GET", "/v1/me", try Wire.me(channels: [Wire.app], seq: 12))
        await rig.hear(try Wire.recorded("reset"))
        #expect(rig.copy.thread(sharedThread) == nil)
        #expect(rig.requested("/v1/me") == 2)
        #expect(rig.copy.me()?.cursor == Cursor(12))
    }

    @Test func aThreadAddedWithThePersonsMarkIsPutAndItsMessagesAreRead() async throws {
        let rig = Rig()
        try rig.warm()
        await rig.listen()
        let message = ["id": "\(secretThread).1", "thread_id": secretThread, "seq": 1, "author": bob, "at": "2026-11-11T09:00:00.656Z", "kind": "text", "text": "Restricted note.", "event": 3] as [String: Any]
        rig.answer("GET", "/v1/threads/\(secretThread)/messages", try Wire.answer(["messages": [message], "last_read_seq": 0], seq: 18))
        await rig.hear(try Wire.recorded("thread-added-personal"))
        let held = try #require(rig.copy.thread(secretThread)?.value)
        #expect(held.lastReadSeq == 0 && rig.copy.readIsKnown(thread: secretThread))
        #expect(rig.copy.messages(in: secretThread).map(\.seq) == [1])
    }

    @Test func aThreadAddedToEveryoneIsReadForItsAuthorAndUnreadForAnyoneElse() async throws {
        for (person, unread) in [(ada, false), (bob, true)] {
            let rig = Rig(person: person)
            try rig.warm()
            await rig.listen()
            await rig.hear(try Wire.recorded("thread-added"))
            let held = try #require(rig.copy.thread(sharedThread)?.value)
            #expect(held.isUnread == unread, "\(person)")
            #expect(rig.copy.readIsKnown(thread: sharedThread) == !unread || person == ada)
        }
    }

    @Test func aThreadChangedIsSharedAndLeavesTheMarkThePersonHolds() async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(read: 1), at: Cursor(0)) }
        await rig.listen()
        await rig.hear(try Wire.recorded("thread-changed"))
        let held = try #require(rig.copy.thread(sharedThread)?.value)
        #expect(held.participants == [ada, bob] && held.lastReadSeq == 1)
    }

    @Test func aThreadReadCarriesTheMarkAndIsPutForAPersonWhoDidNotWriteItsLastLine() async throws {
        let rig = Rig(person: bob)
        try rig.warm { try $0.put(try recordedThread(id: secretThread, read: 0), at: Cursor(0)) }
        await rig.listen()
        await rig.hear(try Wire.recorded("thread-read"))
        #expect(rig.copy.thread(secretThread)?.value.lastReadSeq == 1)
    }

    @Test func aThreadRemovedIsGoneAndAnOlderReadOfItDoesNotBringItBack() async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(id: secretThread, read: 0), at: Cursor(0)) }
        await rig.listen()
        await rig.hear(try Wire.recorded("thread-removed"))
        #expect(rig.copy.thread(secretThread) == nil)
        rig.answer("GET", "/v1/threads/\(secretThread)/messages", try Wire.answer(["messages": [], "last_read_seq": 0], seq: 18))
        await rig.hear(try Wire.recorded("thread-added-personal"))
        #expect(rig.copy.thread(secretThread) == nil)
    }

    @Test func aChannelOpenedReadsItsFirstPageAndMembersAndTheNextPageIsAskedByItsToken() async throws {
        let rig = Rig(serving: ["channel-threads-first-page", "channel-threads-next-page", "channel-members"])
        try rig.warm()
        await rig.listen()
        rig.sync.open(channel: channelID)
        await rig.quiet()
        let first = try #require(rig.copy.threads(in: channelID))
        #expect(first.threads.map(\.id) == [otherThread] && first.next == "MjU" && first.cursor == Cursor(25))
        #expect(rig.copy.members(of: channelID)?.value.count == 2)
        rig.sync.olderThreads(in: channelID)
        await rig.quiet()
        let both = try #require(rig.copy.threads(in: channelID))
        #expect(both.threads.map(\.id) == [otherThread, sharedThread] && both.next == nil)
        #expect(rig.copy.thread(sharedThread)?.value.lastReadSeq == 2)
    }

    @Test func aThreadOpenedReadsTheThreadAndItsNewestMessagesAndAThreadHeldAndCurrentReadsNothing() async throws {
        let rig = Rig(serving: ["thread"])
        try rig.warm()
        rig.answer("GET", "/v1/threads/\(sharedThread)/messages", try Wire.page(read: 2, seq: 8))
        await rig.listen()
        rig.sync.open(thread: sharedThread)
        await rig.quiet()
        #expect(rig.copy.thread(sharedThread)?.value.lastReadSeq == 2, "the person wrote message 2, which reads it")
        #expect(rig.copy.messages(in: sharedThread).map(\.seq) == [1, 2])
        let asked = rig.server.requests.count
        rig.sync.close(thread: sharedThread)
        rig.sync.open(thread: sharedThread)
        await rig.quiet()
        #expect(rig.server.requests.count == asked)
    }

    @Test func everyFrameOfTheWireIsOneTheseTestsMakeAndNoneWaitsInWireNext() throws {
        let frames = try Goldens.names(in: "wire").filter { $0.hasPrefix(Goldens.streamFramePrefix) }
        #expect(Set(frames) == Self.frames)
        #expect(Set(try Goldens.namesWaiting).isDisjoint(with: Self.frames))
    }

    private static let frames: Set<String> = [
        "stream-channel-added", "stream-channel-changed", "stream-channel-removed", "stream-hello", "stream-member-added",
        "stream-member-changed", "stream-message-added", "stream-reset", "stream-thread-added-personal", "stream-thread-added",
        "stream-thread-changed", "stream-thread-read", "stream-thread-removed", "stream-words", "stream-message-added-mentions",
        "stream-thread-changed-agent", "stream-live", "stream-thread-changed-turn-open", "stream-thread-changed-turn-closed",
        "stream-message-added-steps", "stream-message-added-note", "stream-message-added-agent-text", "stream-message-added-ask",
        "stream-message-added-answer", "stream-message-changed-answered", "stream-message-changed-withdrawn",
    ]

    @Test func aThreadToldWithATurnAndWithoutItCarriesNoWordsAndNoneAfterItEnds() throws {
        let open = try Wire.decode(ChannelThread.self, try Wire.object("stream-thread-changed-turn-open"))
        #expect(open.turn?.turnID == "\(spokenThread).1" && open.turn?.words == nil && open.turn?.nextIndex == nil)
        #expect(try Wire.decode(ChannelThread.self, try Wire.object("stream-thread-changed-turn-closed")).turn == nil)
    }

    @Test func aThreadChangedThatNamesAnAgentIsReadWithItsDirectionAndKeptAsAnUnknownWhenTheWordIsNew() async throws {
        let object = try Wire.object("stream-thread-changed-agent")
        let thread = try Wire.decode(ChannelThread.self, object)
        #expect(thread.agent == .init(id: "codex", forPerson: ada, direct: .known(.participants), directEffective: .known(.owner)))
        var newer = object
        newer["agent"] = ["id": "codex", "for_person": ada, "direct": "nobody", "direct_effective": "owner"]
        #expect(try Wire.decode(ChannelThread.self, newer).agent?.direct == .unknown("nobody"))
        #expect(try Wire.decode(ChannelThread.self, try Wire.object("stream-thread-changed")).agent == nil)
    }

    @Test func aThreadChangedThatNamesAnAgentIsHeldWithItAndOneThatNamesNoneTakesItAway() async throws {
        let rig = Rig()
        try rig.warm { try $0.put(try recordedThread(), at: Cursor(0)) }
        await rig.listen()
        await rig.hear(try Wire.recorded("thread-changed-agent") { data in
            var object = data["object"] as? [String: Any] ?? [:]
            object["id"] = sharedThread
            object["channel_id"] = channelID
            data["object"] = object
            data["channel_id"] = channelID
            data["thread_id"] = sharedThread
        })
        #expect(rig.copy.thread(sharedThread)?.value.agent?.id == "codex")
        await rig.hear(Wire.change(40, "thread.changed", thread: sharedThread, object: try Wire.object("stream-thread-changed")))
        #expect(rig.copy.thread(sharedThread)?.value.agent == nil)
    }

    @Test func aMessageThatMentionsIsReadWithTheMentionsInTheOrderSentAndOneThatDoesNotHasNone() async throws {
        let message = try Wire.decode(ChannelMessage.self, try Wire.object("stream-message-added-mentions"))
        #expect(message.mentions == [bob, "codex"])
        #expect(try Wire.decode(ChannelMessage.self, try Wire.object("stream-message-added")).mentions == nil)
    }
}
#endif
