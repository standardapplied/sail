import SailSession

/// A thread's row on a channel's page as it reads, apart from how it draws: the mark that leads it, its title, the one line under it
/// (none for a read thread at rest, which stands on one line), whether its title is at full weight, and what VoiceOver says of it.
///
/// The line under it says only what the row carries: who waits on the person, the agent whose turn is open, or for a thread unread
/// and a routine's desk who wrote last and what. A list row carries no ask's words and no turn's words (WIRE.md section 2: those come
/// with a read of the thread alone), so neither is said here.
struct ChannelThreadLine: Equatable, Identifiable {
    let facts: ThreadRowFacts
    /// The group it stands in; nil where it is pinned above them, a routine's desk.
    let group: ChannelLayout.Group?

    init(_ facts: ThreadRowFacts, in group: ChannelLayout.Group?) {
        self.facts = facts
        self.group = group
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
        switch facts.lead {
        case let .needsYou(by)?: return by.map { "\($0) is waiting on you" } ?? "Waiting on you"
        case let .working(by)?: return by.map { "\($0) is working" } ?? "An agent is working"
        case nil: break
        }
        if case .starting = facts.key { return facts.row.detail }
        if pinned { return facts.at == nil ? nil : facts.row.detail }
        return facts.row.new ? facts.row.detail : nil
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
        return [state, title, detail ?? "", children ?? "", facts.row.time].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
