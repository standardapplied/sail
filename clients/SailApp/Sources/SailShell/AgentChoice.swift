import Foundation
import SailAPI

/// What the composer's agent chip says and offers (WIRE.md section 4, "Agents" and "Mentions"; one agent a thread). In a thread
/// whose agent takes part: that agent, who directs it on hover, nothing to choose. Where the person may add one (a new thread, or
/// a thread of their own with none): the agent the next send brings in, which a mentioned agent is, else the one they chose for the
/// channel on this Mac, else the first the channel lists; or No Agent; chosen from the channel's agents. Anyone else, and a channel
/// whose Environment offers no agents, No Agent and why on hover. Nil while the channel's members are not read.
struct AgentChoice: Equatable {
    struct Agent: Equatable {
        let id: String
        let name: String
    }

    /// The thread the composer writes in, as far as who may add an agent: its owner and their name, its agent, and whether the
    /// people who post direct it (`direct_effective` is `participants`).
    struct Thread: Equatable {
        let owner: String
        let ownerName: String
        let agent: String?
        let othersDirect: Bool
    }

    /// The person's choice for a channel on this Mac: none made, No Agent, or an agent.
    enum Remembered: Equatable {
        case unset, none
        case agent(String)
    }

    static let noAgent = "No agent"
    static let notOwner = "Only this thread’s owner adds an agent to it. Ask them to, or start a thread of your own."
    static let noneOffered = "This channel’s Environment offers no agents yet"
    static let othersDirect = "Anyone who can post here directs this agent"
    static let youDirect = "Only you direct this agent"

    static func onlyDirects(_ owner: String) -> String {
        "Only \(owner) directs this agent"
    }

    let says: String
    let tip: String?
    /// The agents it offers to choose from, the one chosen ``brings``; none where it offers no choice.
    let agents: [Agent]
    /// The agent the next send names to bring into the thread.
    let brings: String?

    /// Whether it opens a menu.
    var chooses: Bool {
        !agents.isEmpty
    }

    /// Its offer for `thread` (nil: a new thread, the person's own), the channel's `agents` (nil while its members are not read),
    /// `me`, the person's `remembered` choice for the channel, and the agent `mentioned` in the text.
    static func of(agents: [Agent]?, thread: Thread?, me: String?, remembered: Remembered, mentioned: String?) -> AgentChoice? {
        guard let agents else { return nil }
        if let thread, let agent = thread.agent {
            let named = agents.first { $0.id == agent }?.name ?? agent
            let tip = thread.othersDirect ? othersDirect : thread.owner == me ? youDirect : onlyDirects(thread.ownerName)
            return AgentChoice(says: named, tip: tip, agents: [], brings: nil)
        }
        guard thread.map({ $0.owner == me }) ?? true else { return AgentChoice(says: noAgent, tip: notOwner, agents: [], brings: nil) }
        guard !agents.isEmpty else { return AgentChoice(says: noAgent, tip: noneOffered, agents: [], brings: nil) }
        let offered = { (id: String) in agents.contains { $0.id == id } ? id : nil }
        let chosen: String? = switch remembered {
        case .none: nil
        case let .agent(id): offered(id) ?? agents.first?.id
        case .unset: agents.first?.id
        }
        let brings = mentioned.flatMap(offered) ?? chosen
        return AgentChoice(says: agents.first { $0.id == brings }?.name ?? noAgent, tip: nil, agents: agents, brings: brings)
    }
}

/// The agent a person chose for each channel on this Mac, kept in the app's defaults under the person and their server: a choice
/// of No Agent is kept as an empty name.
struct AgentMemory {
    let defaults: UserDefaults

    static func key(server: String, person: String, channel: String) -> String {
        "sail.agent.\(server).\(person).\(channel)"
    }

    func remembered(_ key: String) -> AgentChoice.Remembered {
        guard let id = defaults.string(forKey: key) else { return .unset }
        return id.isEmpty ? .none : .agent(id)
    }

    func keep(_ agent: String?, under key: String) {
        defaults.set(agent ?? "", forKey: key)
    }
}
