import Foundation
import SailAPI
import SailPanels

/// A member the `@` list offers: a person or an agent.
public struct MentionCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let agent: Bool

    public init(id: String, name: String, agent: Bool = false) {
        self.id = id
        self.name = name
        self.agent = agent
    }
}

/// Where the composer gets the members an `@` names: the members that match what has been typed after it, and the name a member's
/// id goes by now (to show a kept draft's mentions). Two closures, so the live session, a gallery and a test each bring their own.
///
/// The Mac's `Mentions` (`Pick`, `listing`, `candidates`) is moving into SailKit; where it lands, `MentionCandidate` is its `Pick`,
/// `candidates` is `Mentions.listed(_:typed:named:agents:)` over `Mentions.candidates(_:me:)`, and ``ComposerEditing/query`` is
/// `Mentions.typing(in:caret:)`.
public struct MentionSource: Sendable {
    public var candidates: @MainActor (String) -> [MentionCandidate]
    public var name: @MainActor (String) -> String?

    public init(candidates: @escaping @MainActor (String) -> [MentionCandidate], name: @escaping @MainActor (String) -> String?) {
        self.candidates = candidates
        self.name = name
    }

    /// Nobody to mention.
    public static let none = MentionSource(candidates: { _ in [] }, name: { _ in nil })

    /// `members`, filtered by what is typed: those whose name holds it, case and accents aside, in their order.
    public static func members(_ members: [MentionCandidate]) -> MentionSource {
        MentionSource(
            candidates: { typed in
                typed.isEmpty ? members : members.filter { $0.name.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            },
            name: { id in members.first { $0.id == id }?.name }
        )
    }
}

/// What a send hands on: the words as Markdown (a mention as its member's id, a reference as its label's words), the things they
/// refer to, each once, in the order they stand, and the words as a draft keeps them (each reference the link it is kept by), for a
/// page that keeps what was sent as its draft until the server takes it.
public struct ComposerMessage: Equatable, Sendable {
    public let markdown: String
    public let refs: [MessageRef]
    public let draft: String

    public init(markdown: String, refs: [MessageRef] = [], draft: String? = nil) {
        self.markdown = markdown
        self.refs = refs
        self.draft = draft ?? markdown
    }
}

/// What the `@` list offers below its people and agents (WIRE.md 4zg): its groups of things for what is typed and how many things
/// the words refer to already (``ReferenceListing``), the line under it while nothing is typed; told what is typed after the `@` as it
/// changes (nil, the list closed), which asks what a list needs (a search, the thread's artifacts, the company's skills); and Start
/// for a stopped computer whose files it would offer. Closures, so the live session, a gallery and a test each bring their own.
public struct ReferenceSource: Sendable {
    public var list: @MainActor (_ typed: String, _ held: Int) -> ReferenceList
    public var typing: @MainActor (String?) -> Void
    public var startComputer: @MainActor () -> Void

    public init(
        list: @escaping @MainActor (_ typed: String, _ held: Int) -> ReferenceList, typing: @escaping @MainActor (String?) -> Void = { _ in },
        startComputer: @escaping @MainActor () -> Void = {}
    ) {
        self.list = list
        self.typing = typing
        self.startComputer = startComputer
    }

    /// Nothing to refer to.
    public static let none = ReferenceSource(list: { _, _ in ReferenceList() })
}

/// The things the `@` list shows: its groups, the line under them while nothing is typed (or where typing found nothing), and whether the words already refer to as
/// many things as a message may (then no group is offered, and one line says why).
public struct ReferenceList: Equatable, Sendable {
    public var groups: [ReferenceGroup]
    public var hint: String?
    public var full: Bool
    /// What the list says where typing found no thing, drawn only where it lists no member either.
    public var nothing: String?

    public init(groups: [ReferenceGroup] = [], hint: String? = nil, full: Bool = false, nothing: String? = nil) {
        self.groups = groups
        self.hint = hint
        self.full = full
        self.nothing = nothing
    }

    /// Nothing to show.
    public var isEmpty: Bool {
        groups.isEmpty && hint == nil && !full && nothing == nil
    }

    /// The first thing offered: what a hardware Return picks where no member is listed.
    public var first: ReferenceOption? {
        groups.lazy.flatMap(\.options).first
    }
}

/// Where a thread's unsent words are kept: read when the composer opens on a thread, written as they change. Markdown, a mention
/// as its member's id, a reference as the link a draft keeps it by (``ComposerDraft``).
public struct ComposerDrafts: Sendable {
    public var load: @MainActor (String) -> String?
    public var save: @MainActor (String, String) -> Void

    public init(load: @escaping @MainActor (String) -> String?, save: @escaping @MainActor (String, String) -> Void) {
        self.load = load
        self.save = save
    }

    /// Keeps nothing.
    public static let none = ComposerDrafts(load: { _ in nil }, save: { _, _ in })
}

/// What the composer says of the thread it writes in.
public struct ComposerFacts: Equatable, Sendable {
    /// Before the person writes, in the one line the box has at rest: "Message" (``ThreadWords/compactMessage``).
    public var placeholder: String
    /// What the field is called to VoiceOver: the fuller words, who hears a plain message ("Message Claude Code, or @ someone else",
    /// ``ThreadWords``). The placeholder itself where there are none.
    public var label: String
    /// Whether the person may post at all; Send is off while not.
    public var canPost: Bool
    /// An agent's turn is open and the person may stop it: Stop stands where Send does while there are no words.
    public var canInterrupt: Bool
    /// A line above the box: why a reply is a comment, the server's refusal of the last stop.
    public var notice: String?
    /// Why Send is off where it is not for the words alone (a new thread with no channel chosen): said to VoiceOver on Send.
    public var unsendable: String?

    public init(placeholder: String, label: String? = nil, canPost: Bool = true, canInterrupt: Bool = false, notice: String? = nil, unsendable: String? = nil) {
        self.placeholder = placeholder
        self.label = label ?? placeholder
        self.canPost = canPost
        self.canInterrupt = canInterrupt
        self.notice = notice
        self.unsendable = unsendable
    }
}
