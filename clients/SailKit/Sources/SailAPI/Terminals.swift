import Foundation

extension Route {
    package static let terminals = ["v1", "terminals"]
}

/// Every terminal the caller may open from one place (`GET /v1/terminals`): one per running Cloud thread computer of their own,
/// each with its live sessions as the thread's own read lists them, an agent's and a plain shell's alike, newest first, a harness's
/// own sign-in left out.
public struct Terminals: Codable, Equatable, Sendable {
    public let terminals: [ThreadTerminals]

    public init(terminals: [ThreadTerminals]) {
        self.terminals = terminals
    }
}

/// One thread's computer in `Terminals`: which thread and channel, its title, the computer's state, and its sessions, the same
/// `ThreadSession` that `ThreadSessions` holds.
public struct ThreadTerminals: Codable, Equatable, Sendable {
    public let threadID: String
    public let channelID: String
    public let title: String
    public let computer: ThreadSessions.Computer
    public let sessions: [ThreadSession]

    public init(threadID: String, channelID: String, title: String, computer: ThreadSessions.Computer, sessions: [ThreadSession]) {
        self.threadID = threadID
        self.channelID = channelID
        self.title = title
        self.computer = computer
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey {
        case title, computer, sessions
        case threadID = "thread_id"
        case channelID = "channel_id"
    }
}

extension Endpoint where Response == Terminals {
    /// The caller's own running thread computers and the sessions open in each: it starts nothing.
    public static var terminals: Self {
        Self(.get, Route.terminals)
    }
}
