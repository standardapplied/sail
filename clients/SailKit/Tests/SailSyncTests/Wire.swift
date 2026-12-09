#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport

extension MessagePage {
    init(messages: [ChannelMessage]) {
        self.init(messages: messages, lastReadSeq: 0)
    }
}

/// Frames of the stream as bytes, from the recorded examples or made as WIRE.md says.
enum Wire {
    static func sse(_ event: String, id: Int? = nil, _ data: [String: Any]) -> [UInt8] {
        let json = (try? JSONSerialization.data(withJSONObject: data, options: .sortedKeys)) ?? Data()
        let head = "event: \(event)\n" + (id.map { "id: \($0)\n" } ?? "")
        return Array((head + "data: " + String(decoding: json, as: UTF8.self) + "\n\n").utf8)
    }

    /// The recorded frame `stream-<name>` of `wire/`, as the server's bytes.
    static func recorded(_ name: String, altering change: (inout [String: Any]) -> Void = { _ in }) throws -> [UInt8] {
        let file = try Goldens.object("wire/stream-\(name).json")
        var data = try require(file["data"] as? [String: Any], name)
        change(&data)
        return sse(try require(file["event"] as? String, name), id: file["id"] as? Int, data)
    }

    /// The `data` of the recorded frame `stream-<name>`, as the server wrote it.
    static func recordedData(_ name: String) throws -> Data {
        let file = try Goldens.object("wire/stream-\(name).json")
        return try body(try require(file["data"] as? [String: Any], name))
    }

    static func hello(server: String = serverID, cursor: Int = 0) -> [UInt8] {
        sse("hello", ["server_id": server, "cursor": cursor, "heartbeat_seconds": 15, "schema_version": 1])
    }

    /// The end of the replay (draft 12): no recorded example of it yet.
    static func live(cursor: Int) -> [UInt8] {
        sse("live", ["cursor": cursor, "schema_version": 1])
    }

    static func reset(_ scope: Any = "all", cursor: Int) -> [UInt8] {
        sse("reset", ["scope": scope, "cursor": cursor, "schema_version": 1])
    }

    static func change(_ id: Int, _ type: String, channel: String = channelID, thread: String? = nil, object: [String: Any]) -> [UInt8] {
        var data: [String: Any] = ["type": type, "channel_id": channel, "object": object, "schema_version": 1]
        data["thread_id"] = thread
        return sse("change", id: id, data)
    }

    static func answer(_ body: [String: Any], seq: Int? = nil, status: Int = 200) throws -> HTTPResponse {
        var body = body
        body["schema_version"] = 1
        return HTTPResponse(status: status, headers: seq.map { ["seq": String($0)] } ?? [:], body: try Self.body(body))
    }

    static func me(person: String = ada, server: String = serverID, channels: [[String: Any]] = [], seq: Int = 0) throws -> HTTPResponse {
        try answer(["person": ["id": person, "name": "Ada"], "server": ["id": server], "channels": channels, "inbox_open": 0], seq: seq)
    }

    static var app: [String: Any] {
        ["id": channelID, "name": "app", "agents_paused": false, "unread": false]
    }

    /// A recorded answer's body, answered as the contract says the server will: with the `Seq` it is true at.
    static func command(_ name: String, seq: Int, status: Int = 200) throws -> HTTPResponse {
        try answer(try object(name), seq: seq, status: status)
    }

    /// The answer to a thread read as S39 will record it: the recorded thread with its channel's `unread`.
    static func threadRead(_ name: String = "thread-read", channelUnread: Bool, seq: Int) throws -> HTTPResponse {
        var body = try object(name)
        body["channel"] = ["id": channelID, "unread": channelUnread]
        return try answer(body, seq: seq)
    }

    /// The answer to a post as draft 13 says it (S40, not yet recorded): the recorded message with the cursor of its own
    /// `message.added` and the caller's channel as the post leaves it.
    static func posted(_ name: String = "message-posted", client: ClientID, event: Int, channelUnread: Bool, seq: Int, status: Int = 201) throws -> HTTPResponse {
        var body = try object(name)
        body["client_id"] = client.rawValue
        body["event"] = event
        body["channel"] = ["id": channelID, "unread": channelUnread]
        return try answer(body, seq: seq, status: status)
    }

    /// The recorded page of messages, with the caller's mark of the thread that the contract says it carries.
    static func page(_ name: String = "thread-messages", read: Int, seq: Int) throws -> HTTPResponse {
        var body = try object(name)
        body["last_read_seq"] = read
        return try answer(body, seq: seq)
    }

    static let heartbeat = Array(": heartbeat\n\n".utf8)

    static func exchange(_ name: String) throws -> HTTPResponse {
        let exchange = try Exchange(name, in: "wire")
        return HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
    }

    /// The object a recorded exchange or frame carries.
    static func object(_ name: String) throws -> [String: Any] {
        let file = try Goldens.object("wire/\(name).json")
        let body = (file["response"] as? [String: Any])?["body"] ?? (file["data"] as? [String: Any])?["object"]
        return try require(body as? [String: Any], name)
    }

    static func body(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ object: [String: Any]) throws -> Value {
        try SailJSON.decode(type, from: body(object), route: "test")
    }

    static func require<Value>(_ value: Value?, _ name: String) throws -> Value {
        guard let value else { throw GoldenError(reason: "\(name) does not hold what the test needs") }
        return value
    }
}
#endif
