import Foundation
import SailAPI
import SailChat
import SailDesign

/// A line of the sidebar: one of the person's channels, in the order the server lists them; then, while the store asks, each channel
/// the person is creating that the server has not made, by its client id and name, which opens nothing: under way, or not confirmed
/// where its outcome is not known (one the server refused is not listed).
public enum SidebarEntry: Equatable, Sendable {
    case channel(SidebarChannel)
    case creating(ClientID, name: String, unconfirmed: Bool)
}

/// Where what the person asked for under a client id (a new channel, a person added to a channel) stands: under way; refused in
/// these words, nothing made; not known in these words, the server may have made it; or made, by its id (the channel's, the
/// member's).
public enum CommandOutcome: Equatable, Sendable {
    case underWay
    case refused(String)
    case unconfirmed(String)
    case made(String)
}

/// A channel as the sidebar says it: its name, whether anything in it is unread, and whether its
/// agents are paused.
public struct SidebarChannel: Equatable, Sendable {
    public let id: String
    public let name: String
    public let unread: Bool
    public let agentsPaused: Bool
    /// A thread of it is in the state needs-you for the person (I19).
    public let needsYou: Bool
    /// What of it notifies the person (I20); all messages where the server says nothing.
    public let notifications: Channel.Notifications
    /// Pinned to the top of the person's channels (I20).
    public let pinned: Bool
    /// The person's archive or leave of it is on its way.
    public let leaving: Bool
    /// Where the person's last write to it stands; nil when none is under way or failed.
    public let outcome: CommandOutcome?

    public init(
        id: String, name: String, unread: Bool, agentsPaused: Bool, needsYou: Bool = false, notifications: Channel.Notifications = .all, pinned: Bool = false,
        leaving: Bool = false, outcome: CommandOutcome? = nil
    ) {
        self.id = id
        self.name = name
        self.unread = unread
        self.agentsPaused = agentsPaused
        self.needsYou = needsYou
        self.notifications = notifications
        self.pinned = pinned
        self.leaving = leaving
        self.outcome = outcome
    }

    /// `channel` as the person sees it, with `write` of it shown as it asks while it is on its way.
    init(_ channel: Channel, write: ChannelWrite?, outcome: CommandOutcome?) {
        var level = Channel.Notifications.all
        if case let .known(held)? = channel.notifications { level = held }
        var (name, unread, pinned) = (channel.name, channel.unread ?? false, channel.pinned ?? false)
        let asked = write?.underWay == true ? write?.kind : nil
        switch asked {
        case let .rename(given)?: name = given
        case .readAll?: unread = false
        case let .notify(given)?: level = given
        case let .pin(given)?: pinned = given
        case .defaultAgent?, .archive?, .leave?, nil: break
        }
        self.init(
            id: channel.id, name: name, unread: unread, agentsPaused: channel.agentsPaused, needsYou: channel.needsYou ?? false, notifications: level,
            pinned: pinned, leaving: asked == .archive || asked == .leave, outcome: outcome
        )
    }
}

/// What a channel's screen draws: its threads, newest activity first, after those the person started that the server has not
/// answered (starting; not started, where it refused; not confirmed, where the outcome is not known), nil until the first are read;
/// the failure of the last read of them; how many people are in it; whether older threads are left to read; and the connection.
public struct ChannelScreen: Equatable, Sendable {
    public let name: String
    public let rows: [ThreadRowFacts]?
    public let failed: SailError?
    public let people: Int
    /// The token of the list's next page, which changes with each page read; none after its last.
    public let next: String?
    public let connection: SessionStore.Connection

    /// Older pages are left to read.
    public var more: Bool {
        next != nil
    }
}

/// A thread's row in its channel's list.
public struct ThreadRowFacts: Equatable, Sendable {
    /// What a row is of: a thread, by its id; or one the person started that the server has not answered, by its client id, which
    /// opens nothing.
    public enum Key: Hashable, Sendable {
        case thread(String)
        case starting(ClientID)

        /// The id its list knows it by.
        public var id: String {
            switch self {
            case let .thread(id): id
            case let .starting(clientID): clientID.rawValue
            }
        }
    }

    /// What the person can do with a row of a thread not started: ask again for one that may be the server's, or let go of one
    /// that made nothing.
    public enum Offer: Equatable, Sendable {
        case askAgain, discard
    }

    /// What a thread asks of the person now, which a channel's list sorts it by: it needs them (``ThreadState/needsYou``), with
    /// the agent that asks (the ask's own `by`, else the thread's one agent) and what it asks (the ask's `summary`, WIRE.md 4zf N2);
    /// or its agent's turn is open and nothing ranks above it (``ThreadState/working``), with that agent and the step it is on (the
    /// turn's `doing`, N1). Each agent named as the channel names it; nil where its members do not name it, and words nil where
    /// the server sends none.
    public enum Lead: Equatable, Sendable {
        case needsYou(by: String?, asks: String? = nil)
        case working(by: String?, doing: String? = nil)
    }

    public let key: Key
    public let row: TwoLineRow
    public let offer: Offer?
    /// The person marked it done for themselves (I20), or asked to; a mark of it under way or failed is said by `marking`.
    public let done: Bool
    /// Where the person's mark of it done or open again stands; nil when none is under way or failed.
    public let marking: CommandOutcome?
    /// How many sub-threads it has that the person may see (`children_count`); 0, none.
    public let children: Int
    /// A sub-thread's agent's mark, where the app has one for it; nil on a channel's own thread.
    public let agent: ProgramMark?
    /// What it asks of the person now; nil when nothing.
    public let lead: Lead?
    /// The routine whose desk it is (`thread.routine`), with its latest run and when it next runs; nil for any other thread.
    public let routine: ChannelThread.Desk?
    /// When its newest message came; nil for a thread not started yet, and for one that holds no message (a routine's desk before its
    /// first run).
    public let at: Date?
    /// Its newest message as a channel's page says it (``LastLine``); nil for a thread not started yet, one that holds no message,
    /// and on a list that does not ask for it.
    public let last: LastLine?

    public init(
        key: Key, row: TwoLineRow, offer: Offer? = nil, done: Bool = false, marking: CommandOutcome? = nil, children: Int = 0, agent: ProgramMark? = nil,
        lead: Lead? = nil, routine: ChannelThread.Desk? = nil, at: Date? = nil, last: LastLine? = nil
    ) {
        self.key = key
        self.row = row
        self.offer = offer
        self.done = done
        self.marking = marking
        self.children = children
        self.agent = agent
        self.lead = lead
        self.routine = routine
        self.at = at
        self.last = last
    }

    public var id: String {
        key.id
    }

    /// The name of the routine whose desk it is; nil for any other thread.
    public var desk: String? {
        routine?.name
    }
}

extension SessionStore {
    /// Someone the members held do not name: a thread's newest line is never shown without an author.
    public static let someone = "Someone"

    /// Who writes Sail's own notes (an agent's claim that lapsed), and what they are called.
    public static let sail = (id: "sail", name: "Sail")

    /// What `id`, a person or an agent of `channel`, or Sail, is called there; one who left is still named. Nil while the channel's
    /// members are not held, or when they do not list `id`.
    public func name(of id: String, in channel: String) -> String? {
        id == Self.sail.id ? Self.sail.name : members[channel]?.first { $0.id == id }?.name
    }

    /// The threads started in `channel` not answered yet, or not taken: the top of its list.
    public func starting(in channel: String) -> [Outgoing] {
        pending.filter { if case .channel(channel, _) = $0.into { true } else { false } }
    }

    /// The person's channels, those pinned first, each in the server's order (which a read of the person sorts by name), each shown
    /// as a write of it under way asks; then a
    /// channel being created, which is not listed once the person's channels hold its name, which the server's `channel.added`
    /// for it, heard before its answer, puts there: a name is the server's alone.
    public func sidebar() -> [SidebarEntry] {
        let channels = me?.channels ?? []
        let held = Set(channels.map(\.name))
        let creating = asks ? pending.filter { $0.into == .channels && $0.made == nil && ($0.failed == nil || $0.mayBeTaken) && !held.contains($0.text) } : []
        let shown = channels.map { SidebarChannel($0, write: channelWrites[$0.id], outcome: outcome(ofChannel: $0.id)) }
        return (shown.filter(\.pinned) + shown.filter { !$0.pinned }).map { .channel($0) }
            + creating.map { .creating($0.clientID, name: $0.text, unconfirmed: $0.failed != nil) }
    }

    /// Where the channel created, or the person added, under `clientID` stands; nil when nothing was asked under it, or what was is
    /// let go.
    public func outcome(of clientID: ClientID) -> CommandOutcome? {
        guard let outgoing = pending.first(where: { $0.clientID == clientID }) else { return nil }
        if let id = outgoing.made { return .made(id) }
        guard let error = outgoing.failed else { return .underWay }
        let words = ChatWords.refusal(error) ?? error.description
        return outgoing.mayBeTaken ? .unconfirmed(words) : .refused(words)
    }

    /// Whom Add People lists over `channel`: the people read for it who are not in it now, as its members stand, in the order the
    /// server lists them; nil while they are being read, and why when their read failed.
    public func addable(to channel: String) -> Result<[Candidate], SailError>? {
        guard let roster = candidates, roster.channel == channel else { return nil }
        switch roster.list {
        case .reading: return nil
        case let .failed(error): return .failure(error)
        case let .read(people):
            let here = Set((members[channel] ?? []).filter { !$0.left }.map(\.id))
            return .success(people.filter { !here.contains($0.id) })
        }
    }

    /// The screen of channel `id`, one of the person's; its rows' times are said as of `now`, and each row's last line said where
    /// `lastLines` asks (a channel's page draws it; a list that counts or lists channels does not).
    public func channelScreen(_ id: String, now: Date, lastLines: Bool = false) -> ChannelScreen? {
        guard let me, let channel = me.channels.first(where: { $0.id == id }) else { return nil }
        let named = { [self] (member: String) in name(of: member, in: id) ?? Self.someone }
        let starting = starting(in: id).map { post in
            let title = if case let .channel(_, title?) = post.into { title } else { preview(post.text, in: id) }
            let detail = post.failed == nil ? ThreadWords.starting : post.mayBeTaken ? ChannelWords.notConfirmed : ThreadWords.notStarted
            let offer: ThreadRowFacts.Offer? = post.failed == nil ? nil : post.mayBeTaken ? .askAgain : .discard
            return ThreadRowFacts(key: .starting(post.clientID), row: TwoLineRow(title: title, time: "", detail: detail, keepsGlyphSlot: true), offer: offer)
        }
        let byID: [String: Member]? = lastLines ? Dictionary((members[id] ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : nil
        let rows = threads[id].map { threads in
            starting + threads.map { row(of: $0, now: now, members: byID) }
        }
        let people = members[id]?.filter { $0.kind == .known(.person) && !$0.left }.count ?? 0
        return ChannelScreen(name: channel.name, rows: rows, failed: failed[.channel(id)], people: people, next: next[id], connection: connection)
    }
}

extension SessionStore {
    /// The state `thread` says to the person, in its row, its pane and its card on the board, with whom it waits on named by `named`.
    public func state(of thread: ChannelThread, named: (String) -> String) -> ThreadState {
        let paused = me?.channels.first { $0.id == thread.channelID }?.agentsPaused ?? false
        let facts = ThreadState.Facts(
            turn: thread.turn != nil, askTo: thread.ask?.to, needs: thread.task?.waitsOn, stage: thread.task?.known, agent: thread.agent != nil,
            agentsPaused: paused
        )
        return ThreadState(facts, me: me?.person.id ?? "", name: named)
    }
}

extension ChannelThread.BoardTask {
    /// Its stage when this client knows the word.
    var known: TaskStage? {
        if case let .known(stage) = stage { stage } else { nil }
    }
}
