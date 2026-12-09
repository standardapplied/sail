#if HAS_SQLITE
import Foundation

/// One task of the engine's own that was kept for something, and the number it was given.
struct Flight {
    let number: Int
    let task: Task<Void, Never>
}

/// The one place every task of the engine's own is started, so that ``SailSync/stop()`` ends them all and an observer is told
/// of each as it begins and ends.
@MainActor
final class TaskBook {
    private let observer: (any ChainObserver)?
    private var cancels: [Int: () -> Void] = [:]
    private static var started = 0

    init(observer: (any ChainObserver)?) {
        self.observer = observer
    }

    /// Starts `work`, told its number: the only thing that may clear what was kept for it.
    func spawn(_ kind: ChainKind, _ work: @escaping @MainActor (Int) async -> Void) -> Flight {
        let (task, number) = start(kind, work)
        return Flight(number: number, task: task)
    }

    /// Starts `work` and answers the task, for a task that is awaited.
    func launch<Value: Sendable>(_ kind: ChainKind, _ work: @escaping @MainActor () async -> Value) -> Task<Value, Never> {
        start(kind) { _ in await work() }.task
    }

    func cancelAll() {
        let all = cancels
        cancels = [:]
        for number in all.keys.sorted() { all[number]?() }
    }

    private func start<Value: Sendable>(_ kind: ChainKind, _ work: @escaping @MainActor (Int) async -> Value) -> (task: Task<Value, Never>, number: Int) {
        Self.started += 1
        let chain = Chain(id: Self.started, kind: kind)
        let task = Task { [self] in
            let value = if let observer { await observer.around(chain) { await work(chain.id) } } else { await work(chain.id) }
            cancels[chain.id] = nil
            observer?.ended(chain)
            return value
        }
        cancels[chain.id] = { task.cancel() }
        observer?.began(chain)
        return (task, chain.id)
    }
}

/// What a kind of task was started for, one at a time each: a read by its key, a thread's sends by its id, an owed read by what
/// it owes. Only the task that was kept may clear its own entry.
@MainActor
struct Flights<Key: Hashable> {
    private var held: [Key: Flight] = [:]

    func has(_ key: Key) -> Bool {
        held[key] != nil
    }

    var keys: [Key] {
        Array(held.keys)
    }

    mutating func keep(_ flight: Flight, for key: Key) {
        held[key] = flight
    }

    /// Clears the entry when it is still the one `number` kept; whether it was.
    @discardableResult
    mutating func finish(_ key: Key, number: Int) -> Bool {
        guard held[key]?.number == number else { return false }
        held[key] = nil
        return true
    }

    mutating func cancel(_ key: Key) {
        held[key]?.task.cancel()
        held[key] = nil
    }

    mutating func cancelAll() {
        for flight in held.values.sorted(by: { $0.number < $1.number }) { flight.task.cancel() }
        held = [:]
    }
}

/// The reads in flight, one a key, and the openings asked again while one was: an opening asked again runs once more when it ends.
@MainActor
struct ReadFlights {
    private var flights = Flights<Read>()
    private var askedAgain: Set<Read> = []
    private var changed: [String: Set<String>] = [:]

    func has(_ key: Read) -> Bool {
        flights.has(key)
    }

    func hasAny(where matches: (Read) -> Bool) -> Bool {
        flights.keys.contains(where: matches)
    }

    mutating func keep(_ flight: Flight, for key: Read) {
        flights.keep(flight, for: key)
    }

    /// Asked again while in flight: it runs once more when it ends.
    mutating func askAgainWhenDone(_ key: Read) {
        askedAgain.insert(key)
    }

    /// A thread of `channel` that the copy does not hold changed while the list of the channel was being read.
    mutating func changedMeanwhile(_ thread: String, in channel: String) {
        changed[channel, default: []].insert(thread)
    }

    func hasChanged(_ thread: String, in channel: String) -> Bool {
        changed[channel]?.contains(thread) == true
    }

    /// The read ended: clears it when it is still the one `number` kept, and says whether it was asked again meanwhile. The changes told
    /// during the lists of a channel are forgotten when its last list ends.
    mutating func finish(_ key: Read, number: Int) -> (kept: Bool, askedAgain: Bool) {
        guard flights.finish(key, number: number) else { return (false, false) }
        if let channel = key.listChannel, !flights.keys.contains(where: { $0.readsList(of: channel) }) { changed[channel] = nil }
        return (true, askedAgain.remove(key) != nil)
    }

    /// The changes told while a list of `channel` was in flight, given back to the reads that are asked again.
    mutating func remember(_ changes: [String: Set<String>]) {
        changed.merge(changes) { $0.union($1) }
    }

    /// Cancels every read, and answers their keys in a fixed order with the changes that were remembered for them.
    mutating func cancelAll() -> (reads: [Read], remembered: [String: Set<String>]) {
        let ended = (flights.keys.sorted { "\($0)" < "\($1)" }, changed)
        flights.cancelAll()
        askedAgain = []
        changed = [:]
        return ended
    }
}
#endif
