import Foundation
import SailAPI

/// The words the channels' screens say, each once.
public enum ChannelWords {
    /// The sheet that asks before an admin archives a channel (I20).
    public static func archiveTitle(_ name: String) -> String {
        "Archive # \(name)?"
    }

    public static let archiveBody = "It leaves everyone’s channels, with its threads, and its name is free for a new channel. This cannot be undone here."

    /// A channel's row while anyone in it has paused its agents (`channel.agents_paused`).
    public static let agentsPaused = "Agents paused"
    /// The members button's tooltip.
    public static let members = "Members"
    /// The eyebrows over a channel's people and over its agents.
    public static let people = "People", agents = "Agents"
    /// After the person's own name among a channel's members.
    public static let you = "You"
    /// A new thread in the chosen channel: the side panel's compose button, at its title's end.
    public static let newThread = "New thread"
    /// What the canvas says while the person has no channel, and its one action.
    public static let noChannels = "No channels yet", noChannelsBody = "A channel holds a team’s threads, its board and its Environment.", createAChannel = "Create a channel"
    /// The sidebar's action at its head, and the sheet it opens; the sheet's field, and its primary.
    public static let newChannel = "New channel", name = "Name", create = "Create", creating = "Creating"

    /// What a channel's name breaks of the wire's rule, said under its field.
    public static func broken(_ broken: ChannelName.Broken) -> String {
        switch broken {
        case .characters: "Lowercase letters, digits and dashes only."
        case .start: "Start with a letter or a digit."
        case .length: "At most \(ChannelName.most) characters."
        }
    }

    /// A create whose answer never came, which the server may have made, and what Create then does; its row in the sidebar.
    public static let notKnown = "Not known whether it was made.", askAgain = "Create asks again.", notConfirmed = "Not confirmed"

    /// Add People: the row at the end of a channel's members and the sheet it opens; the sheet's filter and its primary.
    public static let addPeople = "Add people", filter = "Filter", add = "Add", adding = "Adding"
    /// What Add People's list says in place of people: no one is left to add, no one matches the filter, their read failed.
    public static let everyoneHere = "Everyone is already here.", noOneMatches = "No one matches.", cantListPeople = "Sail can’t list who can be added"
    /// An add whose answer never came, which the server may have made, and what Add then does.
    public static let notKnownAdded = "Not known whether they were added.", addAsksAgain = "Add asks again."
    /// Under a refusal of an add sent again after one whose answer never came: the refusal says only that this one made nothing.
    public static let earlierNotKnown = "Not known whether an earlier try added them."
    /// What Add People's list is called to VoiceOver.
    public static let addable = "People who can be added"
    /// Add People's list while it is read, as VoiceOver hears its skeleton, and the one line a slow read adds under it.
    public static let readingPeople = "Reading who can be added", waitingForPeople = "Waiting for the server"

    /// The name that keeps the rule, offered under what it breaks.
    public static func instead(_ name: String) -> String {
        "Try \(name)."
    }

    /// An agent as it is named for the person it acts for: "Claude, for Ada".
    public static func agent(_ name: String, for person: String) -> String {
        "\(name), for \(person)"
    }
}

/// The New Channel sheet as it stands: the name typed; whether its create is under way, refused in these words (nothing was made),
/// or not known (the server may have made it); and why nothing can be created now, where nothing can (the connection's word).
/// Create is offered for a name that keeps the wire's rule, and after an outcome not known, while nothing is under way. A name that
/// breaks the rule says what it breaks under the field, and the name that would keep it; a name too long offers none. The name can be
/// edited only while nothing is under way or not known: after an outcome not known, Create asks again under the same name.
public struct NewChannelFacts: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case typing, creating, refused(String), unconfirmed
    }

    public let name: String
    public let stage: Stage
    public let closed: String?

    public init(name: String, stage: Stage = .typing, closed: String? = nil) {
        self.name = name
        self.stage = stage
        self.closed = closed
    }

    public var creates: Bool {
        closed == nil && (stage == .unconfirmed || stage != .creating && !name.isEmpty && ChannelName.broken(name) == nil)
    }

    public var editable: Bool {
        closed == nil && stage != .creating && stage != .unconfirmed
    }

    /// What is said under the field: the refusal, that the outcome is not known, else what the name breaks.
    public var error: String? {
        switch stage {
        case let .refused(words): words
        case .unconfirmed: ChannelWords.notKnown
        case .typing, .creating: ChannelName.broken(name).map(ChannelWords.broken)
        }
    }

    /// Under that: what Create does after an outcome not known, or the name that keeps the rule where one is offered.
    public var remedy: String? {
        if stage == .unconfirmed { return ChannelWords.askAgain }
        guard stage == .typing, let broken = ChannelName.broken(name), broken != .length else { return nil }
        let kept = ChannelName.kept(name)
        return kept.isEmpty || ChannelName.broken(kept) != nil ? nil : ChannelWords.instead(kept)
    }

    /// The connection's word while nothing can be created.
    public var help: String? {
        closed
    }
}

/// Add People as it stands: who can be added, as read; the filter typed; the person chosen, by their id; whether their add is under
/// way, refused in these words (that send made nothing), or not known (the server may have added them); whether an earlier send of
/// it was not known (`unsure`), which a later refusal does not settle; and why no one can be added now, where no one can (the
/// connection's word). The people are listed by name, as the person's language orders names, those of one
/// name by id; the filter keeps those whose name or handle holds it, whatever its case and accents. Add is offered for a person
/// chosen among those listed, and after an outcome not known, while nothing is under way. The filter and the choice can change only
/// while nothing is under way or not known: after an outcome not known, Add asks again for the same person.
public struct AddPeopleFacts: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case choosing, adding, refused(String), unconfirmed
    }

    /// Who can be added: being read; why they could not be read, and what a button that asks again says where asking may mend it;
    /// or read.
    public enum People: Equatable, Sendable {
        case reading
        case failed(String, again: String?)
        case read([Candidate])
    }

    /// What the list's place shows: nothing yet, rows, words in place of rows, or why they could not be read.
    public enum Place: Equatable, Sendable {
        case reading
        case rows
        case said(String)
        case failed(String, again: String?)
    }

    public let people: People
    public let filter: String
    public let chosen: String?
    public let stage: Stage
    public let unsure: Bool
    public let closed: String?

    public init(people: People, filter: String = "", chosen: String? = nil, stage: Stage = .choosing, unsure: Bool = false, closed: String? = nil) {
        self.people = people
        self.filter = filter
        self.chosen = chosen
        self.stage = stage
        self.unsure = unsure
        self.closed = closed
    }

    public var listed: [Candidate] {
        guard case let .read(people) = people else { return [] }
        let asked = filter.trimmingCharacters(in: .whitespaces)
        let kept = asked.isEmpty ? people : people.filter { person in
            [person.name, person.handle].contains { $0.range(of: asked, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return kept.sorted { first, second in
            let order = first.name.localizedStandardCompare(second.name)
            return order == .orderedSame ? first.id < second.id : order == .orderedAscending
        }
    }

    public var place: Place {
        switch people {
        case .reading: .reading
        case let .failed(why, again): .failed(why, again: again)
        case let .read(people): listed.isEmpty ? .said(people.isEmpty ? ChannelWords.everyoneHere : ChannelWords.noOneMatches) : .rows
        }
    }

    public var adds: Bool {
        closed == nil && (stage == .unconfirmed || stage != .adding && listed.contains { $0.id == chosen })
    }

    public var editable: Bool {
        closed == nil && stage != .adding && stage != .unconfirmed
    }

    /// What is said under the filter: the refusal, or that the outcome is not known.
    public var error: String? {
        switch stage {
        case let .refused(words): words
        case .unconfirmed: ChannelWords.notKnownAdded
        case .choosing, .adding: nil
        }
    }

    /// Under that: what Add does after an outcome not known; under a refusal, that an earlier send is still not known.
    public var remedy: String? {
        switch stage {
        case .unconfirmed: ChannelWords.addAsksAgain
        case .refused: unsure ? ChannelWords.earlierNotKnown : nil
        case .choosing, .adding: nil
        }
    }

    /// The connection's word while no one can be added.
    public var help: String? {
        closed
    }
}

/// A place the sidebar lists, on its row (`RowStyle.sidebar`): a channel, its `#` before its name, or a place of the app's own
/// (the Inbox, Terminals), its icon before it. While everything in it is read, its name is in the secondary ink;
/// while something is unread, and while its row is chosen or under the pointer, it is semibold in
/// full ink. At the row's end a quiet glyph (``status``): paused, where its agents are. A channel
/// the person is creating is `pending`: dimmed, and it opens nothing until the server has made it; one whose
/// outcome is not known says Not confirmed at its end.
public struct ChannelRow: Equatable, Sendable {
    public let name: String
    public let unread: Bool
    public let agentsPaused: Bool
    public let pending: Bool
    public let unconfirmed: Bool

    public init(name: String, unread: Bool = false, agentsPaused: Bool = false, pending: Bool = false, unconfirmed: Bool = false) {
        self.name = name
        self.unread = unread
        self.agentsPaused = agentsPaused
        self.pending = pending
        self.unconfirmed = unconfirmed
    }

    /// A channel as the caller sees it. One carried by an event sent to everyone has no `unread`,
    /// and the app keeps the value it holds: such a channel is never made a row of.
    public init(_ channel: Channel) {
        self.init(name: channel.name, unread: channel.unread == true, agentsPaused: channel.agentsPaused)
    }

    /// What leads a channel's name, in its row and its header.
    public static let sign = "#"

    /// Its words at the row's end: its create not confirmed, or none.
    public var note: String? {
        unconfirmed ? ChannelWords.notConfirmed : nil
    }

    /// Its glyph at the row's end and its word, said on hover and to VoiceOver: its agents paused; none while they are not.
    public var status: Status? {
        agentsPaused ? Status(.paused, said: ChannelWords.agentsPaused) : nil
    }

    /// Its words for VoiceOver: its name, and its glyph's word where it shows one.
    public var said: String {
        status.map { "\(name), \($0.said)" } ?? name
    }

    /// Its name's style: semibold while unread, or `strong` (chosen or under the pointer).
    public func style(strong: Bool) -> TextStyle<TextFace.Sans> {
        unread || strong ? .labelStrong : .label
    }

    /// Its name's ink: full while unread or `strong`, else the secondary.
    public func ink(strong: Bool, look: Look) -> Tint {
        unread || strong ? look.text : look.textSecondary
    }
}

/// A channel's members as its header counts and lists them: the people, the person themself
/// first and said to be them, then the others by name; then the agents, each for the person it
/// acts for. Those who left are neither counted nor listed. The count is of people: an agent is
/// a harness the channel offers, not someone in it.
public struct ChannelMembers: Equatable, Sendable {
    public struct Person: Equatable, Sendable {
        public let name: String
        public let you: Bool

        public init(name: String, you: Bool = false) {
            self.name = name
            self.you = you
        }
    }

    public let people: [Person]
    public let agents: [String]
    /// Whether they were read: until they are, nothing is counted.
    public let known: Bool

    public init(people: [Person], agents: [String] = [], known: Bool = true) {
        self.people = people
        self.agents = agents
        self.known = known
    }

    /// A channel's members not read yet, or whose read failed.
    public static let unknown = Self(people: [], known: false)

    /// `members` as `me` sees them, a person an agent acts for named by `name`.
    public init(_ members: [Member], me: String, name: (String) -> String) {
        let present = members.filter { !$0.left }
        let people = present.filter { $0.kind == .known(.person) }
        let others = people.filter { $0.id != me }.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.people = people.filter { $0.id == me }.map { Person(name: $0.name, you: true) } + others.map { Person(name: $0) }
        agents = present.filter { $0.kind == .known(.agent) }.map { agent in agent.forPerson.map { ChannelWords.agent(agent.name, for: name($0)) } ?? agent.name }
        known = true
    }

    public var count: Int {
        people.count
    }

    /// The count as its button says it; nothing until they are known.
    public var said: String {
        known ? String(count) : ""
    }
}

/// How the app's one stream stands, as a channel's header says it at its end: nothing while live;
/// otherwise its word, in room the header always keeps for the widest, so nothing moves as it
/// comes and goes. Reconnecting is under way, and says so with the working mark beside its word.
public enum ChannelConnection: CaseIterable, Equatable, Sendable {
    case live, reconnecting, signedOut, needsUpdate

    public var said: String? {
        switch self {
        case .live: nil
        case .reconnecting: "Reconnecting"
        case .signedOut: "Signed out"
        case .needsUpdate: "Update Sail"
        }
    }

    public var working: Bool {
        self == .reconnecting
    }
}

/// A channel's header bar's measures: the header bar's height; its words from where the threads
/// under it start their rows' content, its controls ending where their rows' do; the channel's
/// sign in a sidebar tile's slot, a row's inner gap before the name, in the bar's heading style;
/// the connection's word in the small style; its controls small, a group's gap apart and from
/// the room the connection keeps; the name never under its least.
public enum ChannelHeaderMeasure {
    public static let height = Look.Size.bar
    public static let leading = RowStyle.list.leading, trailing = RowStyle.list.trailing
    public static let sign = TilePaint.side, signGap = RowStyle.gap
    public static let title = TextStyle<TextFace.Sans>.body.weighted(.semibold), word = TextStyle<TextFace.Sans>.small
    public static let control = ButtonSize.small, gap = Look.Space.s
    /// The least the name keeps after the sign however narrow the bar: two or three letters and the
    /// ellipsis, its label's own room round them. The connection's word takes only what is left
    /// beyond it.
    public static let nameLeast = Look.Space.x3l + Look.Space.s
}
