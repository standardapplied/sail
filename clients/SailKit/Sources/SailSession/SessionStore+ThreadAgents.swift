import SailAPI
import SailChat

/// The person's add of an agent to a thread (`POST /v1/threads/{t}/agents`, WIRE.md 4s, 4zf), from People and agents, kept until the
/// server answers it, or, failed, until it is asked again or its screen lets it go; a failure that lands while no screen shows its
/// thread is let go as it lands. One that failed in words made nothing
/// (``SailError/tookNothing``); any other failure may follow an add the server did (`mayBeTaken`). The request names no client id:
/// asked again, it is the same add, which the server takes once. Taken, it is let go: the thread its answer places holds the agent.
public struct AgentAdd: Equatable, Sendable {
    /// Which agent of which thread.
    public struct Key: Hashable, Sendable {
        public let thread: String
        public let agent: String

        public init(thread: String, agent: String) {
            self.thread = thread
            self.agent = agent
        }
    }

    public let key: Key
    public internal(set) var failed: SailError?
    public internal(set) var mayBeTaken = false
}

extension SessionStore {
    /// Adds `agent` (a harness by its name, a company agent by its routine's id) to `thread`. The answer places the thread, which
    /// then lists it, and its own `thread.changed` says the same to everyone; a refusal (only one who would direct it may, `403`; a
    /// paused company agent, `422`) is said in the server's words. Nothing is sent while an add of it there is on its way, or unless
    /// the store ``asks``; one that failed is sent again as it was.
    public func addAgent(_ agent: String, to thread: String) {
        let key = AgentAdd.Key(thread: thread, agent: agent)
        guard asks, agentAdds[key].map({ $0.failed != nil }) ?? true else { return }
        var add = AgentAdd(key: key)
        add.mayBeTaken = agentAdds[key]?.mayBeTaken ?? false
        agentAdds[key] = add
        onChange(.thread)
        spawn { [self] in
            do throws(SailError) {
                let (answer, at) = try await answered(try .addAgent(agent, thread: thread))
                agentAdds[key] = nil
                place(answer, at: at, answer: true)
                onChange([.threads, .thread])
            } catch {
                guard !Task.isCancelled, !ends(error), var failing = agentAdds[key] else { return }
                guard agentAddsShown == thread else {
                    agentAdds[key] = nil
                    return onChange(.thread)
                }
                failing.failed = error
                failing.mayBeTaken = error.tookNothing ? failing.mayBeTaken : true
                agentAdds[key] = failing
                onChange(.thread)
            }
        }
    }

    /// Where the add of `agent` to `thread` stands; nil when none is under way or failed.
    public func outcome(ofAdding agent: String, to thread: String) -> CommandOutcome? {
        guard let add = agentAdds[AgentAdd.Key(thread: thread, agent: agent)] else { return nil }
        guard let error = add.failed else { return .underWay }
        let words = ChatWords.refusal(error) ?? error.description
        return add.mayBeTaken ? .unconfirmed(words) : .refused(words)
    }

    /// The screen that adds agents to `thread` shows: it starts clean, each add of it that failed before let go; one on its way is
    /// shown so. A failure is said only on the screen that shows its thread.
    public func showAgentAdds(to thread: String) {
        agentAddsShown = thread
        letGoFailedAdds(to: thread)
    }

    /// The screen that adds agents to `thread` goes: each add of it that failed is let go, and one on its way that fails later is let
    /// go as it lands; one the server takes places its thread as any answer does.
    public func letGoAgentAdds(to thread: String) {
        if agentAddsShown == thread { agentAddsShown = nil }
        letGoFailedAdds(to: thread)
    }

    private func letGoFailedAdds(to thread: String) {
        let before = agentAdds.count
        agentAdds = agentAdds.filter { $0.key.thread != thread || $0.value.failed == nil }
        if agentAdds.count != before { onChange(.thread) }
    }
}
