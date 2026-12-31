extension Route {
    package static let templates = ["v1", "templates"]
}

/// What one channel is set up with, read whole at one `Seq` (`GET /v1/channels/{c}/setup`, WIRE.md 4zzd AE7): the slug of the
/// template it starts sandboxes from (none where none is assigned), its Environment, the company's agents that live in it, the
/// company skills attached to it by hand, those every channel takes, and its own connectors. Nobody's personal skill or connector is
/// among them.
public struct ChannelSetup: Codable, Equatable, Sendable {
    public let channelID: String
    public private(set) var template: String?
    public private(set) var environment: ChannelEnvironment
    public let agents: [Routine]
    public private(set) var skills: [Skill]
    public let autoAttachedSkills: [Skill]
    public let connectors: [Connector]

    public init(
        channelID: String, template: String? = nil, environment: ChannelEnvironment, agents: [Routine] = [], skills: [Skill] = [],
        autoAttachedSkills: [Skill] = [], connectors: [Connector] = []
    ) {
        self.channelID = channelID
        self.template = template
        self.environment = environment
        self.agents = agents
        self.skills = skills
        self.autoAttachedSkills = autoAttachedSkills
        self.connectors = connectors
    }

    /// Skill `skill` attached to it, in place of the copy it held.
    public mutating func attach(_ skill: Skill) {
        detach(skill: skill.id)
        skills.append(skill)
    }

    /// Skill `id` taken off it.
    public mutating func detach(skill id: String) {
        skills.removeAll { $0.id == id }
    }

    /// Its template and Environment as an assignment answered them.
    public mutating func take(_ assigned: TemplateAssigned) {
        template = assigned.template
        environment = assigned.environment
    }

    private enum CodingKeys: String, CodingKey {
        case template, environment, agents, skills, connectors
        case channelID = "channel_id"
        case autoAttachedSkills = "auto_attached_skills"
    }
}

/// The company's named templates the caller may read (`GET /v1/templates`, WIRE.md 4zzb).
public struct SandboxTemplates: Codable, Equatable, Sendable {
    public let templates: [SandboxTemplate]

    public init(templates: [SandboxTemplate]) {
        self.templates = templates
    }
}

/// A named template as a channel chooses one: its slug, which an assignment names, its name, what it is for, and whether the caller
/// may change it, without which the server refuses to assign it.
public struct SandboxTemplate: Codable, Equatable, Sendable, Identifiable {
    public struct May: Codable, Equatable, Sendable {
        public let change: Bool

        public init(change: Bool) {
            self.change = change
        }
    }

    public let slug: String
    public let name: String
    public let description: String?
    public let may: May

    public init(slug: String, name: String, description: String? = nil, may: May) {
        self.slug = slug
        self.name = name
        self.description = description
        self.may = may
    }

    public var id: String {
        slug
    }
}

/// What assigning a template to a channel answers: the template now assigned and the channel's Environment as it leaves it.
public struct TemplateAssigned: Codable, Equatable, Sendable {
    public let channelID: String
    public let template: String?
    public let environment: ChannelEnvironment

    public init(channelID: String, template: String?, environment: ChannelEnvironment) {
        self.channelID = channelID
        self.template = template
        self.environment = environment
    }

    private enum CodingKeys: String, CodingKey {
        case template, environment
        case channelID = "channel_id"
    }
}

private struct TemplateNamed: Encodable {
    let template: String
}

extension Endpoint where Response == ChannelSetup {
    /// What channel `id` is set up with, read by every member.
    public static func setup(channel id: String) -> Self {
        Self(.get, Route.channel(id) + ["setup"])
    }
}

extension Endpoint where Response == SandboxTemplates {
    public static var templates: Self {
        Self(.get, Route.templates)
    }
}

extension Endpoint where Response == TemplateAssigned {
    /// Assigns the template `slug` to channel `id`; assigned already, it is answered as it is.
    public static func assignTemplate(_ slug: String, channel id: String) throws(SailError) -> Self {
        Self(.put, Route.channel(id) + ["template"], body: try SailJSON.encode(TemplateNamed(template: slug)))
    }
}
