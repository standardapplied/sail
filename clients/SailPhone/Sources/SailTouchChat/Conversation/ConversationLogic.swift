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
