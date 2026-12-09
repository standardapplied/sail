#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Synchronization
import Testing

let ada = "fde_00000000000000000000000000000001"
let bob = "fde_00000000000000000000000000000002"
let channelID = "00000000-0000-7000-8000-000000000001"
let sharedThread = "00000000-0000-7000-8000-000000000002"
let secretThread = "00000000-0000-7000-8000-000000000003"
let otherThread = "00000000-0000-7000-8000-000000000004"
let serverID = "00000000000000000000000000000001"

/// How many times the session was told to have ended.
final class SignOuts: Sendable {
    let count = Mutex(0)

    var times: Int {
        count.withLock { $0 }
    }
}

/// A folder of its own under the system's temporary one, removed when the test lets it go.
final class Folder {
    let url = FileManager.default.temporaryDirectory.appending(path: "sync-\(UUID().uuidString)")

    init() {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Every chain of the engine's work that is running, as the engine tells of them, and the chain a request is made from.
@MainActor
final class ChainWatch: ChainObserver {
    /// The number of the chain a request is made from, 0 for none: what tells two otherwise identical requests apart.
    @TaskLocal static var origin = 0

    private var alive: [Int: Chain] = [:]
    /// The test's own work that asks through the engine, each with the chain of the engine's it waits on once that has begun.
    private var launchers: [Int: Int?] = [:]

    func began(_ chain: Chain) {
        alive[chain.id] = chain
        if chain.kind == .send, let waiting = launchers.keys.sorted().last(where: { launchers[$0] == .some(nil) }) { launchers[waiting] = chain.id }
    }

    func ended(_ chain: Chain) {
        alive[chain.id] = nil
    }

    func launched(_ chain: Chain) {
        alive[chain.id] = chain
        launchers[chain.id] = .some(nil)
    }

    func finished(_ chain: Chain) {
        alive[chain.id] = nil
        launchers[chain.id] = nil
    }

    /// How many launchers wait on a chain of the engine's that is running: they cannot move until it ends.
    var blockedLaunchers: Int {
        launchers.values.filter { $0.map { alive[$0] != nil } ?? false }.count
    }

    func around<Value: Sendable>(_ chain: Chain, _ work: @MainActor () async -> Value) async -> Value {
        await Self.$origin.withValue(chain.id) { await work() }
    }

    /// How many chains can be running: the loop that keeps the stream counts only while it waits on no other of them.
    var leaves: Int {
        let kinds = alive.values.map(\.kind)
        let loopWaits = kinds.contains(.loop) && (kinds.contains(.reader) || kinds.contains(.backoff))
        return alive.count - (loopWaits ? 1 : 0)
    }

    var isReading: Bool {
        alive.values.contains { $0.kind == .reader }
    }

    /// How many reads, sends and owed reads run.
    var working: Int {
        alive.values.filter { [.read, .send, .owed].contains($0.kind) }.count
    }
}

/// True the first time it is asked, and never again: a request held once and answered after.
final class First: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        defer { taken = true }
        return !taken
    }
}

/// The engine, a copy on a file, a fake server and a clock the test moves: everything a behaviour
/// needs, nothing real.
@MainActor
final class Rig {
    let server = FakeServer()
    let clock = TestClock()
    let chains = ChainWatch()
    let folder = Folder()
    private(set) var copy: LocalCopy
    private(set) var sync: SailSync
    private(set) var statuses: [SailSync.Connection] = []
    private(set) var told: [LocalCopy.Change] = []
    let signOuts = SignOuts()
    let person: String
    private var hellos = 0

    init(person: String = ada, serving names: [String] = []) {
        self.person = person
        copy = LocalCopy.open(at: folder.url.appending(path: "copy.sqlite3"), ceiling: Ceiling(bytes: 100_000_000), person: person)
        sync = Rig.engine(copy, server, clock, signOuts, chains)
        server.replies = { [weak self] in self?.answers[Self.key(method: $0.method.rawValue, path: $0.path)].map { .answer($0) } ?? .unreachable }
        serve(names)
        watch()
    }

    /// What the server answers, by `METHOD path` with the query kept only as `before=` says a page after another.
    var answers: [String: HTTPResponse] = [:]

    /// The recorded exchanges `names` of `wire/`, answered for their route.
    func serve(_ names: [String]) {
        for name in names {
            guard let exchange = try? Exchange(name, in: "wire") else { continue }
            answers[Self.key(method: exchange.method, path: exchange.path)] = HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
        }
    }

    func answer(_ method: String, _ path: String, _ response: HTTPResponse) {
        answers[Self.key(method: method, path: path)] = response
    }

    private static func engine(_ copy: LocalCopy, _ server: FakeServer, _ clock: TestClock, _ signOuts: SignOuts, _ chains: ChainWatch) -> SailSync {
        let client = SailClient(transport: server, token: "tok", ended: { signOuts.count.withLock { $0 += 1 } })
        return SailSync(client: client, copy: copy, sleep: { try await clock.sleep($0) }, now: { clock.date }, uptime: { clock.elapsed }, observer: chains)
    }

    private func watch() {
        sync.onStatus = { [weak self] in self?.statuses.append($0) }
        sync.onChange = { [weak self] in self?.told.append($0) }
    }

    /// The copy as an app launch finds it: the file opened again, and a new engine over it.
    func relaunch() {
        sync.stop()
        copy = LocalCopy.open(at: folder.url.appending(path: "copy.sqlite3"), ceiling: Ceiling(bytes: 100_000_000), person: person)
        sync = Rig.engine(copy, server, clock, signOuts, chains)
        watch()
    }

    static func key(method: String, path: String) -> String {
        let parts = path.split(separator: "?", maxSplits: 1)
        let after = parts.count > 1 && (parts[1].contains("before=") || parts[1].contains("before_seq=")) ? "?before" : ""
        return "\(method) \(parts[0])\(after)"
    }

    /// Whether nothing of the engine can move until the test acts: every chain of work it has is waiting on something the test
    /// holds, a request held or at the fake server's door, a sleep of the test clock, or a stream with everything written to it
    /// handed over. Exact: it counts what runs, not how long it has been given.
    var isIdle: Bool {
        chains.leaves == server.blocked + clock.pending.count + server.blockedReaders + chains.blockedLaunchers
    }

    private var launched = 0

    /// Starts work of the test's own that asks of the server through the engine (a thread the person starts), as a chain of the
    /// engine's work, so that the engine is not idle while it waits at the door.
    func launch(_ work: @escaping @MainActor () async -> Void) {
        launched += 1
        let chain = Chain(id: -launched, kind: .read)
        chains.launched(chain)
        Task {
            await ChainWatch.$origin.withValue(chain.id) { await work() }
            chains.finished(chain)
        }
    }

    var isReading: Bool {
        chains.isReading
    }

    /// The longest the test lets anything take in real time: a bound a person can reason about, since nothing in a test waits on
    /// time but the machine.
    static let patience = Duration.seconds(30)

    /// Lets the engine run until it is idle: nothing of it is left running that the test does not hold.
    func settle(line: UInt = #line) async {
        let start = ContinuousClock.now
        while !isIdle {
            guard ContinuousClock.now - start < Self.patience else {
                Issue.record("the engine was still running \(Self.patience) after line \(line): chains \(chains.leaves), blocked \(server.blocked), sleeping \(clock.pending.count), \(sync.status)")
                return
            }
            await Task.yield()
        }
    }

    /// Lets the engine run until `condition` holds. When it does not and the engine is idle, nothing will make it hold: the test
    /// fails there, saying what the engine had asked, and goes on.
    @discardableResult
    func until(line: UInt = #line, _ condition: () -> Bool) async -> Bool {
        let start = ContinuousClock.now
        while !condition() {
            if isIdle {
                await Task.yield()
                guard !condition() else { return true }
                guard isIdle else { continue }
                Issue.record("the engine is idle at line \(line) and what the test waited for did not happen; \(sync.status), asked \(server.requests.map(\.path).suffix(5))")
                return false
            }
            guard ContinuousClock.now - start < Self.patience, !Task.isCancelled else {
                Issue.record("waited \(Self.patience) at line \(line) for something that did not happen; \(sync.status), chains \(chains.leaves), blocked \(server.blocked)")
                return false
            }
            await Task.yield()
        }
        return true
    }

    /// Opens a connection for the engine, as the server answers it: `hello`, then what is written.
    func connect(server id: String = serverID, cursor: Int = 0) async {
        hellos += 1
        await until { server.streams.count >= hellos }
        await deliver(Wire.hello(server: id, cursor: cursor), Wire.live(cursor: cursor))
    }

    /// Writes `chunks` to the live stream and lets the engine read each, and all it does with them, until it is idle.
    func deliver(_ chunks: [UInt8]...) async {
        for chunk in chunks { server.write(chunk) }
        await settle()
    }

    /// Lets the test's own tasks and the engine run until `condition` holds, for a test that has a task of its own running (the engine
    /// being idle then says nothing of whether that task is done). Fails after the same real time as everything else.
    func untilReached(line: UInt = #line, _ condition: () -> Bool) async {
        let start = ContinuousClock.now
        while !condition() {
            guard ContinuousClock.now - start < Self.patience, !Task.isCancelled else {
                Issue.record("waited \(Self.patience) at line \(line) for something that did not happen; \(sync.status), chains \(chains.leaves), blocked \(server.blocked)")
                return
            }
            await Task.yield()
        }
    }

    /// Until the engine is idle.
    func quiet(line: UInt = #line) async {
        await settle(line: line)
    }

    func requested(_ path: String) -> Int {
        server.requests.filter { $0.path == path }.count
    }

    var paths: [String] {
        server.requests.map(\.path)
    }
}
#endif
