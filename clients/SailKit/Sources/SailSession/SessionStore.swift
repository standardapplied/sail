import Foundation
import SailAPI

/// What the app holds of channels, threads and messages while it runs, from the server and nothing else: the person and their
/// channels, read at launch; a channel's threads and a thread's messages, read when a screen opens them; and the one stream, which
/// keeps all of it true. Nothing is kept on disk or owed across launches. After any break in the stream it reads again what it
/// holds and replaces it with the answers.
///
/// Every piece it holds is true at a cursor, and only two things move it: a read that replaces the piece, to the read's `Seq`, and each
/// stream event applied to it, to the event's `id`. An event is applied to a piece only when its `id` is greater, so nothing is applied
/// twice; the stream opens after the cursor the person was read at, which is never above any other piece's, and the events heard while
/// a read is in flight are kept and applied to its answer, so nothing is missed. A command's answer (a post, a new thread, an answer to
/// an ask, a stop, a read mark) moves no cursor: events below its `Seq` may not have been heard yet, and each must still be applied.
/// It places the object it carries when its `Seq` is above the piece's cursor, by the object's id, and is kept as that object's: a
/// thread's, at its `Seq`, which an event at or below it, heard later, does not take back; a channel's `unread`, the only part of a
/// channel a command sets, likewise; a message, which never changes but by `message.changed`, replaced by its id.
///
/// A piece may be held at no cursor: a thread seen before, shown again at once when it is opened, and a piece whose read again after a
/// break failed, which stays as it was with its failure said. No event is applied to it and nothing is written from it, and the
/// person's own row for what it will hold stays, until its read answers. After a break, what is held stays until its own read
/// answers; only the lists no screen has open are let go, once the person is read.
@MainActor
public final class SessionStore {
    /// After `signedOut` (the server ended the sign-in) and `needsUpdate` (it speaks a newer wire) nothing more is asked.
    public enum Connection: Equatable, Sendable {
        case connecting, live, reconnecting, stopped, signedOut, needsUpdate
    }

    /// A message the person posted, or a thread they started, that the server has not answered yet, or did not take.
    public struct Outgoing: Equatable, Sendable {
        public let clientID: ClientID
        public let text: String
        public let into: Into
        public internal(set) var failed: SailError?

        public enum Into: Equatable, Sendable {
            case thread(String, when: Delivery)
            case channel(String, title: String?)
        }
    }

    /// What a change touched, so a screen redraws only what shows it: `threads` is a channel's list, its members and its pages;
    /// `spoken` alone is all an agent's words ever change, one frame about every 50 ms.
    public struct Changed: OptionSet, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let me = Self(rawValue: 1), threads = Self(rawValue: 2), thread = Self(rawValue: 4), messages = Self(rawValue: 8)
        public static let spoken = Self(rawValue: 16), connection = Self(rawValue: 32)
        static let held: Self = [.me, .threads, .thread, .messages, .spoken]
    }

    /// What a read is of, which a screen says the failure of and asks again.
    public enum Scope: Hashable, Sendable {
        case me
        case channel(String)
        case thread(String)

        var changed: Changed {
            switch self {
            case .me: .me
            case .channel: .threads
            case .thread: [.thread, .messages, .spoken]
            }
        }
    }

    /// What the agent has said so far in the open thread's turn.
    public struct Spoken: Equatable, Sendable {
        public let turnID: String
        public internal(set) var text: String
        var next: Int
    }

    public internal(set) var me: Me?
    /// The threads of each channel opened since launch, newest activity first.
    public internal(set) var threads: [String: [ChannelThread]] = [:]
    /// The members of each channel whose threads are held, those who left included.
    public internal(set) var members: [String: [Member]] = [:]
    public internal(set) var openChannel: String?
    public internal(set) var openThread: String?
    public internal(set) var thread: ChannelThread?
    /// The open thread's messages, oldest first.
    public internal(set) var messages: [ChannelMessage] = []
    /// Every post and new thread not answered yet, in the order made, whichever thread or channel shows.
    public internal(set) var pending: [Outgoing] = []
    /// The decision of each ask whose answer is on its way.
    public internal(set) var answering: [String: ChatDecision] = [:]
    /// What the server refused of an answer to an ask, by the ask's id, or of a stop of a turn, by the thread's.
    public internal(set) var refusals: [String: SailError] = [:]
    /// The first message of the open thread the person had not read when it was opened; it stays while the thread is open.
    public internal(set) var unreadFrom: Int?
    public internal(set) var spoken: Spoken?
    public internal(set) var connection = Connection.stopped
    /// The `id` of the last event heard: how far the person has seen.
    public internal(set) var cursor: Cursor?
    /// The last read of each scope that failed, until it is asked again.
    public internal(set) var failed: [Scope: SailError] = [:]

    /// Told after every change, with what it touched; empty when only the store's own work moved.
    public var onChange: @MainActor (Changed) -> Void = { _ in }
    /// A `change` or `words` frame this app could not read was skipped.
    public var onUnreadable: @MainActor (SailError) -> Void = { _ in }

    /// The seconds without a byte after which the connection is taken as lost (WIRE.md section 4).
    static let silence = Duration.seconds(45)
    /// The page a list asks for: WIRE.md's default, said as the recorded examples ask it.
    static let page = 50

    let client: SailClient
    let sleep: @Sendable (Duration) async throws -> Void
    let uptime: @Sendable () -> Duration
    var meAt: Cursor?
    var listsAt: [String: Cursor] = [:]
    /// The token of each held list's next page; none after its last.
    var next: [String: String] = [:]
    var threadAt: Cursor?
    /// The `Seq` of the command's answer that last set each thread, and each channel's `unread`, by its id.
    var answeredAt: [String: Cursor] = [:]
    /// The answer last pressed on each ask and its client id, sent again as it was when the same answer is pressed again.
    var pressed: [String: (answer: ChatAnswer, clientID: ClientID)] = [:]
    /// What was held of each thread opened before, as another was opened; the threads last opened, the oldest first, the open one last.
    var recent: [String: (thread: ChannelThread, messages: [ChannelMessage])] = [:]
    var order: [String] = []
    var heard = Duration.zero
    var failures = 0
    var generation = 0
    var reading = 0
    var kept: [Change] = []
    var asking: Set<Scope> = []
    var waiting: Task<Void, any Error>?
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var made = 0
    private var started = false

    public convenience init(client: SailClient) {
        let start = ContinuousClock.now
        self.init(client: client, sleep: { try await Task.sleep(for: $0) }, uptime: { start.duration(to: .now) })
    }

    /// With the waits and the clock handed in, as a test plays them.
    public init(client: SailClient, sleep: @escaping @Sendable (Duration) async throws -> Void, uptime: @escaping @Sendable () -> Duration) {
        self.client = client
        self.sleep = sleep
        self.uptime = uptime
    }

    /// How many tasks of the store's own are still running, a stopped one until it has ended.
    package var running: Int {
        tasks.count
    }

    /// Reads the person, then keeps the stream, until ``stop()`` or the server ends the sign-in; once, a stopped store is not started
    /// again.
    public func start() {
        guard !started else { return }
        started = true
        set(.connecting)
        spawn { [self] in await run() }
    }

    /// Ends every task of the store's, for good; an answer that comes after is not used. What is held stays.
    public func stop() {
        moveOn()
        for task in tasks.values { task.cancel() }
        set(.stopped)
    }

    /// A screen shows the channel: its threads and members are read unless they are held at a cursor.
    public func open(channel id: String) {
        openChannel = id
        onChange(.threads)
        guard listsAt[id] == nil else { return }
        fetch(.channel(id), { [self] () async throws(SailError) in try await readChannel(id) }, still: { true }) { [self] read, at in
            hold(read.0, read.1, of: id, at: at)
        }
    }

    /// A screen shows the thread: what was held of it shows at once, it and its newest messages are read, and what is held of the one
    /// open before is remembered, with the 20 opened last before it.
    public func open(thread id: String) {
        if let thread { recent[thread.id] = (thread, messages) }
        show(thread: id)
        (thread, messages) = recent[id] ?? (nil, [])
        order = order.filter { $0 != id } + [id]
        if order.count > 21 { recent[order.removeFirst()] = nil }
        onChange(Scope.thread(id).changed)
        fetch(.thread(id), { [self] () async throws(SailError) in try await readThread(id) }, still: { [self] in openThread == id }) { [self] read, at in
            hold(read.0, read.1, at: at)
        }
    }

    /// Asks again the read of `scope` that failed: the person's (the wait before the next connection is cut, or they are read
    /// again), a channel's (its first page, or the next when it holds one at a cursor) or the open thread's (the page before the
    /// oldest held when it is held at a cursor and has one, or else the thread).
    public func retry(_ scope: Scope) {
        guard failed[scope] != nil else { return }
        switch scope {
        case .me where waiting != nil: reconnectNow()
        case .me: readMe()
        case let .channel(id) where listsAt[id] != nil: more(channel: id)
        case let .channel(id): open(channel: id)
        case let .thread(id) where openThread == id && threadAt != nil && (messages.first?.seq ?? 1) > 1: older()
        case let .thread(id) where openThread == id: open(thread: id)
        case .thread: break
        }
    }

    /// The person has read the thread up to message `seq`.
    public func read(thread id: String, through seq: Int) {
        fetch(nil, { [client] () async throws(SailError) in try await client.read(try .readThread(id, through: seq)) }, still: { true }) { [self] thread, at in
            place(thread, at: at, answer: true)
        }
    }

    /// The person has read every thread of the channel up to `cursor`, the stream's as they saw it.
    public func read(channel id: String, upTo cursor: Cursor) {
        fetch(nil, { [client] () async throws(SailError) in try await client.read(try .readChannel(id, upTo: cursor)) }, still: { true }) { [self] channel, at in
            if fresh(&meAt, at, channel.id, answer: true) { place(channel) }
        }
    }

    func set(_ connection: Connection) {
        self.connection = connection
        onChange(.connection)
    }

    /// Runs `work` as a task of the store's, which ``stop()`` ends.
    func spawn(_ work: @escaping @MainActor () async -> Void) {
        made += 1
        let id = made
        tasks[id] = Task { [weak self] in
            await work()
            self?.tasks[id] = nil
            self?.onChange([])
        }
    }

    /// Asks `read` and gives its answer to `place`, unless the store moved on meanwhile (a stop, a read again of everything) or
    /// `still` no longer holds; then applies to it the events heard while it was asked. A read of a `scope` already being asked is
    /// not asked twice, and its failure is kept for the screen to say; one asked `quietly` says no failure,
    /// and leaves the scope's as it was.
    func fetch<Answer>(
        _ scope: Scope?, quietly: Bool = false, _ read: @escaping @MainActor () async throws(SailError) -> (Answer, Cursor), still: @escaping @MainActor () -> Bool,
        _ place: @escaping @MainActor (Answer, Cursor) -> Void
    ) {
        let asked = generation
        if let scope {
            guard asking.insert(scope).inserted else { return }
            if !quietly, failed.removeValue(forKey: scope) != nil { onChange(scope.changed) }
        }
        reading += 1
        spawn { [self] in
            defer {
                reading -= 1
                if reading == 0 { kept = [] }
                if let scope, asked == generation { asking.remove(scope) }
            }
            do throws(SailError) {
                let (answer, at) = try await read()
                guard asked == generation, still() else { return }
                place(answer, at)
                var changed = scope?.changed ?? .held
                for change in kept where change.id > at { changed.formUnion((try? apply(change)) ?? []) }
                onChange(changed)
            } catch {
                guard asked == generation, !ends(error), let scope, !quietly else { return }
                failed[scope] = error
                onChange(scope.changed)
            }
        }
    }

    /// Everything asked before is let go: its answers, the events kept for them, their failures, and what the server refused.
    func moveOn() {
        generation += 1
        kept = []
        answeredAt = [:]
        asking = []
        failed = [:]
        refusals = [:]
    }

    /// The threads, members and pages held of channel `id` are let go.
    func letGo(channel id: String) {
        (threads[id], members[id], next[id], listsAt[id]) = (nil, nil, nil, nil)
    }

    /// The thread `id` is the open one, and nothing of another is held.
    func show(thread id: String?) {
        openThread = id
        thread = nil
        messages = []
        unreadFrom = nil
        spoken = nil
        threadAt = nil
    }

    func readThread(_ id: String) async throws(SailError) -> ((ChannelThread, MessagePage), Cursor) {
        try await read(.thread(id), then: .messages(thread: id, limit: Self.page))
    }

    func readChannel(_ id: String) async throws(SailError) -> ((ThreadPage, MemberList), Cursor) {
        try await read(.threads(channel: id, limit: Self.page), then: .members(channel: id))
    }

    /// Two reads, true together at the older of their cursors; the second is not asked once the task is cancelled.
    private func read<First, Second>(_ first: Endpoint<First>, then second: Endpoint<Second>) async throws(SailError) -> ((First, Second), Cursor) {
        let (one, at) = try await client.read(first)
        guard !Task.isCancelled else { throw .unreachable("cancelled") }
        let (two, then) = try await client.read(second)
        return ((one, two), min(at, then))
    }

    /// A read's answer in place of what was held; the person's own rows it holds are let go.
    func hold(_ page: ThreadPage, _ list: MemberList, of channel: String, at: Cursor) {
        threads[channel] = page.threads.sorted(by: Self.newest)
        members[channel] = list.members
        next[channel] = page.next
        listsAt[channel] = at
        pending.removeAll { outgoing in page.threads.contains { $0.clientID == outgoing.clientID } }
    }

    /// As a channel's; what was pressed on each ask it says is settled is let go too.
    func hold(_ thread: ChannelThread, _ page: MessagePage, at: Cursor) {
        if threadAt == nil { unreadFrom = page.messages.map(\.seq).filter { $0 > page.lastReadSeq }.min() }
        self.thread = thread
        messages = page.messages.sorted { $0.seq < $1.seq }
        threadAt = at
        spoken = Spoken(thread.turn)
        pending.removeAll { outgoing in page.messages.contains { $0.clientID == outgoing.clientID } }
        for message in page.messages where message.ask?.answered != nil || message.ask?.withdrawn != nil { pressed[message.id] = nil }
    }

    /// An error that ends what the store can do: the sign-in ended, or the wire is newer.
    func ends(_ error: SailError) -> Bool {
        switch error {
        case .signIn(.ended): halt(.signedOut)
        case .newerThanThisApp: halt(.needsUpdate)
        default: return false
        }
        return true
    }

    private func halt(_ connection: Connection) {
        stop()
        set(connection)
    }

    static func newest(_ first: ChannelThread, _ second: ChannelThread) -> Bool {
        (first.activity ?? 0) > (second.activity ?? 0)
    }
}
