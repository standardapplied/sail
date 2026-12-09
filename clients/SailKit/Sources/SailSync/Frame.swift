#if HAS_SQLITE
import Foundation
import SailAPI
import SailEvents
import SailLocalCopy

/// What the first frame of a connection says: which server this is and where the connection starts.
struct Hello: Decodable, Equatable {
    let serverID: String
    let cursor: Int
    let heartbeatSeconds: Int

    private enum CodingKeys: String, CodingKey {
        case cursor
        case serverID = "server_id"
        case heartbeatSeconds = "heartbeat_seconds"
    }
}

/// The replay is over: what follows is live. Sent once a connection, after the last replayed event and before any live one.
struct Live: Decodable, Equatable {
    let cursor: Int
}

/// The cursor is too old, or what the person may see changed: what the scope holds is dropped and read again, and the
/// stream goes on from `cursor`. The scope is `"all"`, `{ channel_id }` or `{ channel_id, thread_id }` (WIRE.md section 4);
/// any other shape is a frame this app cannot read.
struct Reset: Decodable, Equatable {
    let scope: LocalCopy.Scope
    let cursor: Int

    private enum CodingKeys: String, CodingKey {
        case scope, cursor
    }

    private enum Named: String, CodingKey {
        case channelID = "channel_id"
        case threadID = "thread_id"
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        cursor = try fields.decode(Int.self, forKey: .cursor)
        if let word = try? fields.decode(String.self, forKey: .scope) {
            guard word == "all" else { throw DecodingError.dataCorruptedError(forKey: .scope, in: fields, debugDescription: "'\(word)' is not a scope") }
            scope = .all
            return
        }
        let named = try fields.nestedContainer(keyedBy: Named.self, forKey: .scope)
        let channel = try named.decode(String.self, forKey: .channelID)
        scope = try named.decodeIfPresent(String.self, forKey: .threadID).map { LocalCopy.Scope.thread($0, in: channel) } ?? .channel(channel)
    }
}

/// An agent's words as they come, never stored and never replayed: `index` counts a turn's frames from
/// 0, so a hole means the app was sent fewer. The turn's whole text arrives as its `message.added`.
struct Words: Decodable, Equatable, Sendable {
    let threadID: String
    let agent: String
    let turnID: String
    let index: Int
    let text: String

    init(threadID: String, agent: String, turnID: String, index: Int, text: String) {
        self.threadID = threadID
        self.agent = agent
        self.turnID = turnID
        self.index = index
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case agent, index, text
        case threadID = "thread_id"
        case turnID = "turn_id"
    }
}

/// One event of the stream, read.
enum Frame: Equatable {
    case change(Change)
    case hello(Hello)
    case live(Live)
    case reset(Reset)
    case words(Words)
    case unknown(String)

    /// The frame `sent` holds. An event this app does not know is `unknown`; a `schema_version`
    /// above the one it reads is ``SailError/newerThanThisApp(route:version:)`` and a shape it cannot
    /// read is ``SailError/undecodable(_:)``.
    static func read(_ sent: ServerSentEvent, route: String) throws(SailError) -> Frame {
        let data = Data(sent.data.utf8)
        switch sent.type {
        case "change": return .change(try Change.read(data, id: sent.lastEventID, route: route))
        case "hello": return .hello(try SailJSON.decode(Hello.self, from: data, route: route))
        case "live": return .live(try SailJSON.decode(Live.self, from: data, route: route))
        case "reset": return .reset(try SailJSON.decode(Reset.self, from: data, route: route))
        case "words": return .words(try SailJSON.decode(Words.self, from: data, route: route))
        default: return .unknown(sent.type)
        }
    }
}
#endif
