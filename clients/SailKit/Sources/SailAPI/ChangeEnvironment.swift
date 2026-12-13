/// The Change Environment sheet as a person fills it in, and Set Up, the same sheet for a channel not set up: the repositories
/// and the size as the Environment read holds them, edited; what Save Changes sends and over which tag; the server's refusal under
/// the field it names (`repositories[i].url` or `.path` of the i-th repository sent, `computer.cpu`, `.memory` or `.disk` while
/// Custom is chosen) or, naming none, over the foot; and, when the Environment changed since it was read, theirs as read again.
/// Save Changes then sends the person's edits again over theirs, and Start Over takes theirs in place of the edits. The sheet only
/// draws this and sends the person's edits here.
public struct ChangeEnvironment: Equatable, Sendable {
    public static let footHelp = "Running workspaces take the new size. New repositories need the template built again."

    /// The repositories and the size, as the person fills them in.
    public var fields: RepositoriesAndSize
    /// The Environment the edits began from.
    public private(set) var base: ChannelEnvironment
    /// The Environment as read again once a save found it changed since `base` was read; nil until then.
    public private(set) var theirs: ChannelEnvironment?
    /// Save Changes was pressed and the server has not answered.
    public private(set) var underWay = false
    /// The fields as `base` filled them: what an edit is told by.
    private var start: RepositoriesAndSize

    public init(_ environment: ChannelEnvironment) {
        base = environment
        start = environment.setUp ? RepositoriesAndSize(environment.repositories, computer: environment.computer) : RepositoriesAndSize()
        fields = start
    }

    /// The sheet sets the channel up: it had no Environment when it was read.
    public var setsUp: Bool {
        !base.setUp
    }

    /// Save Changes is offered: every path typed has a URL to clone into it, and nothing is under way.
    public var saves: Bool {
        !underWay && fields.cloneable
    }

    /// What Save Changes sends: the repositories when they were edited, the size when it was, both when it sets the channel up.
    public var change: EnvironmentChange {
        let repositories = fields.cloned.map { ChannelEnvironment.Repository(url: $0.url, path: $0.path) }
        let size = fields.spelled
        return EnvironmentChange(
            repositories: setsUp || repositories != start.cloned.map({ ChannelEnvironment.Repository(url: $0.url, path: $0.path) }) ? repositories : nil,
            computer: setsUp || fields.resources != start.resources ? EnvironmentChange.Size(cpu: size.cpu, memory: size.memory, disk: size.disk) : nil
        )
    }

    /// The tag a save sends: of theirs, once a save found the Environment changed, else of the one read.
    public var tag: String {
        (theirs ?? base).tag
    }

    /// Save Changes pressed: what to send over which tag, now under way; nil while one is, or while a path has no URL.
    public mutating func send() -> (change: EnvironmentChange, tag: String)? {
        guard saves else { return nil }
        underWay = true
        fields.sending()
        return (change, tag)
    }

    /// The save found the Environment changed since it was read: `theirs` is it read again, and the edits stay for Save Changes to
    /// send over it.
    public mutating func outdated(by theirs: ChannelEnvironment) {
        underWay = false
        self.theirs = theirs
    }

    /// The save refused: a refusal naming a field of a part sent stands under it in the server's words, and any other over the
    /// foot, a failure to reach the server said at `address`. What was typed stays.
    public mutating func refuse(_ error: SailError, at address: String) {
        underWay = false
        guard case let .refused(refusal) = error else {
            fields.refused = [error.said(at: address)]
            return
        }
        let sent = change
        var named = false
        for field in refusal.fieldErrors {
            let said = RepositoriesAndSize.Refused(said: field.message, remedy: Said.fix(refusal.remedy, otherwise: refusal.action))
            if fields.refuse(field.field, said, repositories: sent.repositories == nil ? nil : "repositories", computer: sent.computer == nil ? nil : "computer") { named = true }
        }
        if !named { fields.refused = refusal.lines }
    }

    /// Start Over: theirs, as read again, in place of the edits.
    public mutating func startOver() {
        guard let theirs else { return }
        self = Self(theirs)
    }
}
