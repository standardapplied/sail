import Foundation

extension Route {
    package static let terminals = ["v1", "terminals"]
}

/// Every Cloud thread sandbox of the caller's own that is running, starting or stopped (`GET /v1/terminals`, WIRE.md 4zza), each with
/// its live sessions as the thread's own read lists them, an agent's and a plain shell's alike, newest first, a harness's own sign-in
/// left out; none while it does not run. Those kept come first, then running, starting and stopped, each the latest to change first.
public struct Terminals: Codable, Equatable, Sendable {
    public let terminals: [ThreadTerminals]

    public init(terminals: [ThreadTerminals]) {
        self.terminals = terminals
    }
}

/// One thread's sandbox in `Terminals`: which thread and channel, its title, the thread's state for the caller, the sandbox's state,
/// whether it is kept, the template it was made from and the machine it is on, and its sessions, the same `ThreadSession` that
/// `ThreadSessions` holds.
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
    public var computer: ThreadSessions.Computer
    /// Sent only where it is kept.
    private var keepAlive: Bool?
    public let templateName: String?
    /// The machine it is on, the server itself as `local` (``CompanyRunner``).
    public let runnerID: String?
    public let runnerKind: Open<CompanyRunner.Kind>?
    public let runnerName: String?
    public var sessions: [ThreadSession]

    public init(
        threadID: String, channelID: String, title: String, threadState: Open<State>? = nil,
        computer: ThreadSessions.Computer, kept: Bool = false, templateName: String? = nil,
        runnerID: String? = nil, runnerKind: Open<CompanyRunner.Kind>? = nil, runnerName: String? = nil, sessions: [ThreadSession]
    ) {
        self.threadID = threadID
        self.channelID = channelID
        self.title = title
        self.threadState = threadState
        self.computer = computer
        self.templateName = templateName
        self.runnerID = runnerID
        self.runnerKind = runnerKind
        self.runnerName = runnerName
        self.sessions = sessions
        self.kept = kept
    }

    /// Whether its owner keeps it: it is not stopped for being idle, nor deleted once its thread is done.
    public var kept: Bool {
        get { keepAlive == true }
        set { keepAlive = newValue ? true : nil }
    }

    private enum CodingKeys: String, CodingKey {
        case title, computer, sessions
        case keepAlive = "keep_alive"
        case templateName = "template_name"
        case runnerID = "runner_id"
        case runnerKind = "runner_kind"
        case runnerName = "runner_name"
        case threadID = "thread_id"
        case channelID = "channel_id"
        case threadState = "thread_state"
    }
}

extension Endpoint where Response == Terminals {
    /// The caller's own thread sandboxes, running or not, and the sessions open in each: it starts nothing.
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
    /// Session `session` of thread `thread`'s sandbox titled `title`, or its title cleared by nil: its owner's to ask, while the
    /// sandbox runs and the session lives.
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
