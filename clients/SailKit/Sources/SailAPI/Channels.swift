import Foundation

/// Who the caller is, which server this is, the channels they are in and how much waits in their
/// inbox.
public struct Me: Codable, Equatable, Sendable {
    public let person: Person
    public let server: Server
    public let channels: [Channel]
    public let inboxOpen: Int
    public let inboxNeedsYou: Int?
    /// The server's one count for an app's icon, what needs the person in the inbox and in terminals (WIRE.md 4zd): the server leaves it out at
    /// zero, and an older server leaves it out always.
    public let badgeCount: Int?
    public let tasksOpen: Int?
    public let running: Int?
    public let runningTurns: Int?
    public let unreadThreads: Int?

    public init(
        person: Person, server: Server, channels: [Channel], inboxOpen: Int, tasksOpen: Int? = nil, running: Int? = nil,
        inboxNeedsYou: Int? = nil, badgeCount: Int? = nil, runningTurns: Int? = nil, unreadThreads: Int? = nil
    ) {
        self.person = person
        self.server = server
        self.channels = channels
        self.inboxOpen = inboxOpen
        self.inboxNeedsYou = inboxNeedsYou
        self.badgeCount = badgeCount
        self.tasksOpen = tasksOpen
        self.running = running
        self.runningTurns = runningTurns
        self.unreadThreads = unreadThreads
    }

    public struct Person: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        /// The caller's company role (`admin`, `member`, or `viewer`, WIRE.md section 4zn, R4); nil on older servers.
        public let role: Open<Role>?

        public init(id: String, name: String, role: Open<Role>? = nil) {
            self.id = id
            self.name = name
            self.role = role
        }
    }

    /// The installation and its database: another id than the one a copy was made from means the
    /// copy is of another server.
    public struct Server: Codable, Equatable, Sendable {
        public let id: String
        public let name: String?
        /// The company's logo, where an admin set one: read with ``Endpoint/serverLogo``, a new `etag` for a new image.
        public let logo: Logo?
        /// Every agent of the company is held by an admin (WIRE.md 4w, K4c): no turn, run or wake starts while it is. The server leaves
        /// it out while they are not, so nil is not paused.
        public let agentsPaused: Bool?
        /// The company's cap on a UTC day's API-key spend of its routines, in cents (WIRE.md 4r); none where it sets none.
        public let dailyBudgetCents: Int?
        /// What its routines spent of API keys since 00:00 UTC today, in cents (WIRE.md 4w, K4a); none while it is nothing.
        public let dailySpentCents: Int?

        public init(
            id: String, name: String? = nil, logo: Logo? = nil, agentsPaused: Bool? = nil, dailyBudgetCents: Int? = nil, dailySpentCents: Int? = nil
        ) {
            self.id = id
            self.name = name
            self.logo = logo
            self.agentsPaused = agentsPaused
            self.dailyBudgetCents = dailyBudgetCents
            self.dailySpentCents = dailySpentCents
        }

        private enum CodingKeys: String, CodingKey {
            case id, name, logo
            case agentsPaused = "agents_paused"
            case dailyBudgetCents = "daily_budget_cents"
            case dailySpentCents = "daily_spent_cents"
        }

        /// Where the company's logo is read and which image it is.
        public struct Logo: Codable, Equatable, Sendable {
            public let url: String
            public let etag: String

            public init(url: String, etag: String) {
                self.url = url
                self.etag = etag
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case person, server, channels, running
        case runningTurns = "running_turns"
        case unreadThreads = "unread_threads"
        case inboxOpen = "inbox_open"
        case inboxNeedsYou = "inbox_needs_you"
        case badgeCount = "badge_count"
        case tasksOpen = "tasks_open"
    }
}

/// A channel as the caller sees it: `unread` is theirs alone, true when any thread of it is. An
/// object an event sent to everyone carries has none, so it is nil there and only there.
public struct Channel: Codable, Equatable, Sendable, Identifiable {
    public enum Notifications: String, CaseIterable, Sendable {
        case all
        case needsYou = "needs_you"
        case none
    }

    public let id: String
    public let name: String
    public let agentsPaused: Bool
    public let defaultAgent: String?
    public let unread: Bool?
    /// The cursor the caller's own read mark of the channel stands at, in what is told to them alone and absent from what goes to everyone.
    public let readUpTo: Int?
    public let needsYou: Bool?
    public let notifications: Open<Notifications>?
    public let pinned: Bool?

    public init(
        id: String, name: String, agentsPaused: Bool, defaultAgent: String? = nil, unread: Bool?, readUpTo: Int? = nil,
        needsYou: Bool? = nil, notifications: Open<Notifications>? = nil, pinned: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.agentsPaused = agentsPaused
        self.defaultAgent = defaultAgent
        self.unread = unread
        self.readUpTo = readUpTo
        self.needsYou = needsYou
        self.notifications = notifications
        self.pinned = pinned
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, unread, notifications, pinned
        case agentsPaused = "agents_paused"
        case defaultAgent = "default_agent"
        case readUpTo = "read_up_to"
        case needsYou = "needs_you"
    }
}

/// A channel's name as the wire takes it (WIRE.md section 2): a lowercase letter or a digit, then up to 63 more of those and dashes.
public enum ChannelName {
    public static let most = 64

    /// What a name breaks of the rule.
    public enum Broken: Equatable, Sendable {
        case characters, start, length
    }

    /// What `name` breaks of the rule, the first found; nil when it keeps it, and for an empty name, which breaks nothing yet.
    public static func broken(_ name: String) -> Broken? {
        let allowed = { (character: Character) in character.isASCII && (character.isLowercase || character.isNumber || character == "-") }
        if !name.allSatisfy(allowed) { return .characters }
        if name.first == "-" { return .start }
        return name.count > most ? .length : nil
    }

    /// `name` as it is typed, mended where typing can mend it: lowercased, a space or an underscore a dash. What the rule takes no
    /// mend for (another character, a leading dash, a name too long) is left for ``broken(_:)`` to say.
    public static func typed(_ name: String) -> String {
        String(name.lowercased().map { $0 == " " || $0 == "_" ? "-" : $0 })
    }

    /// `name` as near as it can keep the rule: its ends' spaces trimmed, mended as typed (``typed(_:)``), any other character the
    /// rule does not take left out, its leading dashes too, cut at ``most``, and a trailing dash it did not end in left out.
    public static func kept(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let dashed = typed(trimmed)
        let taken = String(dashed.filter { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }.drop { $0 == "-" }.prefix(most))
        guard !trimmed.hasSuffix("-") else { return taken }
        return String(taken.reversed().drop { $0 == "-" }.reversed())
    }
}

/// A person or an agent in a channel: an agent the channel offers by its harness, or one of the company's own (a routine that can be
/// mentioned, WIRE.md 4w "Mentionable Company Agents"), by the routine's id. One who left stays listed, `left`, so the author of an
/// old message can be named.
public struct Member: Codable, Equatable, Sendable {
    public let channelID: String
    public let kind: Open<Kind>
    public let id: String
    public let name: String
    public let handle: String?
    public let left: Bool
    /// The person an agent acts for.
    public let forPerson: String?
    public let harness: Open<Harness>?
    public let asksFirst: Bool?
    public let status: Open<CompanyRoutineAgent.Status>?
    public let pausedReason: String?
    public let consecutiveFailures: Int?
    public let threadID: String?
    public let nextRunAt: Date?
    public let workingThreads: Int?
    public let lastActiveAt: Date?
    public let signedIn: Bool?
    public let authSource: Open<CompanyAgent.AuthSource>?
    public let needsSignInBy: String?
    public let needsSignInByName: String?

    public init(
        channelID: String, kind: Open<Kind>, id: String, name: String, handle: String? = nil, left: Bool,
        forPerson: String? = nil, harness: Open<Harness>? = nil, asksFirst: Bool? = nil,
        status: Open<CompanyRoutineAgent.Status>? = nil, pausedReason: String? = nil,
        consecutiveFailures: Int? = nil, threadID: String? = nil, nextRunAt: Date? = nil,
        workingThreads: Int? = nil, lastActiveAt: Date? = nil,
        signedIn: Bool? = nil, authSource: Open<CompanyAgent.AuthSource>? = nil, needsSignInBy: String? = nil,
        needsSignInByName: String? = nil
    ) {
        self.channelID = channelID
        self.kind = kind
        self.id = id
        self.name = name
        self.handle = handle
        self.left = left
        self.forPerson = forPerson
        self.harness = harness
        self.asksFirst = asksFirst
        self.status = status
        self.pausedReason = pausedReason
        self.consecutiveFailures = consecutiveFailures
        self.threadID = threadID
        self.nextRunAt = nextRunAt
        self.workingThreads = workingThreads
        self.lastActiveAt = lastActiveAt
        self.signedIn = signedIn
        self.authSource = authSource
        self.needsSignInBy = needsSignInBy
        self.needsSignInByName = needsSignInByName
    }

    public enum Kind: String, CaseIterable, Sendable {
        case person, agent
        case companyAgent = "company_agent"
    }

    public enum Harness: String, CaseIterable, Sendable {
        case claudeCode = "claude-code"
        case codex, antigravity
    }

    private enum CodingKeys: String, CodingKey {
        case kind, id, name, handle, left, harness, status
        case channelID = "channel_id"
        case forPerson = "for_person"
        case asksFirst = "asks_first"
        case pausedReason = "paused_reason"
        case consecutiveFailures = "consecutive_failures"
        case threadID = "thread_id"
        case nextRunAt = "next_run_at"
        case workingThreads = "working_threads"
        case lastActiveAt = "last_active_at"
        case signedIn = "signed_in"
        case authSource = "auth_source"
        case needsSignInBy = "needs_sign_in_by"
        case needsSignInByName = "needs_sign_in_by_name"
    }
}

/// A channel's members, those who left included.
public struct MemberList: Codable, Equatable, Sendable {
    public let members: [Member]

    public init(members: [Member]) {
        self.members = members
    }
}

/// A person who can be added to a channel: the id an add takes, the name their member would have, and their handle, which tells two
/// people of one name apart.
public struct Candidate: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let handle: String

    public init(id: String, name: String, handle: String) {
        self.id = id
        self.name = name
        self.handle = handle
    }
}

/// The people the caller can add to a channel, by their ids: true when it was read, and kept true by nothing.
public struct CandidateList: Codable, Equatable, Sendable {
    public let candidates: [Candidate]

    public init(candidates: [Candidate]) {
        self.candidates = candidates
    }
}

extension Route {
    package static let me = ["v1", "me"]
    package static let channels = ["v1", "channels"]

    package static func channel(_ id: String) -> [String] {
        channels + [id]
    }

    package static func members(channel id: String) -> [String] {
        channel(id) + ["members"]
    }
}

extension Endpoint where Response == Me {
    public static var me: Self {
        Self(.get, Route.me)
    }
}

private struct NewChannel: Encodable {
    let clientID: ClientID
    let name: String

    private enum CodingKeys: String, CodingKey {
        case name
        case clientID = "client_id"
    }
}

private struct ChannelReadMark: Encodable {
    let upTo: Int

    private enum CodingKeys: String, CodingKey {
        case upTo = "up_to"
    }
}

extension Endpoint where Response == Channel {
    /// A channel named `name`, with the caller its first member. Sent again with the same
    /// `clientID` and name it answers the channel it made.
    public static func createChannel(_ name: String, clientID: ClientID) throws(SailError) -> Self {
        Self(.post, Route.channels, body: try SailJSON.encode(NewChannel(clientID: clientID, name: name)))
    }

    /// Every thread of the channel is read up to the cursor `upTo` and nothing after it, so a read sent late reads no more
    /// than the person saw; answers the channel, whose `unread` is true when something newer is unread. Sent again, it
    /// carries the same cursor.
    public static func readChannel(_ id: String, upTo cursor: Cursor) throws(SailError) -> Self {
        Self(.post, Route.channel(id), action: "read", body: try SailJSON.encode(ChannelReadMark(upTo: cursor.value)))
    }
}

/// The body of a channel's rename (I20).
struct ChannelRename: Encodable {
    let name: String
}

/// The body of a channel's default agent set, or cleared: `default_agent` an agent's id, or `null` for none.
struct ChannelDefaultAgent: Encodable {
    let agent: String?

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agent, forKey: .agent)
    }

    private enum CodingKeys: String, CodingKey {
        case agent = "default_agent"
    }
}

/// The body of a channel's notifications for the caller (I20).
struct ChannelNotifications: Encodable {
    let level: String
}

/// The body of a channel pinned or not for the caller (I20).
struct ChannelPin: Encodable {
    let pinned: Bool
}

/// The empty body of a channel read whole (I20).
struct EveryThread: Encodable {}

extension Endpoint where Response == Channel {
    /// The channel renamed `name` for everyone in it: `409` while another channel holds the name. Answers the caller's channel.
    public static func renameChannel(_ id: String, to name: String) throws(SailError) -> Self {
        Self(.patch, Route.channel(id), body: try SailJSON.encode(ChannelRename(name: name)))
    }

    /// The agent a new thread of the channel starts with where its first message names none, for everyone in it: `agent` one the
    /// channel offers, or nil for none. Answers the caller's channel.
    public static func defaultAgent(_ agent: String?, channel id: String) throws(SailError) -> Self {
        Self(.patch, Route.channel(id), body: try SailJSON.encode(ChannelDefaultAgent(agent: agent)))
    }

    /// Every thread of the channel the caller sees read up to now (Mark all read): answers the caller's channel, `unread` false.
    public static func readEveryThread(of id: String) throws(SailError) -> Self {
        Self(.post, Route.channel(id), action: "read", body: try SailJSON.encode(EveryThread()))
    }

    /// What of the channel notifies the caller: everything, what needs them, or nothing. Answers the caller's channel.
    public static func notify(_ level: Channel.Notifications, channel id: String) throws(SailError) -> Self {
        Self(.put, Route.channel(id) + ["notifications"], body: try SailJSON.encode(ChannelNotifications(level: level.rawValue)))
    }

    /// The channel pinned, or not, to the top of the caller's channels. Answers the caller's channel.
    public static func pin(_ pinned: Bool, channel id: String) throws(SailError) -> Self {
        Self(.put, Route.channel(id) + ["pin"], body: try SailJSON.encode(ChannelPin(pinned: pinned)))
    }
}

extension Endpoint where Response == NoContent {
    /// The channel archived, an admin's act: it leaves everyone's channels, its name free again.
    public static func archiveChannel(_ id: String) -> Self {
        Self(.post, Route.channel(id), action: "archive")
    }

    /// The caller leaves the channel; `409` while they are its last member.
    public static func leaveChannel(_ id: String) -> Self {
        Self(.post, Route.channel(id), action: "leave")
    }
}

extension Endpoint where Response == MemberList {
    public static func members(channel id: String) -> Self {
        Self(.get, Route.members(channel: id))
    }
}

extension Endpoint where Response == CandidateList {
    /// Whom the caller can add to the channel: read by whoever may add a member, and no one else.
    public static func candidates(channel id: String) -> Self {
        Self(.get, Route.channel(id) + ["candidates"])
    }
}

/// The body of a call that takes in a person or an agent by its id.
package struct Addition: Encodable {
    let id: String
}

extension Endpoint where Response == Member {
    public static func addMember(_ id: String, channel channelID: String) throws(SailError) -> Self {
        Self(.post, Route.members(channel: channelID), body: try SailJSON.encode(Addition(id: id)))
    }
}

extension Endpoint where Response == NoContent {
    /// `id` leaves the channel: the caller themself, or anyone when the caller made the channel.
    public static func removeMember(_ id: String, channel channelID: String) -> Self {
        Self(.delete, Route.members(channel: channelID) + [id])
    }
}
