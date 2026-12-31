import Foundation

extension Route {
    package static let runners = ["v1", "runners"]
}

/// The machines the caller's work runs on (`GET /v1/runners`, WIRE.md 4o, 4zza): the server itself where it runs sandboxes, every Cloud
/// runner of the company and the caller's own Macs, never another person's.
public struct Runners: Codable, Equatable, Sendable {
    public let runners: [CompanyRunner]

    public init(runners: [CompanyRunner]) {
        self.runners = runners
    }
}

/// A runner (WIRE.md 4o, 4zza) as Configure lists it: its name, the server itself, a Cloud server or a person's Mac (and whose), whether
/// it is reached, and how many of the sandboxes it may hold it holds.
public struct CompanyRunner: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case local = "local_incus"
        case cloud = "cloud_incus"
        case mac = "personal_mac"
    }

    /// Reached; not reached; reached and finishing the sandboxes it holds, taking no new one (W3).
    public enum Status: String, Sendable {
        case online, offline, draining
    }

    public let id: String
    public let name: String
    public let kind: Open<Kind>
    public let status: Open<Status>
    public let activeComputers: Int
    public let maxComputers: Int
    /// Its system and architecture as the runner reported them; empty until it connected once.
    public let os: String?
    public let arch: String?
    /// When it was last heard from; none before its first heartbeat.
    public let lastSeen: Date?
    /// A Mac's owner; none for the server itself or a Cloud server.
    public let ownerID: String?
    /// The server itself, as WIRE.md 4zza sends it: never revoked.
    let local: Bool?

    public init(
        id: String, name: String, kind: Open<Kind>, status: Open<Status>, activeComputers: Int, maxComputers: Int, os: String? = nil, arch: String? = nil,
        lastSeen: Date? = nil, ownerID: String? = nil, local: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.status = status
        self.activeComputers = activeComputers
        self.maxComputers = maxComputers
        self.os = os
        self.arch = arch
        self.lastSeen = lastSeen
        self.ownerID = ownerID
        self.local = local ? true : nil
    }

    /// The server itself (`local: true`, or its kind): first among the machines, and never revoked.
    public var isLocal: Bool {
        local == true || kind == .known(.local)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, status, os, arch, local
        case activeComputers = "active_computers"
        case maxComputers = "max_computers"
        case lastSeen = "last_seen"
        case ownerID = "owner_id"
    }
}

/// A machine to enroll (`POST /v1/runners/enroll`, WIRE.md 4o, AE6): its name, a Cloud server (an admin's alone) or the person's Mac,
/// and how many sandboxes it holds at once where given.
public struct RunnerEnroll: Encodable, Equatable, Sendable {
    public let name: String
    public let kind: CompanyRunner.Kind
    public let maxComputers: Int?

    public init(name: String, kind: CompanyRunner.Kind, maxComputers: Int? = nil) {
        self.name = name
        self.kind = kind
        self.maxComputers = maxComputers
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(name, forKey: .name)
        try fields.encode(kind.rawValue, forKey: .kind)
        try fields.encodeIfPresent(maxComputers, forKey: .maxComputers)
    }

    private enum CodingKeys: String, CodingKey {
        case name, kind
        case maxComputers = "max_computers"
    }
}

/// What an enrolment answers (WIRE.md AE6): the machine, its token (`sail_run_…`, a permanent credential shown once and never again,
/// valid until the machine is revoked), and, where the server's tunnel is on, the address the machine connects to and the command that
/// connects it, the token in it (4zze AG8). Its description never holds the token.
public struct RunnerEnrolled: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let runner: CompanyRunner
    public let runnerToken: String
    public let connectURL: String?
    public let connectCommand: String?

    public init(runner: CompanyRunner, runnerToken: String, connectURL: String? = nil, connectCommand: String? = nil) {
        self.runner = runner
        self.runnerToken = runnerToken
        self.connectURL = connectURL
        self.connectCommand = connectCommand
    }

    public var description: String {
        "\(runner.name) enrolled"
    }

    public var debugDescription: String {
        description
    }

    private enum CodingKeys: String, CodingKey {
        case runner
        case runnerToken = "runner_token"
        case connectURL = "connect_url"
        case connectCommand = "connect_command"
    }
}

extension Endpoint where Response == Runners {
    public static var runners: Self {
        Self(.get, Route.runners)
    }
}

extension Endpoint where Response == RunnerEnrolled {
    /// Enrolls `enroll`: a Cloud server is an admin's alone (`403`); a Mac any member's, bound to them.
    public static func enrollRunner(_ enroll: RunnerEnroll) throws(SailError) -> Self {
        Self(.post, Route.runners + ["enroll"], body: try SailJSON.encode(enroll))
    }
}

extension Endpoint where Response == NoContent {
    /// Revokes runner `id` at once, sandboxes running on it or not (WIRE.md AE6): a Cloud server an admin's alone; the server itself,
    /// another person's Mac and one already revoked are `404`.
    public static func revokeRunner(_ id: String) -> Self {
        Self(.delete, Route.runners + [id])
    }
}
