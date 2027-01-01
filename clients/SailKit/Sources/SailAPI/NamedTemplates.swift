import Foundation

/// A named sandbox template of the company's (WIRE.md 4zzb): what `GET /v1/templates` lists and every other route of `/v1/templates*`
/// answers, as its caller reads it. `channels` are those of the caller's channels it is assigned to, never anyone else's; `template`
/// says where its version stands (none until the server has read it); `tag` is what a change of its repositories or size is sent over.
public struct SandboxTemplate: Codable, Equatable, Sendable, Identifiable {
    /// What the caller may do, as the server decides it: change or delete it and assign it, and build and edit its template.
    public struct May: Codable, Equatable, Sendable {
        public let change: Bool
        public let template: Bool

        public init(change: Bool, template: Bool = false) {
            self.change = change
            self.template = template
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            change = try fields.decode(Bool.self, forKey: .change)
            template = try fields.decodeIfPresent(Bool.self, forKey: .template) ?? false
        }
    }

    public let slug: String
    public let name: String
    public let description: String?
    public var isDefault: Bool
    public let channels: [String]
    public let repositories: [ChannelEnvironment.Repository]
    public let computer: ChannelEnvironment.Computer?
    public let agentsFound: [String]
    public let template: ChannelEnvironment.Template?
    public let tag: String
    public let changed: ChannelEnvironment.Changed?
    public let createdAt: Date?
    public let updatedAt: Date?
    public let may: May

    public init(
        slug: String, name: String, description: String? = nil, isDefault: Bool = false, channels: [String] = [],
        repositories: [ChannelEnvironment.Repository] = [], computer: ChannelEnvironment.Computer? = nil, agentsFound: [String] = [],
        template: ChannelEnvironment.Template? = nil, tag: String = "", changed: ChannelEnvironment.Changed? = nil, createdAt: Date? = nil,
        updatedAt: Date? = nil, may: May
    ) {
        self.slug = slug
        self.name = name
        self.description = description
        self.isDefault = isDefault
        self.channels = channels
        self.repositories = repositories
        self.computer = computer
        self.agentsFound = agentsFound
        self.template = template
        self.tag = tag
        self.changed = changed
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.may = may
    }

    /// Only what names it and what may be done with it must be there: the rest is none where an answer leaves it out, as a
    /// stand-in server's short list does.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        slug = try fields.decode(String.self, forKey: .slug)
        name = try fields.decode(String.self, forKey: .name)
        description = try fields.decodeIfPresent(String.self, forKey: .description)
        isDefault = try fields.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        channels = try fields.decodeIfPresent([String].self, forKey: .channels) ?? []
        repositories = try fields.decodeIfPresent([ChannelEnvironment.Repository].self, forKey: .repositories) ?? []
        computer = try fields.decodeIfPresent(ChannelEnvironment.Computer.self, forKey: .computer)
        agentsFound = try fields.decodeIfPresent([String].self, forKey: .agentsFound) ?? []
        template = try fields.decodeIfPresent(ChannelEnvironment.Template.self, forKey: .template)
        tag = try fields.decodeIfPresent(String.self, forKey: .tag) ?? ""
        changed = try fields.decodeIfPresent(ChannelEnvironment.Changed.self, forKey: .changed)
        createdAt = try fields.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try fields.decodeIfPresent(Date.self, forKey: .updatedAt)
        may = try fields.decode(May.self, forKey: .may)
    }

    public var id: String {
        slug
    }

    /// What person `me` is offered of its template, by the rules a channel's is offered by
    /// (``ChannelEnvironment/templateOffers(me:)``).
    public func offers(me: String) -> TemplateOffers {
        guard may.template else { return .none }
        return TemplateOffers.of(template, sized: computer != nil, me: me)
    }

    private enum CodingKeys: String, CodingKey {
        case slug, name, description, channels, repositories, computer, template, tag, changed, may
        case isDefault = "is_default"
        case agentsFound = "agents_found"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// What `POST /v1/templates` sends: the slug it is known by for good, and what is given of the rest. The server names one given no
/// name by its slug. `isDefault` is sent only where it is asked, which only an admin may.
public struct NewTemplate: Encodable, Equatable, Sendable {
    public let slug: String
    public let name: String?
    public let description: String?
    public let repositories: [ChannelEnvironment.Repository]?
    public let computer: EnvironmentChange.Size?
    public let isDefault: Bool

    public init(
        slug: String, name: String? = nil, description: String? = nil, repositories: [ChannelEnvironment.Repository]? = nil,
        computer: EnvironmentChange.Size? = nil, isDefault: Bool = false
    ) {
        self.slug = slug
        self.name = name
        self.description = description
        self.repositories = repositories
        self.computer = computer
        self.isDefault = isDefault
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(slug, forKey: .slug)
        try fields.encodeIfPresent(name, forKey: .name)
        try fields.encodeIfPresent(description, forKey: .description)
        try fields.encodeIfPresent(repositories, forKey: .repositories)
        try fields.encodeIfPresent(computer, forKey: .computer)
        if isDefault { try fields.encode(true, forKey: .isDefault) }
    }

    private enum CodingKeys: String, CodingKey {
        case slug, name, description, repositories, computer
        case isDefault = "is_default"
    }
}

/// What `PUT /v1/templates/{slug}` sends: only what changes. An empty description clears it. `makesDefault` makes it the company's
/// default, which only an admin may; there is no unmaking one, only making another.
public struct TemplateChange: Encodable, Equatable, Sendable {
    public let name: String?
    public let description: String?
    public let repositories: [ChannelEnvironment.Repository]?
    public let computer: EnvironmentChange.Size?
    public let makesDefault: Bool

    public init(
        name: String? = nil, description: String? = nil, repositories: [ChannelEnvironment.Repository]? = nil,
        computer: EnvironmentChange.Size? = nil, makesDefault: Bool = false
    ) {
        self.name = name
        self.description = description
        self.repositories = repositories
        self.computer = computer
        self.makesDefault = makesDefault
    }

    /// It changes what a template is built from, which the server takes only over the tag read.
    public var changesDefinition: Bool {
        repositories != nil || computer != nil
    }

    public var isEmpty: Bool {
        name == nil && description == nil && !changesDefinition && !makesDefault
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(name, forKey: .name)
        try fields.encodeIfPresent(description, forKey: .description)
        try fields.encodeIfPresent(repositories, forKey: .repositories)
        try fields.encodeIfPresent(computer, forKey: .computer)
        if makesDefault { try fields.encode(true, forKey: .isDefault) }
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, repositories, computer
        case isDefault = "is_default"
    }
}

/// What `DELETE /v1/templates/{slug}` answers.
public struct TemplateDeleted: Codable, Equatable, Sendable {
    public let slug: String
    public let deleted: Bool

    public init(slug: String, deleted: Bool) {
        self.slug = slug
        self.deleted = deleted
    }
}

extension Endpoint where Response == SandboxTemplate {
    /// The template `slug`, as its caller reads it.
    public static func namedTemplate(_ slug: String) -> Self {
        Self(.get, Route.templates + [slug])
    }

    public static func createTemplate(_ new: NewTemplate) throws(SailError) -> Self {
        Self(.post, Route.templates, body: try SailJSON.encode(new))
    }

    /// Changes template `slug`. A change of its repositories or size is sent over `tag`, the one it was read with, and refused as
    /// `precondition_failed` when they changed since; any other change is sent over none, as the tag does not cover it.
    public static func changeTemplate(_ slug: String, _ change: TemplateChange, tag: String) throws(SailError) -> Self {
        Self(.put, Route.templates + [slug], headers: change.changesDefinition ? ["If-Match": tag] : [:], body: try SailJSON.encode(change))
    }

    /// `ask` of template `slug`'s build or edit: answers the template as the ask leaves it, when it began something and when there
    /// was nothing to begin alike.
    public static func namedTemplate(_ ask: TemplateAsk, slug: String) throws(SailError) -> Self {
        Self(.post, Route.templates + [slug], action: ask.action, body: try ask.body())
    }
}

extension Endpoint where Response == TemplateDeleted {
    public static func deleteTemplate(_ slug: String) -> Self {
        Self(.delete, Route.templates + [slug])
    }
}

extension Endpoint where Response == ThreadTerminalTicket {
    /// A ticket to the terminal of template `slug`, its editor's alone, asked as a channel's is
    /// (``templateTerminalTicket(channel:session:open:)``). It starts a template that stopped.
    public static func namedTemplateTerminalTicket(_ slug: String, session: String? = nil, open: Bool = false) throws(SailError) -> Self {
        Self(
            .post, Route.templates + [slug, "terminal"], action: "ticket",
            body: try SailJSON.encode(ThreadTicketAsked(session: session, open: open ? true : nil))
        )
    }
}
