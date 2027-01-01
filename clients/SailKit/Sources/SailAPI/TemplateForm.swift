/// A named template as a person fills it in: a new one, or the name, description, repositories and size of one read, edited. What is
/// sent and over which tag; the server's refusal under the field it names (`slug`, `name`, `description`, `repositories[i].url` or
/// `.path`, `computer.cpu`, `.memory` or `.disk` while Custom is chosen) or, naming none, over the foot; and, when the repositories
/// or size changed since they were read, theirs as read again, which Save Changes then sends the person's edits over and Start Over
/// takes in their place. A sheet only draws this and sends the person's edits here.
public struct TemplateForm: Equatable, Sendable {
    public enum Field: Hashable, Sendable {
        case slug, name, description
    }

    public enum Sent: Equatable, Sendable {
        case create(NewTemplate)
        case change(TemplateChange, tag: String)
    }

    /// The slug of a new template; one read keeps its own.
    public var slug = "" {
        didSet { if slug != oldValue { problems[.slug] = nil } }
    }

    public var name = "" {
        didSet { if name != oldValue { problems[.name] = nil } }
    }

    public var description = "" {
        didSet { if description != oldValue { problems[.description] = nil } }
    }

    /// The repositories and the size, and what was refused over the foot (``RepositoriesAndSize/refused``).
    public var fields = RepositoriesAndSize()
    /// The template the edits began from; none for a new one.
    public private(set) var base: SandboxTemplate?
    /// The template as read again once a save found it changed since `base` was read.
    public private(set) var theirs: SandboxTemplate?
    public private(set) var underWay = false
    public private(set) var problems: [Field: FieldProblem] = [:]
    /// The fields as `base` filled them: what an edit is told by.
    private var start = RepositoriesAndSize()

    /// A new template.
    public init() {}

    public init(_ template: SandboxTemplate) {
        base = template
        slug = template.slug
        name = template.name
        description = template.description ?? ""
        start = RepositoriesAndSize(template.repositories, computer: template.computer)
        fields = start
    }

    public var isNew: Bool {
        base == nil
    }

    /// The person typed or chose something that leaving the form would lose.
    public var edited: Bool {
        guard let base else { return !trimmed(slug).isEmpty || !trimmed(name).isEmpty || !trimmed(description).isEmpty || fields != start }
        return trimmed(name) != base.name || trimmed(description) != (base.description ?? "") || repositories != cloned(start)
            || fields.resources != start.resources
    }

    /// The button is offered: nothing is under way, every path typed has a URL, a new one has a slug, and one read has a change.
    public var saves: Bool {
        guard !underWay, fields.cloneable else { return false }
        return isNew ? !trimmed(slug).isEmpty : !change.isEmpty
    }

    /// The create or save pressed: what to send, now under way; nil while ``saves`` is not, or where it is refused here.
    public mutating func send() -> Sent? {
        guard saves else { return nil }
        if !isNew, trimmed(name).isEmpty {
            problems[.name] = FieldProblem("A template needs a name.")
            return nil
        }
        underWay = true
        problems = [:]
        fields.sending()
        guard let base else {
            let size = fields.spelled
            return .create(NewTemplate(
                slug: trimmed(slug), name: trimmed(name).isEmpty ? nil : trimmed(name),
                description: trimmed(description).isEmpty ? nil : trimmed(description), repositories: repositories,
                computer: EnvironmentChange.Size(cpu: size.cpu, memory: size.memory, disk: size.disk)
            ))
        }
        return .change(change, tag: (theirs ?? base).tag)
    }

    /// The save found the template changed since it was read: `theirs` is it read again, and the edits stay.
    public mutating func outdated(by theirs: SandboxTemplate) {
        underWay = false
        self.theirs = theirs
    }

    /// Refused: a field error stands under the field it names in the server's words, and any other refusal over the foot, a
    /// failure to reach the server said at `address`.
    public mutating func refuse(_ error: SailError, at address: String = "") {
        underWay = false
        guard case let .refused(refusal) = error else {
            fields.refused = [error.said(at: address)]
            return
        }
        var named = false
        for field in refusal.fieldErrors {
            let said = FieldProblem(field.message, remedy: field.remedy ?? Said.fix(refusal.remedy, otherwise: refusal.action))
            switch field.field {
            case "slug" where isNew: problems[.slug] = said
            case "name": problems[.name] = said
            case "description": problems[.description] = said
            default:
                guard fields.refuse(field.field, said, repositories: "repositories", computer: "computer") else { continue }
            }
            named = true
        }
        if !named { fields.refused = refusal.lines }
    }

    /// The send was let go with no answer to say: the button is offered again.
    public mutating func rest() {
        underWay = false
    }

    /// What became of the send is not yet known: `words` over the foot, and the button offered again.
    public mutating func doubt(_ words: String) {
        underWay = false
        fields.refused = [words]
    }

    /// Start Over: theirs, as read again, in place of the edits. Nothing while a send is on its way, whose outcome the form is
    /// there to take.
    public mutating func startOver() {
        guard let theirs, !underWay else { return }
        self = Self(theirs)
    }

    /// What a save of one read sends: each part only where it was edited, and the size too where the template has none, as a
    /// template with no size cannot be built and the form shows one.
    public var change: TemplateChange {
        guard let base else { return TemplateChange() }
        let size = fields.spelled
        let sized = fields.resources != start.resources || base.computer == nil
        return TemplateChange(
            name: trimmed(name) == base.name ? nil : trimmed(name),
            description: trimmed(description) == (base.description ?? "") ? nil : trimmed(description),
            repositories: repositories == cloned(start) ? nil : repositories,
            computer: sized ? EnvironmentChange.Size(cpu: size.cpu, memory: size.memory, disk: size.disk) : nil
        )
    }

    private var repositories: [ChannelEnvironment.Repository] {
        cloned(fields)
    }

    private func cloned(_ fields: RepositoriesAndSize) -> [ChannelEnvironment.Repository] {
        fields.cloned.map { ChannelEnvironment.Repository(url: $0.url, path: $0.path) }
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
