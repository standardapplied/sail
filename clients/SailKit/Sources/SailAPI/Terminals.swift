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

/// One thread's computer in `Terminals`: which thread and channel, its title, the thread's state for the caller, the computer's state,
/// and its sessions, the same `ThreadSession` that `ThreadSessions` holds.
public struct ThreadTerminals: Codable, Equatable, Sendable {
    /// Where a thread stands for the caller as `GET /v1/terminals` sends it: an open ask or task wait first, then a paused channel's
    /// agent, an open turn, a done task, else quiet.
    public enum State: String, CaseIterable, Sendable {
        case quiet, working
        case needsYou = "needs_you"
        case waiting, paused, done
    }

    public let threadID: String
    public let channelID: String
    public let title: String
    public let threadState: Open<State>?
    public let computer: ThreadSessions.Computer
    public let sessions: [ThreadSession]

    public init(
        threadID: String, channelID: String, title: String, threadState: Open<State>? = nil,
        computer: ThreadSessions.Computer, sessions: [ThreadSession]
    ) {
        self.threadID = threadID
        self.channelID = channelID
        self.title = title
        self.threadState = threadState
        self.computer = computer
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey {
        case title, computer, sessions
        case threadID = "thread_id"
        case channelID = "channel_id"
        case threadState = "thread_state"
    }
}

extension Endpoint where Response == Terminals {
    /// The caller's own running thread computers and the sessions open in each: it starts nothing.
    public static var terminals: Self {
        Self(.get, Route.terminals)
    }
}

/// A session's title as `PATCH /v1/threads/{t}/terminal/sessions/{session}` answers it: the session, and the title it now has, none
/// once cleared.
public struct SessionTitled: Codable, Equatable, Sendable {
    public let session: String
    public let title: String?

    public init(session: String, title: String?) {
        self.session = session
        self.title = title
    }
}

/// What the rename sends: the title, or null to clear it, which the server requires either way.
private struct SessionTitle: Encodable {
    let title: String?

    func encode(to encoder: any Encoder) throws {
        var keyed = encoder.container(keyedBy: CodingKeys.self)
        try keyed.encode(title, forKey: .title)
    }

    private enum CodingKeys: String, CodingKey {
        case title
    }
}

extension Endpoint where Response == SessionTitled {
    /// Session `session` of thread `thread`'s computer titled `title`, or its title cleared by nil: its owner's to ask, while the
    /// computer runs and the session lives.
    public static func titleSession(_ session: String, thread: String, title: String?) throws(SailError) -> Self {
        Self(.patch, Route.thread(thread) + ["terminal", "sessions", session], body: try SailJSON.encode(SessionTitle(title: title)))
    }
}

/// How a Cloud session is named where a list of them names its rows (and a page of the phone is addressed): its thread, then its
/// session, the one spelling every client reads and writes.
public enum CloudSessionID {
    public static func make(thread: String, session: String) -> String {
        "\(thread)/\(session)"
    }
}
