import Foundation

/// Whose a skill is (WIRE.md 4p, 4x, 4zzd AE4): the company's (`/v1/skills`, written by an admin alone) or the person's own
/// (`/v1/me/skills`, theirs alone, never attached to every channel). Every write and read of a skill goes to its scope's routes.
public enum SkillScope: String, Hashable, Sendable {
    case company, personal

    /// Its routes' root.
    var route: [String] {
        switch self {
        case .company: Route.skills
        case .personal: Route.personalSkills
        }
    }
}

/// A new skill (`POST /v1/skills`, `POST /v1/me/skills`): its slug, name, the line that says when to use it (none where nothing is
/// typed), its Markdown, and for a company skill whether every channel takes it. A personal skill sends no `auto_attach`.
public struct SkillMade: Encodable, Equatable, Sendable {
    public let slug: String
    public let name: String
    public let description: String?
    public let content: String
    public let autoAttach: Bool?

    public init(slug: String, name: String, description: String?, content: String, autoAttach: Bool?) {
        self.slug = slug
        self.name = name
        self.description = description
        self.content = content
        self.autoAttach = autoAttach
    }

    private enum CodingKeys: String, CodingKey {
        case slug, name, description
        case content = "content_md"
        case autoAttach = "auto_attach"
    }
}

/// What a `PUT` of a skill changes (WIRE.md 4zzd AE4): only the fields named, each left as it is where nil. The server keeps the last
/// write (it takes no `expected_version`), so nothing the person did not change is ever sent.
public struct SkillChange: Encodable, Equatable, Sendable {
    public var name: String?
    public var description: String?
    public var content: String?
    public var autoAttach: Bool?

    public init(name: String? = nil, description: String? = nil, content: String? = nil, autoAttach: Bool? = nil) {
        self.name = name
        self.description = description
        self.content = content
        self.autoAttach = autoAttach
    }

    /// Nothing is changed.
    public var isEmpty: Bool {
        name == nil && description == nil && content == nil && autoAttach == nil
    }

    private enum CodingKeys: String, CodingKey {
        case name, description
        case content = "content_md"
        case autoAttach = "auto_attach"
    }
}

/// A skill's versions, newest first (`GET /v1/skills/{id}/versions`, `GET /v1/me/skills/{id}/versions`, WIRE.md 4x).
public struct SkillVersions: Codable, Equatable, Sendable {
    public let versions: [SkillVersion]

    public init(versions: [SkillVersion]) {
        self.versions = versions
    }
}

/// One version of a skill as the server records it: its number, its name, line and Markdown then, the hash of that Markdown, and who
/// made it (by id: the wire names no one) and when. A version is made only where the Markdown changed (AE4).
public struct SkillVersion: Codable, Equatable, Sendable, Identifiable {
    public let skillID: String
    public let version: Int
    public let name: String
    public let description: String?
    public let content: String
    public let contentSHA256: String
    public let createdBy: String
    /// Who made it, by name, where the server knows (WIRE.md 4zze AH2).
    public let createdByName: String?
    public let createdAt: Date

    public init(
        skillID: String, version: Int, name: String, description: String?, content: String, contentSHA256: String, createdBy: String, createdByName: String? = nil,
        createdAt: Date
    ) {
        self.skillID = skillID
        self.version = version
        self.name = name
        self.description = description
        self.content = content
        self.contentSHA256 = contentSHA256
        self.createdBy = createdBy
        self.createdByName = createdByName
        self.createdAt = createdAt
    }

    public var id: Int {
        version
    }

    private enum CodingKeys: String, CodingKey {
        case version, name, description
        case skillID = "skill_id"
        case content = "content_md"
        case contentSHA256 = "content_sha256"
        case createdBy = "created_by"
        case createdByName = "created_by_name"
        case createdAt = "created_at"
    }
}

/// A channel a company skill is attached to, as the skill lists it (WIRE.md 4zze AH1): its id and its name.
public struct SkillChannel: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

extension Skill {
    /// This skill attached to `channels` and no others, nothing else of it changed.
    public func attached(to channels: [SkillChannel]?) -> Skill {
        Skill(
            id: id, slug: slug, name: name, description: description, autoAttach: autoAttach, content: content, version: version, updatedBy: updatedBy,
            updatedByName: updatedByName, updatedAt: updatedAt, channels: channels
        )
    }

    /// Whether a write at `at`, `version` came after one at `otherAt`, `otherVersion`: by its time where both carry one, else by its
    /// version. The store and the form order a skill's copies by this one rule, so an earlier copy landing late never wins.
    public static func later(_ at: Date?, _ version: Int?, than otherAt: Date?, _ otherVersion: Int?) -> Bool {
        if let at, let otherAt { return at > otherAt }
        return (version ?? 0) > (otherVersion ?? 0)
    }

    /// Whether this copy was written after `other`.
    public func written(after other: Skill) -> Bool {
        Self.later(updatedAt, version, than: other.updatedAt, other.version)
    }
}

extension Endpoint where Response == Skills {
    /// The company skills attached to channel `channel` (`GET /v1/channels/{c}/skills`, WIRE.md 4zzd AE4): only those attached by
    /// hand, never the ones every channel takes.
    public static func channelSkills(_ channel: String) -> Self {
        Self(.get, Route.channels + [channel, "skills"])
    }
}

extension Endpoint where Response == Skill {
    /// Makes `made` in `scope` (WIRE.md 4zzd AE4): a slug taken is refused (`409`), a company skill by one who is no admin (`403`), a
    /// Markdown over the server's length (`422`). It answers the skill made, at version 1.
    public static func createSkill(_ made: SkillMade, in scope: SkillScope) throws(SailError) -> Self {
        Self(.post, scope.route, body: try SailJSON.encode(made))
    }

    /// Changes skill `id` of `scope` by `change` alone. A new version is made only where its Markdown changed; it answers the skill
    /// as it now is.
    public static func changeSkill(_ id: String, _ change: SkillChange, in scope: SkillScope) throws(SailError) -> Self {
        Self(.put, scope.route + [id], body: try SailJSON.encode(change))
    }

    /// Writes version `version` of skill `id` back as its newest: its name, line and Markdown copied into a new version, one past the
    /// current (WIRE.md 4x, AE4). It answers the skill as it now is.
    public static func rollBackSkill(_ id: String, to version: Int, in scope: SkillScope) -> Self {
        Self(.post, scope.route + [id, "versions", String(version)], action: "rollback")
    }

    /// Attaches company skill `id` to channel `channel` (WIRE.md 4p, AE4): it answers the skill as the channel holds it. Attached
    /// already, it is answered as it is.
    public static func attachSkill(_ id: String, channel: String) -> Self {
        Self(.put, Route.channels + [channel, "skills", id])
    }
}

extension Endpoint where Response == NoContent {
    /// Deletes skill `id` of `scope` for good: every channel it was attached to loses it.
    public static func deleteSkill(_ id: String, in scope: SkillScope) -> Self {
        Self(.delete, scope.route + [id])
    }

    /// Takes company skill `id` off channel `channel`.
    public static func detachSkill(_ id: String, channel: String) -> Self {
        Self(.delete, Route.channels + [channel, "skills", id])
    }
}

extension Endpoint where Response == SkillVersions {
    /// Skill `id`'s versions, newest first.
    public static func skillVersions(_ id: String, in scope: SkillScope) -> Self {
        Self(.get, scope.route + [id, "versions"])
    }
}
