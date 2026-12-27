import SailSession

/// A thread's row on a channel's page as it reads, apart from how it draws: the mark that leads it, its title, the one line under it
/// (none for a read thread at rest, which stands on one line), whether its title is at full weight, and what VoiceOver says of it.
///
/// The line under it says only what the row carries (WIRE.md 4zf): what an ask of the person asks and who asks it, else who waits
/// on them; the step a working agent is on and which agent, else the agent whose turn is open; for a thread unread who wrote last
/// and what; and for a routine's desk where its routine stands, unless something new was written there.
struct ChannelThreadLine: Equatable, Identifiable {
    let facts: ThreadRowFacts
    /// The group it stands in; nil where it is pinned above them, a routine's desk.
    let group: ChannelLayout.Group?
    /// Where a desk's routine stands, in words (``RoutineWords``); nil for any other thread, and where nothing of it is known.
    let routine: String?
    /// The channel it is in, where a list of many channels names it (Home); nil on its own channel's page.
    let channel: String?
    /// The line it stands on where it would have none, so a list of many channels keeps one rhythm of two lines (Home's Recent): a
    /// thread's newest line, or the channel of a thread the store does not hold.
    let otherwise: String?
    /// The person's name, whose mark leads a thread they are starting; nil where it is not known.
    let you: String?

    init(
        _ facts: ThreadRowFacts, in group: ChannelLayout.Group?, routine: String? = nil, channel: String? = nil, otherwise: String? = nil, you: String? = nil
    ) {
        self.you = you
        self.facts = facts
        self.group = group
        self.routine = routine
        self.channel = channel
        self.otherwise = otherwise
    }

    var id: String {
        facts.id
    }

    var pinned: Bool {
        group == nil
    }

    /// What leads it: its state's mark, but a desk at rest leads with the pin.
    var mark: ThreadMark {
        pinned && facts.lead == nil ? .pinned : ThreadMark(facts)
    }

    /// A desk is called by its routine's name.
    var title: String {
        pinned ? facts.desk ?? facts.row.title : facts.row.title
    }

    var strong: Bool {
        guard case .needsYou? = facts.lead else { return facts.row.new }
        return true
    }

    var detail: String? {
        own ?? otherwise
    }

    /// Its own line, as its channel's page says it.
    private var own: String? {
        switch facts.lead {
        case let .needsYou(by, words?)?, let .working(by, words?)?: return by.map { "\($0) · \(words)" } ?? words
        case let .needsYou(by, nil)?: return by.map { "\($0) is waiting on you" } ?? "Waiting on you"
        case let .working(by, nil)?: return by.map { "\($0) is working" } ?? "An agent is working"
        case nil: break
        }
        if case .starting = facts.key { return facts.row.detail }
        guard pinned else { return facts.row.new ? facts.row.detail : nil }
        let written = facts.at == nil ? nil : facts.row.detail
        return facts.row.new ? written ?? routine : routine ?? written
    }

    /// What a row on its channel's page says first on its line: it needs the person (said in flare), an agent's turn is open, or
    /// whatever else its state says (who it waits on, its channel's agents paused, its task's stage), in its own words.
    enum State: Equatable {
        case needsYou, working
        case other(String)

        var words: String {
            switch self {
            case .needsYou: "Needs you"
            case .working: "Working"
            case let .other(words): words
            }
        }
    }

    /// Its state on its channel's page; nil for a thread at rest.
    var state: State? {
        switch facts.lead {
        case .needsYou?: .needsYou
        case .working?: .working
        case nil: facts.row.status.map { State.other($0.said) }
        }
    }

    /// Who leads its row on its channel's page: whoever wrote its newest message (a person's disc, an agent's square), its words or
    /// none; a thread the person is starting, the person; a desk with no message yet, its routine's agent; nil where the members do
    /// not name the author yet (drawn neutral until they do).
    var author: PeopleRoster.Face? {
        if case .starting = facts.key { return you.map(PeopleRoster.Face.person) }
        if let last = facts.last {
            switch last.kind {
            case .person: return .person(last.name)
            case let .agent(harness): return .agent(last.name, harness: harness)
            case .companyAgent: return .companyAgent(last.name)
            case .unknown: return nil
            }
        }
        return facts.desk.map(PeopleRoster.Face.companyAgent)
    }

    /// The words of its line on its channel's page after its state, saying what the state is about: what its open ask of the person
    /// asks ("Claude Code: Tag and publish 0.84.18"), the step its working agent is on; else who wrote last and what ("Mira: Can we
    /// move this to 3 pm?": a person's first name, an agent's whole one, "You" for the person); a desk at rest where its routine
    /// stands; a thread being started what it waits on; nil where it has none, and it stands on one line.
    var pageLine: String? {
        if case .starting = facts.key { return facts.row.detail }
        switch facts.lead {
        case let .needsYou(by, words?)?, let .working(by, words?)?: return by.map { "\($0): \(words)" } ?? words
        case .needsYou?, .working?, nil: break
        }
        if pinned, facts.lead == nil, let routine, !facts.row.new || facts.last == nil { return routine }
        guard let last = facts.last, !last.words.isEmpty else { return nil }
        let who = Self.who(last)
        return who.isEmpty ? last.words : who + ": " + last.words
    }

    /// Its line on a list of many channels (Home), where no last line is read: what its state is about where the server says it,
    /// else the newest message as its row holds it ("Ada: words"), else what the row says otherwise.
    var listLine: String? {
        if let page = pageLine { return page }
        guard facts.lead != nil else { return detail }
        return facts.row.detail.isEmpty ? otherwise : facts.row.detail
    }

    /// How a row names who wrote last: "You", a person's first name, an agent's whole name; nothing while the members do not name
    /// them.
    static func who(_ last: LastLine) -> String {
        if last.you { return "You" }
        guard last.kind == .person else { return last.name }
        return last.name.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? last.name
    }

    /// Its row on its channel's page to VoiceOver, as one: its state, unread, its title, its line, its sub-threads, its time.
    var saidOnPage: String {
        let first = [state?.words, pinned ? "Pinned" : nil, facts.row.new ? "Unread" : nil].compactMap(\.self).joined(separator: ", ")
        return [first, title, pageLine ?? "", children ?? "", facts.row.time].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The sub-threads it has, in words.
    var children: String? {
        switch facts.children {
        case 0: nil
        case 1: "1 sub-thread"
        case let count: "\(count) sub-threads"
        }
    }

    /// One element's words, in the order the row reads: its state (pinned and unread among it), its title, its line, its
    /// sub-threads and its time.
    var said: String {
        let state = [facts.row.status?.said, pinned ? "Pinned" : nil, facts.row.new ? "Unread" : nil].compactMap(\.self).joined(separator: ", ")
        let place = channel.map { "in " + $0 } ?? ""
        return [state, title, detail ?? "", children ?? "", place, facts.row.time].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
