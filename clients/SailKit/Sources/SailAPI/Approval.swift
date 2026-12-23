import Foundation

/// What a company agent asks leave to do, as an `ask` message and its inbox item carry it (`approval`, WIRE.md section 4v, K3a): the
/// action, the agent and the routine that asks, where it would act, the whole text it would post, the threads it would start, and the
/// channel a standing grant would cover. Every field the server leaves out is absent here; an action this client does not know is
/// kept by its word.
public struct Approval: Codable, Equatable, Sendable {
    /// The kinds of action an agent asks leave for.
    public enum Action: String, CaseIterable, Sendable {
        case postMessage = "post_message"
        case spawnThread = "spawn_thread"
        case spawnPlan = "spawn_plan"
        case taskSet = "task_set"
        case mcpTool = "mcp_tool"
    }

    /// One thread of a plan the agent would start: its title, its channel where the plan names one, and its agent.
    public struct Planned: Codable, Equatable, Sendable {
        public let channelID: String?
        public let channelName: String?
        public let title: String
        public let agent: String?

        public init(channelID: String? = nil, channelName: String? = nil, title: String, agent: String? = nil) {
            self.channelID = channelID
            self.channelName = channelName
            self.title = title
            self.agent = agent
        }

        private enum CodingKeys: String, CodingKey {
            case title, agent
            case channelID = "channel_id"
            case channelName = "channel_name"
        }
    }

    /// What `allow_always` would allow from now on: the routine's posts to one channel (`channel_outbound_post`).
    public struct Scope: Codable, Equatable, Sendable {
        public let kind: String
        public let channelID: String?
        public let channelName: String?

        /// The one grant WIRE.md names: the routine's posts to one channel. Another this app cannot say, so it offers none.
        public static let channelPosts = "channel_outbound_post"

        public init(kind: String, channelID: String? = nil, channelName: String? = nil) {
            self.kind = kind
            self.channelID = channelID
            self.channelName = channelName
        }

        private enum CodingKeys: String, CodingKey {
            case kind
            case channelID = "channel_id"
            case channelName = "channel_name"
        }
    }

    public let action: Open<Action>
    public let agent: String?
    public let routineID: String?
    public let routineName: String?
    public let targetChannelID: String?
    public let targetChannelName: String?
    public let targetThreadID: String?
    public let targetThreadTitle: String?
    /// The whole draft it would post, unclipped (up to 16,000 characters).
    public let text: String?
    public let mentions: [String]?
    public let spawnPlan: [Planned]?
    public let alwaysAllowScope: Scope?

    public init(
        action: Open<Action>, agent: String? = nil, routineID: String? = nil, routineName: String? = nil, targetChannelID: String? = nil,
        targetChannelName: String? = nil, targetThreadID: String? = nil, targetThreadTitle: String? = nil, text: String? = nil,
        mentions: [String]? = nil, spawnPlan: [Planned]? = nil, alwaysAllowScope: Scope? = nil
    ) {
        self.action = action
        self.agent = agent
        self.routineID = routineID
        self.routineName = routineName
        self.targetChannelID = targetChannelID
        self.targetChannelName = targetChannelName
        self.targetThreadID = targetThreadID
        self.targetThreadTitle = targetThreadTitle
        self.text = text
        self.mentions = mentions
        self.spawnPlan = spawnPlan
        self.alwaysAllowScope = alwaysAllowScope
    }

    private enum CodingKeys: String, CodingKey {
        case action, agent, text, mentions
        case routineID = "routine_id"
        case routineName = "routine_name"
        case targetChannelID = "target_channel_id"
        case targetChannelName = "target_channel_name"
        case targetThreadID = "target_thread_id"
        case targetThreadTitle = "target_thread_title"
        case spawnPlan = "spawn_plan"
        case alwaysAllowScope = "always_allow_scope"
    }
}
