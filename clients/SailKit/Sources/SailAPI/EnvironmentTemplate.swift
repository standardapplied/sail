import Foundation

/// What the server is doing with a template's open edit: starting the template (`opening`), nothing while it runs (`open`), nothing
/// while it does not (`stopped`), or the verb it runs on it.
public enum EditPhase: String, CaseIterable, Sendable {
    case opening, open, stopped, saving, discarding
    case takingOver = "taking_over"
}

/// A verb of a template's edit, as its failure names it.
public enum TemplateVerb: String, CaseIterable, Sendable {
    case edit, save, discard
    case takeOver = "take_over"
}

/// The groups of a template's build a person waits through, in the build's order.
public enum BuildGroupName: String, CaseIterable, Sendable {
    case containerCreated = "container_created"
    case toolsInstalled = "tools_installed"
    case runtimesInstalled = "runtimes_installed"
    case repositoriesCloned = "repositories_cloned"
    case servicesSetUp = "services_set_up"
    case agentsInstalled = "agents_installed"
    case ready

    /// The group as the build card says it.
    public var words: String {
        switch self {
        case .containerCreated: "Container created"
        case .toolsInstalled: "Tools installed"
        case .runtimesInstalled: "Runtimes installed"
        case .repositoriesCloned: "Repositories cloned"
        case .servicesSetUp: "Services set up"
        case .agentsInstalled: "Agents installed"
        case .ready: "Ready for sandboxes"
        }
    }
}

/// What a person asks of a channel's template: a build, or an edit opened, saved with a note of what changed, discarded, or taken
/// over from the person the Environment says is editing it. Each is answered at once with the Environment as the ask leaves it, and
/// finished by `environment.changed`.
public enum TemplateAsk: Equatable, Sendable {
    case build, edit
    case save(note: String)
    case discard
    case takeOver(from: String)

    /// What it sends beside the route.
    func body() throws(SailError) -> Data? {
        switch self {
        case .build, .edit, .discard: nil
        case let .save(note): try SailJSON.encode(TemplateSaved(note: note))
        case let .takeOver(from): try SailJSON.encode(TemplateTaken(from: from))
        }
    }

    var action: String {
        switch self {
        case .build: "build"
        case .edit: "edit"
        case .save: "save"
        case .discard: "discard"
        case .takeOver: "take-over"
        }
    }
}

/// What the app offers of a channel's template to one person now (``ChannelEnvironment/templateOffers(me:)``), each as the server
/// would take it: none is offered that the server refuses for what the Environment says.
public struct TemplateOffers: Equatable, Sendable {
    /// Build, and Build Again after a build that failed.
    public let build: Bool
    /// Edit: open an edit.
    public let edit: Bool
    /// Continue Editing: the open edit is theirs, with nothing under way on it.
    public let continueEditing: Bool
    /// Take Over: the open edit is someone else's, with nothing under way on it.
    public let takeOver: Bool

    public init(build: Bool = false, edit: Bool = false, continueEditing: Bool = false, takeOver: Bool = false) {
        self.build = build
        self.edit = edit
        self.continueEditing = continueEditing
        self.takeOver = takeOver
    }

    /// The template's terminal, Save and Discard are its editor's whenever Continue Editing is: the server decides the three alike.
    public var terminal: Bool {
        continueEditing
    }

    public var save: Bool {
        continueEditing
    }

    public var discard: Bool {
        continueEditing
    }

    public static let none = TemplateOffers()
}

extension ChannelEnvironment {
    /// What person `me` is offered of the template, from this Environment alone, as the server decides each verb (WIRE.md 4l's
    /// refusals, in their order): nothing unless they build and edit it (`may.template`, which is false while the channel is not
    /// set up), nothing while the template is not read, is unavailable, or is in a state this app does not know. Build while no
    /// edit is open, a size is set, and it is missing, failed, or stale; Edit while no edit is open, it is not building and has a
    /// version; Continue Editing, with the terminal, Save and Discard, while the edit is theirs and nothing is under way on it;
    /// Take Over while it is someone else's and nothing is under way on it.
    public func templateOffers(me: String) -> TemplateOffers {
        guard may?.template == true, setUp else { return .none }
        return TemplateOffers.of(template, sized: computer != nil, me: me)
    }
}

extension TemplateOffers {
    /// What `me`, who builds and edits it, is offered of `template`, `sized` where its size is set.
    static func of(_ template: ChannelEnvironment.Template?, sized: Bool, me: String) -> TemplateOffers {
        guard let template, case let .known(state) = template.state, state != .unavailable else { return .none }
        guard let editing = template.editing else {
            let builds = sized && (state == .missing || state == .failed || state == .ready && template.stale)
            return TemplateOffers(build: builds, edit: state != .building && template.version != nil)
        }
        return TemplateOffers(continueEditing: editing.rests && editing.by == me, takeOver: editing.rests && editing.by != me)
    }
}

/// A thread's sandbox beside its channel's template (rule 16): on the version new threads start from, or on its `own`, made
/// before `current` was saved or built.
public enum TemplateStanding: Equatable, Sendable {
    case current(String)
    case behind(own: String, current: String)
}

extension ChannelThread.Computer {
    /// Where this sandbox stands beside `environment`'s template; nil when it names no version it was made from, or the
    /// Environment, not held or with no template built, names none.
    public func standing(in environment: ChannelEnvironment?) -> TemplateStanding? {
        Self.standing(own: templateVersion, current: environment?.template?.version)
    }

    /// Where this sandbox stands beside its channel's template as the thread itself says it (`template_current`), with no
    /// Environment held: what a thread shows its owner. Nil when it names no version it was made from, or no current one (a
    /// sandbox that shares its owner's workspace, or a template the server has not read).
    public var standing: TemplateStanding? {
        Self.standing(own: templateVersion, current: templateCurrent)
    }

    private static func standing(own: String?, current: String?) -> TemplateStanding? {
        guard let own, let current else { return nil }
        return own == current ? .current(current) : .behind(own: own, current: current)
    }
}

/// A save's note of what changed, as the server takes one (`TemplateEdit.validateNote`): 1 to 200 characters once the space
/// around it is cut, none of them a control character, at least one a letter or a digit.
public enum TemplateNote {
    public enum Problem: Equatable, Sendable {
        case control, empty, tooLong, noLetterOrDigit
    }

    public static let longest = 200

    /// Why the server would refuse `note`, or nil when it takes it.
    public static func problem(of note: String) -> Problem? {
        let scalars = Array(note.unicodeScalars)
        guard !scalars.contains(where: { $0.properties.generalCategory == .control }) else { return .control }
        let cut = scalars.trimmingPrefix(while: isSpace).reversed().trimmingPrefix(while: isSpace)
        guard !cut.isEmpty else { return .empty }
        guard cut.reduce(0, { $0 + $1.utf16.count }) <= longest else { return .tooLong }
        return cut.contains(where: isLetterOrDigit) ? nil : .noLetterOrDigit
    }

    /// Whether the server cuts `scalar` from a note's ends: a space, but one that does not break.
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .spaceSeparator: !["\u{A0}", "\u{2007}", "\u{202F}"].contains(scalar)
        case .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }

    private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: true
        default: false
        }
    }
}

private struct TemplateSaved: Encodable {
    let note: String
}

private struct TemplateTaken: Encodable {
    let from: String
}

extension Endpoint where Response == ChannelEnvironment {
    /// `ask` of channel `id`'s template: answers the Environment as the ask leaves it, when it began something and when there was
    /// nothing to begin (it is building already, or the caller's own edit is open already) alike.
    public static func template(_ ask: TemplateAsk, channel id: String) throws(SailError) -> Self {
        Self(.post, Route.channel(id) + ["environment", "template"], action: ask.action, body: try ask.body())
    }
}

extension Endpoint where Response == ThreadTerminalTicket {
    /// A ticket to the terminal of channel `id`'s template, its editor's alone, shaped as a thread's: to `session`, the one held,
    /// when a reconnect names it; to a new one when `open`; else to the one the server chooses. It starts a template that stopped.
    public static func templateTerminalTicket(channel id: String, session: String? = nil, open: Bool = false) throws(SailError) -> Self {
        Self(
            .post, Route.channel(id) + ["environment", "template", "terminal"], action: "ticket",
            body: try SailJSON.encode(ThreadTicketAsked(session: session, open: open ? true : nil))
        )
    }
}
