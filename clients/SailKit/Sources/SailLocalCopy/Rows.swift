#if HAS_SQLITE
import Foundation
import SailAPI

/// Where a wire object meets a row: what each is written as, and read back as.
extension Bind {
    init(_ date: Date) {
        self = .real(date.timeIntervalSince1970)
    }

    init(_ cursor: Cursor) {
        self = .int(cursor.value)
    }

    init(_ flag: Bool) {
        self = .int(flag ? 1 : 0)
    }
}

extension Channel {
    func binds(position: Int, at cursor: Cursor, perPerson: Bool = true) -> [Bind] {
        [.text(id), .text(name), Bind(agentsPaused), Bind(perPerson && unread == true), .int(position), Bind(cursor), Bind(perPerson)]
    }

    init(_ row: Row) {
        self.init(id: row.text(0), name: row.text(1), agentsPaused: row.bool(2), unread: row.bool(3))
    }
}

extension Member {
    func binds(at cursor: Cursor) -> [Bind] {
        [.text(channelID), .text(id), .text(kind.rawValue), .text(name), Bind(left), Bind(forPerson), Bind(harness?.rawValue), Bind(cursor)]
    }

    init(_ row: Row) {
        self.init(
            channelID: row.text(0), kind: Open(rawValue: row.text(2)), id: row.text(1), name: row.text(3), left: row.bool(4),
            forPerson: row.optionalText(5), harness: row.optionalText(6).map { Open(rawValue: $0) }
        )
    }
}

extension ChannelThread {
    /// `newest` is the cursor of the thread's newest message: the cursor it was read at, except for a thread everyone is told is new,
    /// whose first message is told by an event of its own right after (WIRE.md: a new thread sends two events).
    func binds(at cursor: Cursor, perPerson: Bool = true, person: String? = nil, newest: Cursor? = nil) -> [Bind] {
        [
            .text(id), .text(channelID), Bind(clientID?.rawValue), .text(title), .text(visibility.rawValue), .text(owner),
            .text(Stored.json(participants)), .int(last.seq), .text(last.author), .text(last.text), Bind(last.at), .int(perPerson ? lastReadSeq ?? 0 : readWhenFirstMetShared(by: person)),
            .text(computer.kind.rawValue), .text(computer.state.rawValue), Bind(computer.templateVersion), Bind(createdAt), Bind(cursor), .int(activity ?? -1), Bind(perPerson), Bind(agent.map { Stored.json($0) }), Bind(turn.map { Stored.json(Turn(turnID: $0.turnID, agent: $0.agent, since: $0.since)) }), Bind(newest ?? cursor),
        ]
    }

    init(_ row: Row) {
        self.init(
            id: row.text(0), clientID: row.optionalText(2).map { ClientID(rawValue: $0) }, channelID: row.text(1), title: row.text(3),
            visibility: Open(rawValue: row.text(4)), owner: row.text(5), participants: Stored.names(row.text(6)),
            last: Last(seq: row.int(7), author: row.text(8), text: row.text(9), at: Date(timeIntervalSince1970: row.real(10))),
            activity: row.int(19) >= 0 ? row.int(19) : nil, lastReadSeq: row.int(11),
            computer: Computer(kind: Open(rawValue: row.text(12)), state: Open(rawValue: row.text(13)), templateVersion: row.optionalText(14)),
            createdAt: Date(timeIntervalSince1970: row.real(15)), agent: row.optionalText(17).flatMap { Stored.decoded($0) }, turn: row.optionalText(18).flatMap { Stored.decoded($0) }
        )
    }

    /// What a thread first met in an event sent to everyone holds as read. WIRE.md section 4 says it
    /// for a `thread.added`: `last.seq` if the caller wrote the first message, else 0, so a thread of
    /// another's is unread; and for a `message.added` of a thread not held. A shared `thread.changed`
    /// of a thread not held makes no row (``Writer/put(_:at:perPerson:added:)``), so the rule is
    /// only ever used for a `thread.added`.
    func readWhenFirstMetShared(by person: String?) -> Int {
        last.author == person ? last.seq : 0
    }
}

/// What a row keeps as JSON text: an agent, an open turn (its name, agent and start: its words are never stored), a message's steps,
/// ask and answer, the ids a thread lists.
enum Stored {
    static func json<Value: Encodable>(_ value: Value) -> String {
        String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self)
    }

    static func decoded<Value: Decodable>(_ json: String) -> Value? {
        try? JSONDecoder().decode(Value.self, from: Data(json.utf8))
    }

    static func names(_ json: String) -> [String] {
        decoded(json) ?? []
    }
}

extension ChannelMessage {
    func binds(at cursor: Cursor) -> [Bind] {
        [
            .text(id), Bind(clientID?.rawValue), .text(threadID), .int(seq), .text(author), Bind(at), .text(kind.rawValue), Bind(text),
            Bind(cursor), Bind(mentions.map { Stored.json($0) }), Bind(turnID), Bind(steps.map { Stored.json($0) }),
            Bind(clipped.map { $0 ? 1 : 0 }), Bind(ask.map { Stored.json($0) }), Bind(answer.map { Stored.json($0) }), .int(event),
        ]
    }

    init(_ row: Row) {
        self.init(
            id: row.text(0), clientID: row.optionalText(1).map { ClientID(rawValue: $0) }, threadID: row.text(2), seq: row.int(3),
            author: row.text(4), at: Date(timeIntervalSince1970: row.real(5)), kind: Open(rawValue: row.text(6)), text: row.optionalText(7),
            mentions: row.optionalText(9).map { Stored.names($0) }, turnID: row.optionalText(10),
            steps: row.optionalText(11).flatMap { Stored.decoded($0) }, clipped: row.optionalInt(12).map { $0 != 0 },
            ask: row.optionalText(13).flatMap { Stored.decoded($0) }, answer: row.optionalText(14).flatMap { Stored.decoded($0) }, event: row.int(15)
        )
    }
}

extension PendingMessage {
    init(_ row: Row) {
        self.init(
            clientID: ClientID(rawValue: row.text(0)), threadID: row.text(1), text: row.text(2),
            delivery: Delivery(rawValue: row.text(3)) ?? .now, at: Date(timeIntervalSince1970: row.real(4)), notSent: row.optionalText(5)
        )
    }
}
#endif
