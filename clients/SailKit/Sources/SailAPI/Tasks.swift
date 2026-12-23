/// A task's stage on its channel's board (`task.stage`). Waiting on a person is no stage: a task
/// that does keeps its stage and names that person in `task.needs`.
public enum TaskStage: String, CaseIterable, Codable, Sendable {
    case ready
    case inProgress = "in_progress"
    case inReview = "in_review"
    case done, dropped
}

/// What an inbox item asks of its person (`inbox_item.kind`): an agent's question or its asking leave to act, a limit reached, a task
/// to review or that waits on them, a mention of them.
public enum InboxKind: String, CaseIterable, Codable, Sendable {
    case ask, approval, limit, review, waits, mention
    /// A company agent the server paused after its runs failed in a row (WIRE.md 4v, K3e): it ends when the agent is resumed.
    case agentPaused = "agent_paused"

    /// Whether its person may mark an item of it done. An agent's question or approval is not: it ends only when it is answered in
    /// its thread, and is snoozed until then; the server refuses it done.
    public var canBeMarkedDone: Bool {
        self != .ask && self != .approval
    }
}

/// What an agent's ask requests (`ask.request.type`): the decisions its answer may name follow
/// from it.
public enum AskRequestType: String, CaseIterable, Codable, Sendable {
    case permission, question, plan
}
