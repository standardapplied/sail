import Foundation

/// A post in a channel and everything under it. `lastReadSeq` is the caller's own: 0 when they
/// have read nothing, and the thread is unread when `last.seq` is greater. An object an event sent
/// to everyone carries has none, so it is nil there and only there.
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
    public let lastReadSeq: Int?
    public let computer: Computer
    public let createdAt: Date
    /// Who may direct an agent in this thread, present even before any agent joins.
    public let direct: Open<Agent.Direct>?
    /// The active agent that takes part, present only while one does.
    public let agent: Agent?
    /// Every agent taking part, the active one among them; absent while none does (an older server left it out for one).
    public let agents: [Agent]?
    /// The thread's channel as the caller's own reading leaves it: carried by the answer to a thread read and by a personal
    /// `thread.read` and `thread.removed`, where the channel's `unread` may go false with no channel read.
    public let channel: ChannelUnread?
    /// The agent's open turn, present only while one is open. Its `words` and `nextIndex` come in the answer to a read of
    /// the thread alone.
    public let turn: Turn?
    /// The oldest of the agent's asks that is open (neither answered nor withdrawn), present only while one is: which message
    /// it is and whom it asks, so the thread's row says who it waits on without its messages.
    public let ask: Ask?
    /// The thread's task on its channel's board, present only while it is on the board.
    public let task: BoardTask?
    /// Whether the caller marked this thread done (person-level); omitted on the wire when false.
    public let done: Bool?
    /// The agents that wait behind the open turn, in the order they will run; absent when none waits.
    public let queue: [Queued]?
    /// The thread an agent started this one from, to hand off a piece of its work; nil for a thread of its channel's own list.
    public let parentThreadID: String?
    /// How many threads stand over it, 1 or 2; nil for a thread of its channel's own list.
    public let spawnDepth: Int?
    /// How many sub-threads of its own the caller may see, and how many of those have an agent's turn open; each nil for none.
    public let childrenCount: Int?
    public let childrenRunning: Int?
    /// The routine whose desk this thread is (WIRE.md section 4v, "Desk Thread Binding"), present only while one is bound to it.
    public let routine: Desk?
    /// The name of the newest file the thread made that the caller may see (WIRE.md N5), carried on a page of sub-threads alone
    /// (`GET /v1/threads/{t}/children`); absent where it made none.
    public let latestArtifact: String?

    public init(
        id: String, clientID: ClientID? = nil, channelID: String, title: String, visibility: Open<Visibility>, owner: String,
        participants: [String], last: Last, activity: Int? = nil, lastReadSeq: Int?, computer: Computer, createdAt: Date,
        direct: Open<Agent.Direct>? = nil, agent: Agent? = nil, agents: [Agent]? = nil, channel: ChannelUnread? = nil,
        turn: Turn? = nil, ask: Ask? = nil, task: BoardTask? = nil, done: Bool? = nil,
        queue: [Queued]? = nil, parentThreadID: String? = nil, spawnDepth: Int? = nil, childrenCount: Int? = nil, childrenRunning: Int? = nil,
        routine: Desk? = nil, latestArtifact: String? = nil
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
        self.direct = direct
        self.agent = agent
        self.agents = agents
        self.channel = channel
        self.turn = turn
        self.ask = ask
        self.task = task
        self.done = done
        self.queue = queue
        self.parentThreadID = parentThreadID
        self.spawnDepth = spawnDepth
        self.childrenCount = childrenCount
        self.childrenRunning = childrenRunning
        self.routine = routine
        self.latestArtifact = latestArtifact
    }

    /// Whether the caller has not read the newest message. A thread with no mark of theirs counts
    /// as nothing read.
    public var isUnread: Bool {
        last.seq > (lastReadSeq ?? 0)
    }

    /// A turn of the thread's agent that is open: `turnID` is the one its `words` frames and its messages carry. `words`, what
    /// the agent has said so far, and `nextIndex`, the `index` of the next frame, are absent when this server no longer holds
    /// them.
    public struct Turn: Codable, Equatable, Sendable {
        public let turnID: String
        public let agent: String
        public let since: Date
        public let doing: String?
        public let words: String?
        public let nextIndex: Int?

        public init(turnID: String, agent: String, since: Date, doing: String? = nil, words: String? = nil, nextIndex: Int? = nil) {
            self.turnID = turnID
            self.agent = agent
            self.since = since
            self.doing = doing
            self.words = words
            self.nextIndex = nextIndex
        }

        private enum CodingKeys: String, CodingKey {
            case agent, since, doing, words
            case turnID = "turn_id"
            case nextIndex = "next_index"
        }
    }

    /// An agent that waits behind the thread's open turn: the message it will answer (`message` its id, `author` who wrote it,
    /// `at` when, `textPreview` its first 280 characters).
    public struct Queued: Codable, Equatable, Sendable {
        public let agent: String
        public let message: String
        public let author: String
        public let textPreview: String
        public let at: Date

        public init(agent: String, message: String, author: String, textPreview: String, at: Date) {
            self.agent = agent
            self.message = message
            self.author = author
            self.textPreview = textPreview
            self.at = at
        }

        private enum CodingKeys: String, CodingKey {
            case agent, message, author, at
            case textPreview = "text_preview"
        }
    }

    /// The routine a desk thread is bound to: its id, its slug and the name its desk is shown by, with its latest run, when it
    /// next runs (`nextRunAt` is absent while the routine is disabled), and quiet checks since the newest loud wake.
    public struct Desk: Codable, Equatable, Sendable {
        public let id: String
        public let slug: String
        public let name: String
        public let lastRun: Run?
        public let nextRunAt: Date?
        public let quietBefore: QuietBefore?

        /// Quiet checks (`noop`, `skipped_precheck`) folded since the previous loud wake (O1).
        public struct QuietBefore: Codable, Equatable, Sendable {
            public let count: Int
            public let since: Date

            public init(count: Int, since: Date) {
                self.count = count
                self.since = since
            }
        }

        /// A routine's latest run: its status as the server names it and when it ended, or started if it has not.
        public struct Run: Codable, Equatable, Sendable {
            /// Where a run of a routine stands (`routine_runs.status`, WIRE.md 4v and 4zf N3): waiting to start or under way, waiting on
            /// a person's approval, ended quiet (`noop`, `skipped_precheck`), finished, failed, stopped at the day's spend, or cancelled.
            public enum Status: String, Sendable {
                case queued, running, completed, noop, failed, cancelled
                case waitingApproval = "waiting_approval", skippedPrecheck = "skipped_precheck", budgetExceeded = "budget_exceeded"
            }

            public let status: Open<Status>
            public let at: Date

            public init(status: Open<Status>, at: Date) {
                self.status = status
                self.at = at
            }
        }

        public init(id: String, slug: String, name: String, lastRun: Run? = nil, nextRunAt: Date? = nil, quietBefore: QuietBefore? = nil) {
            self.id = id
            self.slug = slug
            self.name = name
            self.lastRun = lastRun
            self.nextRunAt = nextRunAt
            self.quietBefore = quietBefore
        }

        private enum CodingKeys: String, CodingKey {
            case id, slug, name
            case lastRun = "last_run"
            case nextRunAt = "next_run_at"
            case quietBefore = "quiet_before"
        }
    }

    /// An open ask of the thread's agent: `message` is the ask's message id, `to` the person it asks, `by` the asking agent, and
    /// `summary` a short single-line description of what it asks.
    public struct Ask: Codable, Equatable, Sendable {
        public let message: String
        public let to: String
        public let by: String?
        public let summary: String?

        public init(message: String, to: String, by: String? = nil, summary: String? = nil) {
            self.message = message
            self.to = to
            self.by = by
            self.summary = summary
        }
    }

    /// A thread's task on its channel's board, as the server sends it (WIRE.md section 2, `task`, less what it does not send: no
    /// `spent`, and no `claim_lapses_at`, which is in no task). `stageAt` is when it entered its stage; `needs` is the
    /// person it waits on, or "nobody"; `claimant` and `claimedAt` are present only while someone holds it, and `limit` only when one
    /// is set.
    public struct BoardTask: Codable, Equatable, Sendable {
        public let stage: Open<TaskStage>
        public let stageAt: Date
        public let needs: String
        public let accountable: String
        public let claimant: String?
        public let claimedAt: Date?
        public let waitsFor: [String]
        public let limit: Limit?

        /// What `needs` says when the task waits on nobody.
        public static let nobody = "nobody"

        public init(
            stage: Open<TaskStage>, stageAt: Date, needs: String = Self.nobody, accountable: String, claimant: String? = nil,
            claimedAt: Date? = nil, waitsFor: [String] = [], limit: Limit? = nil
        ) {
            self.stage = stage
            self.stageAt = stageAt
            self.needs = needs
            self.accountable = accountable
            self.claimant = claimant
            self.claimedAt = claimedAt
            self.waitsFor = waitsFor
            self.limit = limit
        }

        /// The person the task waits on; nil when it waits on nobody.
        public var waitsOn: String? {
            needs == Self.nobody ? nil : needs
        }

        /// The money and time a task is allowed: kept and answered by the server, not enforced yet.
        public struct Limit: Codable, Equatable, Sendable {
            public let usd: Double
            public let seconds: Int

            public init(usd: Double, seconds: Int) {
                self.usd = usd
                self.seconds = seconds
            }
        }

        private enum CodingKeys: String, CodingKey {
            case stage, needs, accountable, claimant, limit
            case stageAt = "stage_at"
            case claimedAt = "claimed_at"
            case waitsFor = "waits_for"
        }
    }

    /// A channel's `unread`, the caller's own, as it is after what carries it.
    public struct ChannelUnread: Codable, Equatable, Sendable {
        public let id: String
        public let unread: Bool

        public init(id: String, unread: Bool) {
            self.id = id
            self.unread = unread
        }
    }

    /// An agent taking part, for the thread's owner. `direct` is the owner's setting and `directEffective`
    /// what holds: the app shows the effective one.
    public struct Agent: Codable, Equatable, Sendable {
        public let id: String
        public let forPerson: String
        public let direct: Open<Direct>
        public let directEffective: Open<Direct>

        public init(id: String, forPerson: String, direct: Open<Direct>, directEffective: Open<Direct>) {
            self.id = id
            self.forPerson = forPerson
            self.direct = direct
            self.directEffective = directEffective
        }

        public enum Direct: String, CaseIterable, Sendable {
            case owner, participants
        }

        private enum CodingKeys: String, CodingKey {
            case id, direct
            case forPerson = "for_person"
            case directEffective = "direct_effective"
        }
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

    /// The sandbox behind a thread, if it has one: which it is, its owner alone asks the thread for (``ThreadComputer``). The
    /// same for everyone who reads the thread: never why it failed. `since` is when it entered its state, absent with `none`;
    /// `templateVersion` the version of the channel's template it was cloned from, once known; `templateCurrent` the version of
    /// that template new sandboxes are cloned from now, on a sandbox of the thread's own while the server knows it, told again
    /// (`computer.changed`) when a build or a save makes another current. `changedFiles` is how many files of its workspace differ
    /// from its last checkpoint as the server last counted them (WIRE.md N5), absent at none. `keepAlive` is sent only where its
    /// owner keeps it (WIRE.md 4zza).
    public struct Computer: Codable, Equatable, Sendable {
        public let kind: Open<Kind>
        public let state: Open<State>
        public let templateVersion: String?
        public let templateCurrent: String?
        public let since: Date?
        public let changedFiles: Int?
        public let runnerID: String?
        public let runnerName: String?
        public let runnerKind: String?
        public let keepAlive: Bool?

        public init(
            kind: Open<Kind>, state: Open<State>, templateVersion: String? = nil,
            templateCurrent: String? = nil, since: Date? = nil, changedFiles: Int? = nil,
            runnerID: String? = nil, runnerName: String? = nil, runnerKind: String? = nil, keepAlive: Bool? = nil
        ) {
            self.kind = kind
            self.state = state
            self.templateVersion = templateVersion
            self.templateCurrent = templateCurrent
            self.since = since
            self.changedFiles = changedFiles
            self.runnerID = runnerID
            self.runnerName = runnerName
            self.runnerKind = runnerKind
            self.keepAlive = keepAlive
        }

        public enum Kind: String, CaseIterable, Sendable {
            case none, workspace, mac
        }

        /// `failed`: the last make or start did not succeed, and its owner's Start Sandbox tries again.
        public enum State: String, CaseIterable, Sendable {
            case none, starting, running, stopped, failed
        }

        private enum CodingKeys: String, CodingKey {
            case kind, state, since
            case templateVersion = "template_version"
            case templateCurrent = "template_current"
            case changedFiles = "changed_files"
            case runnerID = "runner_id"
            case runnerName = "runner_name"
            case runnerKind = "runner_kind"
            case keepAlive = "keep_alive"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, visibility, owner, participants, last, activity, computer, direct, agent, agents, channel, turn, ask, task, done
        case queue, routine
        case clientID = "client_id"
        case channelID = "channel_id"
        case lastReadSeq = "last_read_seq"
        case createdAt = "created_at"
        case parentThreadID = "parent_thread_id"
        case spawnDepth = "spawn_depth"
        case childrenCount = "children_count"
        case childrenRunning = "children_running"
        case latestArtifact = "latest_artifact"
    }
}

/// A page of a channel's threads, newest activity first, or of a thread's sub-threads, newest made first. `next` is the token for
/// the page after it, when there is one.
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

    package static func children(thread id: String) -> [String] {
        thread(id) + ["children"]
    }
}

/// The sandbox a new thread is started with (WIRE.md 4zza, 4zzb): kept, so the server starts it as it makes the thread; from
/// `template`, by its slug, in place of the channel's; and on `runner`, a machine of ``Runners`` by its id, in place of the server's
/// own choice.
public struct NewThreadSandbox: Equatable, Sendable {
    public let kept: Bool
    public let template: String?
    public let runner: String?

    public init(kept: Bool, template: String? = nil, runner: String? = nil) {
        self.kept = kept
        self.template = template
        self.runner = runner
    }
}

private struct NewThread: Encodable {
    let clientID: ClientID
    let title: String?
    let text: String
    let visibility: ChannelThread.Visibility?
    let mentions: [String]?
    let refs: [MessageRef]?
    let agent: String?
    let keepAlive: Bool?
    let template: String?
    let runnerID: String?

    private enum CodingKeys: String, CodingKey {
        case title, text, visibility, mentions, refs, agent, template
        case clientID = "client_id"
        case keepAlive = "keep_alive"
        case runnerID = "runner_id"
    }
}

private struct ReadMark: Encodable {
    let seq: Int
}

/// What a thread's rename sends: the title, or null to clear it, which the server requires either way; and the client id, where one
/// is named.
private struct ThreadTitle: Encodable {
    let title: String?
    let clientID: ClientID?

    func encode(to encoder: any Encoder) throws {
        var keyed = encoder.container(keyedBy: CodingKeys.self)
        try keyed.encode(title, forKey: .title)
        try keyed.encodeIfPresent(clientID, forKey: .clientID)
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case clientID = "client_id"
    }
}

extension Endpoint where Response == ThreadPage {
    /// A page of `channel`'s threads: the newest, or those after the page that gave `before`.
    public static func threads(channel id: String, before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.threads(channel: id), query: [("before", before), ("limit", limit.map(String.init))])
    }

    /// A page of `channel`'s threads that are active for the caller (WIRE.md section 4x, "Active Thread Filter"): unread, an ask
    /// open to them, a task that needs them, or an agent's turn open; the newest activity first, paged as the whole list is.
    public static func activeThreads(channel id: String, before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.threads(channel: id), query: [("filter", "active"), ("before", before), ("limit", limit.map(String.init))])
    }

    /// A page of the threads at work for the caller in every channel they see (WIRE.md section 4x, "Paged `GET /v1/running`"): an
    /// agent's turn open, or a sandbox of their own starting or running; the newest activity first, then by id, or those after the
    /// page that gave `before`.
    public static func running(before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, ["v1", "running"], query: [("before", before), ("limit", limit.map(String.init))])
    }

    /// A page of visible threads with an open agent turn across all channels (`GET /v1/running?filter=turns`, Q2/Q4), ordered by
    /// `(turn.since DESC, id DESC)`.
    public static func runningTurns(before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, ["v1", "running"], query: [("filter", "turns"), ("before", before), ("limit", limit.map(String.init))])
    }

    /// Cross-channel active or unread root threads visible to the caller (`GET /v1/threads?filter=active|unread`, Q1), ordered by
    /// `(activity DESC, id DESC)`.
    public static func allThreads(filter: String, before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, ["v1", "threads"], query: [("filter", filter), ("before", before), ("limit", limit.map(String.init))])
    }

    /// A page of thread `id`'s sub-threads the caller may see: the newest made, or those after the page that gave `before`.
    public static func children(thread id: String, before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.children(thread: id), query: [("before", before), ("limit", limit.map(String.init))])
    }
}

extension Endpoint where Response == ChannelThread {
    /// One thread as the caller sees it, with their `last_read_seq`.
    public static func thread(_ id: String) -> Self {
        Self(.get, Route.thread(id))
    }

    /// A thread in `channel` that begins with `text`, naming `mentions` as a post does (an agent the person may add joins it), and
    /// referring to `refs` as a post does (WIRE.md 4zg; none sends no key). The agent a person asks for is named as a mention, which
    /// answers in place of the channel's default (WIRE.md 4n); with `noAgent`, none answers, the channel's default neither. `sandbox`
    /// is the one it is started with, none for one made when it is first needed. Sent again with the same `clientID` and body it
    /// answers the thread it made, starting no sandbox, and refuses other refs or another template under that `clientID` as a
    /// conflict.
    public static func startThread(
        channel id: String, clientID: ClientID, title: String? = nil, text: String, visibility: ChannelThread.Visibility? = nil,
        mentions: [String] = [], refs: [MessageRef] = [], noAgent: Bool = false, sandbox: NewThreadSandbox? = nil
    ) throws(SailError) -> Self {
        let named: [String]? = mentions.isEmpty ? nil : mentions
        let referred: [MessageRef]? = refs.isEmpty ? nil : refs
        let thread = NewThread(
            clientID: clientID, title: title, text: text, visibility: visibility, mentions: named, refs: referred, agent: noAgent ? "none" : nil,
            keepAlive: sandbox?.kept == true ? true : nil, template: sandbox?.template, runnerID: sandbox?.runner
        )
        return Self(.post, Route.threads(channel: id), body: try SailJSON.encode(thread))
    }

    /// The caller has read the thread up to message `seq`; the mark never moves back. Answers the
    /// thread.
    public static func readThread(_ id: String, through seq: Int) throws(SailError) -> Self {
        Self(.post, Route.thread(id), action: "read", body: try SailJSON.encode(ReadMark(seq: seq)))
    }

    /// The thread titled `title` for everyone who reads it, or untitled by nil (WIRE.md 4zi): a blank title is untitled too, and a
    /// title the server holds already changes nothing. Its owner's, its channel's creator's or an admin's to ask (`403` otherwise); a
    /// company agent's desk is renamed by its agent (`409`); over 200 UTF-16 units is refused (`422`). Answers the thread as
    /// ``thread(_:)`` reads it, and sends one shared `thread.changed`; it never marks the thread unread. Sent again, the last one wins.
    public static func renameThread(_ id: String, to title: String?, clientID: ClientID? = nil) throws(SailError) -> Self {
        Self(.patch, Route.thread(id), body: try SailJSON.encode(ThreadTitle(title: title, clientID: clientID)))
    }

    /// The thread marked done for the caller alone (a thread that is no task too): it stays done until reopened. Answers the
    /// thread, `done` true.
    public static func markDone(thread id: String) -> Self {
        Self(.post, Route.thread(id), action: "done")
    }

    /// The thread the caller marked done open again. Answers the thread.
    public static func reopen(thread id: String) -> Self {
        Self(.post, Route.thread(id), action: "reopen")
    }

    /// Adds agent `id` to the thread: a harness by its name, a company agent by its routine's id or slug (WIRE.md 4s, 4zf). Only one
    /// who would direct it may (`403`, in words); a paused or unseen company agent is refused (`422`). Answers the thread, its
    /// `agents` holding it, and sends one shared `thread.changed`. The body names no client id: sent again, it is the same add.
    public static func addAgent(_ id: String, thread threadID: String) throws(SailError) -> Self {
        Self(.post, Route.thread(threadID) + ["agents"], body: try SailJSON.encode(Addition(id: id)))
    }

    public static func addParticipant(_ id: String, thread threadID: String) throws(SailError) -> Self {
        Self(.post, Route.participants(thread: threadID), body: try SailJSON.encode(Addition(id: id)))
    }

    /// `id` stops taking part; the thread's owner cannot.
    public static func removeParticipant(_ id: String, thread threadID: String) -> Self {
        Self(.delete, Route.participants(thread: threadID) + [id])
    }
}

/// Where a thread's sandbox is, to its owner: the workspace of the project the server backs the thread with.
public struct ThreadPlace: Codable, Equatable, Sendable {
    public let project: String
    public let workspace: String

    public init(project: String, workspace: String) {
        self.project = project
        self.workspace = workspace
    }
}

/// A thread's sandbox as its owner is told it (`GET /v1/threads/{t}/computer`): as the thread says it, which workspace it is, and
/// `reason`, in words, why its last make or start failed, present only while it is `failed`; `keepAlive` is sent only where they keep
/// it. ``Endpoint/keepComputer(_:_:)`` answers the same.
public struct ThreadComputer: Codable, Equatable, Sendable {
    public let kind: Open<ChannelThread.Computer.Kind>
    public let state: Open<ChannelThread.Computer.State>
    public let templateVersion: String?
    public let templateCurrent: String?
    public let since: Date?
    public let project: String
    public let workspace: String
    public let reason: String?
    public let ended: Ended?
    public let runnerID: String?
    public let runnerName: String?
    public let runnerKind: String?
    public let keepAlive: Bool?

    public init(
        kind: Open<ChannelThread.Computer.Kind>, state: Open<ChannelThread.Computer.State>,
        templateVersion: String? = nil, templateCurrent: String? = nil, since: Date? = nil,
        project: String, workspace: String, reason: String? = nil, ended: Ended? = nil,
        runnerID: String? = nil, runnerName: String? = nil, runnerKind: String? = nil, keepAlive: Bool? = nil
    ) {
        self.kind = kind
        self.state = state
        self.templateVersion = templateVersion
        self.templateCurrent = templateCurrent
        self.since = since
        self.project = project
        self.workspace = workspace
        self.reason = reason
        self.ended = ended
        self.runnerID = runnerID
        self.runnerName = runnerName
        self.runnerKind = runnerKind
        self.keepAlive = keepAlive
    }

    public struct Ended: Codable, Equatable, Sendable {
        public let verb: String
        public let reason: String

        public init(verb: String, reason: String) {
            self.verb = verb
            self.reason = reason
        }
    }

    public var place: ThreadPlace {
        ThreadPlace(project: project, workspace: workspace)
    }

    private enum CodingKeys: String, CodingKey {
        case kind, state, since, project, workspace, reason, ended
        case templateVersion = "template_version"
        case templateCurrent = "template_current"
        case runnerID = "runner_id"
        case runnerName = "runner_name"
        case runnerKind = "runner_kind"
        case keepAlive = "keep_alive"
    }
}

/// What `POST /v1/threads/{t}/computer:start` answers: the thread and its sandbox as the start leaves it, `starting` when it began
/// making or starting it, or as it was when it was already `starting` or `running`.
public struct ComputerAnswer: Codable, Equatable, Sendable {
    public let threadID: String
    public let computer: ChannelThread.Computer

    public init(threadID: String, computer: ChannelThread.Computer) {
        self.threadID = threadID
        self.computer = computer
    }

    private enum CodingKeys: String, CodingKey {
        case computer
        case threadID = "thread_id"
    }
}

/// What deleting a thread's stopped sandbox would lose, as Sail sees it (`GET /v1/threads/{t}/computer/holdings`, its owner's
/// alone): each repository under its home that holds work no remote has, the work named, or why it could not be looked at; whether
/// its owner's other threads share it (a workspace from before threads had sandboxes of their own); and `confirm`, the word a delete
/// sends to say its owner saw this and confirms losing it. Files outside a repository, and ignored files, are not seen.
public struct ComputerHoldings: Codable, Equatable, Sendable {
    public let threadID: String
    public let computer: ChannelThread.Computer
    public let shared: Bool
    public let repositories: [Repository]
    /// Why Sail could not look at what it holds, in words; nil, it looked.
    public let unread: String?
    public let confirm: String

    public init(threadID: String, computer: ChannelThread.Computer, shared: Bool, repositories: [Repository], unread: String?, confirm: String) {
        self.threadID = threadID
        self.computer = computer
        self.shared = shared
        self.repositories = repositories
        self.unread = unread
        self.confirm = confirm
    }

    /// Whether Sail looked and found nothing a delete would lose.
    public var nothing: Bool {
        repositories.isEmpty && unread == nil
    }

    /// One repository by its path under the sandbox's home (`.` the home itself), a worktree or submodule as its own: missing when
    /// its Environment names it and it is not there; else its uncommitted changes and untracked files by the paths git's status gives,
    /// its stashes, and its commits no remote has, each as its short id and subject; a kind it holds none of, nil.
    public struct Repository: Codable, Equatable, Sendable {
        public let path: String
        public let missing: Bool
        public let uncommitted: Listed?
        public let untracked: Listed?
        public let stashes: Listed?
        public let unpushed: Listed?

        public init(path: String, missing: Bool = false, uncommitted: Listed? = nil, untracked: Listed? = nil, stashes: Listed? = nil, unpushed: Listed? = nil) {
            self.path = path
            self.missing = missing
            self.uncommitted = uncommitted
            self.untracked = untracked
            self.stashes = stashes
            self.unpushed = unpushed
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            path = try container.decode(String.self, forKey: .path)
            missing = try container.decodeIfPresent(Bool.self, forKey: .missing) ?? false
            uncommitted = try container.decodeIfPresent(Listed.self, forKey: .uncommitted)
            untracked = try container.decodeIfPresent(Listed.self, forKey: .untracked)
            stashes = try container.decodeIfPresent(Listed.self, forKey: .stashes)
            unpushed = try container.decodeIfPresent(Listed.self, forKey: .unpushed)
        }

        /// As the server writes it: `missing` only when it is.
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(path, forKey: .path)
            if missing { try container.encode(true, forKey: .missing) }
            try container.encodeIfPresent(uncommitted, forKey: .uncommitted)
            try container.encodeIfPresent(untracked, forKey: .untracked)
            try container.encodeIfPresent(stashes, forKey: .stashes)
            try container.encodeIfPresent(unpushed, forKey: .unpushed)
        }

        private enum CodingKeys: String, CodingKey {
            case path, missing, uncommitted, untracked, stashes, unpushed
        }
    }

    /// The first of what there is, by name, and how many there are.
    public struct Listed: Codable, Equatable, Sendable {
        public let shown: [String]
        public let count: Int

        public init(shown: [String], count: Int) {
            self.shown = shown
            self.count = count
        }
    }

    private enum CodingKeys: String, CodingKey {
        case computer, shared, repositories, unread, confirm
        case threadID = "thread_id"
    }
}

/// What a start of a thread's sandbox sends where it says anything: the machine it is made on, and whether it is kept.
private struct ComputerStartAsked: Encodable {
    let runnerID: String?
    let keepAlive: Bool?

    private enum CodingKeys: String, CodingKey {
        case runnerID = "runner_id"
        case keepAlive = "keep_alive"
    }
}

private struct ComputerKept: Encodable {
    let keepAlive: Bool

    private enum CodingKeys: String, CodingKey {
        case keepAlive = "keep_alive"
    }
}

/// What a delete of a thread's sandbox sends: the word of the look its owner confirmed, nil for none.
struct ComputerDeleteAsked: Encodable {
    let confirm: String?
}

/// A ticket to a thread's terminal (`POST /v1/threads/{t}/terminal:ticket`): the ticket, the session the server chose, whether
/// it is to be opened or attached to, and where it runs, which the host is told when it is opened.
public struct ThreadTerminalTicket: Codable, Equatable, Sendable {
    public enum Start: String, Codable, Sendable {
        case open, attach
    }

    public let ticket: String
    public let address: String
    public let expiresAt: Date
    public let session: String
    public let start: Start
    public let place: ThreadPlace
    /// Where to present it over a WebSocket when the server sent one (see ``TerminalTicket/wsURL``).
    public let wsURL: String?

    public init(ticket: String, address: String, expiresAt: Date, session: String, start: Start, place: ThreadPlace, wsURL: String? = nil) {
        self.ticket = ticket
        self.address = address
        self.expiresAt = expiresAt
        self.wsURL = wsURL
        self.session = session
        self.start = start
        self.place = place
    }

    /// The ticket as a terminal's door presents it.
    public var terminal: TerminalTicket {
        TerminalTicket(ticket: ticket, address: address, expiresAt: expiresAt, wsURL: wsURL)
    }

    private enum CodingKeys: String, CodingKey {
        case ticket, address, session, start, place
        case expiresAt = "expires_at"
        case wsURL = "ws_url"
    }
}

/// A ticket to a thread's files (`POST /v1/threads/{t}/files:ticket`): the ticket and where the thread's sandbox is, which the
/// files panel shows. It never starts a stopped sandbox: one stopped, starting or failed is refused in words.
public struct ThreadFilesTicket: Codable, Equatable, Sendable {
    public let ticket: String
    public let address: String
    public let expiresAt: Date
    public let place: ThreadPlace
    /// Where to present it over a WebSocket when the server sent one (see ``TerminalTicket/wsURL``).
    public let wsURL: String?

    public init(ticket: String, address: String, expiresAt: Date, place: ThreadPlace, wsURL: String? = nil) {
        self.ticket = ticket
        self.address = address
        self.expiresAt = expiresAt
        self.wsURL = wsURL
        self.place = place
    }

    /// The ticket as a files connection's door presents it.
    public var terminal: TerminalTicket {
        TerminalTicket(ticket: ticket, address: address, expiresAt: expiresAt, wsURL: wsURL)
    }

    private enum CodingKeys: String, CodingKey {
        case ticket, address, place
        case expiresAt = "expires_at"
        case wsURL = "ws_url"
    }
}

/// What a terminal ticket asked by a thread, or by a channel for its template, names.
struct ThreadTicketAsked: Encodable {
    let session: String?
    let open: Bool?
}

extension Endpoint where Response == ThreadComputer {
    /// Which workspace thread `id`'s sandbox is: its owner's to ask.
    public static func threadComputer(_ id: String) -> Self {
        Self(.get, Route.thread(id) + ["computer"])
    }

    /// Thread `id`'s sandbox kept, or kept no longer (WIRE.md 4zza): its owner's to ask (`403` otherwise), while it has one (`409`).
    /// Kept already, or not, it changes nothing.
    public static func keepComputer(_ id: String, _ kept: Bool) throws(SailError) -> Self {
        Self(.patch, Route.thread(id) + ["computer"], body: try SailJSON.encode(ComputerKept(keepAlive: kept)))
    }
}

extension Endpoint where Response == ComputerAnswer {
    /// Thread `id`'s sandbox made or started: its owner's to ask. The thread names what it makes, so asked again it makes nothing
    /// twice. `runner` is the machine a new one is made on, by its id; one that lives on another is refused (`409`), as it is never
    /// moved. `kept` keeps it, or no longer; nil leaves that as it is.
    public static func startComputer(_ id: String, on runner: String? = nil, kept: Bool? = nil) throws(SailError) -> Self {
        let asks = runner != nil || kept != nil
        return Self(
            .post, Route.thread(id) + ["computer"], action: "start",
            body: asks ? try SailJSON.encode(ComputerStartAsked(runnerID: runner, keepAlive: kept)) : nil
        )
    }

    /// Thread `id`'s running sandbox stopped, off the request: its owner's to ask. Asked again once stopped, it stops nothing.
    public static func stopComputer(_ id: String) -> Self {
        Self(.post, Route.thread(id) + ["computer"], action: "stop")
    }

    /// Thread `id`'s stopped sandbox deleted, off the request: its owner's to ask, with `confirm`, the word of the look at what it
    /// holds they confirmed losing; without it, a sandbox that holds anything is refused, naming it.
    public static func deleteComputer(_ id: String, confirm: String?) throws(SailError) -> Self {
        Self(.post, Route.thread(id) + ["computer"], action: "delete", body: try SailJSON.encode(ComputerDeleteAsked(confirm: confirm)))
    }
}

extension Endpoint where Response == ComputerHoldings {
    /// What deleting thread `id`'s stopped sandbox would lose, looked at now: its owner's to ask.
    public static func computerHoldings(_ id: String) -> Self {
        Self(.get, Route.thread(id) + ["computer", "holdings"])
    }
}

extension Endpoint where Response == ThreadTerminalTicket {
    /// A ticket to thread `id`'s terminal: to `session`, the one held, when a reconnect names it; to a new one when `open`; else
    /// to the one the server chooses.
    public static func threadTerminalTicket(_ id: String, session: String? = nil, open: Bool = false) throws(SailError) -> Self {
        Self(.post, Route.thread(id) + ["terminal"], action: "ticket", body: try SailJSON.encode(ThreadTicketAsked(session: session, open: open ? true : nil)))
    }
}

/// A thread's terminal sessions as its owner may reach them (`GET /v1/threads/{t}/terminal/sessions`): its sandbox's state, and
/// every live session of the owner's there, an agent's among them and a harness's own sign-in left out, newest first; none while the
/// sandbox does not run (`none`, `starting`, `stopped`, `failed`, or `gone`, a workspace no longer theirs), which is no refusal.
public struct ThreadSessions: Codable, Equatable, Sendable {
    public struct Computer: Codable, Equatable, Sendable {
        public let state: Open<ChannelThread.Computer.State>

        public init(state: Open<ChannelThread.Computer.State>) {
            self.state = state
        }
    }

    public let computer: Computer
    public let sessions: [ThreadSession]

    public init(computer: Computer, sessions: [ThreadSession]) {
        self.computer = computer
        self.sessions = sessions
    }
}

/// The foreground program currently running in a Cloud terminal session, as basenames only (`argv0`
/// and optional script name `argv1` for runtimes like `node`, `bun`, or `python`). Omitted on the
/// wire when the shell itself is in front or unknown.
public struct ForegroundProgram: Codable, Equatable, Sendable {
    public let argv0: String
    public let argv1: String

    public init(argv0: String, argv1: String = "") {
        self.argv0 = argv0
        self.argv1 = argv1
    }
}

/// One live session in a thread's sandbox: who opened it and when, how many clients it has, what it runs, the harness it runs
/// (nil for a shell), the title its owner gave it (nil while they gave none), and the foreground program currently in front (nil
/// when the shell itself is in front or unknown).
public struct ThreadSession: Codable, Equatable, Sendable {
    public let name: String
    public let opener: String
    public let attached: Int
    public let createdAt: Date
    public let command: [String]
    public let agent: RunnerAgent?
    public let title: String?
    public let program: ForegroundProgram?
    /// What it asks of its person, nil while it asks nothing (WIRE.md 4t).
    public let attention: SessionAttention?

    public init(
        name: String, opener: String, attached: Int, createdAt: Date, command: [String],
        agent: RunnerAgent? = nil, title: String? = nil, program: ForegroundProgram? = nil, attention: SessionAttention? = nil
    ) {
        self.name = name
        self.opener = opener
        self.attached = attached
        self.createdAt = createdAt
        self.command = command
        self.agent = agent
        self.title = title
        self.program = program
        self.attention = attention
    }

    private enum CodingKeys: String, CodingKey {
        case name, opener, attached, command, agent, title, program, attention
        case createdAt = "created_at"
    }
}

extension Endpoint where Response == ThreadSessions {
    /// Thread `id`'s terminal sessions: its owner's to ask; it starts nothing.
    public static func threadSessions(_ id: String) -> Self {
        Self(.get, Route.thread(id) + ["terminal", "sessions"])
    }
}

extension Endpoint where Response == ThreadFilesTicket {
    /// A ticket to thread `id`'s files: its owner's to ask, by the thread alone, while its sandbox runs.
    public static func threadFilesTicket(_ id: String) -> Self {
        Self(.post, Route.thread(id) + ["files"], action: "ticket")
    }
}
