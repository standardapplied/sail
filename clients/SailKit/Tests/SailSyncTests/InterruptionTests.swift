#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

private let other = "11111111111111111111111111111111"
private let elsewhere = "00000000-0000-7000-8000-0000000000aa"
private let thread = "/v1/threads/\(sharedThread)"

/// Whatever ends the engine's work in flight.
private enum Cut: CaseIterable, CustomTestStringConvertible {
    case stopAndStart, unreadableFrame, anotherServersHello, anotherServersAnswer, resetOfAll, resetOfAScope, reopenedFile

    var testDescription: String { "\(self)" }

    /// The copy is dropped whole.
    var wipes: Bool {
        switch self {
        case .unreadableFrame, .anotherServersHello, .anotherServersAnswer, .resetOfAll: true
        case .stopAndStart, .resetOfAScope, .reopenedFile: false
        }
    }

    /// The server is another than the copy's.
    var foreign: Bool {
        self == .anotherServersHello || self == .anotherServersAnswer
    }
}

/// What is in flight when it ends.
private enum Work: CaseIterable, CustomTestStringConvertible {
    case person, openingRead, loneThreadRead, list, messagesPage, send, owedThreadRead, owedChannelRead, rememberedChange

    var testDescription: String { "\(self)" }

    /// The request that carries it, and the one that is counted to see it done again.
    var request: (method: String, path: String) {
        switch self {
        case .person: ("GET", "/v1/me")
        case .openingRead, .messagesPage: ("GET", "\(thread)/messages?limit=50")
        case .loneThreadRead: ("GET", thread)
        case .list, .rememberedChange: ("GET", "/v1/channels/\(channelID)/threads?limit=50")
        case .send: ("POST", "\(thread)/messages")
        case .owedThreadRead: ("POST", "\(thread):read")
        case .owedChannelRead: ("POST", "/v1/channels/\(channelID):read")
        }
    }

    var counted: String {
        self == .rememberedChange ? "/v1/threads/\(elsewhere)" : request.path
    }

    /// Why it is not asked again after `cut`, or nil when it is.
    func moot(after cut: Cut) -> String? {
        switch self {
        case .person, .openingRead: nil
        case .loneThreadRead, .list, .messagesPage, .rememberedChange:
            cut.wipes ? "the copy is dropped whole: nothing it held is there for the read to be for, and no screen has it open" : nil
        case .send, .owedThreadRead, .owedChannelRead:
            cut.foreign ? "what was typed for one server is not for another, and the copy drops it with the other's person" : nil
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct InterruptionTests {
    /// Every kind of work in flight, whatever ends it: it is done again afterwards, or the reason it is not is the one `Work.moot` says.
    @Test(arguments: Cut.allCases, Work.allCases)
    private func theWorkInFlightIsAskedAgainWhateverEndedItOrIsMootForAReason(cut: Cut, work: Work) async throws {
        let rig = Rig()
        try rig.warm([Channel(id: channelID, name: "app", agentsPaused: false, unread: true)]) { try $0.put(try recordedThread(last: 3, read: 1), at: Cursor(0)) }
        try Self.answers(rig, serverAfter: serverID)
        await rig.listen()
        try Self.answers(rig, serverAfter: cut.foreign ? other : serverID)
        let first = First()
        let target = work.request
        rig.hold { $0.method.rawValue == target.method && $0.path == target.path && first.take() }
        try await Self.start(work, in: rig)
        await rig.until { rig.server.held.count == 1 }
        let before = rig.requested(work.counted)
        let threadReadsBefore = rig.requested(Work.openingRead.counted)
        try await Self.cut(cut, work: work, in: rig)
        await rig.quiet()
        for _ in 0 ..< 3 {
            rig.clock.advance(by: .seconds(60))
            await rig.quiet()
        }
        let asked = rig.requested(work.counted) - before
        if let why = work.moot(after: cut) {
            #expect(asked == 0, "\(work) is moot after \(cut) (\(why)) and was asked \(asked) times more; \(rig.paths)")
            if cut.foreign, work == .send || work == .owedThreadRead || work == .owedChannelRead {
                #expect(rig.copy.unsent().isEmpty && rig.copy.owed().isEmpty, "the other server's what was typed is dropped")
            }
        } else {
            #expect(asked >= 1, "\(work) in flight at \(cut) is asked again; \(rig.paths)")
        }
        if work == .send, !cut.foreign {
            #expect(rig.requested(Work.openingRead.counted) > threadReadsBefore, "the thread of a message not sent is read again: the stream may have told of it meanwhile; \(rig.paths)")
        }
    }

    private static func answers(_ rig: Rig, serverAfter: String) throws {
        let channel: [String: Any] = ["id": channelID, "name": "app", "agents_paused": false, "unread": true]
        rig.answer("GET", "/v1/me", try Wire.me(server: serverAfter, channels: [channel], seq: 40))
        var brought = try Wire.object("thread")
        brought["activity"] = 7
        var elsewhereThread = brought
        elsewhereThread["id"] = elsewhere
        rig.answer("GET", "/v1/channels/\(channelID)/threads?limit=50", try rig.page([brought, elsewhereThread], seq: 40))
        rig.answer("GET", thread, HTTPResponse(status: 200, headers: ["seq": "40"], body: try Wire.exchange("thread").body))
        rig.answer("GET", "/v1/threads/\(elsewhere)", try Wire.answer(elsewhereThread, seq: 41))
        rig.answer("GET", "\(thread)/messages?limit=50", try Wire.page(read: 1, seq: 40))
        rig.answer("POST", "\(thread)/messages", try Wire.posted(client: ClientID(), event: 40, channelUnread: true, seq: 40))
        rig.answer("POST", "\(thread):read", try Wire.threadRead(channelUnread: true, seq: 40))
        rig.answer("POST", "/v1/channels/\(channelID):read", try Wire.command("channel-read", seq: 41))
    }

    private static func start(_ work: Work, in rig: Rig) async throws {
        switch work {
        case .person: rig.sync.read(.me)
        case .openingRead: rig.sync.open(thread: sharedThread)
        case .loneThreadRead: rig.sync.read(.thread(sharedThread))
        case .list: rig.sync.read(.threads(channel: channelID, before: nil))
        case .messagesPage: rig.sync.read(.messages(thread: sharedThread, before: nil))
        case .send: _ = try rig.sync.send("hi", in: sharedThread)
        case .owedThreadRead: rig.sync.markRead(thread: sharedThread, through: 3)
        case .owedChannelRead: rig.sync.markRead(channel: channelID)
        case .rememberedChange:
            rig.sync.read(.threads(channel: channelID, before: nil))
            await rig.until { rig.server.held.count == 1 }
            var changed = try Wire.object("stream-thread-changed")
            changed["id"] = elsewhere
            await rig.hear(Wire.change(12, "thread.changed", thread: elsewhere, object: changed))
        }
    }

    private static func cut(_ cut: Cut, work: Work, in rig: Rig) async throws {
        switch cut {
        case .stopAndStart:
            rig.sync.stop()
            rig.sync.start()
            await rig.connect()
        case .unreadableFrame:
            rig.server.write(Wire.sse("live", ["schema_version": 1, "nonsense": true]))
            await rig.quiet()
            await rig.wait(.milliseconds(500))
            await rig.connect()
        case .anotherServersHello:
            rig.server.write(Wire.hello(server: other, cursor: 3))
            await rig.connect(server: other, cursor: 40)
        case .anotherServersAnswer:
            if work == .person {
                rig.server.release(try Wire.me(server: other, channels: [], seq: 40))
            } else {
                rig.sync.read(.me)
            }
            await rig.connect(server: other, cursor: 40)
        case .resetOfAll: await rig.hear(Wire.reset(cursor: 40))
        case .resetOfAScope: await rig.hear(Wire.reset(["channel_id": channelID], cursor: 40))
        case .reopenedFile:
            rig.copy.onChange(.reopened)
            await rig.connect()
        }
    }
}
#endif
