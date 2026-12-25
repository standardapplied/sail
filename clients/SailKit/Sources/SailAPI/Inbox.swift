import Foundation

/// An item of the caller's inbox (`inbox_item`): something that asks them, made and ended by the server alone, which they snooze or
/// mark done. It names its thread and its channel for the app to open, and `message` the message it is about where there is one (an
/// agent's ask, the newest mention); `text` is a preview cut at 280 Unicode scalars, the whole being in the thread; `options` are the
/// decisions an approval offers, and `approval` what a company agent asks leave for (WIRE.md 4v, K3a). An `agent_paused` item names
/// the company agent the server paused (`routine`, K3e). `at` is when it was made, or for a mention when its newest message was
/// posted. `snoozedUntil` is present exactly while it is snoozed.
public struct InboxItem: Codable, Equatable, Sendable, Identifiable {
    /// Whether an item is open, and counted in the person's `inbox_open`, snoozed, or marked done.
    public enum State: String, CaseIterable, Codable, Sendable {
        case open, snoozed, done
    }

    /// Until when an item is snoozed: an instant, or the next message in its thread by anyone but its person (`"next_reply"`).
    public enum Until: Codable, Equatable, Sendable {
        case instant(Date)
        case nextReply

        private static let nextReplyWord = "next_reply"

        public init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            self = try value.decode(String.self) == Self.nextReplyWord ? .nextReply : .instant(value.decode(Date.self))
        }

        public func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case let .instant(date): try value.encode(date)
            case .nextReply: try value.encode(Self.nextReplyWord)
            }
        }
    }

    /// An item as it now is, with the person's count of open items once its change is made: what a snooze answers, and what
    /// `inbox.added` and `inbox.changed` carry.
    public struct Counted: Codable, Equatable, Sendable {
        public let item: InboxItem
        public let inboxOpen: Int
        public let inboxNeedsYou: Int?

        public init(item: InboxItem, inboxOpen: Int, inboxNeedsYou: Int? = nil) {
            self.item = item
            self.inboxOpen = inboxOpen
            self.inboxNeedsYou = inboxNeedsYou
        }

        public init(from decoder: any Decoder) throws {
            item = try InboxItem(from: decoder)
            let container = try decoder.container(keyedBy: OpenKey.self)
            inboxOpen = try container.decode(Int.self, forKey: .inboxOpen)
            inboxNeedsYou = try container.decodeIfPresent(Int.self, forKey: .inboxNeedsYou)
        }

        public func encode(to encoder: any Encoder) throws {
            try item.encode(to: encoder)
            var container = encoder.container(keyedBy: OpenKey.self)
            try container.encode(inboxOpen, forKey: .inboxOpen)
            try container.encodeIfPresent(inboxNeedsYou, forKey: .inboxNeedsYou)
        }
    }

    /// An item out of the inbox, by its id, with the person's count of open items after it: what `inbox.removed` carries.
    public struct Gone: Codable, Equatable, Sendable {
        public let id: String
        public let inboxOpen: Int
        public let inboxNeedsYou: Int?

        public init(id: String, inboxOpen: Int, inboxNeedsYou: Int? = nil) {
            self.id = id
            self.inboxOpen = inboxOpen
            self.inboxNeedsYou = inboxNeedsYou
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case inboxOpen = "inbox_open"
            case inboxNeedsYou = "inbox_needs_you"
        }
    }

    /// The company agent an `agent_paused` item is about: its routine, its name, how many of its runs failed in a row, and why it was
    /// paused, each where the server sent it.
    public struct Paused: Equatable, Sendable {
        public let routineID: String
        public let routineName: String?
        public let failures: Int?
        public let reason: String?

        public init(routineID: String, routineName: String? = nil, failures: Int? = nil, reason: String? = nil) {
            self.routineID = routineID
            self.routineName = routineName
            self.failures = failures
            self.reason = reason
        }
    }

    public let id: String
    public let kind: Open<InboxKind>
    public let threadID: String
    public let channelID: String
    public let message: String?
    public let by: String?
    public let summary: String?
    public let text: String
    public let options: [Open<ChatDecision>]?
    public let at: Date
    public let state: Open<State>
    public let snoozedUntil: Until?
    public let doneAt: Date?
    public let threadTitle: String?
    public let unread: Bool?
    public let approval: Approval?
    public let paused: Paused?

    public init(
        id: String, kind: Open<InboxKind>, threadID: String, channelID: String, message: String? = nil, text: String,
        options: [Open<ChatDecision>]? = nil, at: Date, state: Open<State>, snoozedUntil: Until? = nil,
        doneAt: Date? = nil, threadTitle: String? = nil, unread: Bool? = nil, approval: Approval? = nil, paused: Paused? = nil,
        by: String? = nil, summary: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.threadID = threadID
        self.channelID = channelID
        self.message = message
        self.by = by
        self.summary = summary
        self.text = text
        self.options = options
        self.at = at
        self.state = state
        self.snoozedUntil = snoozedUntil
        self.doneAt = doneAt
        self.threadTitle = threadTitle
        self.unread = unread
        self.approval = approval
        self.paused = paused
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, message, by, summary, text, options, at, state, unread, approval
        case threadID = "thread_id"
        case channelID = "channel_id"
        case snoozedUntil = "snoozed_until"
        case doneAt = "done_at"
        case threadTitle = "thread_title"
        case routineID = "routine_id"
        case routineName = "routine_name"
        case failures = "consecutive_failures"
        case reason = "paused_reason"
    }

    public init(from decoder: any Decoder) throws {
        let item = try decoder.container(keyedBy: CodingKeys.self)
        id = try item.decode(String.self, forKey: .id)
        kind = try item.decode(Open<InboxKind>.self, forKey: .kind)
        threadID = try item.decode(String.self, forKey: .threadID)
        channelID = try item.decode(String.self, forKey: .channelID)
        message = try item.decodeIfPresent(String.self, forKey: .message)
        by = try item.decodeIfPresent(String.self, forKey: .by)
        summary = try item.decodeIfPresent(String.self, forKey: .summary)
        text = try item.decode(String.self, forKey: .text)
        options = try item.decodeIfPresent([Open<ChatDecision>].self, forKey: .options)
        at = try item.decode(Date.self, forKey: .at)
        state = try item.decode(Open<State>.self, forKey: .state)
        snoozedUntil = try item.decodeIfPresent(Until.self, forKey: .snoozedUntil)
        doneAt = try item.decodeIfPresent(Date.self, forKey: .doneAt)
        threadTitle = try item.decodeIfPresent(String.self, forKey: .threadTitle)
        unread = try item.decodeIfPresent(Bool.self, forKey: .unread)
        approval = try item.decodeIfPresent(Approval.self, forKey: .approval)
        paused = try item.decodeIfPresent(String.self, forKey: .routineID).map { routine in
            Paused(
                routineID: routine, routineName: try item.decodeIfPresent(String.self, forKey: .routineName),
                failures: try item.decodeIfPresent(Int.self, forKey: .failures), reason: try item.decodeIfPresent(String.self, forKey: .reason)
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var item = encoder.container(keyedBy: CodingKeys.self)
        try item.encode(id, forKey: .id)
        try item.encode(kind, forKey: .kind)
        try item.encode(threadID, forKey: .threadID)
        try item.encode(channelID, forKey: .channelID)
        try item.encodeIfPresent(message, forKey: .message)
        try item.encodeIfPresent(by, forKey: .by)
        try item.encodeIfPresent(summary, forKey: .summary)
        try item.encode(text, forKey: .text)
        try item.encodeIfPresent(options, forKey: .options)
        try item.encode(at, forKey: .at)
        try item.encode(state, forKey: .state)
        try item.encodeIfPresent(snoozedUntil, forKey: .snoozedUntil)
        try item.encodeIfPresent(doneAt, forKey: .doneAt)
        try item.encodeIfPresent(threadTitle, forKey: .threadTitle)
        try item.encodeIfPresent(unread, forKey: .unread)
        try item.encodeIfPresent(approval, forKey: .approval)
        try item.encodeIfPresent(paused?.routineID, forKey: .routineID)
        try item.encodeIfPresent(paused?.routineName, forKey: .routineName)
        try item.encodeIfPresent(paused?.failures, forKey: .failures)
        try item.encodeIfPresent(paused?.reason, forKey: .reason)
    }

    private enum OpenKey: String, CodingKey {
        case inboxOpen = "inbox_open"
        case inboxNeedsYou = "inbox_needs_you"
    }
}

/// Which of the caller's items a read lists: the active ones, open and snoozed, or those they marked done (WIRE.md 4h, I7), which the
/// server keeps for 30 days, the newest 200.
public enum InboxList: Hashable, Sendable {
    case active, done
}

/// A page of the caller's inbox, in the inbox's order: every open item before every snoozed one, in each the latest `at` first, and two
/// at the same millisecond by id, greater first (comparing the bytes); of the items done, the latest `done_at` first, then by id the
/// same way. `next`, when a page is left, is an opaque token at this page's last item, passed back as it came: the pages after hold
/// exactly the items after that place. `inboxOpen` is the person's count of open items, true at the page's `Seq`.
public struct InboxPage: Codable, Equatable, Sendable {
    public let items: [InboxItem]
    public let next: String?
    public let inboxOpen: Int
    public let inboxNeedsYou: Int?

    public init(items: [InboxItem], next: String? = nil, inboxOpen: Int, inboxNeedsYou: Int? = nil) {
        self.items = items
        self.next = next
        self.inboxOpen = inboxOpen
        self.inboxNeedsYou = inboxNeedsYou
    }

    private enum CodingKeys: String, CodingKey {
        case items, next
        case inboxOpen = "inbox_open"
        case inboxNeedsYou = "inbox_needs_you"
    }
}

extension Route {
    package static let inbox = ["v1", "inbox"]

    package static func inbox(item id: String) -> [String] {
        inbox + [id]
    }
}

private struct SnoozeAsked: Encodable {
    let until: InboxItem.Until
}

extension Endpoint where Response == InboxPage {
    /// A page of the caller's `list`: the first, or the one after the page whose `next` is `before`, a token passed back as it came.
    public static func inbox(_ list: InboxList = .active, before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.inbox, query: [("state", list == .done ? "done" : nil), ("before", before), ("limit", limit.map(String.init))])
    }

    /// A page of the caller's open inbox items excluding task reviews (`GET /v1/inbox?kind=needs_you`, Q5).
    public static func inboxNeedsYou(before: String? = nil, limit: Int? = nil) -> Self {
        Self(.get, Route.inbox, query: [("kind", "needs_you"), ("before", before), ("limit", limit.map(String.init))])
    }
}

extension Endpoint where Response == InboxItem.Counted {
    /// Puts item `id` away until `until`, an instant to come or the next reply in its thread. The snooze it already has writes nothing
    /// and answers it as it is; any other replaces the one it has. Answers the item and the open count after it.
    public static func snooze(item id: String, until: InboxItem.Until) throws(SailError) -> Self {
        Self(.post, Route.inbox(item: id), action: "snooze", body: try SailJSON.encode(SnoozeAsked(until: until)))
    }

    /// Marks item `id` done, keeping it in the caller's Done history for up to 30 days. Idempotent on an already-done item.
    /// Answers the item and the open count after it. An agent's question or approval is refused `409` (``InboxKind/canBeMarkedDone``):
    /// it is answered in its thread or snoozed.
    public static func done(item id: String) -> Self {
        Self(.post, Route.inbox(item: id), action: "done")
    }

    /// Puts done item `id` back in the caller's inbox, open. Answers the item and the open count after it; an open item is answered
    /// as it is. A snoozed item, or one whose cause has ended (its task moved on, its thread no longer the caller's), is refused `409`.
    public static func reopen(item id: String) -> Self {
        Self(.post, Route.inbox(item: id), action: "reopen")
    }
}
