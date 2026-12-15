import Foundation
import SailAPI
@testable import SailSession
import Testing

/// The differential check's run: random valid operations by Ada's and Bob's apps (post now or after the step, start a thread, read
/// a thread or a channel, open and close channels and threads, older messages, the next page of threads, a dropped connection, open
/// a channel's board and write its tasks: put on, move, wait on, claim, take over, release, take off), by their other devices and by
/// Carol over plain HTTP (post, start, read, a channel made, a person added, a task's write), chosen by a seeded
/// generator; at quiet points each app's store is set beside the server's view of its person. The first difference ends the run,
/// said with the seed, every operation since the last quiet point and both sides: none is tolerated. The same seed asks the same
/// operations; the network's timing, which the run does not hold, may still order their answers otherwise.
@MainActor
final class LiveRun {
    private let world: LiveWorld
    private var random: SplitMix
    private let seed: UInt64
    /// The run's channels and who of Ada (a), Bob (b) and Carol (c) is in each.
    private var channels: [String: Set<Character>] = [:]
    /// Every thread of the run's channels, by its channel.
    private var threads: [String: String] = [:]
    private var since: [String] = []
    private var done: [String: Int] = [:]
    private var quiets = 0

    init(_ world: LiveWorld, seed: UInt64) async throws {
        self.world = world
        self.seed = seed
        random = SplitMix(seed)
        for (maker, other) in [(world.aDevice, world.ids.b), (world.bDevice, world.ids.a)] {
            let channel = try await maker.createChannel(Live.name("random")).id
            _ = try await maker.add(other, to: channel)
            channels[channel] = ["a", "b"]
            threads[try await maker.startThread(in: channel, text: "the first thread", title: "first").id] = channel
        }
    }

    var summary: String {
        """
        \(quiets) quiet points matched the server exactly (requests answered 429 and asked again: Ada's app \(world.a.transport.limited), Bob's \(world.b.transport.limited)); operations done: \(done.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        """
    }

    func go(_ operations: Int) async throws {
        var nextQuiet = Int.random(in: 6 ... 25, using: &random)
        for index in 1 ... operations {
            try await step(index)
            if index == nextQuiet || index == operations {
                try await check(at: index)
                nextQuiet = index + Int.random(in: 6 ... 25, using: &random)
            }
        }
    }

    private func check(at index: Int) async throws {
        for app in world.apps where app.store.connection == .reconnecting { app.store.reconnectNow() }
        try await world.quiet()
        quiets += 1
        for app in world.apps {
            let found = try await world.differences(app)
            guard found.isEmpty else {
                let said = """
                SessionLiveTests: MISMATCH at operation \(index), seed \(seed), quiet point \(quiets): \(app.name)'s store differs from the server.
                The operations since the last quiet point:
                \(since.joined(separator: "\n"))
                The differences:
                \(LiveView.summary(found))
                What \(app.name)'s store holds of each thread named:
                \(held(app, named: found))
                """
                print(said)
                Issue.record(Comment(rawValue: said))
                throw LiveStuck(description: "the differential run stopped at its first mismatch (seed \(seed))")
            }
        }
        since = []
    }

    /// The store's own rows of the threads `lines` name, whole, for a mismatch to show.
    private func held(_ app: LiveApp, named lines: [String]) -> String {
        let ids = Set(lines.compactMap { $0.firstMatch(of: /thread ([0-9a-f]{8}-[0-9a-f-]{27})/).map { String($0.1) } })
        let rows = app.store.threads.values.flatMap(\.self).filter { ids.contains($0.id) } + [app.store.thread].compactMap(\.self).filter { ids.contains($0.id) }
        return rows.map { "\($0)" }.joined(separator: "\n")
    }

    private func step(_ index: Int) async throws {
        learn()
        let app = Bool.random(using: &random) ? world.a : world.b
        let roll = Int.random(in: 0 ..< 100, using: &random)
        let said: String
        switch roll {
        case 0 ..< 22: said = post(app)
        case 22 ..< 28: said = start(app)
        case 28 ..< 38: said = openThread(app)
        case 38 ..< 43: said = openChannel(app)
        case 43 ..< 46: said = close(app)
        case 46 ..< 53: said = readThread(app)
        case 53 ..< 57: said = readChannel(app)
        case 57 ..< 60: said = older(app)
        case 60 ..< 62: said = more(app)
        case 62 ..< 64: said = try await drop(app)
        case 64 ..< 76: said = try await device(app)
        case 76 ..< 86: said = try await carol()
        case 86 ..< 89: said = try await join()
        case 89 ..< 95: said = board(app)
        case 95 ..< 98: said = try await task(app)
        default: said = try await settle(app)
        }
        let name = said.split(separator: " ").drop { ["Ada", "Bob", "Ada's", "Bob's"].contains($0) }.prefix { !$0.allSatisfy(\.isNumber) }.prefix(2)
            .joined(separator: " ")
        done[name, default: 0] += 1
        since.append("#\(index) \(said)")
        if roll < 64 || (89 ..< 95).contains(roll), Int.random(in: 0 ..< 10, using: &random) < 6 { try await app.until("settle after #\(index)") { app.settled } }
    }

    /// The threads the apps started join those of the run, for the devices and Carol to write in too.
    private func learn() {
        for app in world.apps {
            for (channel, list) in app.store.threads where channels[channel] != nil {
                for thread in list { threads[thread.id] = channel }
            }
        }
    }

    private func letter(_ app: LiveApp) -> Character {
        app === world.a ? "a" : "b"
    }

    private func pick<Element>(_ elements: [Element]) -> Element? {
        elements.isEmpty ? nil : elements[Int.random(in: 0 ..< elements.count, using: &random)]
    }

    /// A text of a few words, or now and then one past the 280 characters of a preview, with characters of more than one scalar.
    private func text() -> String {
        let words = ["sail", "harbour", "knot", "tide", "über", "naïve", "e\u{301}cole", "👩‍👩‍👧", "🇳🇴", "한국어", "mast", "keel"]
        let count = Int.random(in: 0 ..< 20, using: &random) == 0 ? Int.random(in: 60 ... 120, using: &random) : Int.random(in: 1 ... 8, using: &random)
        return (0 ..< count).compactMap { _ in pick(words) }.joined(separator: " ")
    }

    private func short(_ id: String?) -> String {
        id.map { String($0.suffix(6)) } ?? "none"
    }

    private func post(_ app: LiveApp) -> String {
        guard app.store.writable else { return openThread(app) }
        let when: Delivery = Bool.random(using: &random) ? .now : .afterThisStep
        let words = text()
        let id = app.store.post(words, when: when)
        return "\(app.name) post \(words.count) chars in \(short(app.store.openThread)) \(when) as \(short(id?.rawValue))"
    }

    private func start(_ app: LiveApp) -> String {
        guard let channel = app.store.openChannel, channels[channel] != nil else { return openChannel(app) }
        let title = Bool.random(using: &random) ? "t\(Int.random(in: 0 ..< 1000, using: &random))" : nil
        let id = app.store.startThread(in: channel, text: text(), title: title)
        return "\(app.name) start thread in \(short(channel)) as \(short(id?.rawValue))"
    }

    private func openThread(_ app: LiveApp) -> String {
        guard let channel = app.store.openChannel, let thread = pick(app.store.threads[channel] ?? []) else { return openChannel(app) }
        app.store.open(thread: thread.id)
        return "\(app.name) open thread \(short(thread.id))"
    }

    private func openChannel(_ app: LiveApp) -> String {
        let mine = channels.filter { $0.value.contains(letter(app)) }.keys.sorted()
        guard let channel = pick(mine) else { return "\(app.name) open nothing" }
        app.store.open(channel: channel)
        return "\(app.name) open channel \(short(channel))"
    }

    private func close(_ app: LiveApp) -> String {
        app.store.closeThread()
        return "\(app.name) close thread"
    }

    private func readThread(_ app: LiveApp) -> String {
        guard let id = app.store.openThread, let last = app.store.thread?.last.seq else { return openThread(app) }
        let seq = Int.random(in: 0 ..< 4, using: &random) == 0 ? Int.random(in: 1 ... last, using: &random) : last
        app.store.read(thread: id, through: seq)
        return "\(app.name) read thread \(short(id)) through \(seq) of \(last)"
    }

    private func readChannel(_ app: LiveApp) -> String {
        guard let channel = app.store.openChannel, let cursor = app.store.cursor else { return openChannel(app) }
        app.store.read(channel: channel, upTo: cursor)
        return "\(app.name) read channel \(short(channel)) up to \(cursor.value)"
    }

    private func older(_ app: LiveApp) -> String {
        app.store.older()
        return "\(app.name) older messages of \(short(app.store.openThread)) from \(app.store.messages.first?.seq ?? 0)"
    }

    private func more(_ app: LiveApp) -> String {
        guard let channel = app.store.openChannel else { return openChannel(app) }
        app.store.more(channel: channel)
        return "\(app.name) more threads of \(short(channel)) past \(app.store.threads[channel]?.count ?? 0)"
    }

    /// The app opens its channel's board, or writes a task of a thread it lists there: each write one the server may refuse in
    /// words, which the run lets go.
    private func board(_ app: LiveApp) -> String {
        guard let channel = app.store.openChannel, channels[channel] != nil else { return openChannel(app) }
        guard app.store.board?.scope == .channel(channel) else {
            app.store.open(board: .channel(channel))
            return "\(app.name) open board of \(short(channel))"
        }
        for (id, write) in app.store.taskWrites where write.failed != nil { app.store.discard(task: id) }
        guard let thread = pick(app.store.threads[channel] ?? []) else { return "\(app.name) board has no thread" }
        let id = thread.id
        let cards = app.store.board?.cards.map(\.thread.id) ?? []
        switch Int.random(in: 0 ..< 9, using: &random) {
        case 0: app.store.change(task: id, TaskChange())
        case 8:
            app.store.moreCards()
            return "\(app.name) more cards of \(short(channel)) past \(cards.count)"
        case 1: app.store.claim(task: id)
        case 2: app.store.release(task: id)
        case 3: app.store.takeOver(task: id)
        case 4: app.store.takeOff(task: id)
        case 5: app.store.change(task: id, TaskChange(needs: Bool.random(using: &random) ? app.person : ChannelThread.BoardTask.nobody))
        case 6: app.store.change(task: id, TaskChange(waitsFor: pick(cards.filter { $0 != id }).map { [$0] } ?? []))
        default: app.store.change(task: id, TaskChange(stage: pick([.ready, .inReview, .done, .dropped])))
        }
        return "\(app.name) board write on \(short(id)): \(app.store.taskWrites[id].map { "\($0.kind)" } ?? "none")"
    }

    /// The person's other device writes a task of a thread of a channel they are in, as another app would: refusals are the server's.
    private func task(_ app: LiveApp) async throws -> String {
        let device = app === world.a ? world.aDevice : world.bDevice
        let mine = threads.filter { channels[$0.value]?.contains(letter(app)) == true }.keys.sorted()
        guard let thread = pick(mine) else { return "\(app.name)'s device has no task" }
        let kind = Int.random(in: 0 ..< 4, using: &random), stage = pick([TaskStage.ready, .inReview, .done])
        let said: String
        do throws(SailError) {
            said = try await write(kind, on: thread, stage: stage, by: device)
        } catch {
            guard case let .refused(refusal) = error else { throw error }
            said = "refused: \(refusal.message)"
        }
        return "\(app.name)'s device task \(short(thread)) \(said)"
    }

    /// The device's write `kind` of thread `thread`'s task: put it on the board, claim it, move it to `stage`, or take it off.
    private func write(_ kind: Int, on thread: String, stage: TaskStage?, by device: LiveDevice) async throws(SailError) -> String {
        switch kind {
        case 0: "put \(try await device.client.send(try .changeTask(thread, TaskChange())).task?.stage.rawValue ?? "none")"
        case 1: "claim \(try await device.client.send(try .claimTask(thread, clientID: ClientID())).task?.stage.rawValue ?? "none")"
        case 2: "move to \(stage?.rawValue ?? "none"): \(try await device.client.send(try .changeTask(thread, TaskChange(stage: stage))).task?.stage.rawValue ?? "none")"
        default: "take off: \(try await device.client.send(.removeTask(thread)).task == nil)"
        }
    }

    private func drop(_ app: LiveApp) async throws -> String {
        guard app.store.connection == .live else { return "\(app.name) drop skipped (\(app.store.connection))" }
        let cut = app.transport.cut()
        try await app.until("lose the cut stream") { app.store.connection == .reconnecting }
        let now = Bool.random(using: &random)
        if now { app.store.reconnectNow() }
        return "\(app.name) drop the connection (\(cut) cut), reconnect \(now ? "at once" : "after its wait")"
    }

    private func settle(_ app: LiveApp) async throws -> String {
        try await app.until("settle") { app.settled }
        return "\(app.name) settle"
    }

    /// The person's other device: a post in, a thread started in or a read of a thread of a channel they are in.
    private func device(_ app: LiveApp) async throws -> String {
        let device = app === world.a ? world.aDevice : world.bDevice
        let mine = threads.filter { channels[$0.value]?.contains(letter(app)) == true }.keys.sorted()
        guard let thread = pick(mine), let channel = threads[thread] else { return "\(app.name)'s device has no thread" }
        switch Int.random(in: 0 ..< 10, using: &random) {
        case 0 ..< 5:
            let posted = try await device.post(text(), in: thread)
            return "\(app.name)'s device post in \(short(thread)): seq \(posted.message.seq) event \(posted.message.event)"
        case 5 ..< 7:
            let made = try await device.startThread(in: channel, text: text())
            threads[made.id] = channel
            return "\(app.name)'s device start thread \(short(made.id)) in \(short(channel)) activity \(made.activity ?? 0)"
        case 7 ..< 9:
            let read = try await device.client.read(.thread(thread)).response
            let seq = Int.random(in: 1 ... read.last.seq, using: &random)
            let after = try await device.read(thread: thread, through: seq)
            return "\(app.name)'s device read thread \(short(thread)) through \(seq): last_read_seq \(after.lastReadSeq ?? -1)"
        default:
            let cursor = try await device.cursor()
            let after = try await device.read(channel: channel, upTo: cursor)
            return "\(app.name)'s device read channel \(short(channel)) up to \(cursor.value): unread \(after.unread.map(String.init) ?? "none")"
        }
    }

    /// Carol posts in, or starts, a thread of a channel she is in.
    private func carol() async throws -> String {
        let hers = threads.filter { channels[$0.value]?.contains("c") == true }.keys.sorted()
        guard let thread = pick(hers), let channel = threads[thread] else { return try await join() }
        if Int.random(in: 0 ..< 4, using: &random) == 0 {
            let made = try await world.carol.startThread(in: channel, text: text())
            threads[made.id] = channel
            return "Carol start thread \(short(made.id)) in \(short(channel))"
        }
        let posted = try await world.carol.post(text(), in: thread)
        return "Carol post in \(short(thread)): seq \(posted.message.seq) event \(posted.message.event)"
    }

    /// Carol joins a channel of the run, or one of the two people makes a channel with the other in it.
    private func join() async throws -> String {
        if let channel = pick(channels.filter { !$0.value.contains("c") }.keys.sorted()), Bool.random(using: &random) {
            let by = Bool.random(using: &random) ? world.aDevice : world.bDevice
            _ = try await by.add(world.ids.c, to: channel)
            channels[channel]?.insert("c")
            return "join Carol to \(short(channel))"
        }
        guard channels.count < 6 else { return "join nothing: six channels" }
        let (maker, other) = Bool.random(using: &random) ? (world.aDevice, world.ids.b) : (world.bDevice, world.ids.a)
        let channel = try await maker.createChannel(Live.name("random")).id
        _ = try await maker.add(other, to: channel)
        channels[channel] = ["a", "b"]
        threads[try await maker.startThread(in: channel, text: text()).id] = channel
        return "join a new channel \(short(channel)) with both"
    }
}

/// SplitMix64: a small generator whose seed says every number it gives.
struct SplitMix: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
