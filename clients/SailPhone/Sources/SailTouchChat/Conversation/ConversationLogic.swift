import SailSession

/// How many lines arrived at the end, for the jump button: the pure rule.
public enum Arrival {
    /// The lines that came after `old`, the last line there was: those standing after it in `keys`. Where `old` is no longer there
    /// the line was replaced, not followed: the person's own pending post taking the server's id (a line of theirs: nothing came), or
    /// any other line replaced by one (one came). Never the whole thread.
    public static func count(afterLast old: ThreadLine.Key?, in keys: [ThreadLine.Key]) -> Int {
        guard let old else { return keys.count }
        if let index = keys.firstIndex(of: old) { return keys.count - index - 1 }
        if case .mine = old { return 0 }
        return min(1, keys.count)
    }
}

/// How a conversation first shows: the pure rule. A list does not open at its end by itself, so it stays unseen until it is laid
/// out and, where it opens at its newest line, has been taken to it; each measure of its scroll until then says what is done next.
/// Nothing waits on a clock: one with no rows, or one opened at its first line, shows as it is laid out, and any other as soon as
/// the scroll that takes it to its end has been made. What a list first measures of its rows is a guess (a few tall messages are
/// guessed to fit a room they do not), so how far it says it is from its end decides nothing: with rows it is always taken there.
public enum FirstStand: Equatable, Sendable {
    /// Not laid out yet: nothing to do.
    case wait
    /// Laid out: it is taken to its end, still unseen, and shown once that is done.
    case toEnd
    /// It stands where it opens: it shows.
    case show

    /// `room` is the view's height and `content` its rows' (`rows`, whether it has any to lay out); `latest` whether it opens at
    /// its newest line.
    public static func next(room: Double, content: Double, rows: Bool, latest: Bool) -> FirstStand {
        guard room > 0, content > 0 || !rows else { return .wait }
        return latest && rows ? .toEnd : .show
    }
}

/// Whether a conversation opened at its end is taken there again: the pure rule. Its first scroll is made against heights a list
/// guessed, and lands short once its rows take their own; so while it follows its end and stands still, each measure that finds it
/// further than the slack from its end takes it there again, seen or not yet. It holds until the person acts on the conversation
/// (a scroll, a fold opened), after which where it stands is theirs: a fold opened under a finger is never pulled to its foot.
public struct OpeningPin: Equatable, Sendable {
    public private(set) var holds = true

    public init() {}

    /// The person scrolled the conversation or opened a fold in it.
    public mutating func personActed() {
        holds = false
    }

    /// Whether to scroll to the end now: `following` whether it follows its end, `distance` how far its foot is above it, `idle`
    /// whether nothing is scrolling it (a finger, a fling, a scroll of the code's under way).
    public func repins(following: Bool, distance: Double, idle: Bool) -> Bool {
        holds && following && idle && distance > ScrollPin.slack
    }
}

/// Whether older lines have been asked for, so that reaching the top asks once: the pure rule behind the spinner at the top. It asks
/// once the conversation is open, not again while that ask is out, and again only when lines came in (it was answered) or the person
/// pressed Try again after it failed.
public struct OlderLoad: Equatable, Sendable {
    public private(set) var asked = false

    public init() {}

    /// Whether to ask now.
    public mutating func ask(opened: Bool) -> Bool {
        guard opened, !asked else { return false }
        asked = true
        return true
    }

    /// Older lines came in: the next top asks again.
    public mutating func answered() {
        asked = false
    }

    /// Try again, after a failure: the next ask goes out.
    public mutating func retry() {
        asked = false
    }
}
