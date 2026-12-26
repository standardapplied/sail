import Foundation
import SailAPI
import SailEvents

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
    /// This thread as a shared event tells it, keeping the caller's own mark that such an event leaves out: the one held, or, for a
    /// thread first met in its `thread.added`, its first message when `person` wrote it and none otherwise (WIRE.md section 4); a
    /// channel read reaches it with that first message, the next event.
    func keeping(_ held: ChannelThread?, met person: String?) -> ChannelThread {
        guard lastReadSeq == nil else { return self }
        return with(
            last: last, activity: activity, lastReadSeq: held.map(\.lastReadSeq) ?? (last.author == person ? last.seq : 0),
            computer: computer, task: task, done: held?.done
        )
    }

    /// This sub-thread as an event tells it, naming the newest file `held` named where it names none: only a page of sub-threads
    /// says that (WIRE.md N5), and an event is silent on it.
    func naming(artifactOf held: ChannelThread?) -> ChannelThread {
        guard latestArtifact == nil, let artifact = held?.latestArtifact else { return self }
        return with(last: last, activity: activity, lastReadSeq: lastReadSeq, computer: computer, task: task, latestArtifact: artifact)
    }

    /// This thread with `message` heard: `last` moves to a newer message, cut as the server cuts a preview (WIRE.md section 2),
    /// `activity` to the message's event, the first message's too, and a message `person` wrote, or one at or below their channel
    /// read `readTo`, reads the thread to it (sections 2 and 3); none moves back.
    func moved(by message: ChannelMessage, reader person: String?, readTo: Int?) -> ChannelThread {
        let line = message.seq > last.seq ? Last(seq: message.seq, author: message.author, text: Self.preview(message.text ?? last.text), at: message.at) : last
        let read = message.author == person || readTo.map { message.event <= $0 } == true
        let mark = read ? max(lastReadSeq ?? 0, message.seq) : lastReadSeq
        return with(last: line, activity: max(activity ?? 0, message.event), lastReadSeq: mark, computer: computer, task: task)
    }

    /// This thread as a channel read up to `cursor`, if any, leaves it: read to its last message when its newest activity is at or
    /// below the cursor (WIRE.md section 3), else as it was.
    func read(upTo cursor: Int?) -> ChannelThread {
        guard let cursor, (activity ?? .max) <= cursor else { return self }
        return reading(marked(last.seq))
    }

    /// This thread read no less far than `other` is: a mark never moves back (WIRE.md section 3).
    func reading(_ other: ChannelThread?) -> ChannelThread {
        guard let mark = other?.lastReadSeq, mark > lastReadSeq ?? 0 else { return self }
        return marked(mark)
    }

    /// This thread with its task as a `task.changed` tells it, or off the board (nil) as a `task.removed` does: a task change is
    /// told alone, with no `thread.changed` (WIRE.md section 4).
    func tasked(_ task: BoardTask?) -> ChannelThread {
        with(last: last, activity: activity, lastReadSeq: lastReadSeq, computer: computer, task: task)
    }

    /// This thread with its computer as a `computer.changed` or a start's answer tells it: a computer's change is told alone, with no
    /// `thread.changed` (WIRE.md section 4i).
    func computed(_ computer: Computer) -> ChannelThread {
        with(last: last, activity: activity, lastReadSeq: lastReadSeq, computer: computer, task: task)
    }

    /// The first 280 Unicode scalars of `text`, as the server's preview is (`Strings.clip`, which counts code points).
    static func preview(_ text: String) -> String {
        String(text.unicodeScalars.prefix(280))
    }

    private func marked(_ mark: Int?) -> ChannelThread {
        with(last: last, activity: activity, lastReadSeq: mark, computer: computer, task: task)
    }

    private func with(last: Last, activity: Int?, lastReadSeq: Int?, computer: Computer, task: BoardTask?, done: Bool? = nil, latestArtifact: String? = nil) -> ChannelThread {
        ChannelThread(
            id: id, clientID: clientID, channelID: channelID, title: title, visibility: visibility, owner: owner, participants: participants,
            last: last, activity: activity, lastReadSeq: lastReadSeq, computer: computer, createdAt: createdAt, direct: direct, agent: agent,
            agents: agents, channel: channel, turn: turn, ask: ask, task: task, done: done ?? self.done,
            queue: queue, parentThreadID: parentThreadID, spawnDepth: spawnDepth, childrenCount: childrenCount, childrenRunning: childrenRunning,
            routine: routine, latestArtifact: latestArtifact ?? self.latestArtifact
        )
    }
}

extension Channel {
    /// This channel with the caller's own `unread`, which a shared event leaves out.
    func marked(_ unread: Bool?) -> Channel {
        Channel(
            id: id, name: name, agentsPaused: agentsPaused, defaultAgent: defaultAgent, unread: unread, readUpTo: readUpTo,
            needsYou: needsYou, notifications: notifications, pinned: pinned
        )
    }

    /// This channel as an event older than the person's own answer for it tells it: the person's mark (`unread`) and what only
    /// they set of it (its notifications and pin) are the answer's, held, not the event's; what anyone sets (its name) is the event's.
    func behind(_ held: Channel?) -> Channel {
        guard let held else { return marked(nil) }
        return Channel(
            id: id, name: name, agentsPaused: agentsPaused, defaultAgent: defaultAgent, unread: nil, readUpTo: readUpTo, needsYou: needsYou,
            notifications: held.notifications, pinned: held.pinned
        )
    }

    /// This channel keeping any caller-only fields (`unread`, `needsYou`, `notifications`, `pinned`) a shared event leaves out.
    func keeping(_ held: Channel?) -> Channel {
        Channel(
            id: id, name: name, agentsPaused: agentsPaused, defaultAgent: defaultAgent, unread: unread ?? held?.unread, readUpTo: readUpTo,
            needsYou: needsYou ?? held?.needsYou, notifications: notifications ?? held?.notifications, pinned: pinned ?? held?.pinned
        )
    }
}

extension Me {
    func replacing(_ channels: [Channel]) -> Me { with(channels: channels) }

    /// The person with `open` items open in their inbox (and `needsYou` and the icon's `badge` count when told).
    func counting(_ open: Int, needsYou: Int? = nil, badge: Int? = nil) -> Me {
        with(inboxOpen: open, inboxNeedsYou: needsYou, badgeCount: badge)
    }

    /// The person on `server` as a `server.changed` tells it (WIRE.md 4n): its name and logo now.
    func serving(_ server: Server) -> Me { with(server: server) }

    /// The person with the counts of what is at work for them, their open tasks and their unread threads a `counts.changed` tells (WIRE.md 4x, K5e; 4zl, Q2; 4zs, X1).
    func running(_ running: Int, tasksOpen: Int, runningTurns: Int? = nil, unreadThreads: Int? = nil) -> Me {
        Me(
            person: person, server: server, channels: channels, inboxOpen: inboxOpen, tasksOpen: tasksOpen, running: running,
            inboxNeedsYou: inboxNeedsYou, badgeCount: badgeCount, runningTurns: runningTurns ?? self.runningTurns,
            unreadThreads: unreadThreads ?? self.unreadThreads
        )
    }

    private func with(server: Server? = nil, channels: [Channel]? = nil, inboxOpen: Int? = nil, inboxNeedsYou: Int? = nil, badgeCount: Int? = nil) -> Me {
        Me(
            person: person, server: server ?? self.server, channels: channels ?? self.channels, inboxOpen: inboxOpen ?? self.inboxOpen,
            tasksOpen: tasksOpen, running: running, inboxNeedsYou: inboxNeedsYou ?? self.inboxNeedsYou,
            badgeCount: badgeCount ?? self.badgeCount, runningTurns: runningTurns, unreadThreads: unreadThreads
        )
    }
}

/// What a `badge.changed` carries (WIRE.md 4zd): the icon's count and the two it adds up, always all present.
struct BadgeChange: Decodable {
    let badgeCount: Int
    let inboxNeedsYou: Int
    let terminalsAttention: Int

    private enum CodingKeys: String, CodingKey {
        case badgeCount = "badge_count"
        case inboxNeedsYou = "inbox_needs_you"
        case terminalsAttention = "terminals_attention"
    }
}

/// What a `server.changed` carries (WIRE.md 4n): the server as it now is.
struct ServerChange: Decodable {
    let server: Me.Server
}

extension SessionStore.Spoken {
    /// What a read of the thread says of its open turn; nothing when the server no longer holds the turn's words.
    init?(_ turn: ChannelThread.Turn?) {
        guard let turn, let words = turn.words else { return nil }
        self.init(turnID: turn.turnID, text: words, next: turn.nextIndex ?? 0)
    }
}
