import Foundation
import SailAPI

/// Which of a channel's agents a person's words may name in a thread, and whether naming one brings it in (WIRE.md section 4,
/// "Agents" and "Mentions", and section 4n). A new thread is the person's own. In a thread they own, and in one whose people direct
/// its agents, the `@` list offers every agent the channel offers. In anyone else's it offers the agents that take part, whom a
/// reply reaches as a comment; or, where none does, every agent, and the line above the composer says why naming one adds none.
/// A mention adds an agent where the person owns the thread, or where its people direct its agents and the agent asks before it
/// acts.
public struct AgentReach: Equatable {
    /// The thread the composer writes in, as far as who names agents in it: its owner, the agents that take part, and whether the
    /// people who post direct its agents (`direct` is `participants`).
    public struct Thread: Equatable {
        public let owner: String
        public let agents: [String]
        public let othersDirect: Bool

        public init(owner: String, agents: [String] = [], othersDirect: Bool = false) {
            self.owner = owner
            self.agents = agents
            self.othersDirect = othersDirect
        }

        public init(_ thread: ChannelThread) {
            self.init(
                owner: thread.owner, agents: thread.agents?.map(\.id) ?? thread.agent.map { [$0.id] } ?? [],
                othersDirect: (thread.direct ?? thread.agent?.direct) == .known(.participants)
            )
        }
    }

    /// Nil for a new thread.
    public let thread: Thread?
    public let me: String?

    public init(thread: Thread?, me: String?) {
        self.thread = thread
        self.me = me
    }

    /// The agents the `@` list offers; nil, every agent the channel offers.
    public var listed: Set<String>? {
        guard let thread, thread.owner != me, !thread.othersDirect, !thread.agents.isEmpty else { return nil }
        return Set(thread.agents)
    }

    /// Whether the thread takes `agent` named by the person: it takes part already, or they may add it.
    public func takes(_ agent: String, asksFirst: Bool) -> Bool {
        guard let thread, thread.owner != me else { return true }
        return thread.agents.contains(agent) || thread.othersDirect && asksFirst
    }
}
