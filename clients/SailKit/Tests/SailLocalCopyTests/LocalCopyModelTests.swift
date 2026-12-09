#if HAS_SQLITE
import Foundation
import SailAPI
@testable import SailLocalCopy
import Testing

/// Convergence against a server the test plays from WIRE.md alone. The server holds its true state
/// at every cursor and an ordered log of events: `activity` is the id of the event that last moved a
/// thread (a thread added, a message added, someone added to a restricted thread); what the person
/// has read is what a `GET` would answer them at a cursor; a thread or channel carried by a shared
/// event has no `last_read_seq` or `unread`, one carried by a personal event has them. The copy is
/// fed the events in order (one dropped arrives as the `reset` the stream would send, followed by the
/// reads it asks for), reads answer at an older cursor than the events already heard, some copies
/// begin in memory with their file opening later (and the stream is taken up again from the cursor
/// the file reports), and when every event is heard and the late reads have come, what the copy
/// holds is what the server had: every thread of a list that is held, in the server's order, with
/// the server's lines, activity and marks (a mark the contract cannot make known may say unread, never
/// read). Then everything held is read again, and must still agree. A failure names its seed.
private let modelSeeds: [UInt64] = Array(1 ... 500)
private let channelNames = ["c1", "c2", "c3"]
private let threadNames = ["t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t9"]
private let steps = 130

private struct Splitmix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// `value` from `cursor` on.
private struct Stamped<Value> {
    let cursor: Int
    let value: Value
}

private func newest<Value>(_ history: [Stamped<Value>], at cursor: Int) -> Value? {
    history.filter { $0.cursor <= cursor }.max { $0.cursor < $1.cursor }?.value
}

private struct ServerThread {
    let channel: String
    let born: Int
    let restricted: Bool
    var joined: Int?
    var removed: Int?
    var titles: [Stamped<String>]
    var activity: [Stamped<Int>]
    var messages: [[Stamped<Int>]] = []
    var authors: [Int: String] = [:]
    var clientIDs: [Int: String] = [:]
    var reads: [Stamped<Int>] = [Stamped(cursor: 0, value: 0)]

    func visible(at cursor: Int) -> Bool {
        born <= cursor && (removed.map { cursor < $0 } ?? true) && (!restricted || (joined.map { $0 <= cursor } ?? false))
    }

    func last(at cursor: Int) -> Int {
        messages.filter { ($0.first?.cursor ?? .max) <= cursor }.count
    }

    func read(at cursor: Int) -> Int {
        newest(reads, at: cursor) ?? 0
    }

    func message(_ seq: Int, in name: String, at cursor: Int) -> ChannelMessage? {
        guard seq >= 1, seq <= messages.count, let version = newest(messages[seq - 1], at: cursor) else { return nil }
        return SailLocalCopyTests.message(seq, in: name, by: authors[seq] ?? bob, clientID: clientIDs[seq], text: "\(name).\(seq) v\(version)")
    }
}

private enum Happening {
    case channelAdded(String), channelRenamed(String), channelRead(String), channelRemoved(String)
    case member(String, String)
    case threadAdded(String, personal: Bool), threadChanged(String), threadRemoved(String), threadRead(String)
    case messageAdded(String, Int), messageChanged(String, Int)

    var channel: String? {
        switch self {
        case let .channelAdded(channel), let .channelRenamed(channel), let .channelRead(channel), let .channelRemoved(channel),
             let .member(channel, _): channel
        default: nil
        }
    }

    var thread: String? {
        switch self {
        case let .threadAdded(thread, _), let .threadChanged(thread), let .threadRemoved(thread), let .threadRead(thread),
             let .messageAdded(thread, _), let .messageChanged(thread, _): thread
        default: nil
        }
    }
}

private struct Event {
    let cursor: Int
    let what: Happening
}

private struct Server {
    var present: [String: [Stamped<Bool>]] = Dictionary(uniqueKeysWithValues: channelNames.map { ($0, [Stamped(cursor: 0, value: true)]) })
    var names: [String: [Stamped<String>]] = Dictionary(uniqueKeysWithValues: channelNames.map { ($0, [Stamped(cursor: 0, value: $0)]) })
    var left: [String: [String: [Stamped<Bool>]]] = Dictionary(uniqueKeysWithValues: channelNames.map { ($0, [ada: [Stamped(cursor: 0, value: false)], bob: [Stamped(cursor: 0, value: false)]]) })
    var joined: [String: Int] = [:]
    var threads: [String: ServerThread] = [:]
    var log: [Event] = []

    func isPresent(_ channel: String, at cursor: Int) -> Bool {
        newest(present[channel] ?? [], at: cursor) ?? false
    }

    /// What the person's `GET` of the channel would say of its unread at `cursor`.
    func unread(_ channel: String, at cursor: Int) -> Bool {
        threads.values.contains { $0.channel == channel && $0.visible(at: cursor) && $0.last(at: cursor) > $0.read(at: cursor) }
    }

    func channelObject(_ channel: String, at cursor: Int, personal: Bool) -> Channel {
        Channel(id: channel, name: newest(names[channel] ?? [], at: cursor) ?? channel, agentsPaused: false, unread: personal && unread(channel, at: cursor))
    }

    func object(_ name: String, at cursor: Int, personal: Bool) -> ChannelThread? {
        guard let truth = threads[name], truth.visible(at: cursor) else { return nil }
        let last = truth.last(at: cursor)
        let line = truth.message(last, in: name, at: cursor)
        return ChannelThread(
            id: name, channelID: truth.channel, title: newest(truth.titles, at: cursor) ?? "T", visibility: .known(truth.restricted ? .restricted : .channel),
            owner: bob, participants: [bob], last: .init(seq: last, author: line?.author ?? bob, text: line?.text ?? "", at: line?.at ?? at(0)),
            activity: newest(truth.activity, at: cursor), lastReadSeq: personal ? truth.read(at: cursor) : nil,
            computer: .init(kind: .known(.none), state: .known(.none)), createdAt: at(0)
        )
    }

    /// The channel's threads as the server orders them: most recent activity first.
    func listed(_ channel: String, at cursor: Int) -> [ChannelThread] {
        threadNames.compactMap { threads[$0]?.channel == channel ? object($0, at: cursor, personal: true) : nil }
            .sorted { ($0.activity ?? 0) > ($1.activity ?? 0) }
    }

    func members(_ channel: String, at cursor: Int) -> [Member] {
        [ada, bob].filter { $0 == ada || (joined[channel].map { $0 <= cursor } ?? false) }
            .map { Member(channelID: channel, kind: .known(.person), id: $0, name: $0, left: newest(left[channel]?[$0] ?? [], at: cursor) ?? false) }
    }
}

/// What the runs together reached, so that coverage cannot fall without a test saying so.
@MainActor
private final class Reach {
    var ties: [String: Int] = [:]
    func note(_ what: String) {
        ties[what, default: 0] += 1
    }
}

@MainActor
private final class Run {
    var random: Splitmix
    var server = Server()
    var clock = 1
    let disk: Disk
    let memoryOnly: Bool
    let reach: Reach
    let seed: UInt64
    var delivered = 0
    var played = 0
    var sent = 0
    var log: [String] = []
    var dead: [String: Int] = [:]
    var lastRead: [String: Int] = [:]
    var maxHeard = 1
    /// Reads in flight when the file opened are asked again: none older than this arrives.
    var oldestRead = 0
    /// The newest cursor a reset was heard at, and what the file that opened held of it when the stream
    /// was taken up again: events older than it cannot make a row again.
    var lastReset = 0
    var replayFloor = 0
    /// Threads the server had before the copy heard of anything: the stream never told of them.
    var older: [String] = []
    var counted = 0
    var heldByEvent: [String: Int] = [:]
    var channelByEvent: [String: Int] = [:]
    var memberByEvent: [String: Int] = [:]
    /// Threads a message or a read of was heard while the copy held no row of them.
    var heardUnheld: Set<String> = []
    /// Threads a shared change of was heard while no row was held: WIRE.md makes no row of it, so a read
    /// of the thread older than the change may bring one that has not the change.
    var unchanged: Set<String> = []

    init(seed: UInt64, reach: Reach) throws {
        random = Splitmix(state: seed)
        self.reach = reach
        self.seed = seed
        memoryOnly = seed % 5 == 0
        disk = Disk(blocked: memoryOnly)
        disk.tombstoneLimit = seed % 2 == 0 ? 3 : 50
        for name in ["t8", "t9"] { beOlder(name) }
        for channel in channelNames { channelByEvent[channel] = 1 }
        let channels = channelNames.map { server.channelObject($0, at: 1, personal: true) }
        try disk.copy.write { try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "server-1"), channels: channels, inboxOpen: 0), at: Cursor(1)) }
    }

    /// A thread the server had before the copy was started, which the stream never tells of.
    func beOlder(_ name: String) {
        clock += 1
        let channel = pick(channelNames), born = clock
        var thread = ServerThread(channel: channel, born: born, restricted: false, titles: [Stamped(cursor: born, value: "T")], activity: [Stamped(cursor: born, value: born)])
        thread.messages = [[Stamped(cursor: born, value: 0)]]
        thread.authors[1] = bob
        server.threads[name] = thread
        older.append(name)
        reach.note("a thread older than the copy's first page")
    }

    func chance(_ percent: Int) -> Bool {
        Int.random(in: 0 ..< 100, using: &random) < percent
    }

    func pick(_ names: [String]) -> String {
        names.randomElement(using: &random) ?? names[0]
    }

    func lagged() -> Int {
        max(1, oldestRead, clock - (chance(35) ? 0 : Int.random(in: 1 ... 6, using: &random)))
    }

    /// The next cursor of the server's one sequence, told to the person when `thread` is one they may see.
    func tick(_ what: Happening, tells: Bool = true) {
        clock += 1
        guard tells else { return }
        server.log.append(Event(cursor: clock, what: what))
        log.append("\(what)@\(clock)")
    }

    func alive(_ name: String) -> ServerThread? {
        server.threads[name].flatMap { $0.removed == nil && server.isPresent($0.channel, at: clock) ? $0 : nil }
    }

    func seen(_ thread: ServerThread) -> Bool {
        !thread.restricted || thread.joined != nil
    }

    func heard(_ cursor: Int) {
        maxHeard = max(maxHeard, cursor)
        if server.log.contains(where: { $0.cursor == cursor }) {
            reach.note(delivered > (server.log.firstIndex { $0.cursor == cursor } ?? 0) ? "tie: the event first" : "tie: the read first")
        }
    }
}

@MainActor
@Suite struct LocalCopyModelTests {
    private func play(_ run: Run) throws {
        run.played += 1
        switch Int.random(in: 0 ..< 33, using: &run.random) {
        case 0: addThread(run)
        case 1: removeThread(run)
        case 2, 3: append(run)
        case 4: change(run)
        case 5: rename(run)
        case 6: bump(run)
        case 7: leave(run)
        case 8: churnChannel(run)
        case 9: readOwn(run)
        case 10: readChannel(run)
        case 11: send(run)
        case 12: addRestricted(run)
        case 13, 14, 15, 16: try deliver(run)
        case 17, 18: try readList(run)
        case 31, 32: try newestOfAnOlderThread(run)
        case 19, 20: try readMessages(run)
        case 21: try readMembers(run)
        case 22: try readMe(run)
        case 23: try readThreadObject(run)
        case 24, 25: try answerChannelRead(run)
        case 26: try readJustBefore(run)
        case 28: try evict(run)
        case 29, 30: try answerWanted(run)
        case 27: if run.memoryOnly, run.chance(10) { run.disk.release() } else if !run.memoryOnly { run.disk.reopen() }
        default: try deliver(run)
        }
        try resumeIfReopened(run)
    }

    /// The copy lets go of what it holds of threads, as its ceiling makes it: not a removal, so what is
    /// read after it of them may bring them back.
    private func evict(_ run: Run) throws {
        run.reach.note("an eviction")
        try run.disk.copy.setCeiling(Ceiling(bytes: 1))
        try run.disk.copy.setCeiling(Ceiling(bytes: 100_000_000))
        run.heldByEvent = [:]
        run.lastRead = [:]
        run.heardUnheld = []
        run.unchanged = []
    }

    // MARK: the server

    private func addThread(_ run: Run) {
        let name = run.pick(threadNames), channel = run.pick(channelNames)
        guard run.server.threads[name] == nil, run.server.isPresent(channel, at: run.clock) else { return }
        let restricted = run.chance(25)
        let mine = !restricted && run.chance(30)
        run.clock += 1
        let born = run.clock
        var thread = ServerThread(channel: channel, born: born, restricted: restricted, titles: [Stamped(cursor: born, value: "T")], activity: [Stamped(cursor: born, value: born)])
        thread.messages = [[Stamped(cursor: born, value: 0)]]
        thread.authors[1] = mine ? ada : bob
        if mine { thread.clientIDs[1] = "first-\(name)"; thread.reads.append(Stamped(cursor: born, value: 1)) }
        run.server.threads[name] = thread
        guard !restricted else { return }
        run.server.log.append(Event(cursor: born, what: .threadAdded(name, personal: false)))
        run.log.append("add \(name)@\(born)")
        run.tick(.messageAdded(name, 1))
        run.server.threads[name]?.activity.append(Stamped(cursor: run.clock, value: run.clock))
    }

    private func addRestricted(_ run: Run) {
        let hidden = threadNames.filter { run.server.threads[$0].map { $0.restricted && $0.joined == nil && $0.removed == nil && run.server.isPresent($0.channel, at: run.clock) } ?? false }
        guard let name = hidden.randomElement(using: &run.random) else { return }
        run.tick(.threadAdded(name, personal: true))
        run.server.threads[name]?.joined = run.clock
        run.server.threads[name]?.activity.append(Stamped(cursor: run.clock, value: run.clock))
        run.server.threads[name]?.reads.append(Stamped(cursor: run.clock, value: 0))
    }

    private func removeThread(_ run: Run) {
        let name = run.pick(threadNames)
        guard let truth = run.alive(name), run.seen(truth) else { return }
        run.tick(.threadRemoved(name))
        run.server.threads[name]?.removed = run.clock
    }

    private func append(_ run: Run) {
        append(run, run.pick(threadNames))
    }

    private func append(_ run: Run, _ name: String) {
        guard var truth = run.alive(name) else { return }
        let tells = run.seen(truth)
        run.tick(.messageAdded(name, truth.messages.count + 1), tells: tells)
        truth.messages.append([Stamped(cursor: run.clock, value: 0)])
        truth.activity.append(Stamped(cursor: run.clock, value: run.clock))
        run.server.threads[name] = truth
    }

    private func change(_ run: Run) {
        let name = run.pick(threadNames)
        guard var truth = run.alive(name), run.seen(truth), !truth.messages.isEmpty else { return }
        let seq = Int.random(in: 1 ... truth.messages.count, using: &run.random)
        run.tick(.messageChanged(name, seq))
        truth.messages[seq - 1].append(Stamped(cursor: run.clock, value: (truth.messages[seq - 1].last?.value ?? 0) + 1))
        run.server.threads[name] = truth
    }

    private func rename(_ run: Run) {
        if run.chance(25) {
            let channel = run.pick(channelNames)
            guard run.server.isPresent(channel, at: run.clock) else { return }
            run.tick(.channelRenamed(channel))
            run.server.names[channel]?.append(Stamped(cursor: run.clock, value: "\(channel)-\(run.clock)"))
            return
        }
        let name = run.pick(threadNames)
        guard let truth = run.alive(name), run.seen(truth) else { return }
        run.tick(.threadChanged(name))
        run.server.threads[name]?.titles.append(Stamped(cursor: run.clock, value: "T\(run.clock)"))
    }

    /// Someone else is added to a restricted thread I can see: the thread moves.
    private func bump(_ run: Run) {
        let name = run.pick(threadNames)
        guard let truth = run.alive(name), run.seen(truth), truth.restricted else { return }
        run.tick(.threadChanged(name))
        run.server.threads[name]?.activity.append(Stamped(cursor: run.clock, value: run.clock))
    }

    private func leave(_ run: Run) {
        let channel = run.pick(channelNames), who = run.pick([ada, bob])
        run.tick(.member(channel, who))
        if who == bob, run.server.joined[channel] == nil {
            run.server.joined[channel] = run.clock
            return
        }
        let now = !(run.server.left[channel]?[who]?.last?.value ?? false)
        run.server.left[channel]?[who]?.append(Stamped(cursor: run.clock, value: now))
    }

    private func churnChannel(_ run: Run) {
        let channel = run.pick(channelNames)
        let present = run.server.isPresent(channel, at: run.clock)
        run.tick(present ? .channelRemoved(channel) : .channelAdded(channel))
        run.server.present[channel]?.append(Stamped(cursor: run.clock, value: !present))
        if present {
            for (name, var truth) in run.server.threads where truth.channel == channel && truth.removed == nil {
                truth.removed = run.clock
                run.server.threads[name] = truth
            }
        } else {
            run.server.names[channel]?.append(Stamped(cursor: run.clock, value: "\(channel)-back"))
        }
    }

    private func readOwn(_ run: Run) {
        let name = run.pick(threadNames)
        guard var truth = run.alive(name), run.seen(truth) else { return }
        let seq = Int.random(in: 0 ... truth.last(at: run.clock), using: &run.random)
        run.tick(.threadRead(name))
        truth.reads.append(Stamped(cursor: run.clock, value: max(truth.read(at: run.clock), seq)))
        run.server.threads[name] = truth
    }

    private func readChannel(_ run: Run) {
        let channel = run.pick(channelNames)
        guard run.server.isPresent(channel, at: run.clock) else { return }
        run.tick(.channelRead(channel))
        let cursor = run.clock
        for (name, var truth) in run.server.threads where truth.channel == channel && truth.removed == nil && run.seen(truth) {
            truth.reads.append(Stamped(cursor: cursor, value: truth.last(at: cursor)))
            run.server.threads[name] = truth
        }
    }

    private func send(_ run: Run) {
        let name = run.pick(threadNames)
        guard var truth = run.alive(name), run.seen(truth), run.disk.copy.thread(name) != nil else { return }
        run.sent += 1
        let id = "m-\(run.sent)"
        try? run.disk.copy.write { try $0.send(id, in: name, clientID: ClientID(rawValue: id), delivery: .now, at: at(run.sent)) }
        guard run.chance(75) else { return }
        run.tick(.messageAdded(name, truth.messages.count + 1))
        truth.messages.append([Stamped(cursor: run.clock, value: 0)])
        truth.authors[truth.messages.count] = ada
        truth.clientIDs[truth.messages.count] = id
        truth.activity.append(Stamped(cursor: run.clock, value: run.clock))
        truth.reads.append(Stamped(cursor: run.clock, value: truth.messages.count))
        run.server.threads[name] = truth
    }

    /// The screen reads a thread the copy wants at the top of a list: the personal object of the
    /// thread, at the cursor the server is at, which may be after events the stream has yet to deliver.
    private func answerWanted(_ run: Run) throws {
        for channel in channelNames {
            for name in run.disk.copy.wantedThreads(in: channel) {
                run.reach.note("a thread wanted, then read")
                try readThreadObject(run, name, at: run.clock)
            }
        }
    }

    private func noteWanted(_ run: Run) {
        let wanted = run.disk.told.filter { if case .threadWanted = $0 { true } else { false } }.count
        for _ in run.counted ..< wanted { run.reach.note("a thread wanted") }
        run.counted = wanted
    }

    // MARK: the stream

    private func deliver(_ run: Run) throws {
        for _ in 0 ..< Int.random(in: 1 ... 3, using: &run.random) where run.delivered < run.server.log.count {
            let event = run.server.log[run.delivered]
            run.delivered += 1
            try apply(event, in: run, dropped: run.chance(5))
            noteWanted(run)
            try resumeIfReopened(run)
            invariants(run, after: event)
        }
    }

    /// The copy's file opened after a session in memory: the stream is taken up again from the
    /// cursor the file reports.
    private func resumeIfReopened(_ run: Run) throws {
        guard run.disk.told.contains(.reopened) else { return }
        run.disk.forget()
        run.counted = 0
        run.reach.note("the file reopened")
        let earliest = run.disk.copy.earliestCursor()?.value ?? 0
        run.delivered = run.server.log.firstIndex { $0.cursor > earliest } ?? run.server.log.count
        run.heldByEvent = [:]
        run.channelByEvent = [:]
        run.memberByEvent = [:]
        run.dead = [:]
        run.lastRead = [:]
        run.heardUnheld = []
        run.unchanged = []
        run.oldestRead = run.clock
        run.replayFloor = run.lastReset
    }

    private func apply(_ event: Event, in run: Run, dropped: Bool) throws {
        let cursor = Cursor(event.cursor), copy = run.disk.copy, server = run.server
        run.heard(event.cursor)
        note(event, dropped: dropped, in: run, wasHeld: event.what.thread.map { copy.thread($0) != nil } ?? false)
        if dropped {
            run.reach.note("a dropped event")
            run.lastReset = max(run.lastReset, event.cursor)
            run.lastRead = [:]
            run.heardUnheld = []
            run.unchanged = []
            let scope: LocalCopy.Scope = run.chance(15) ? .all : event.what.thread.map { _ in .thread(event.what.thread ?? "", in: server.threads[event.what.thread ?? ""]?.channel ?? "c1") } ?? .channel(event.what.channel ?? "c1")
            if case .thread = scope, let name = event.what.thread, let channel = server.threads[name]?.channel, run.chance(40) {
                try copy.write { try $0.reset(.channel(channel), at: cursor) }
                try readMe(run, at: event.cursor)
            } else {
                try copy.write { try $0.reset(scope, at: cursor) }
                if event.what.thread == nil || scope == .all { try readMe(run, at: event.cursor) }
            }
            if case let .threadRemoved(name) = event.what { run.dead[name] = event.cursor }
            if case let .channelRemoved(channel) = event.what { markDead(run, channel, at: event.cursor) }
            return
        }
        if let name = event.what.thread, copy.thread(name) == nil {
            switch event.what {
            case .messageAdded, .messageChanged, .threadRead: run.heardUnheld.insert(name)
            default: break
            }
        }
        try copy.write { writer in
            switch event.what {
            case let .channelAdded(channel): try writer.put(server.channelObject(channel, at: event.cursor, personal: true), at: cursor)
            case let .channelRenamed(channel): try writer.putShared(server.channelObject(channel, at: event.cursor, personal: false), at: cursor)
            case let .channelRead(channel): try writer.readChannel(channel, at: cursor)
            case let .channelRemoved(channel): try writer.removeChannel(channel, at: cursor)
            case let .member(channel, who):
                if let member = server.members(channel, at: event.cursor).first(where: { $0.id == who }) { try writer.put(member, at: cursor) }
            case let .threadAdded(name, personal):
                if let object = server.object(name, at: event.cursor, personal: personal) { if personal { try writer.put(object, at: cursor) } else { try writer.putShared(object, at: cursor, as: .added) } }
            case let .threadChanged(name):
                if let object = server.object(name, at: event.cursor, personal: false) { try writer.putShared(object, at: cursor, as: .changed) }
            case let .threadRemoved(name): try writer.removeThread(name, at: cursor)
            case let .threadRead(name):
                if let object = server.object(name, at: event.cursor, personal: true) {
                    if run.chance(50) { try writer.readThread(name, through: object.lastReadSeq ?? 0, at: cursor) } else { try writer.put(object, at: cursor) }
                }
            case let .messageAdded(name, seq), let .messageChanged(name, seq):
                guard let message = server.threads[name]?.message(seq, in: name, at: event.cursor) else { break }
                if case .messageAdded = event.what { try writer.messageAdded(message, in: server.threads[name]?.channel ?? "", at: cursor) } else { try writer.messageChanged(message, in: server.threads[name]?.channel ?? "", at: cursor) }
            }
        }
        if case let .threadRemoved(name) = event.what { run.dead[name] = event.cursor; run.lastRead[name] = nil }
        if case let .channelRemoved(channel) = event.what { markDead(run, channel, at: event.cursor); run.lastRead = [:] }
    }

    private func markDead(_ run: Run, _ channel: String, at cursor: Int) {
        run.dead["channel:\(channel)"] = cursor
        for (name, truth) in run.server.threads where truth.channel == channel { run.dead[name] = cursor }
    }

    /// What an event told the copy to hold stays held while the server still has it.
    private func note(_ event: Event, dropped: Bool, in run: Run, wasHeld: Bool) {
        if dropped {
            run.heldByEvent = [:]
            run.channelByEvent = [:]
            run.memberByEvent = [:]
            return
        }
        switch event.what {
        case let .threadAdded(name, _): run.heldByEvent[name] = event.cursor
        case let .threadChanged(name):
            if wasHeld { run.heldByEvent[name] = event.cursor } else { run.unchanged.insert(name) }
        case let .threadRemoved(name): run.heldByEvent[name] = nil
        case let .channelAdded(channel): run.channelByEvent[channel] = event.cursor
        case let .channelRemoved(channel): run.channelByEvent[channel] = nil
        case let .member(channel, who): run.memberByEvent[channel + who] = event.cursor
        default: break
        }
    }

    // MARK: the reads

    private func readMe(_ run: Run) throws {
        try readMe(run, at: run.lagged())
    }

    private func readMe(_ run: Run, at cursor: Int) throws {
        run.heard(cursor)
        let channels = channelNames.filter { run.server.isPresent($0, at: cursor) }.map { run.server.channelObject($0, at: cursor, personal: true) }
        run.log.append("me@\(cursor)")
        try run.disk.copy.write { try $0.put(Me(person: .init(id: ada, name: "Ada"), server: .init(id: "server-1"), channels: channels, inboxOpen: 0), at: Cursor(cursor)) }
    }

    private func readList(_ run: Run) throws {
        let channel = run.pick(channelNames), cursor = run.lagged()
        run.heard(cursor)
        guard run.server.isPresent(channel, at: cursor) else { return }
        try readList(run, channel, at: cursor, size: Int.random(in: 1 ... 2, using: &run.random), second: run.chance(85))
    }

    /// The screen has the newest thread of a channel, and a thread the server had before the copy
    /// started, which is below it, gets a message: the stream tells it and the screen then reads it.
    private func newestOfAnOlderThread(_ run: Run) throws {
        guard let name = run.older.randomElement(using: &run.random), let truth = run.alive(name), let top = run.server.listed(truth.channel, at: run.clock).first, top.id != name else { return }
        try drain(run)
        try readList(run, truth.channel, at: run.clock, size: 1, second: false)
        append(run, name)
        try drain(run)
        if run.chance(50) { try answerWanted(run) }
    }

    private func drain(_ run: Run) throws {
        while run.delivered < run.server.log.count {
            let event = run.server.log[run.delivered]
            run.delivered += 1
            try apply(event, in: run, dropped: run.chance(5))
            try resumeIfReopened(run)
            noteWanted(run)
            invariants(run, after: event)
        }
    }

    /// The first page of a channel, a single thread long, as a screen that has just opened asks for it.
    private func readTopOfList(_ run: Run) throws {
        let channel = run.pick(channelNames), cursor = run.lagged()
        run.heard(cursor)
        guard run.server.isPresent(channel, at: cursor) else { return }
        try readList(run, channel, at: cursor, size: 1, second: false)
    }

    private func readList(_ run: Run, _ channel: String, at cursor: Int, size: Int, second: Bool) throws {
        let all = run.server.listed(channel, at: cursor)
        let first = Array(all.prefix(size))
        run.log.append("list \(channel)@\(cursor) \(first.map(\.id))")
        try run.disk.copy.write { try $0.put(channelPage(first, next: all.count > size ? "after-\(size)@\(cursor)" : nil), in: channel, after: nil, at: Cursor(cursor)) }
        guard all.count > size, second else { return }
        run.reach.note("a second page")
        try run.disk.copy.write {
            try $0.put(channelPage(Array(all.dropFirst(size).prefix(size)), next: all.count > 2 * size ? "after-\(2 * size)@\(cursor)" : nil), in: channel, after: "after-\(size)@\(cursor)", at: Cursor(cursor))
        }
    }

    private func readMessages(_ run: Run) throws {
        let name = run.pick(threadNames), cursor = run.lagged()
        run.heard(cursor)
        guard let truth = run.server.threads[name], truth.visible(at: cursor), truth.last(at: cursor) > 0 else { return }
        let count = truth.last(at: cursor)
        let lo = Int.random(in: 1 ... count, using: &run.random), hi = Int.random(in: lo ... count, using: &run.random)
        try readMessages(run, name, lo ... hi, at: cursor)
    }

    private func readMessages(_ run: Run, _ name: String, _ range: ClosedRange<Int>, at cursor: Int) throws {
        guard let truth = run.server.threads[name], truth.visible(at: cursor) else { return }
        run.log.append("page \(name).\(range.lowerBound)-\(range.upperBound)@\(cursor)")
        let messages = range.reversed().compactMap { truth.message($0, in: name, at: cursor) }
        try run.disk.copy.write { try $0.put(MessagePage(messages: messages), in: name, at: Cursor(cursor)) }
    }

    private func readMembers(_ run: Run) throws {
        let channel = run.pick(channelNames), cursor = run.lagged()
        run.heard(cursor)
        guard run.server.isPresent(channel, at: cursor) else { return }
        run.log.append("members \(channel)@\(cursor)")
        try run.disk.copy.write { try $0.put(MemberList(members: run.server.members(channel, at: cursor)), in: channel, at: Cursor(cursor)) }
    }

    private func readThreadObject(_ run: Run) throws {
        try readThreadObject(run, run.pick(threadNames), at: run.lagged())
    }

    private func readThreadObject(_ run: Run, _ name: String, at cursor: Int) throws {
        run.heard(cursor)
        guard let object = run.server.object(name, at: cursor, personal: true) else { return }
        run.log.append("thread \(name)@\(cursor)")
        try run.disk.copy.write { try $0.put(object, at: Cursor(cursor)) }
    }

    /// The answer to the person's own call to read a channel, which arrives after events past it.
    private func answerChannelRead(_ run: Run) throws {
        let reads = run.server.log.filter { if case .channelRead = $0.what { true } else { false } }
        guard let event = reads.randomElement(using: &run.random), case let .channelRead(channel) = event.what, event.cursor >= run.oldestRead else { return }
        run.heard(event.cursor)
        run.log.append("answer read \(channel)@\(event.cursor)")
        try run.disk.copy.write { try $0.readChannel(channel, at: Cursor(event.cursor)) }
    }

    /// A read made just before one of the events the stream has told, arriving after it.
    private func readJustBefore(_ run: Run) throws {
        guard let event = run.server.log.filter({ $0.cursor > 2 }).randomElement(using: &run.random) else { return }
        let cursor = event.cursor - 1
        guard cursor >= run.oldestRead else { return }
        run.heard(cursor)
        run.log.append("before \(event.what)@\(event.cursor)")
        switch event.what {
        case let .channelRead(channel) where run.server.isPresent(channel, at: cursor):
            try readList(run, channel, at: cursor, size: 3, second: true)
        case let .threadRemoved(name):
            if let channel = run.server.threads[name]?.channel, run.server.isPresent(channel, at: cursor) { try readList(run, channel, at: cursor, size: 1, second: false) }
            if let object = run.server.object(name, at: cursor, personal: true) { try run.disk.copy.write { try $0.put(object, at: Cursor(cursor)) } }
        case let .threadChanged(name), let .threadRead(name):
            if let object = run.server.object(name, at: cursor, personal: true) { try run.disk.copy.write { try $0.put(object, at: Cursor(cursor)) } }
        case let .messageChanged(name, seq), let .messageAdded(name, seq):
            try readMessages(run, name, max(1, seq - 1) ... seq, at: cursor)
        case let .channelRemoved(channel) where run.server.isPresent(channel, at: cursor):
            try readMe(run, at: cursor)
        default: break
        }
    }

    // MARK: what must hold

    private func invariants(_ run: Run, after event: Event) {
        let context = "seed \(run.seed), after \(event.what)@\(event.cursor); \(run.log.suffix(4).joined(separator: "; "))"
        for name in threadNames {
            let held = run.disk.copy.thread(name)
            if let removed = run.dead[name], let held { #expect(held.cursor.value > removed, "\(name) removed at \(removed) but held at \(held.cursor.value); \(context)") }
            if let row = held?.value {
                #expect((row.lastReadSeq ?? 0) >= (run.lastRead[name] ?? 0), "\(name) read mark went back; \(context)")
                run.lastRead[name] = row.lastReadSeq ?? 0
            } else {
                run.lastRead[name] = nil
            }
            let seqs = run.disk.copy.messages(in: name, limit: 10_000).map(\.seq)
            #expect(seqs == (seqs.first.map { Array($0 ... ($0 + seqs.count - 1)) } ?? []), "\(name) range has a hole; \(context)")
        }
        for channel in channelNames {
            if let removed = run.dead["channel:\(channel)"], let held = run.disk.copy.channel(channel) {
                #expect(held.cursor.value > removed, "\(channel) removed at \(removed) but held at \(held.cursor.value); \(context)")
            }
        }
        completeness(run, context: context)
    }

    private func completeness(_ run: Run, context: String) {
        let forgotten = (try? run.disk.copy.database.first("SELECT COALESCE(MAX(cursor), 0) FROM gone WHERE kind LIKE '%forgotten'") { $0.int(0) }) ?? 0
        for (name, since) in run.heldByEvent where since > max(forgotten, run.replayFloor) {
            guard let truth = run.server.threads[name], truth.born <= since, truth.removed.map({ $0 > run.maxHeard }) ?? true else { continue }
            #expect(run.disk.copy.thread(name) != nil, "\(name) told at \(since) and still on the server, but not held; \(context)")
        }
        for (channel, since) in run.channelByEvent where since > max(forgotten, run.replayFloor) {
            guard (run.server.present[channel] ?? []).filter({ $0.cursor > since && $0.cursor <= run.maxHeard }).allSatisfy(\.value) else { continue }
            #expect(run.disk.copy.channel(channel) != nil, "\(channel) told at \(since) and still on the server, but not held; \(context)")
        }
        for (key, since) in run.memberByEvent {
            let channel = String(key.prefix(2)), who = String(key.dropFirst(2))
            guard let members = run.disk.copy.members(of: channel)?.value else { continue }
            #expect(members.contains { $0.id == who }, "\(who) told at \(since) in \(channel) but not held; \(context)")
        }
    }

    /// Agreement at `n`. With `exact`, every mark the copy holds is the server's; without, a mark the
    /// contract cannot make known may say unread where the server says read, never the other way.
    private func agree(_ run: Run, at n: Int, exact: Bool, context: String) {
        for channel in channelNames {
            guard let held = run.disk.copy.channel(channel)?.value else { continue }
            #expect(run.server.isPresent(channel, at: n), "\(channel) held but gone; \(context)")
            let wanted = run.server.channelObject(channel, at: n, personal: true)
            #expect(held.name == wanted.name && held.agentsPaused == wanted.agentsPaused, "\(channel) object held \(held) wanted \(wanted); \(context)")
            if exact { #expect(held.unread == wanted.unread, "\(channel) unread held \(held.unread) wanted \(wanted.unread); \(context)") }
            if let members = run.disk.copy.members(of: channel)?.value {
                #expect(members.map { "\($0.id) \($0.left)" }.sorted() == run.server.members(channel, at: n).map { "\($0.id) \($0.left)" }.sorted(), "\(channel) members; \(context)")
            }
            if let list = run.disk.copy.threads(in: channel) {
                let ids = list.threads.map(\.id), truth = run.server.listed(channel, at: n).map(\.id)
                #expect(ids == Array(truth.prefix(ids.count)), "\(channel) list \(ids) is not the head of the server's \(truth); \(context)")
                if list.next == nil { #expect(ids.count == truth.count, "\(channel) list \(ids) reaches its end but the server has \(truth); \(context)") }
            }
        }
        for name in threadNames {
            guard let held = run.disk.copy.thread(name)?.value else { continue }
            guard let truth = run.server.threads[name], truth.visible(at: n), let wanted = run.server.object(name, at: n, personal: true) else {
                Issue.record("\(name) held but gone; \(context)")
                continue
            }
            let behind = !exact && run.unchanged.contains(name)
            #expect(behind || (held.title == wanted.title && held.activity == wanted.activity) ? held.last == wanted.last && held.channelID == wanted.channelID : false, "\(name) object held (\(held.title), \(held.last.seq), \(String(describing: held.activity))) wanted (\(wanted.title), \(wanted.last.seq), \(String(describing: wanted.activity))); \(context)")
            if wanted.isUnread { #expect(held.isUnread, "\(name) is unread on the server and read here; \(context)") }
            let laid = run.heardUnheld.contains(name) && run.disk.tombstoneLimit > 3
            if laid { run.reach.note("a row laid from what was heard") }
            if exact || laid || run.disk.copy.readIsKnown(thread: name) { #expect(held.lastReadSeq == wanted.lastReadSeq, "\(name) read \(held.lastReadSeq) wanted \(wanted.lastReadSeq); \(context)") }
            let found = run.disk.copy.messages(in: name, limit: 10_000)
            #expect(found.map { "\($0.seq) \($0.text ?? "") \($0.author)" } == found.compactMap { truth.message($0.seq, in: name, at: n) }.map { "\($0.seq) \($0.text ?? "") \($0.author)" }, "\(name) messages; \(context)")
            for pending in run.disk.copy.pending(in: name) { #expect(pending.notSent == nil || run.dead[name] != nil, "\(name) pending; \(context)") }
        }
    }

    /// Everything the copy holds is read again, at the last cursor, as a person's screens would.
    private func readAgain(_ run: Run, at n: Int) throws {
        try readMe(run, at: n)
        for channel in channelNames where run.disk.copy.channel(channel) != nil && run.server.isPresent(channel, at: n) {
            if run.disk.copy.threads(in: channel) != nil { try readList(run, channel, at: n, size: 100, second: false) }
            if run.disk.copy.members(of: channel) != nil { try run.disk.copy.write { try $0.put(MemberList(members: run.server.members(channel, at: n)), in: channel, at: Cursor(n)) } }
        }
        for name in threadNames where run.disk.copy.thread(name) != nil {
            guard let truth = run.server.threads[name], truth.visible(at: n) else { continue }
            if let object = run.server.object(name, at: n, personal: true) { try run.disk.copy.write { try $0.put(object, at: Cursor(n)) } }
            if let range = run.disk.copy.held(in: name)?.value, truth.last(at: n) >= range.lo {
                try readMessages(run, name, range.lo ... max(range.hi, min(truth.last(at: n), range.hi)), at: n)
            }
        }
    }

    /// Every event is heard, the stream taken up again if the file opened, and then reads made long
    /// ago arrive: nothing they say may undo what the stream said.
    private func converge(_ run: Run, seed: UInt64) throws {
        if run.memoryOnly { run.disk.release() }
        for _ in 0 ..< 3 {
            while run.delivered < run.server.log.count {
                let event = run.server.log[run.delivered]
                run.delivered += 1
                try apply(event, in: run, dropped: run.chance(5))
                try resumeIfReopened(run)
                invariants(run, after: event)
            }
            try run.disk.copy.write { _ in }
            try resumeIfReopened(run)
        }
        for event in run.server.log where event.cursor - 1 >= run.oldestRead {
            guard case let .threadRemoved(name) = event.what, let channel = run.server.threads[name]?.channel, run.server.isPresent(channel, at: event.cursor - 1) else { continue }
            try readList(run, channel, at: event.cursor - 1, size: 1, second: false)
        }
        for _ in 0 ..< 10 {
            switch Int.random(in: 0 ..< 8, using: &run.random) {
            case 0, 1: try readList(run)
            case 2, 3: try readMessages(run)
            case 4: try readThreadObject(run)
            case 5: try answerChannelRead(run)
            case 6: try readJustBefore(run)
            default: try readMembers(run)
            }
        }
        let n = run.clock
        for channel in channelNames {
            let wanted = run.disk.copy.wantedThreads(in: channel), ids = run.disk.copy.threads(in: channel)?.threads.map(\.id) ?? []
            guard !wanted.isEmpty else { continue }
            let truth = run.server.listed(channel, at: n).map(\.id)
            #expect(wanted + ids == Array(truth.prefix(wanted.count + ids.count)), "\(channel) list \(ids) with \(wanted) wanted is not the head of the server's \(truth); seed \(seed)")
        }
        try answerWanted(run)
        agree(run, at: n, exact: false, context: "seed \(seed), settled at \(n): \(run.log.suffix(6).joined(separator: "; "))")
        try readAgain(run, at: n)
        agree(run, at: n, exact: true, context: "seed \(seed), read again at \(n): \(run.log.suffix(6).joined(separator: "; "))")
    }

    @Test func whatTheCopyHoldsIsWhatTheServerHadOnceEveryEventIsHeardAndWhatIsHeldIsReadAgain() throws {
        let reach = Reach()
        for seed in modelSeeds {
            let run = try Run(seed: seed, reach: reach)
            if run.memoryOnly { reach.note("a copy that began in memory") }
            for _ in 0 ..< steps { try play(run) }
            try converge(run, seed: seed)
        }
        print("LocalCopyModelTests ran \(modelSeeds.count) seeds")
        print("MODEL reach: \(reach.ties.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        for (what, least) in [
            ("tie: the read first", 2000), ("tie: the event first", 10000), ("a second page", 80), ("a copy that began in memory", 100),
            ("the file reopened", 60), ("a dropped event", 300), ("a row laid from what was heard", 20),
            ("a thread older than the copy's first page", 100), ("a thread wanted", 100), ("a thread wanted, then read", 40),
        ] {
            #expect(reach.ties[what, default: 0] >= least, "\(what) reached \(reach.ties[what, default: 0]) times, fewer than \(least)")
        }
    }
}
#endif
