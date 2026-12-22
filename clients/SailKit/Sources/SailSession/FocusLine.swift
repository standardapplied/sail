/// What the server is told of the threads the person looks at, for the one stream that is open: the threads wanted, the ones the
/// server holds for that stream, and the one request on its way. It tells only a change, one request at a time, and always the newest
/// wish: a wish that changes while a request is out is told when that request is answered, never queued behind it, so no stale
/// value is ever sent after a newer one. A new stream holds no focus, so it is told again whatever was held; a request that fails
/// is let go and asked again only by the next change of the wish or the next stream, never by itself.
struct FocusLine {
    /// The threads wanted, in the server's limit (``limit``).
    private(set) var wanted: [String] = []
    private var stream: String?
    private var held: [String] = []
    private var asked: Ask?

    struct Ask: Equatable {
        let stream: String
        let threads: [String]
    }

    /// WIRE.md section 4s: more than this is refused.
    static let limit = 8

    /// `threads` are wanted from now on: whether that is a change.
    mutating func want(_ threads: [String]) -> Bool {
        let threads = Array(Self.distinct(threads).prefix(Self.limit))
        defer { wanted = threads }
        return threads != wanted
    }

    /// The stream named `stream` is open, which holds no focus yet; none where the server names none.
    mutating func opened(_ stream: String?) {
        self.stream = stream
        held = []
        asked = nil
    }

    /// The stream is over, with what was held of it and what was on its way.
    mutating func closed() {
        opened(nil)
    }

    /// The request to make now, if one is due: the stream is open, none is on its way, and the server holds other than is wanted.
    mutating func due() -> Ask? {
        guard asked == nil, let stream, held != wanted else { return nil }
        let ask = Ask(stream: stream, threads: wanted)
        asked = ask
        return ask
    }

    /// `ask` was answered, or failed. An answer from a stream that is over says nothing now. Whether another request is due at once:
    /// after a taken one, not after a failed one.
    mutating func answered(_ ask: Ask, taken: Bool) -> Bool {
        guard asked == ask else { return false }
        asked = nil
        guard taken else { return false }
        held = ask.threads
        return true
    }

    private static func distinct(_ threads: [String]) -> [String] {
        var seen: Set<String> = []
        return threads.filter { seen.insert($0).inserted }
    }
}
