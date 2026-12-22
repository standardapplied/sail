/// What the server is told of the threads the person looks at, for the one stream that is open: the threads wanted, the ones the
/// server holds for that stream (unknown after a failed request, which the server may or may not have applied), and the one request
/// on its way. It tells only a change, one request at a time, and always the newest wish: a wish that changes while a request is out
/// is told when that request ends, whatever it ended in, never queued behind it, so no stale value is sent after a newer one. A new
/// stream holds no focus, so it is told again whatever was held. A request that fails leaves what the server holds unknown, so it is
/// asked again at once if the wish has changed since, else after a wait that grows, a few times (``waits``), until something
/// changes: the wish, or the stream.
struct FocusLine {
    /// The threads wanted, in the server's limit (``limit``).
    private(set) var wanted: [String] = []
    private var stream: String?
    private var held: [String]? = []
    private var asked: Ask?
    private var failures = 0

    struct Ask: Equatable {
        let stream: String
        let threads: [String]
    }

    /// What follows an answer.
    enum Next: Equatable {
        case nothing
        /// Ask again at once.
        case now
        /// Ask again after this long, if nothing has changed.
        case later(Duration)
    }

    /// WIRE.md section 4s: more than this is refused.
    static let limit = 8
    /// The waits before a failed request is asked again: the tries are as many.
    static let waits: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]

    /// `threads` are wanted from now on: whether that is a change.
    mutating func want(_ threads: [String]) -> Bool {
        let threads = Array(Self.distinct(threads).prefix(Self.limit))
        defer { wanted = threads }
        guard threads != wanted else { return false }
        failures = 0
        return true
    }

    /// The stream named `stream` is open, which holds no focus yet; none where the server names none.
    mutating func opened(_ stream: String?) {
        self.stream = stream
        held = []
        asked = nil
        failures = 0
    }

    /// The stream is over, with what was held of it and what was on its way.
    mutating func closed() {
        opened(nil)
    }

    /// The request to make now, if one is due: the stream is open, none is on its way, and the server may hold other than is wanted.
    mutating func due() -> Ask? {
        guard asked == nil, let stream, held != wanted else { return nil }
        let ask = Ask(stream: stream, threads: wanted)
        asked = ask
        return ask
    }

    /// `ask` was answered, or failed. An answer from a stream that is over says nothing now.
    mutating func answered(_ ask: Ask, taken: Bool, retryable: Bool = true) -> Next {
        guard asked == ask else { return .nothing }
        asked = nil
        guard taken else {
            held = nil
            if wanted != ask.threads { return .now }
            guard retryable, failures < Self.waits.count else { return .nothing }
            failures += 1
            return .later(Self.waits[failures - 1])
        }
        failures = 0
        held = ask.threads
        return held == wanted ? .nothing : .now
    }

    private static func distinct(_ threads: [String]) -> [String] {
        var seen: Set<String> = []
        return threads.filter { seen.insert($0).inserted }
    }
}
