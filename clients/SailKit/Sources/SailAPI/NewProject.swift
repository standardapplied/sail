/// The Create Project sheet as a person fills it in: the name, the repositories with the folder each
/// is cloned to, the agents the template installs (the server's harnesses, all chosen at first),
/// and each workspace's size; what Create sends, and the server's refusal under the field it names.
/// The sheet only draws this and sends the person's edits here.
public struct NewProject: Equatable, Sendable {
    public struct Agent: Equatable, Sendable {
        public let name: String
        public let display: String
        public fileprivate(set) var checked = true

        public init(name: String, display: String) {
            self.name = name
            self.display = display
        }
    }

    public static let nameHelp = "Lowercase letters, digits and dashes. Workspaces are named after it."
    public static let agentsHelp = "Installed in the template, so every workspace has them."
    public static let footHelp = "Sail builds the template next; it takes a few minutes."
    public private(set) var name = ""
    /// The repositories and the size, as the person fills them in.
    public var fields = RepositoriesAndSize()
    public private(set) var agents: [Agent]
    /// Why the server's harnesses could not be listed, said under AGENTS; nil when they were.
    public private(set) var agentsUnlisted: String?
    /// Try Again is offered under that line.
    public private(set) var agentsTryAgain: Bool
    /// Create was pressed and the server has not answered.
    public private(set) var underWay = false
    /// The server's refusal of the name, said under it until the name is edited.
    public private(set) var nameRefused: RepositoriesAndSize.Refused?

    public init(agents: [Agent], unlisted: String? = nil) {
        self.agents = agents
        agentsUnlisted = unlisted
        agentsTryAgain = unlisted != nil
    }

    /// Create is offered: a name is typed, the agents were listed, every path typed has a URL to
    /// clone into it, and nothing is under way.
    public var creates: Bool {
        !underWay && agentsUnlisted == nil && !name.trimmingCharacters(in: .whitespaces).isEmpty && fields.cloneable
    }

    /// The server's harnesses as `GET /v1/agents` answered, each checked; or why they could not be
    /// listed, failing to reach the server said at `address`.
    public mutating func agentsListed(_ listed: Result<KnownAgents, SailError>, at address: String) {
        switch listed {
        case let .success(known):
            agents = known.agents.map { Agent(name: $0.name, display: $0.displayName) }
            agentsUnlisted = nil
            agentsTryAgain = false
        case let .failure(error):
            agentsUnlisted = "Sail could not list the agents: \(error.said(at: address))"
            agentsTryAgain = error.mayTryAgain
        }
    }

    public mutating func named(_ typed: String) {
        name = typed
        nameRefused = nil
        fields.refused = []
    }

    public mutating func check(_ agent: String, _ checked: Bool) {
        guard let at = agents.firstIndex(where: { $0.name == agent }) else { return }
        agents[at].checked = checked
        fields.refused = []
    }

    /// The definition Create sends: every repository given a URL (one typed as a bare host and path
    /// taken as https, which the server clones over), the agents checked, the size chosen.
    public var definition: ProjectDefinition {
        let size = fields.spelled
        return ProjectDefinition(
            name: name,
            repos: fields.cloned.map { ProjectDefinition.Repo(url: $0.url, path: $0.path) },
            agent: ProjectDefinition.Agent(install: agents.filter(\.checked).map(\.name)),
            resources: ProjectDefinition.Resources(cpu: size.cpu, memory: size.memory, disk: size.disk)
        )
    }

    /// Create pressed: the definition to send, now under way; nil while one is, or with no name.
    public mutating func send() -> ProjectDefinition? {
        guard creates else { return nil }
        underWay = true
        nameRefused = nil
        fields.sending()
        return definition
    }

    /// The create refused: a refusal naming the name, or a repository (`repos[i].url` or `.path`,
    /// the i-th repository sent), stands under it, in the server's words, with what to do; any other
    /// stands over the foot. What was typed stays.
    public mutating func refuse(_ error: SailError, at address: String) {
        underWay = false
        guard case let .refused(refusal) = error else {
            fields.refused = [error.said(at: address)]
            return
        }
        var named = false
        for field in refusal.fieldErrors {
            let said = RepositoriesAndSize.Refused(said: field.message, remedy: Said.fix(refusal.remedy, otherwise: refusal.action))
            if field.field == "name" {
                nameRefused = said
                named = true
            } else if fields.refuse(field.field, said, repositories: "repos", computer: nil) {
                named = true
            }
        }
        if !named { fields.refused = refusal.lines }
    }

    /// The server's refusal of the name, where `error` is one: its sentence and what to do.
    public static func nameRefusal(_ error: SailError) -> RepositoriesAndSize.Refused? {
        guard case let .refused(refusal) = error, let field = refusal.fieldErrors.first(where: { $0.field == "name" }) else { return nil }
        return RepositoriesAndSize.Refused(said: field.message, remedy: Said.fix(refusal.remedy, otherwise: refusal.action))
    }
}
