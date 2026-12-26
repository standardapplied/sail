import Foundation

/// The company the demo is: the recorded `me` with a name for the server, the person's name from `whoami`, and the channels a
/// phone's drawer is worth seeing with, each a copy of the recorded channel under another name and with other flags. Every one of
/// them is answered, when it is asked for, as the recorded channel is (``canonical(_:)``).
public struct DemoCompany: Equatable, Sendable {
    public struct Channel: Equatable, Sendable {
        public let name: String
        public let unread: Bool
        public let needsYou: Bool
        public let pinned: Bool
        public let agentsPaused: Bool
        /// The agent a plain message in a new thread of it reaches, by its member id.
        public let defaultAgent: String?

        public init(_ name: String, unread: Bool = false, needsYou: Bool = false, pinned: Bool = false, agentsPaused: Bool = false, defaultAgent: String? = nil) {
            self.name = name
            self.defaultAgent = defaultAgent
            self.unread = unread
            self.needsYou = needsYou
            self.pinned = pinned
            self.agentsPaused = agentsPaused
        }
    }

    public let name: String
    /// The channels after the recorded one, in the order the server lists them.
    public let channels: [Channel]
    /// The recorded channel's own name and flags: it is the first of the company's.
    public let first: Channel

    /// The recorded channel and its id, which the goldens' threads and messages belong to.
    public static let recordedChannel = "00000000-0000-7000-8000-000000000001"

    public init(
        name: String = "Harbor Works", first: Channel = Channel("app", unread: true, needsYou: true, defaultAgent: "claude-code"),
        channels: [Channel] = [
            Channel("infra", unread: true), Channel("design", pinned: true), Channel("release-notes"),
            Channel("support-triage-with-a-very-long-name-indeed"), Channel("lab", agentsPaused: true),
        ]
    ) {
        self.name = name
        self.first = first
        self.channels = channels
    }

    /// A company of many channels, for Home's Show all.
    public static let many = DemoCompany(channels: DemoCompany().channels + [
        "billing", "growth", "hiring", "legal", "mobile", "ops", "research", "security", "web",
    ].map { Channel($0) })

    /// The id of the `index`-th added channel.
    static func id(_ index: Int) -> String {
        "00000000-0000-7000-8000-" + String(format: "%012d", 900 + index)
    }

    /// `route` with the id of a channel this company added replaced by the recorded channel's, so it is answered as that one is.
    func canonical(_ route: String) -> String {
        guard route.contains("/v1/channels/") else { return route }
        var route = route
        for index in channels.indices { route = route.replacingOccurrences(of: Self.id(index), with: Self.recordedChannel) }
        return route
    }

    /// The recorded `me` as this company's: its name, the person's name, the channels, and the inbox's counts as the recorded inbox
    /// has them.
    func me(_ recorded: DemoGoldens.Exchange, personName: String?) throws -> DemoGoldens.Exchange {
        var body = try recorded.object()
        var server = body["server"] as? [String: Any] ?? [:]
        server["name"] = name
        body["server"] = server
        if let personName, var person = body["person"] as? [String: Any] {
            person["name"] = personName
            body["person"] = person
        }
        let template = (body["channels"] as? [[String: Any]])?.first ?? [:]
        func make(_ channel: Channel, id: String) -> [String: Any] {
            var row = template
            row["id"] = id
            row["name"] = channel.name
            row["unread"] = channel.unread
            row["needs_you"] = channel.needsYou
            row["pinned"] = channel.pinned
            row["agents_paused"] = channel.agentsPaused
            if let agent = channel.defaultAgent { row["default_agent"] = agent }
            return row
        }
        body["channels"] = [make(first, id: Self.recordedChannel)] + channels.enumerated().map { make($1, id: Self.id($0)) }
        body["inbox_open"] = 3
        body["inbox_needs_you"] = 2
        return try recorded.with(body: body)
    }
}
