import Foundation

/// A point a thread's computer can be put back to (WIRE.md 4q, 4zr W6): a snapshot of its workspace, kept by its owner (`manual`,
/// with the label they gave it), before an agent's turn (`auto_pre_turn`), or before a restore put another back (`pre_restore`).
/// `gitHead` is the commit the workspace stood at, `createdBy` who kept it, where the server says them. A point kept before an agent's
/// turn names the turn (`turnID`) and the agent whose it was (`agent`, its harness's or company agent's id), and that agent's name
/// (`agentName`, 4zt Y3) where the server still knows it.
public struct Checkpoint: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case manual
        case autoPreTurn = "auto_pre_turn"
        case preRestore = "pre_restore"
    }

    public let id: String
    public let snapshotName: String
    public let kind: Open<Kind>
    public let label: String?
    public let createdAt: Date
    public let createdBy: String?
    public let gitHead: String?
    public let threadID: String?
    public let turnID: String?
    public let agent: String?
    public let agentName: String?

    public init(
        id: String, snapshotName: String, kind: Open<Kind>, label: String? = nil, createdAt: Date, createdBy: String? = nil, gitHead: String? = nil,
        threadID: String? = nil, turnID: String? = nil, agent: String? = nil, agentName: String? = nil
    ) {
        self.id = id
        self.snapshotName = snapshotName
        self.kind = kind
        self.label = label
        self.createdAt = createdAt
        self.createdBy = createdBy
        self.gitHead = gitHead
        self.threadID = threadID
        self.turnID = turnID
        self.agent = agent
        self.agentName = agentName
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, label, agent
        case snapshotName = "snapshot_name"
        case createdAt = "created_at"
        case createdBy = "created_by"
        case gitHead = "git_head"
        case threadID = "thread_id"
        case turnID = "turn_id"
        case agentName = "agent_name"
    }
}

/// What a `checkpoints.changed` carries (WIRE.md 4zt Y2): the thread whose computer's checkpoints changed, told to its owner alone.
public struct CheckpointsChange: Codable, Equatable, Sendable {
    public let threadID: String

    public init(threadID: String) {
        self.threadID = threadID
    }

    private enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
    }
}

/// A thread's checkpoints, newest first.
public struct ThreadCheckpoints: Codable, Equatable, Sendable {
    public let checkpoints: [Checkpoint]

    public init(checkpoints: [Checkpoint]) {
        self.checkpoints = checkpoints
    }
}

/// A checkpoint its owner kept: the one made.
public struct CheckpointMade: Codable, Equatable, Sendable {
    public let checkpoint: Checkpoint

    public init(checkpoint: Checkpoint) {
        self.checkpoint = checkpoint
    }
}

/// A restore done: the checkpoint put back, and the one the server kept of the workspace as it stood just before (`pre_restore`), so
/// the restore itself can be undone.
public struct CheckpointRestored: Codable, Equatable, Sendable {
    public let checkpoint: Checkpoint
    public let safetyCheckpoint: Checkpoint

    public init(checkpoint: Checkpoint, safetyCheckpoint: Checkpoint) {
        self.checkpoint = checkpoint
        self.safetyCheckpoint = safetyCheckpoint
    }

    private enum CodingKeys: String, CodingKey {
        case checkpoint
        case safetyCheckpoint = "safety_checkpoint"
    }
}

/// A checkpoint deleted: its id.
public struct CheckpointDeleted: Codable, Equatable, Sendable {
    public let id: String

    public init(id: String) {
        self.id = id
    }
}

struct CheckpointAsked: Encodable {
    let label: String?
}

struct RestoreAsked: Encodable {
    let interrupt: Bool?
}

extension Route {
    package static func checkpoints(thread id: String) -> [String] {
        thread(id) + ["computer", "checkpoints"]
    }
}

extension Endpoint where Response == ThreadCheckpoints {
    /// Thread `id`'s checkpoints, newest first: its owner's to ask.
    public static func checkpoints(thread id: String) -> Self {
        Self(.get, Route.checkpoints(thread: id))
    }
}

extension Endpoint where Response == CheckpointMade {
    /// A checkpoint of thread `id`'s running computer kept now, named `label` where one is given: its owner's to ask.
    public static func keepCheckpoint(thread id: String, label: String? = nil) throws(SailError) -> Self {
        Self(.post, Route.checkpoints(thread: id), body: try SailJSON.encode(CheckpointAsked(label: label)))
    }
}

extension Endpoint where Response == CheckpointRestored {
    /// Thread `id`'s workspace put back to checkpoint `checkpoint`: its owner's to ask. Refused while an agent's turn is open unless
    /// `interrupt`, which stops that turn first.
    public static func restoreCheckpoint(_ checkpoint: String, thread id: String, interrupt: Bool = false) throws(SailError) -> Self {
        Self(.post, Route.checkpoints(thread: id) + [checkpoint], action: "restore", body: try SailJSON.encode(RestoreAsked(interrupt: interrupt ? true : nil)))
    }
}

extension Endpoint where Response == CheckpointDeleted {
    /// Checkpoint `checkpoint` of thread `id` deleted: its owner's to ask.
    public static func deleteCheckpoint(_ checkpoint: String, thread id: String) -> Self {
        Self(.delete, Route.checkpoints(thread: id) + [checkpoint])
    }
}
