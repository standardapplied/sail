import Foundation
import SailAPI
import SailEvents

/// The first frame of a connection: which server this is.
struct Hello: Decodable {
    let serverID: String

    private enum CodingKeys: String, CodingKey {
        case serverID = "server_id"
    }
}

/// The replay is over: what follows is live.
struct Live: Decodable { let cursor: Int }

/// An agent's words as they come (WIRE.md section 4): `index` counts a turn's frames from 0.
struct Words: Decodable {
    let threadID: String
    let turnID: String
    let index: Int
    let text: String

    private enum CodingKeys: String, CodingKey {
        case index, text
        case threadID = "thread_id"
        case turnID = "turn_id"
    }
}

/// A `change` frame: the cursor it is, its type, the scope it names, and its whole object, read by what the type says it is.
struct Change {
    let id: Cursor
    let type: String
    let channelID: String?
    let threadID: String?
    private let data: Data

    private struct Envelope: Decodable {
        let type: String
        let channelID: String?
        let threadID: String?

        private enum CodingKeys: String, CodingKey {
            case type
            case channelID = "channel_id"
            case threadID = "thread_id"
        }
    }

    private struct Carrying<Object: Decodable>: Decodable {
        let object: Object
    }

    init(_ sent: ServerSentEvent) throws(SailError) {
        guard let id = Cursor(header: sent.lastEventID) else {
            throw .undecodable(Undecodable(route: SessionStore.route, field: "id", reason: "the event has no cursor"))
        }
        data = Data(sent.data.utf8)
        let envelope = try SailJSON.decode(Envelope.self, from: data, route: SessionStore.route)
        self.id = id
        type = envelope.type
        channelID = envelope.channelID
        threadID = envelope.threadID
    }

    func object<Object: Decodable>(_ type: Object.Type) throws(SailError) -> Object {
        try SailJSON.decode(Carrying<Object>.self, from: data, route: SessionStore.route).object
    }
}

extension ChannelThread {
    /// This thread as a shared event tells it, keeping the caller's own mark that such an event leaves out.
    func keeping(_ held: ChannelThread?) -> ChannelThread {
        guard lastReadSeq == nil, let mark = held?.lastReadSeq else { return self }
        return moved(last: last, activity: activity, lastReadSeq: mark)
    }

    /// This thread with `message` as its newest line: `last` and `activity` move, never back.
    func moved(by message: ChannelMessage) -> ChannelThread {
        guard message.seq > last.seq else { return self }
        let line = Last(seq: message.seq, author: message.author, text: String((message.text ?? last.text).prefix(280)), at: message.at)
        return moved(last: line, activity: max(activity ?? 0, message.event), lastReadSeq: lastReadSeq)
    }

    private func moved(last: Last, activity: Int?, lastReadSeq: Int?) -> ChannelThread {
        ChannelThread(
            id: id, clientID: clientID, channelID: channelID, title: title, visibility: visibility, owner: owner, participants: participants,
            last: last, activity: activity, lastReadSeq: lastReadSeq, computer: computer, createdAt: createdAt, agent: agent, channel: channel, turn: turn,
            ask: ask, task: task
        )
    }
}

extension Channel {
    /// This channel with the caller's own `unread`, which a shared event leaves out.
    func marked(_ unread: Bool?) -> Channel {
        Channel(id: id, name: name, agentsPaused: agentsPaused, unread: unread, readUpTo: readUpTo)
    }
}

extension Me {
    func replacing(_ channels: [Channel]) -> Me { Me(person: person, server: server, channels: channels, inboxOpen: inboxOpen) }
}

extension SessionStore.Spoken {
    /// What a read of the thread says of its open turn; nothing when the server no longer holds the turn's words.
    init?(_ turn: ChannelThread.Turn?) {
        guard let turn, let words = turn.words else { return nil }
        self.init(turnID: turn.turnID, text: words, next: turn.nextIndex ?? 0)
    }
}
