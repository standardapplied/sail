import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Synchronization
import Testing

let channelID = Wire.channel
let threadID = Wire.thread
let turnThread = "00000000-0000-7000-8000-000000000009"
let elsewhere = "00000000-0000-7000-8000-000000000008"
let serverID = Wire.server

/// The store over a desk and a clock, and a way to wait for what it does by what it does: no test waits on real time.
@MainActor
final class Bench {
    let desk = StreamDesk()
    let clock = HeldClock()
    let store: SessionStore
    /// What each change the store told of touched, in order.
    private(set) var said: [SessionStore.Changed] = []
    private let changes = WaitQueue<Int>()

    init() {
        let clock = clock
        store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
        store.onChange = { [weak self, changes] changed in
            self?.said.append(changed)
            changes.put(0)
        }
    }

    /// The GETs asked so far, in order.
    var gets: [String] {
        desk.gets
    }

    /// Waits until `condition` holds, the store having changed for it.
    func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        while !condition() {
            guard await changes.next() != nil else {
                Issue.record("what the test waited for never happened", sourceLocation: sourceLocation)
                return
            }
        }
    }

    /// Waits until `count` reads wait out the floor (the stream's own waits sleep on the clock too).
    func floorsWaited(_ count: Int) async -> Bool {
        var seen = 0
        while seen < count, let length = await clock.sleeps.next() {
            if length == SessionStore.agentsFloor { seen += 1 }
        }
        return seen == count
    }

    /// The next request, which must be `line`.
    func asked(_ line: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> StreamDesk.Asked {
        let asked = try #require(await desk.asked.next(), "nothing more was asked", sourceLocation: sourceLocation)
        #expect(asked.line == line, sourceLocation: sourceLocation)
        return asked
    }

    /// The next requests, which must be `lines`, each asked once by a task of its own: nothing orders them on their way to the
    /// server, so they reach the desk in whatever order and each is told by its line.
    func asked(together lines: Set<String>, sourceLocation: SourceLocation = #_sourceLocation) async throws -> [String: StreamDesk.Asked] {
        var asked: [String: StreamDesk.Asked] = [:]
        while asked.count < lines.count {
            let next = try #require(await desk.asked.next(), "never asked: \(lines.subtracting(asked.keys).sorted())", sourceLocation: sourceLocation)
            try #require(lines.contains(next.line) && asked[next.line] == nil, "\(next.line) was asked", sourceLocation: sourceLocation)
            asked[next.line] = next
        }
        return asked
    }

    /// Starts the store and answers its launch: the person, at `cursor`, then the stream opened after it.
    func launch(at cursor: Int = 0, unread: Bool = true) async throws -> StreamDesk.Opened {
        store.start()
        try await asked("GET /v1/me").answer(try Wire.answer("me", seq: cursor) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": unread]]
        })
        let opened = try #require(await desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: cursor))
        await until { store.connection == .live }
        return opened
    }

    /// Opens the thread and answers its reads, at `cursor`.
    func open(thread id: String = threadID, _ thread: String = "thread", _ page: String = "thread-messages", at cursor: Int = 0) async throws {
        store.open(thread: id)
        try await asked("GET /v1/threads/\(id)").answer(try Wire.answer(thread, seq: cursor))
        try await asked("GET /v1/threads/\(id)/messages?limit=50").answer(try Wire.answer(page, seq: cursor))
        await until { store.thread != nil }
    }

    func open(channel id: String = channelID, at cursor: Int = 0) async throws {
        store.open(channel: id)
        try await answerChannel(id, at: cursor)
        await until { store.threads[id] != nil }
    }

    /// Answers the reads of channel `id`'s threads and members, at `cursor`, its page as `change` leaves it.
    func answerChannel(_ id: String = channelID, at cursor: Int = 0, _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
        try await asked("GET /v1/channels/\(id)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: cursor, change))
        try await asked("GET /v1/channels/\(id)/members").answer(try Wire.answer("channel-members", seq: cursor))
    }
}

