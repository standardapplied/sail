import Foundation

/// A message of a thread. `seq` counts inside its thread and has no holes, the same for everyone
/// who can see it.
public struct ChannelMessage: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let clientID: ClientID?
    public let threadID: String
    public let seq: Int
    public let author: String
    public let at: Date
    public let kind: Open<Kind>
    public let text: String?
    /// Member ids, people and agents, in the order sent; absent when none.
    public let mentions: [String]?
    /// The agent turn it is the whole text of, when it is one's; never the `client_id`.
    public let turnID: String?
    /// What a `steps` message stands for: the tool calls of a turn and how long it took.
    public let steps: Steps?
    /// How the turn behind a `steps` message was billed (`subscription` or `api_key`); absent otherwise.
    public let billingSource: Open<BillingSource>?
    /// Cost in cents for an `api_key`-billed `steps` message; omitted for subscription turns.
    public let costCents: Int?
    /// True on an agent's `text` that was cut at 200,000 characters; the whole is in the steps' detail. Absent otherwise.
    public let clipped: Bool?
    /// What an `ask` message asks of the thread's owner, and where it stands.
    public let ask: Ask?
    /// What an `answer` message answers.
    public let answer: Answer?
    /// False on a person's message the thread's agents were not given: its author could not direct them when it was posted, and
    /// it stays so whatever the thread's direction becomes. Absent on every other message, an older one and an agent's too.
    public let directed: Bool?
    /// The cursor of the message's own `message.added`, wherever the message is written: a page, an event, an answer.
    public let event: Int
    /// Why a `note` was written, where it says: ``Spawned/reason`` on the note of a sub-thread's start, with the three fields
    /// after it; nil on any other message.
    public let reason: String?
    public let childThreadID: String?
    public let childTitle: String?
    public let childAgent: String?
    /// The harness a `note` of a turn that closed on its sign-in having ended names (``SignedOut/reason``); nil on any other message.
    public let agent: String?
    /// The person whose sign-in an `agent_signed_out` note was about (U3); nil on any other message or older servers.
    public let forPerson: String?
    /// On the note of a routine's wake (``Woke/reason``): what woke it, and that trigger's own words; nil on any other message.
    public let triggerKind: Open<Woke.Trigger>?
    public let triggerLabel: String?
    /// On the note of a routine's wake: the quiet checks between the routine's previous loud run and this wake, absent where there
    /// were none (WIRE.md section 4zh, O1).
    public let quietBefore: ChannelThread.Desk.QuietBefore?
    /// On the note of an artifact's publication (``ArtifactPublished/reason``): the artifact's id, title, kind and size in bytes;
    /// on a widget action message (``WidgetAction/reason``): the widget's `artifactID`, `action` and optional `payload`.
    public let artifactID: String?
    public let artifactTitle: String?
    public let artifactKind: Open<Artifact.Kind>?
    public let artifactSizeBytes: Int?
    public let action: String?
    public let payload: [String: JSONValue]?
    /// The things its words refer to (WIRE.md section 4zg): files, artifacts, threads and skills, in the order sent; absent when none.
    public let refs: [MessageRef]?

    public init(
        id: String, clientID: ClientID? = nil, threadID: String, seq: Int, author: String, at: Date, kind: Open<Kind>,
        text: String? = nil, mentions: [String]? = nil, turnID: String? = nil, steps: Steps? = nil,
        billingSource: Open<BillingSource>? = nil, costCents: Int? = nil, clipped: Bool? = nil, ask: Ask? = nil,
        answer: Answer? = nil, directed: Bool? = nil, event: Int = 0, spawned: Spawned? = nil, woke: Woke? = nil,
        signedOut: SignedOut? = nil, refs: [MessageRef]? = nil, artifactPublished: ArtifactPublished? = nil,
        widgetAction: WidgetAction? = nil
    ) {
        self.id = id
        self.clientID = clientID
        self.threadID = threadID
        self.seq = seq
        self.author = author
        self.at = at
        self.kind = kind
        self.text = text
        self.mentions = mentions
        self.turnID = turnID
        self.steps = steps
        self.billingSource = billingSource
        self.costCents = costCents
        self.clipped = clipped
        self.ask = ask
        self.answer = answer
        self.directed = directed
        self.event = event
        reason = spawned.map { _ in Spawned.reason }
            ?? woke.map { _ in Woke.reason }
            ?? signedOut.map { _ in SignedOut.reason }
            ?? artifactPublished.map { _ in ArtifactPublished.reason }
            ?? widgetAction.map { _ in WidgetAction.reason }
        agent = signedOut?.agent
        forPerson = signedOut?.forPerson
        childThreadID = spawned?.thread
        childTitle = spawned?.title
        childAgent = spawned?.agent
        triggerKind = woke?.trigger
        triggerLabel = woke?.label
        quietBefore = woke?.quietBefore
        artifactID = artifactPublished?.id ?? widgetAction?.artifactID
        artifactTitle = artifactPublished?.title
        artifactKind = artifactPublished?.kind
        artifactSizeBytes = artifactPublished?.sizeBytes
        action = widgetAction?.action
        payload = widgetAction?.payload
        self.refs = refs
    }

    /// The widget action a `text` message was posted by (`reason: "widget_action"`, WIRE.md section 4zq, R1); nil for any other message.
    public var widgetAction: WidgetAction? {
        guard kind == .known(.text), reason == WidgetAction.reason, let artifactID, !artifactID.isEmpty,
              let action, !action.isEmpty else { return nil }
        return WidgetAction(artifactID: artifactID, action: action, payload: payload)
    }

    /// A structured action triggered from an interactive widget (`reason: "widget_action"`): the widget's id, action name, and optional payload.
    public struct WidgetAction: Equatable, Sendable {
        /// What the message's `reason` says.
        public static let reason = "widget_action"

        public let artifactID: String
        public let action: String
        public let payload: [String: JSONValue]?

        public init(artifactID: String, action: String, payload: [String: JSONValue]? = nil) {
            self.artifactID = artifactID
            self.action = action
            self.payload = payload
        }
    }

    /// The artifact a `note` says was published into this thread (`reason: "artifact_published"`, WIRE.md section 4zn, R1);
    /// nil for any other message.
    public var artifactPublished: ArtifactPublished? {
        guard kind == .known(.note), reason == ArtifactPublished.reason, let artifactID, !artifactID.isEmpty else { return nil }
        return ArtifactPublished(
            id: artifactID, title: artifactTitle ?? "", kind: artifactKind ?? .known(.file), sizeBytes: artifactSizeBytes ?? 0
        )
    }

    /// An artifact published in a thread, as its note names it (`reason: "artifact_published"`): its id, title, kind and byte size.
    public struct ArtifactPublished: Equatable, Sendable {
        /// What the note's `reason` says.
        public static let reason = "artifact_published"

        public let id: String
        public let title: String
        public let kind: Open<Artifact.Kind>
        public let sizeBytes: Int

        public init(id: String, title: String, kind: Open<Artifact.Kind>, sizeBytes: Int) {
            self.id = id
            self.title = title
            self.kind = kind
            self.sizeBytes = sizeBytes
        }
    }

    /// What woke the routine whose run this `note` opens (`reason: "routine_woke"`, WIRE.md section 4v, K3f); nil for any other message.
    public var woke: Woke? {
        guard kind == .known(.note), reason == Woke.reason else { return nil }
        return Woke(trigger: triggerKind, label: triggerLabel, quietBefore: quietBefore)
    }

    /// A routine's wake as its note says it: the kind of trigger that woke it and that trigger's label ("weekdays 08:30"), where
    /// the note carries them, and the quiet checks folded before it.
    public struct Woke: Equatable, Sendable {
        /// What the note's `reason` says.
        public static let reason = "routine_woke"

        /// The kinds of trigger that wake a routine.
        public enum Trigger: String, CaseIterable, Sendable {
            case schedule, event, manual
        }

        public let trigger: Open<Trigger>?
        public let label: String?
        public let quietBefore: ChannelThread.Desk.QuietBefore?

        public init(trigger: Open<Trigger>?, label: String? = nil, quietBefore: ChannelThread.Desk.QuietBefore? = nil) {
            self.trigger = trigger
            self.label = label
            self.quietBefore = quietBefore
        }
    }

    /// The sign-in a `note` says the thread's turn found ended (`reason: "agent_signed_out"`, WIRE.md section 4u, K2c): the harness the
    /// thread's owner signs in to again; nil for any other message, and for such a note that names no harness.
    public var signedOut: SignedOut? {
        guard kind == .known(.note), reason == SignedOut.reason, let agent, !agent.isEmpty else { return nil }
        return SignedOut(agent: agent, forPerson: forPerson)
    }

    /// A turn that closed because the thread owner's sign-in of its harness ended, as its note names it: the harness and the person
    /// whose sign-in was missing (`for_person`, U3).
    public struct SignedOut: Equatable, Sendable {
        /// What the note's `reason` says.
        public static let reason = "agent_signed_out"

        public let agent: String
        public let forPerson: String?

        public init(agent: String, forPerson: String? = nil) {
            self.agent = agent
            self.forPerson = forPerson
        }
    }

    /// The sub-thread a `note` says an agent started from this thread, written in the same transaction as the sub-thread; nil
    /// for any other message.
    public var spawned: Spawned? {
        guard kind == .known(.note), reason == Spawned.reason, let childThreadID else { return nil }
        return Spawned(thread: childThreadID, title: childTitle ?? "", agent: childAgent)
    }

    /// A sub-thread as the note of its start names it (`reason: "subthread_spawned"`): its id, its title then, and the agent it
    /// was started for, when it has one.
    public struct Spawned: Equatable, Sendable {
        /// What the note's `reason` says.
        public static let reason = "subthread_spawned"

        public let thread: String
        public let title: String
        public let agent: String?

        public init(thread: String, title: String, agent: String? = nil) {
            self.thread = thread
            self.title = title
            self.agent = agent
        }
    }

    public enum BillingSource: String, Sendable {
        case subscription
        case apiKey = "api_key"
    }

    /// Whether it is a comment: a person's words the thread's agents never saw.
    public var isComment: Bool {
        directed == false
    }

    public struct Steps: Codable, Equatable, Sendable {
        public let count: Int
        public let seconds: Int

        public init(count: Int, seconds: Int) {
            self.count = count
            self.seconds = seconds
        }
    }

    /// An agent's permission request, question or plan, put to the thread's owner (`to`). It is open (neither `answered` nor
    /// `withdrawn`), answered, or withdrawn with Sail's sentence why nobody is asked any more: the same for everyone who reads the thread.
    public struct Ask: Codable, Equatable, Sendable {
        public let to: String
        public let requestID: String
        public let question: String
        /// The decisions its answer may name.
        public let options: [Open<ChatDecision>]
        /// The chat's own item for it (`type` and its fields), kept as the server sent it for the card a screen draws.
        public let request: JSONValue
        public let answered: Answered?
        public let withdrawn: String?
        /// What a company agent asks leave to do, where the ask is one of theirs (WIRE.md section 4v, K3a); absent otherwise.
        public let approval: Approval?

        public init(
            to: String, requestID: String, question: String, options: [Open<ChatDecision>], request: JSONValue,
            answered: Answered? = nil, withdrawn: String? = nil, approval: Approval? = nil
        ) {
            self.to = to
            self.requestID = requestID
            self.question = question
            self.options = options
            self.request = request
            self.answered = answered
            self.withdrawn = withdrawn
            self.approval = approval
        }

        /// Who answered the ask, what they decided, and the `answer` message that says so.
        public struct Answered: Codable, Equatable, Sendable {
            public let by: String
            public let decision: Open<ChatDecision>
            public let message: String?
            public let answers: JSONValue?
            public let answer: String

            public init(by: String, decision: Open<ChatDecision>, message: String? = nil, answers: JSONValue? = nil, answer: String) {
                self.by = by
                self.decision = decision
                self.message = message
                self.answers = answers
                self.answer = answer
            }
        }

        private enum CodingKeys: String, CodingKey {
            case to, question, options, request, answered, withdrawn, approval
            case requestID = "request_id"
        }
    }

    /// What an `answer` message says: the ask it answers and the decision made.
    public struct Answer: Codable, Equatable, Sendable {
        public let ask: String
        public let decision: Open<ChatDecision>
        public let message: String?
        public let answers: JSONValue?

        public init(ask: String, decision: Open<ChatDecision>, message: String? = nil, answers: JSONValue? = nil) {
            self.ask = ask
            self.decision = decision
            self.message = message
            self.answers = answers
        }
    }

    public enum Kind: String, CaseIterable, Sendable {
        case text, steps, ask, answer, note
    }

    private enum CodingKeys: String, CodingKey {
        case id, seq, author, at, kind, text, mentions, steps, clipped, ask, answer, directed, event, reason, agent, refs, action, payload
        case billingSource = "billing_source"
        case costCents = "cost_cents"
        case forPerson = "for_person"
        case childThreadID = "child_thread_id"
        case childTitle = "child_title"
        case childAgent = "child_agent"
        case triggerKind = "trigger_kind"
        case triggerLabel = "trigger_label"
        case quietBefore = "quiet_before"
        case artifactID = "artifact_id"
        case artifactTitle = "artifact_title"
        case artifactKind = "artifact_kind"
        case artifactSizeBytes = "artifact_size_bytes"
        case turnID = "turn_id"
        case clientID = "client_id"
        case threadID = "thread_id"
    }
}

/// What posting a message answers (WIRE.md draft 13): the message, whose `event` is the cursor of its own `message.added`, and the
/// caller's channel as the post leaves it. A post sent again answers the first one's.
public struct PostAnswer: Codable, Equatable, Sendable {
    public let message: ChannelMessage
    public let channel: ChannelThread.ChannelUnread

    public init(message: ChannelMessage, channel: ChannelThread.ChannelUnread) {
        self.message = message
        self.channel = channel
    }

    private enum CodingKeys: String, CodingKey {
        case channel
    }

    public init(from decoder: any Decoder) throws {
        message = try ChannelMessage(from: decoder)
        channel = try decoder.container(keyedBy: CodingKeys.self).decode(ChannelThread.ChannelUnread.self, forKey: .channel)
    }

    public func encode(to encoder: any Encoder) throws {
        try message.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(channel, forKey: .channel)
    }
}

/// A page of a thread's messages, newest first, with the caller's own `last_read_seq` for the thread, read
/// in the same snapshot as the page's `Seq`.
public struct MessagePage: Codable, Equatable, Sendable {
    public let messages: [ChannelMessage]
    public let lastReadSeq: Int

    public init(messages: [ChannelMessage], lastReadSeq: Int) {
        self.messages = messages
        self.lastReadSeq = lastReadSeq
    }

    private enum CodingKeys: String, CodingKey {
        case messages
        case lastReadSeq = "last_read_seq"
    }
}

/// What a reply does to an agent's open turn.
public enum Delivery: String, CaseIterable, Sendable, Codable {
    /// Stops the turn and gives the agent the reply.
    case now
    /// Waits for the agent to finish its step.
    case afterThisStep = "after_this_step"
}

/// A thing a message refers to by its id (WIRE.md section 4zg): a file of the thread's workspace by its path, an artifact, a thread
/// or a skill, and the words it is shown by. The server checks each one as the agent is handed it, and says nothing to a client of
/// whether the reader may open it: one the reader may not is as one that is gone.
public struct MessageRef: Codable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case file, artifact, thread, skill
    }

    /// How many a message refers to at most, and the most characters of a label, which is one line (the server refuses more).
    public static let most = 20, longestLabel = 160

    public let kind: Open<Kind>
    public let id: String
    /// At most 160 characters on one line; absent where the sender gave none.
    public let label: String?

    public init(kind: Open<Kind>, id: String, label: String? = nil) {
        self.kind = kind
        self.id = id
        self.label = label
    }
}

private struct NewMessage: Encodable {
    let clientID: ClientID
    let text: String
    let mentions: [String]?
    let refs: [MessageRef]?
    let when: Delivery

    private enum CodingKeys: String, CodingKey {
        case text, mentions, refs, when
        case clientID = "client_id"
    }
}

extension Route {
    package static func messages(thread id: String) -> [String] {
        thread(id) + ["messages"]
    }
}

extension Endpoint where Response == MessagePage {
    /// A page of `thread`'s messages: the newest, or those before message `beforeSeq`.
    public static func messages(thread id: String, beforeSeq: Int? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.messages(thread: id), query: [("before_seq", beforeSeq.map(String.init)), ("limit", limit.map(String.init))])
    }
}

/// An answer to an ask: the chat's own answer body, under the caller's `client_id`.
private struct AskAnswer: Encodable {
    let clientID: ClientID
    let answer: ChatAnswer

    private enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
    }

    func encode(to encoder: any Encoder) throws {
        try answer.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(clientID, forKey: .clientID)
    }
}

/// What a queue control names: the caller's `client_id` alone.
private struct QueueControl: Encodable {
    let clientID: ClientID

    private enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
    }
}

extension Route {
    package static func queue(thread id: String, agent: String) -> [String] {
        thread(id) + ["queue", agent]
    }
}

extension Endpoint where Response == ChannelThread {
    /// Stops the agent's open turn in `thread`; answers the thread, its turn still open until the harness has stopped.
    public static func interrupt(thread id: String) -> Self {
        Self(.post, Route.thread(id), action: "interrupt")
    }

    /// Runs `agent`, queued in `thread`, now: the open turn is stopped and `agent` answers next. Answers the thread. Sent again
    /// with the same `clientID` it stops nothing twice.
    public static func runNow(agent: String, thread id: String, clientID: ClientID) throws(SailError) -> Self {
        Self(.post, Route.queue(thread: id, agent: agent), action: "run-now", body: try SailJSON.encode(QueueControl(clientID: clientID)))
    }

    /// Takes `agent` out of `thread`'s queue: it is not handed the messages that wait for it, and stays in the thread. Answers
    /// the thread. Sent again with the same `clientID` it is the same removal.
    public static func removeQueued(agent: String, thread id: String, clientID: ClientID) -> Self {
        Self(.delete, Route.queue(thread: id, agent: agent), query: [("client_id", clientID.rawValue)])
    }
}

extension Endpoint where Response == PostAnswer {
    /// The thread owner's answer to the ask `message` of `thread`; answers the `answer` message as a post is answered. Sent again
    /// with the same `clientID` and answer it answers the same message.
    public static func answer(ask message: String, thread id: String, clientID: ClientID, with answer: ChatAnswer) throws(SailError) -> Self {
        Self(.post, Route.messages(thread: id) + [message], action: "answer", body: try SailJSON.encode(AskAnswer(clientID: clientID, answer: answer)))
    }

    /// A reply in `thread`, naming `mentions` (member ids, people and agents, in that order) and referring to `refs` (at most 20;
    /// none of either sends no key). Send it again after a failure with the same `clientID`, text, mentions and refs, and it is stored
    /// once: the server answers the message it already made, and refuses other refs under the same `clientID` as a conflict.
    public static func postMessage(
        _ text: String, thread id: String, clientID: ClientID, when: Delivery, mentions: [String] = [], refs: [MessageRef] = []
    ) throws(SailError) -> Self {
        let message = NewMessage(clientID: clientID, text: text, mentions: mentions.isEmpty ? nil : mentions, refs: refs.isEmpty ? nil : refs, when: when)
        return Self(.post, Route.messages(thread: id), body: try SailJSON.encode(message))
    }
}

/// The detail of an agent's folded work (a `steps` message): its turn's items in the chat's own shapes, oldest first, a page at a
/// time; `next` is the seq the page after it starts after, absent on the last.
public struct StepsPage: Decodable, Equatable, Sendable {
    public let items: [ChatItem]
    public let next: Int64?
}

extension Endpoint where Response == StepsPage {
    /// The first page of the detail of `thread`'s `steps` message `message`.
    public static func steps(of message: String, thread id: String) -> Self {
        Self(.get, Route.thread(id) + ["steps", message])
    }
}
