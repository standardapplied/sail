import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

/// What the channels screens draw, derived from the store.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ScreensTests {
    /// Five minutes and a second after the recorded threads' newest line, clear of a millisecond's rounding.
    static let now = Date(timeIntervalSince1970: Double(Goldens.pinnedMilliseconds) / 1000 + 301)

    @Test func theSidebarListsTheChannelsAsTheServerDoesThenThisMac() async throws {
        let bench = Bench()
        #expect(bench.store.sidebar() == [.thisMac])
        try await start(bench, channels: [channel(elsewhere, "web", unread: nil), channel(channelID, "app", unread: true)])
        #expect(bench.store.sidebar() == [
            .channel(SidebarChannel(id: elsewhere, name: "web", unread: false, agentsPaused: false)),
            .channel(SidebarChannel(id: channelID, name: "app", unread: true, agentsPaused: false)), .thisMac,
        ])
    }

    /// A channel whose agents someone paused says so in the sidebar from the event alone: nothing is read for it.
    @Test func theSidebarSaysAChannelsAgentsArePausedFromTheStream() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let asked = bench.gets
        stream.write(try Wire.frame("channel-changed") { data in
            var object = data["object"] as? [String: Any] ?? [:]
            object["agents_paused"] = true
            data["object"] = object
        })
        await bench.until { bench.store.cursor == Cursor(21) }
        #expect(bench.store.sidebar().first == .channel(SidebarChannel(id: channelID, name: "app", unread: false, agentsPaused: true)))
        #expect(bench.gets == asked)
    }

    @Test func aChannelIsLoadingThenEmptyOrFailedAndOneNotThePersonsHasNoScreen() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        #expect(bench.store.channelScreen(elsewhere, now: Self.now) == nil)
        bench.store.open(channel: channelID)
        let loading = try #require(bench.store.channelScreen(channelID, now: Self.now))
        #expect(loading.name == "app" && loading.rows == nil && loading.failed == nil && loading.people == 0 && !loading.more && loading.connection == .live)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.channel(channelID)] != nil }
        let failed = try #require(bench.store.channelScreen(channelID, now: Self.now))
        #expect(failed.rows == nil && failed.failed == .unreachable("gone"))
        bench.store.retry(.channel(channelID))
        try await bench.answerChannel { $0["threads"] = [] }
        await bench.until { bench.store.threads[channelID] != nil }
        let empty = try #require(bench.store.channelScreen(channelID, now: Self.now))
        #expect(empty.rows == [] && empty.failed == nil && empty.people == 2)
    }

    /// Rows are newest first, new while unread, and say their newest line's author as the members name them: one who left still
    /// by name, one they do not list as someone. People are those who have not left, agents aside.
    @Test func rowsNameTheirAuthorsAndThePeopleCountThoseStillIn() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        let thread = try recordedThread()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: 2) { page in
            page["threads"] = [
                row(thread, "t-old", activity: 3, author: "fde_00000000000000000000000000000009", read: 2),
                row(thread, "t-new", activity: 9, author: ada, read: 0),
                row(thread, "t-mid", activity: 5, author: bob, read: 2),
            ]
        })
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 2) { list in
            var members = list["members"] as? [[String: Any]] ?? []
            members.append(["channel_id": channelID, "id": "claude-code", "kind": "agent", "left": false, "name": "Claude", "for_person": ada, "harness": "claude-code"])
            list["members"] = members
        })
        await bench.until { bench.store.threads[channelID] != nil }
        stream.write(try Wire.frame("member-changed"))
        await bench.until { bench.store.cursor == Cursor(12) }
        let screen = try #require(bench.store.channelScreen(channelID, now: Self.now))
        #expect(screen.rows?.map(\.id) == ["t-new", "t-mid", "t-old"])
        #expect(screen.rows?.map(\.row.detail) == ["Ada Lovelace: Tests are green.", "Bob: Tests are green.", "Someone: Tests are green."])
        #expect(screen.rows?.map(\.row.new) == [true, false, false])
        #expect(screen.rows?.first?.row == TwoLineRow(title: "Launch checklist", time: "5 min", detail: "Ada Lovelace: Tests are green.", new: true, keepsGlyphSlot: true))
        #expect(screen.people == 1)
    }

    /// Each state today's wire says of a thread in its list: a turn open, its agent paused with the channel's, or nothing under way.
    @Test(arguments: [
        (false, false, false, ThreadState.quiet),
        (false, true, false, ThreadState.quiet),
        (true, true, false, ThreadState.working),
        (false, true, true, ThreadState.paused),
        (true, true, true, ThreadState.paused),
        (false, false, true, ThreadState.quiet),
    ])
    func aRowSaysTheStateTheWireGivesIt(turn: Bool, agent: Bool, paused: Bool, state: ThreadState) async throws {
        let bench = Bench()
        var made = channel(channelID, "app", unread: false)
        made["agents_paused"] = paused
        try await start(bench, channels: [made])
        let open = try #require(try Goldens.object("wire/thread-turn-open.json")["response"] as? [String: Any])["body"] as? [String: Any]
        var thread = try recordedThread()
        thread["turn"] = turn ? open?["turn"] : nil
        thread["agent"] = agent ? open?["agent"] : nil
        bench.store.open(channel: channelID)
        try await bench.answerChannel { [thread] page in page["threads"] = [thread] }
        await bench.until { bench.store.threads[channelID] != nil }
        let held = try #require(bench.store.threads[channelID]?.first)
        #expect(bench.store.state(of: held, named: Self.named(bench, channelID)) == state)
        #expect(bench.store.channelScreen(channelID, now: Self.now)?.rows?.first?.row.status == Status(state, stage: nil))
    }

    /// Whom the store names a person by in `channel`, as its screen does.
    static func named(_ bench: Bench, _ channel: String) -> (String) -> String {
        { bench.store.name(of: $0, in: channel) ?? SessionStore.someone }
    }

    /// Whom a thread waits on, from its own object: an open ask to the person needs them and one to someone else waits on them by
    /// name, read before its task's wait; with no ask open, the task's wait says the same; a done task is done; one that waits on
    /// nobody is quiet.
    @Test(arguments: [
        (bob as String?, nil as String?, nil as String?, ThreadState.needsYou),
        (ada, nil, nil, .waiting(on: "Ada Lovelace")),
        (ada, bob, "in_progress", .waiting(on: "Ada Lovelace")),
        (bob, ada, "in_progress", .needsYou),
        (nil, bob, "in_review", .needsYou),
        (nil, ada, "ready", .waiting(on: "Ada Lovelace")),
        (nil, "nobody", "done", .done),
        (nil, "nobody", "in_progress", .quiet),
        (nil, "nobody", "shelved", .quiet),
    ])
    func aRowSaysWhomItsOpenAskOrItsTaskWaitsOn(askTo: String?, needs: String?, stage: String?, state: ThreadState) async throws {
        let bench = Bench()
        try await start(bench, channels: [channel(channelID, "app", unread: false)])
        var thread = try recordedThread()
        if let askTo { thread["ask"] = ["message": "\(threadID).2", "to": askTo] }
        if let needs, let stage {
            thread["task"] = [
                "stage": stage, "stage_at": "2026-11-11T09:00:00.656Z", "needs": needs, "accountable": ada, "waits_for": [] as [String],
                "limit": ["usd": 5, "seconds": 3600],
            ] as [String: Any]
        }
        bench.store.open(channel: channelID)
        try await bench.answerChannel { [thread] page in page["threads"] = [thread] }
        await bench.until { bench.store.threads[channelID] != nil && bench.store.members[channelID] != nil }
        let row = try #require(bench.store.channelScreen(channelID, now: Self.now)?.rows?.first?.row)
        let held = try #require(bench.store.threads[channelID]?.first)
        #expect(bench.store.state(of: held, named: Self.named(bench, channelID)) == state)
        #expect(row.status == Status(state, stage: stage.flatMap(TaskStage.init(rawValue:))))
    }

    /// A shared `thread.changed` tells the list an ask opened, was answered or was withdrawn: the row says so with nothing read.
    @Test func theRecordedAskEventsMoveTheRowWithNothingRead() async throws {
        let bench = Bench()
        let stream = try await start(bench, channels: [channel(elsewhere, "agents", unread: false)])
        bench.store.open(channel: elsewhere)
        try await bench.asked("GET /v1/channels/\(elsewhere)/threads?limit=50").answer(try Wire.answer("channel-threads-ask", seq: 0) { page in
            page["threads"] = (page["threads"] as? [[String: Any]] ?? []).map { $0.filter { $0.key != "ask" } }
        })
        try await bench.asked("GET /v1/channels/\(elsewhere)/members").answer(try Wire.answer("channel-members", seq: 0))
        await bench.until { bench.store.threads[elsewhere] != nil && bench.store.members[elsewhere] != nil }
        let state = { bench.store.threads[elsewhere]?.first { $0.id == askThread }.map { bench.store.state(of: $0, named: Self.named(bench, elsewhere)) } }
        let status = { bench.store.channelScreen(elsewhere, now: Self.now)?.rows?.first { $0.id == askThread }?.row.status }
        #expect(state() == .working && status() == Status(.working, said: "Working"))
        let asked = bench.gets
        for (frame, id, said) in [
            ("ask-opened", 23, ThreadState.waiting(on: "Ada Lovelace")), ("ask-answered", 26, .working), ("ask-opened", 30, .waiting(on: "Ada Lovelace")),
            ("ask-withdrawn", 31, .working),
        ] {
            stream.write(try Wire.frame("thread-changed-\(frame)", id: id))
            await bench.until { bench.store.cursor == Cursor(id) }
            #expect(state() == said && status() == Status(said, stage: nil), "\(frame) at \(id)")
        }
        #expect(bench.gets == asked)
    }
}

private let askThread = "00000000-0000-7000-8000-000000000014"

/// MODEL.md section 5's bar for the channels screens, as counted requests.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct BarTests {
    /// The person, the channel's threads and its members: three reads, then the channel paints.
    @Test func aLaunchToAPaintedChannelAsksThreeReads() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        #expect(bench.gets == ["GET /v1/me", "GET /v1/channels/\(channelID)/threads?limit=50", "GET /v1/channels/\(channelID)/members"])
        #expect(bench.store.channelScreen(channelID, now: ScreensTests.now)?.rows?.count == 1)
    }

    @Test func aChannelOpenedAgainIsPaintedFromWhatIsHeld() async throws {
        let bench = Bench()
        try await start(bench, channels: [channel(channelID, "app", unread: false), channel(elsewhere, "web", unread: false)])
        try await bench.open(channel: channelID)
        try await bench.open(channel: elsewhere)
        bench.store.open(channel: channelID)
        #expect(bench.store.channelScreen(channelID, now: ScreensTests.now)?.rows?.count == 1)
        await bench.until { bench.store.running == 1 }
        #expect(bench.gets.filter { $0.hasPrefix("GET /v1/channels/\(channelID)/") }.count == 2 && bench.desk.asked.count == 0)
    }

    /// Thirty events of every kind a channel's screens show, and an agent's words, ask nothing.
    @Test func streamEventsAskNothing() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        let before = bench.gets
        for seq in 3 ..< 13 {
            stream.write(try Wire.frame("message-added", id: seq + 7) { frame in
                var message = frame["object"] as? [String: Any] ?? [:]
                message["seq"] = seq
                message["id"] = "\(threadID).\(seq)"
                message["event"] = seq + 7
                frame["object"] = message
            })
        }
        for id in 20 ..< 30 { stream.write(try Wire.frame("thread-changed", id: id) { rename(&$0, threadID, "Title \(id)", activity: id) }) }
        for id in 30 ..< 40 { stream.write(try Wire.frame("member-added", id: id) { member(&$0, id: "fde_\(id)", name: "Member \(id)") }) }
        stream.write(words(1, "elsewhere"))
        await bench.until { bench.store.cursor == Cursor(39) }
        #expect(bench.store.messages.count == 12 && bench.store.members[channelID]?.count == 12)
        #expect(bench.gets == before)
    }

    /// After a break the person, the open channel (threads and members) and the open thread (it and its messages) are read again:
    /// five reads, and no row is held twice.
    @Test func aReconnectReadsAgainExactlyWhatIsOpen() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        let before = bench.gets.count
        #expect(await bench.clock.sleeps.next() == SessionStore.silence)
        stream.writer.finish()
        bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.answerChannel(at: 30)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 30))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 30))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.gets.dropFirst(before) == [
            "GET /v1/me", "GET /v1/channels/\(channelID)/threads?limit=50", "GET /v1/channels/\(channelID)/members", "GET /v1/threads/\(threadID)",
            "GET /v1/threads/\(threadID)/messages?limit=50",
        ])
        #expect(bench.store.threads[channelID]?.map(\.id) == [threadID] && bench.store.messages.map(\.seq) == [1, 2])
        #expect(bench.store.members[channelID]?.map(\.id) == [ada, bob])
    }
}

func channel(_ id: String, _ name: String, unread: Bool?) -> [String: Any] {
    var channel: [String: Any] = ["id": id, "name": name, "agents_paused": false]
    if let unread { channel["unread"] = unread }
    return channel
}

/// Starts the store with the person in `channels`, live, and answers the stream it opened.
@MainActor
@discardableResult
func start(_ bench: Bench, channels: [[String: Any]]) async throws -> StreamDesk.Opened {
    bench.store.start()
    try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { $0["channels"] = channels })
    let opened = try #require(await bench.desk.opened.next())
    opened.write(Wire.hello(), Wire.live(cursor: 0))
    await bench.until { bench.store.connection == .live }
    return opened
}

/// The thread of the recorded page of a channel's threads, `name`.
func recordedThread(_ name: String = "channel-threads") throws -> [String: Any] {
    let answer = try #require(try Goldens.object("wire/\(name).json")["response"] as? [String: Any])
    return try #require(((answer["body"] as? [String: Any])?["threads"] as? [[String: Any]])?.first)
}

/// `thread` as thread `id`, its newest line by `author`, read up to `read`.
func row(_ thread: [String: Any], _ id: String, activity: Int, author: String, read: Int) -> [String: Any] {
    var thread = thread
    var last = thread["last"] as? [String: Any] ?? [:]
    last["author"] = author
    thread["last"] = last
    thread["id"] = id
    thread["activity"] = activity
    thread["last_read_seq"] = read
    return thread
}
