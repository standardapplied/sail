import Foundation

/// A task on a channel's board as a page of it lists it: its thread, the task on it, and the tasks it waits for that were not done
/// as the page was read.
public struct BoardCard: Codable, Equatable, Sendable {
    public let thread: ChannelThread
    public let blockedBy: [String]

    public init(thread: ChannelThread, blockedBy: [String] = []) {
        self.thread = thread
        self.blockedBy = blockedBy
    }

    private enum CodingKeys: String, CodingKey {
        case thread
        case blockedBy = "blocked_by"
    }
}

/// A page of a channel's board, dropped tasks left out, in the board's order: by stage (ready, in progress, in review, done), within a
/// stage the task that entered it last (`stage_at`) first, and two that entered it in the same millisecond by thread id, greater
/// first. `next`, when a page is left, is an opaque cursor at this page's last card, passed back as it came: the pages after hold
/// exactly the cards that come after that place. A page of every channel's tasks (`GET /v1/tasks`) names each person its cards name
/// (`people`: accountable, claimant, whom it waits on), one who left too; a channel's board names none, its members do.
public struct BoardPage: Codable, Equatable, Sendable {
    public let cards: [BoardCard]
    public let next: String?
    public let people: [Me.Person]?

    public init(cards: [BoardCard], next: String? = nil, people: [Me.Person]? = nil) {
        self.cards = cards
        self.next = next
        self.people = people
    }
}

/// A thread read alone for its card on the board (`GET /v1/threads/{t}`): the thread, and, while it has a task, the people its task
/// and its open ask name, one who left too (WIRE.md 4n), so the card names them with no page of the board.
public struct CardThread: Decodable, Equatable, Sendable {
    public let thread: ChannelThread
    public let people: [Me.Person]?

    public init(thread: ChannelThread, people: [Me.Person]? = nil) {
        self.thread = thread
        self.people = people
    }

    public init(from decoder: any Decoder) throws {
        thread = try ChannelThread(from: decoder)
        people = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([Me.Person].self, forKey: .people)
    }

    private enum CodingKeys: String, CodingKey {
        case people
    }
}

extension Endpoint where Response == CardThread {
    /// Thread `id` read alone for its card, with the people its task names.
    public static func card(_ id: String) -> Self {
        Self(.get, Route.thread(id))
    }
}

/// What a change to a thread's task asks, each field left out when nil: the stage it moves to, who is accountable for it, whom it
/// waits on (a person's id, or ``ChannelThread/BoardTask/nobody``), the tasks of its channel it waits for, and its limit. Asked of a
/// thread not on the board, it puts it there, as ready, with the caller accountable unless it names someone.
public struct TaskChange: Encodable, Equatable, Sendable {
    public var stage: TaskStage?
    public var accountable: String?
    public var needs: String?
    public var waitsFor: [String]?
    public var limit: ChannelThread.BoardTask.Limit?

    public init(
        stage: TaskStage? = nil, accountable: String? = nil, needs: String? = nil, waitsFor: [String]? = nil,
        limit: ChannelThread.BoardTask.Limit? = nil
    ) {
        self.stage = stage
        self.accountable = accountable
        self.needs = needs
        self.waitsFor = waitsFor
        self.limit = limit
    }

    private enum CodingKeys: String, CodingKey {
        case stage, accountable, needs, limit
        case waitsFor = "waits_for"
    }
}

extension Route {
    package static let tasks = ["v1", "tasks"]

    package static func task(thread id: String) -> [String] {
        thread(id) + ["task"]
    }
}

private struct ClaimAsked: Encodable {
    let clientID: ClientID
    let takeOver: Bool?

    private enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
        case takeOver = "take_over"
    }
}

/// The body of a release: a person's claim is theirs by who they are, so it carries no token.
private struct Release: Encodable {}

extension Endpoint where Response == BoardPage {
    /// A page of `channel`'s board: the first, or the one after the page whose `next` is `before`, a token passed back as it came.
    public static func board(channel id: String, before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.channel(id) + ["board"], query: [("before", before), ("limit", limit.map(String.init))])
    }

    /// A page of the board across every channel the caller is in (`GET /v1/tasks`), in the board's order: the first, or the one after
    /// the page whose `next` is `before`, a token passed back as it came.
    public static func tasks(before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.tasks, query: [("before", before), ("limit", limit.map(String.init))])
    }
}

extension Endpoint where Response == ChannelThread {
    /// Puts thread `id` on its channel's board, or changes its task, as `change` asks: as its claimant too when the caller holds its
    /// claim. Answers the thread. Sent again it asks the same, over whatever changed since: it names nothing it makes.
    public static func changeTask(_ id: String, _ change: TaskChange) throws(SailError) -> Self {
        Self(.put, Route.task(thread: id), body: try SailJSON.encode(change))
    }

    /// Takes thread `id`'s task off the board; answers the thread, which is no longer on it. A thread not on the board is answered as
    /// it is.
    public static func removeTask(_ id: String) -> Self {
        Self(.delete, Route.task(thread: id))
    }

    /// Claims thread `id`'s task, or, `takeOver`, takes it over from its claimant (its accountable person alone). Answers the thread,
    /// and a `claim_token` this client does not keep: a person's claim is theirs, by who they are, until they let it go. Sent again
    /// under the same `clientID` while the claim it made holds, it answers that claim, and makes nothing.
    public static func claimTask(_ id: String, clientID: ClientID, takeOver: Bool = false) throws(SailError) -> Self {
        Self(.post, Route.task(thread: id), action: "claim", body: try SailJSON.encode(ClaimAsked(clientID: clientID, takeOver: takeOver ? true : nil)))
    }

    /// Gives the caller's claim on thread `id`'s task back: the task is ready again. Answers the thread.
    public static func releaseClaim(_ id: String) throws(SailError) -> Self {
        Self(.post, Route.task(thread: id), action: "release", body: try SailJSON.encode(Release()))
    }
}
