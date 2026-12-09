/// A task's stage on its channel's board (`task.stage`). Waiting on a person is no stage: a task
/// that does keeps its stage and names that person in `task.needs`.
public enum TaskStage: String, CaseIterable, Codable, Sendable {
    case ready
    case inProgress = "in_progress"
    case inReview = "in_review"
    case done, dropped
}

/// What an inbox item asks of its person (`inbox_item.kind`).
public enum InboxKind: String, CaseIterable, Codable, Sendable {
    case ask, approval, limit, review, mention
}

/// What an agent's ask requests (`ask.request.type`): the decisions its answer may name follow
/// from it.
public enum AskRequestType: String, CaseIterable, Codable, Sendable {
    case permission, question, plan
}
