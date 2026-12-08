import Foundation

/// A post in a channel and everything under it. `lastReadSeq` is the caller's own: 0 when they
/// have read nothing, and the thread is unread when `last.seq` is greater.
public struct ChannelThread: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let clientID: ClientID?
    public let channelID: String
    public let title: String
    public let visibility: Open<Visibility>
    public let owner: String
    public let participants: [String]
    public let last: Last
    /// The server's position of the thread's newest activity: greater is more recent, the same for
    /// everyone who sees the thread, and it never goes back. It orders a channel's threads. Absent
    /// until the server sends it.
    public let activity: Int?
    public let lastReadSeq: Int
    public let computer: Computer
    public let createdAt: Date

    public init(
        id: String, clientID: ClientID? = nil, channelID: String, title: String, visibility: Open<Visibility>, owner: String,
        participants: [String], last: Last, activity: Int? = nil, lastReadSeq: Int, computer: Computer, createdAt: Date
    ) {
        self.id = id
        self.clientID = clientID
        self.channelID = channelID
        self.title = title
        self.visibility = visibility
        self.owner = owner
        self.participants = participants
        self.last = last
        self.activity = activity
        self.lastReadSeq = lastReadSeq
        self.computer = computer
        self.createdAt = createdAt
    }

    /// Whether the caller has not read the newest message.
    public var isUnread: Bool {
        last.seq > lastReadSeq
    }

    public enum Visibility: String, CaseIterable, Sendable, Codable {
        case channel, restricted
    }

    /// The newest message of the thread: its text is a preview, the first 280 characters.
    public struct Last: Codable, Equatable, Sendable {
        public let seq: Int
        public let author: String
        public let text: String
        public let at: Date

        public init(seq: Int, author: String, text: String, at: Date) {
            self.seq = seq
            self.author = author
            self.text = text
            self.at = at
        }
    }

    /// The computer behind a thread, if it has one.
    public struct Computer: Codable, Equatable, Sendable {
        public let kind: Open<Kind>
        public let state: Open<State>
        public let templateVersion: String?

        public init(kind: Open<Kind>, state: Open<State>, templateVersion: String? = nil) {
            self.kind = kind
            self.state = state
            self.templateVersion = templateVersion
        }

        public enum Kind: String, CaseIterable, Sendable {
            case none, workspace, mac
        }

        public enum State: String, CaseIterable, Sendable {
            case none, starting, running, stopped
        }

        private enum CodingKeys: String, CodingKey {
            case kind, state
            case templateVersion = "template_version"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, visibility, owner, participants, last, activity, computer
        case clientID = "client_id"
        case channelID = "channel_id"
        case lastReadSeq = "last_read_seq"
        case createdAt = "created_at"
    }
}

/// A page of a channel's threads, newest activity first. `next` is the token for the page after
/// it, when there is one.
public struct ThreadPage: Codable, Equatable, Sendable {
    public let threads: [ChannelThread]
    public let next: String?

    public init(threads: [ChannelThread], next: String? = nil) {
        self.threads = threads
        self.next = next
    }
}

extension Route {
    package static let threads = ["v1", "threads"]

    package static func thread(_ id: String) -> [String] {
        threads + [id]
    }

    package static func threads(channel id: String) -> [String] {
        channel(id) + ["threads"]
    }

    package static func participants(thread id: String) -> [String] {
        thread(id) + ["participants"]
    }
}

private struct NewThread: Encodable {
    let clientID: ClientID
    let title: String?
    let text: String
    let visibility: ChannelThread.Visibility?

    private enum CodingKeys: String, CodingKey {
        case title, text, visibility
        case clientID = "client_id"
    }
}

private struct ReadMark: Encodable {
    let seq: Int
}

extension Endpoint where Response == ThreadPage {
    /// A page of `channel`'s threads: the newest, or those after the page that gave `before`.
    public static func threads(channel id: String, before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.threads(channel: id), query: [("before", before), ("limit", limit.map(String.init))])
    }
}

extension Endpoint where Response == ChannelThread {
    /// A thread in `channel` that begins with `text`. Sent again with the same `clientID` and
    /// body it answers the thread it made.
    public static func startThread(
        channel id: String, clientID: ClientID, title: String? = nil, text: String, visibility: ChannelThread.Visibility? = nil
    ) throws(SailError) -> Self {
        Self(
            .post, Route.threads(channel: id),
            body: try SailJSON.encode(NewThread(clientID: clientID, title: title, text: text, visibility: visibility))
        )
    }

    /// The caller has read the thread up to message `seq`; the mark never moves back. Answers the
    /// thread.
    public static func readThread(_ id: String, through seq: Int) throws(SailError) -> Self {
        Self(.post, Route.thread(id), action: "read", body: try SailJSON.encode(ReadMark(seq: seq)))
    }

    public static func addParticipant(_ id: String, thread threadID: String) throws(SailError) -> Self {
        Self(.post, Route.participants(thread: threadID), body: try SailJSON.encode(Addition(id: id)))
    }

    /// `id` stops taking part; the thread's owner cannot.
    public static func removeParticipant(_ id: String, thread threadID: String) -> Self {
        Self(.delete, Route.participants(thread: threadID) + [id])
    }
}
