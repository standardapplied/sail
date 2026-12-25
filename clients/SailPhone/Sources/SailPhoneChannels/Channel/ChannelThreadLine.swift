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

    init(_ facts: ThreadRowFacts, in group: ChannelLayout.Group?, routine: String? = nil, channel: String? = nil, otherwise: String? = nil) {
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
