#if HAS_SQLITE
import Foundation
import SailAPI
import SailKitTestSupport
import SailLocalCopy
@testable import SailSync
import Testing

/// What the runs together reached, so that coverage cannot fall without a test saying so.
@MainActor
final class Reach {
    var counts: [String: Int] = [:]

    func note(_ what: String) {
        counts[what, default: 0] += 1
    }
}

private struct Connection {
    var next: Int
    var helloed = false
    var written = 0
    var dead = false
    /// The log entry whose being told ends the replay; nil once the `live` frame is sent.
    var liveAfter: Int?
    /// The cursor the stream has reached on this connection.
    var at = 0
}

/// One run: the engine and a real copy against the model server, with faults at the transport.
@MainActor
final class Play {
    var random: SplitMix
    var model: ModelServer
    let rig: Rig
    let seed: UInt64
    let reach: Reach
    private var connections: [Connection] = []
    private var faulty = true
    private var signOutPlanned = false
    private var channels: Set<String> = []
    private var threads: Set<String> = []
    private var sent: [String] = []
    private var sends = 0
    /// A restarted server is not yet met: what the copy of the old one held, unsent messages included, goes at its `hello`.
    private var unmet = false
    private var trail: [String] = []
    private var stepsPlayed = 0
    /// The words frames the server has queued for the connection: it writes every queued change of a batch before every queued words
    /// frame, and sheds the frames of a slow connection past 64 (StreamConnection.next and its offer).
    /// The turns of which a frame was lost for the app (shed, sent to no one, written to a dead connection): what the app shows of them
    /// is a prefix of what was said until a read of the thread says the rest.
    private var lostWords: Set<String> = []
    /// Bumped by what drops the copy or what it holds (a reset, a removal, a churn, a restart, a relaunch, a trim): frames that came while a
    /// thread was not held are lost to the app without the app being able to say, so an open turn is held to be shown exactly only once
    /// it has been seen exactly, and again only while nothing of the kind has happened since.
    private var epoch = 0
    private var exact: [String: String] = [:]
    private var queuedWords: [(frame: [UInt8], thread: String, turn: String)] = []
    var signedOut = false

    init(seed: UInt64, reach: Reach) {
        random = SplitMix(state: seed)
        self.seed = seed
        self.reach = reach
        model = ModelServer(id: "00000000000000000000000000000001", head: Int(seed % 7))
        rig = Rig()
        rig.server.gated = true
        rig.server.replies = { [unowned self] in reply(to: $0) }
        rig.server.openings = { [unowned self] in opening($0) }
    }

    func chance(_ percent: Int) -> Bool {
        Int.random(in: 0 ..< 100, using: &random) < percent
    }

    func pick<Value>(_ values: [Value]) -> Value {
        values[Int.random(in: 0 ..< values.count, using: &random)]
    }

    /// A number the trail of the run comes to, the ids the engine makes left out: the same seed must come to the same one in every run.
    var trailHash: String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        let said = trail.joined(separator: "\n").replacing(/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/, with: "uuid")
        for byte in said.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
        return String(hash, radix: 16)
    }

    private static func append(_ line: String, to path: String) {
        guard let handle = FileHandle(forWritingAtPath: path) ?? (FileManager.default.createFile(atPath: path, contents: nil) ? FileHandle(forWritingAtPath: path) : nil) else { return }
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    }

    private func note(_ what: String) {
        trail.append(what)
        reach.note(what)
    }

    private func say(_ what: String) {
        trail.append(what.replacingOccurrences(of: "\n", with: " "))
    }

    var story: String {
        "seed \(seed) (\(rig.sync.status), reading \(rig.isReading), \(connections.map { "\($0.helloed ? "h" : "-")\($0.dead ? "d" : "-")\($0.next)/\($0.written)" }) connections, opens \(rig.server.opened.map(\.path)), log \(model.log.count), floor \(model.floor)): " + trail.suffix(6).joined(separator: ", ")
    }


    private func reply(to request: HTTPRequest) -> FakeServer.Reply {
        let fault = faulty ? Int.random(in: 0 ..< 100, using: &random) : 99
        if (14 ..< 18).contains(fault) {
            note("a request never arrived")
            return .unreachable
        }
        var answer = model.respond(request)
        if faulty, (18 ..< 22).contains(fault), answer.status < 400 {
            answer = fault < 20 ? Self.refused(429, "rate_limited", retryAfter: chance(50)) : Self.refused(500, "internal")
            note(fault < 20 ? "a request answered 429" : "a request answered 500")
            say("asked \(request.method.rawValue) \(request.path) refused \(answer.status)")
            return .answer(answer)
        }
        say("asked \(request.method.rawValue) \(request.path) answered \(answer.status) at \(answer.headers["seq"] ?? "-")")
        guard faulty else { return .answer(answer) }
        if request.method == .get, request.path.hasPrefix("/v1/threads/"), !request.path.contains("/messages"),
           model.chats[String(request.path.dropFirst("/v1/threads/".count))]?.open != nil, chance(90)
        {
            note("a thread read held mid-turn")
            return .hold(late: answer)
        }
        switch fault {
        case 0 ..< 10:
            note("a late answer")
            return .hold(late: answer)
        case 10 ..< 14:
            note("an answer lost")
            return .unreachable
        default: return .answer(answer)
        }
    }

    private static func refused(_ status: Int, _ code: String, retryAfter: Bool = false) -> HTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: ["schema_version": 1, "error": ["code": code, "message": "Said by the server.", "field_errors": [Any]()]] as [String: Any])) ?? Data()
        return HTTPResponse(status: status, headers: retryAfter ? ["retry-after": "1"] : [:], body: body)
    }

    private func opening(_ request: HTTPRequest) -> FakeServer.Opening {
        if signOutPlanned {
            let refusal = (try? Exchange("refusal-invalid-bearer-token").body) ?? Data()
            return .status(403, body: refusal)
        }
        if faulty, chance(8) { note("a refused connection"); return .unreachable }
        if faulty, chance(4) { note("too many streams"); return .status(429, headers: ["retry-after": "2"]) }
        let after = request.path.split(separator: "=").last.flatMap { Int($0) }
        var connection = Connection(next: model.log.count)
        if let after, after <= model.head, after >= model.floor {
            connection.next = model.log.firstIndex { $0.id > after } ?? model.log.count
        } else if after != nil {
            note("a cursor the server cannot resume")
        }
        say("open connection \(connections.count) \(request.path)")
        connections.append(connection)
        return .stream
    }

    private func hello() {
        guard let index = connections.indices.last, !connections[index].helloed, !connections[index].dead else { return }
        connections[index].helloed = true
        for queued in queuedWords { lostWords.insert(queued.turn) }
        queuedWords = []
        if unmet { sent = []; unmet = false }
        let after = rig.server.opened.last(where: { $0.path.hasPrefix("/v1/stream") })?.path.split(separator: "=").last.flatMap { Int($0) }
        let start = after ?? model.head
        write(Wire.hello(server: model.id, cursor: start))
        connections[index].at = start
        let reset = after.map { $0 > model.head || $0 < model.floor } ?? false
        if reset {
            write(Wire.reset(cursor: model.head))
            connections[index].next = model.log.count
            connections[index].at = model.head
        }
        connections[index].liveAfter = connections[index].next < model.log.count ? model.log.count - 1 : nil
        if connections[index].liveAfter == nil, !reset { write(Wire.live(cursor: connections[index].at)) }
    }

    /// A reset of everything ends a replay too, with no `live` after it.
    private func endReplay(_ index: Int) {
        connections[index].liveAfter = nil
    }

    @discardableResult
    private func write(_ bytes: [UInt8]) -> Bool {
        guard let index = connections.indices.last, !connections[index].dead else { return false }
        say("sent " + String(decoding: bytes, as: UTF8.self))
        var rest = bytes[...]
        while !rest.isEmpty {
            let take = chance(70) ? rest.count : Int.random(in: 1 ... rest.count, using: &random)
            guard rig.server.write(Array(rest.prefix(take))) else { say("write failed on connection \(index)"); connections[index].dead = true; return false }
            rest = rest.dropFirst(take)
            connections[index].written += 1
        }
        return true
    }

    private func deliver(_ count: Int) {
        hello()
        guard var connection = connections.last, connection.helloed, !connection.dead else { return }
        for _ in 0 ..< count where connection.next < model.log.count {
            guard write(model.log[connection.next].bytes) else { break }
            connection.at = model.log[connection.next].id
            if connection.liveAfter == connection.next { write(Wire.live(cursor: connection.at)); connection.liveAfter = nil }
            connection.next += 1
        }
        connections[connections.count - 1].next = connection.next
        connections[connections.count - 1].liveAfter = connection.liveAfter
        flushWords()
        connections[connections.count - 1].at = connection.at
    }


    /// Until the engine is idle, letting in the requests waiting at the fake server's door one at a time, the first by what it asks,
    /// each time the engine has nothing left to run.
    private func settleStep() async {
        repeat {
            await rig.settle()
            say("door \(rig.server.doorKeys)")
        } while rig.server.admitNext()
    }

    /// The engine is stopped and nothing it started is left running.
    func drain() async {
        await rig.settle()
    }

    /// The turn an answer to a read of a thread says is open.
    private static func turn(of answer: HTTPResponse) -> String? {
        let body = (try? JSONSerialization.jsonObject(with: answer.body)) as? [String: Any]
        return (body?["turn"] as? [String: Any])?["turn_id"] as? String
    }

    /// Answers `count` held requests, chosen by the seed, each once what was written to the connection before it has been read: an
    /// answer let go while frames still wait would race them to the engine, and the same seed would not play the same way twice.
    func releaseLate(_ count: Int = 1) async {
        await rig.settle()
        for _ in 0 ..< count {
            let now = rig.server.held
            guard !now.isEmpty else { return }
            let chosen = now[Int.random(in: 0 ..< now.count, using: &random)]
            if let late = chosen.late {
                if Self.turn(of: late) != nil, Self.turn(of: late) != model.chats[String(chosen.request.path.dropFirst("/v1/threads/".count))]?.open {
                    note("a thread read answered across a turn's end")
                }
                rig.server.answer(chosen.id, with: late)
                note("a late answer given")
            } else {
                rig.server.answer(chosen.id, with: HTTPResponse(status: 503, body: Data()))
            }
            await rig.settle()
        }
    }

    /// What the app shows of each open turn, compared with what the server has said, after every step once the engine is idle. Whenever
    /// the connection is caught up the copy has been told every change: with no turn open nothing is shown; with one open, what is shown
    /// is a prefix of what was said, and all of it when no frame was lost and nothing is still in the air.
    private func checkWords() {
        guard let connection = connections.last, connection.helloed, !connection.dead, connection.next >= model.log.count, connection.liveAfter == nil, rig.isIdle else { return }
        for name in ModelServer.names.sorted() where model.visible(name) && rig.copy.thread(name) != nil {
            guard let chat = model.chats[name] else { continue }
            let shown = rig.sync.spoken(in: name).first?.text ?? ""
            let said = chat.words.joined()
            let quiet = rig.server.held.isEmpty && rig.server.waitingToBeAsked == 0 && rig.chains.working == 0
            guard let open = chat.open else {
                #expect(shown.isEmpty || !quiet, "\(name) has no turn open and the app shows \(shown); \(story)")
                continue
            }
            #expect(said.hasPrefix(shown), "\(name) shows \(shown), which is not what was said (\(said)); \(story)")
            let settled = !lostWords.contains(open) && queuedWords.isEmpty && rig.server.held.isEmpty && rig.server.waitingToBeAsked == 0 && rig.chains.working == 0
            let epochNow = "\(epoch).\(connections.count)"
            if settled, exact[open] == epochNow {
                #expect(shown == said, "\(name) shows \(shown) of \(said) with every frame heard and nothing in the air; \(story)")
                reach.note("words compared between steps")
            } else if settled, shown == said, !said.isEmpty {
                exact[open] = epochNow
            }
        }
    }

    func run(steps: Int) async {
        faulty = true
        rig.sync.start()
        for _ in 0 ..< steps {
            await play(stepsPlayed)
            stepsPlayed += 1
            await settleStep()
            checkWords()
            if signedOut { return }
        }
        await settle()
    }

    private func play(_ step: Int) async {
        if seed % 25 == 0, step == 50 { signOutPlanned = true; rig.server.drop(); await lose(); note("a sign-out") }
        if seed % 10 == 0, step == 60 { await restart() }
        if seed % 7 == 0, step == 40 { await relaunch() }
        let name = pick(ModelServer.names), channel = pick(ModelServer.channels), restricted = chance(30)
        switch Int.random(in: 0 ..< 84, using: &random) {
        case 0 ... 2: say("\(name) started in \(channel)\(restricted ? " restricted" : "")"); model.bobStarts(name, in: channel, restricted: restricted, agent: chance(55))
        case 3 ... 5: say("\(name) posted to"); model.bobPosts(name)
        case 6: note("a join"); say("\(name) joined"); model.join(name)
        case 7: say("\(name) renamed"); model.rename(name, "T\(model.head)")
        case 8: if chance(30) { removal(name) }
        case 9: say("\(name) read elsewhere"); model.readElsewhere(name, through: Int.random(in: 0 ... 6, using: &random))
        case 10: say("\(channel) read elsewhere"); model.readChannelElsewhere(channel)
        case 11: say("\(channel) renamed"); model.renameChannel(channel)
        case 12: if chance(35) { note("a channel churn"); epoch += 1; say("\(channel) churned"); model.churn(channel) }
        case 13: if chance(50) { model.memberChanged(channel) } else { say("\(name) agent toggled"); model.toggleAgent(name) }
        case 14 ... 21: deliver(Int.random(in: 1 ... 4, using: &random))
        case 22: if chance(60) { note("a drop"); rig.server.drop(); await lose() }
        case 23: if chance(40) { note("a clean close"); rig.server.close(); await lose() }
        case 24: await silence()
        case 25: await reset()
        case 26: if chance(25) { trim() }
        case 27: await releaseLate(Int.random(in: 1 ... 3, using: &random))
        case 28 ... 29: openSomething()
        case 30: older()
        case 31 ... 33: sendSomething()
        case 34: markSomething()
        case 35: closeSomething()
        case 36 ... 38: await letTimePass()
        case 39: showSomething()
        case 40 ... 43: say("\(name) turn opens"); if model.chats[name]?.open == nil, model.chats[name]?.agent == true { note("a turn opened") }; model.startTurn(name)
        case 44 ... 51: speak(name)
        case 52 ... 54: say("\(name) turn ends"); if model.chats[name]?.open != nil { note("a turn ended") }; deliver(model.log.count + 1); if model.chats[name]?.open != nil { speak(name); speak(name) }; model.endTurn(name, steps: chance(60), note: chance(25)); if chance(90) { await releaseLate(rig.server.held.count) }
        case 62 ... 63: say("\(name) talks a lot"); deliver(model.log.count + 1); for _ in 0 ..< 70 { speak(name) }
        case 64 ... 65: openSomething()
        case 66 ... 68: say("\(name) forgets its words"); if model.chats[name]?.open != nil { note("a server that forgot the words of a turn"); lostWords.insert(model.chats[name]?.open ?? "") }; model.forgetWords(name)
        case 69: startSomething(in: channel)
        case 70 ... 71: await openOpenTurnThenEndIt()
        case 55 ... 61, 80 ... 83: asks(name)
        case 72 ... 76: answers(name)
        case 77: await stopAndStart()
        case 78: await unreadableFrame()
        case 79: await reopenedFile()
        default: deliver(2); markSomething()
        }
    }

    private func lose() async {
        if let index = connections.indices.last { connections[index].dead = true }
        await rig.settle()
    }

    /// The agent of a thread with a turn open asks, when one has: an ask is of an open turn.
    private func asks(_ any: String) {
        let open = ModelServer.names.filter { model.chats[$0]?.open != nil }
        let name = open.isEmpty ? any : pick(open)
        say("\(name) asks")
        guard model.chats[name]?.open != nil else { return model.ask(name) }
        note("an ask of an open turn")
        let again = chance(70)
        if again, model.chats[name]?.messages.contains(where: { $0.kind == "ask" && $0.state == .open }) == true { note("an ask asked again") }
        model.ask(name, again: again)
    }

    private func answers(_ any: String) {
        let waiting = ModelServer.names.filter { model.chats[$0]?.messages.contains(where: { $0.kind == "ask" && $0.state == .open }) == true }
        guard !waiting.isEmpty else { return }
        let name = pick(waiting)
        say("\(name) is answered")
        note("an ask answered")
        model.bobAnswers(name, deciding: pick(["allow", "allow_always", "deny"]))
    }

    /// A `hello`, `live` or `reset` this app cannot read: the copy is dropped and the connection starts again from nothing.
    private func unreadableFrame() async {
        guard let index = connections.indices.last, connections[index].helloed, !connections[index].dead, !signOutPlanned else { return }
        note("an unreadable frame")
        epoch += 1
        write(Wire.sse(pick(["hello", "live", "reset"]), ["schema_version": 1, "nonsense": true]))
        await lose()
    }

    /// The copy's file is reopened: the connection is ended and asked for again from what the file holds.
    private func reopenedFile() async {
        guard !signOutPlanned, !unmet else { return }
        note("a reopened file")
        epoch += 1
        rig.copy.onChange(.reopened)
        await lose()
    }

    /// The engine is stopped and started again, the same one: the copy and the person's screens stay, and what was in flight is owed again.
    private func stopAndStart() async {
        guard !signOutPlanned else { return }
        note("a stop and a start")
        say("stop and start")
        rig.sync.stop()
        await lose()
        rig.sync.start()
    }

    private func openSomething() {
        if chance(50) {
            let channel = pick(ModelServer.channels)
            say("opened \(channel)")
            channels.insert(channel)
            rig.sync.open(channel: channel)
        } else {
            let name = pick(ModelServer.names)
            say("opened \(name)")
            threads.insert(name)
            rig.sync.open(thread: name)
        }
    }

    /// The agent says a word: sent to the connection that is live and to no other, for the server never says it again.
    private func speak(_ name: String) {
        guard let frame = model.say(name, "w\(model.head)\(chance(50) ? " " : "")") else { return }
        note("a word said")
        guard model.visible(name), let connection = connections.last, connection.helloed, !connection.dead, connection.next >= model.log.count, connection.liveAfter == nil else {
            say("\(name) word nobody heard: visible \(model.visible(name)) connection \(connections.last.map { "\($0.helloed) \($0.dead) \($0.next)/\(model.log.count) \(String(describing: $0.liveAfter))" } ?? "none")")
            lostWords.insert(model.chats[name]?.open ?? "")
            return note("a word nobody heard")
        }
        guard queuedWords.count < 64 else {
            lostWords.insert(model.chats[name]?.open ?? "")
            return note("a word shed")
        }
        queuedWords.append((frame, name, model.chats[name]?.open ?? ""))
    }

    /// The queued words are written after every change the connection has been sent, when it is caught up and live; else they are lost.
    private func flushWords() {
        guard let connection = connections.last, connection.helloed, !connection.dead, connection.next >= model.log.count, connection.liveAfter == nil else { return }
        for queued in queuedWords {
            if model.chats[queued.thread]?.open != queued.turn { note("a word of a turn that ended") }
            guard write(queued.frame) else {
                lostWords.insert(queued.turn)
                break
            }
            note("a word heard")
        }
        queuedWords = []
    }

    /// The person starts a thread, through the engine, which is a request like any other.
    private func startSomething(in channel: String) {
        guard model.present[channel] == true, !unmet else { return }
        note("a thread started by the person")
        say("starts a thread in \(channel)")
        let engine = rig.sync
        rig.launch { [self] in
            guard let name = try? await engine.startThread(in: channel, text: "started-\(stepsPlayed)") else { return }
            threads.insert(name)
            engine.open(thread: name)
        }
    }

    /// A thread whose turn is open is opened, its read held; the turn ends; then the answer comes: the answer is of a turn that is over.
    private func openOpenTurnThenEndIt() async {
        guard let name = ModelServer.names.first(where: { model.chats[$0]?.open != nil && model.visible($0) }) else { return openSomething() }
        openOpenTurn()
        await settleStep()
        deliver(model.log.count + 1)
        speak(name)
        model.endTurn(name, steps: chance(60), note: chance(25))
        deliver(model.log.count + 1)
        await releaseLate(rig.server.held.count)
    }

    /// A thread whose turn is open is opened: its words come with the answer to a read.
    private func openOpenTurn() {
        guard let name = ModelServer.names.first(where: { model.chats[$0]?.open != nil && model.visible($0) }) else { return openSomething() }
        say("opened \(name) mid-turn")
        threads.insert(name)
        rig.sync.open(thread: name)
    }

    private func closeSomething() {
        if let channel = channels.sorted().first, chance(50) { say("closed \(channel)"); channels.remove(channel); rig.sync.close(channel: channel) }
        if let name = threads.sorted().first, chance(50) { say("closed \(name)"); threads.remove(name); rig.sync.close(thread: name) }
    }

    private func older() {
        rig.sync.olderThreads(in: pick(ModelServer.channels))
        rig.sync.olderMessages(in: pick(ModelServer.names))
    }

    private func removal(_ name: String) {
        note("a removal")
        epoch += 1
        say("\(name) removed")
        model.remove(name)
    }

    private func sendSomething() {
        let candidates = threads.sorted().filter { rig.copy.thread($0) != nil }
        guard let name = candidates.isEmpty ? nil : pick(candidates) else { return }
        sends += 1
        let text = "send-\(sends)"
        sent.append(text)
        _ = try? rig.sync.send(text, in: name, when: chance(50) ? .now : .afterThisStep)
        note("a send")
    }

    private func markSomething() {
        for name in threads.sorted() where chance(60) {
            if let held = rig.copy.thread(name) { rig.sync.markRead(thread: name, through: Int.random(in: (held.value.lastReadSeq ?? 0) ... max(held.value.last.seq, held.value.lastReadSeq ?? 0), using: &random)) }
        }
        for channel in channels.sorted() where chance(40) { rig.sync.markRead(channel: channel) }
    }

    private func showSomething() {
        for name in ModelServer.names { rig.sync.show(thread: name) }
    }

    private func silence() async {
        let fires = chance(50)
        guard rig.isReading, fires else { return }
        note("a silence")
        rig.clock.advance(by: .seconds(45))
    }

    private func letTimePass() async {
        rig.clock.advance(by: .milliseconds(pick([500, 1000, 4000, 8000])))
    }

    private func reset() async {
        epoch += 1
        guard rig.isReading, let index = connections.indices.last, connections[index].helloed else { return }
        let scope: Any = pick(["all", ["channel_id": pick(ModelServer.channels)], coherentThreadScope()] as [Any])
        note(scope as? String == "all" ? "a reset of all" : "a reset of a scope")
        if scope as? String == "all" {
            write(Wire.reset(scope, cursor: model.head))
            connections[index].next = model.log.count
            connections[index].at = model.head
            endReplay(index)
        } else {
            write(Wire.reset(scope, cursor: connections[index].at))
        }
    }

    /// The log forgets what it held; a connection it had not told all of is told it must read again.
    private func trim() {
        epoch += 1
        note("a trimmed log")
        if let index = connections.indices.last, connections[index].helloed, connections[index].next < model.log.count {
            write(Wire.reset(cursor: model.head))
            endReplay(index)
        }
        model.trim()
        if let index = connections.indices.last { connections[index].next = 0 }
    }

    /// A thread's reset names its channel beside it: the channel the thread is in.
    private func coherentThreadScope() -> [String: String] {
        let name = pick(ModelServer.names)
        return ["channel_id": model.chats[name]?.channel ?? pick(ModelServer.channels), "thread_id": name]
    }

    private func restart() async {
        epoch += 1
        note("a server restart")
        sent = []
        unmet = true
        let next = ModelServer(id: "2222222222222222222222222222222\(seed % 10)", head: Int.random(in: 0 ... 40, using: &random))
        model = next
        rig.server.drop()
        await lose()
    }

    private func relaunch() async {
        epoch += 1
        guard !signOutPlanned else { return }
        note("a relaunch")
        rig.relaunch()
        rig.sync.start()
        for channel in channels.sorted() { rig.sync.open(channel: channel) }
        for name in threads.sorted() { rig.sync.open(thread: name) }
    }


    func settle() async {
        faulty = false
        signedOut = rig.sync.status == .signedOut
        if signOutPlanned {
            for _ in 0 ..< 40 where rig.sync.status != .signedOut {
                await releaseLate(rig.server.held.count)
                await settleStep()
                rig.clock.advance(by: .seconds(8))
            }
            await rig.settle()
            #expect(rig.sync.status == .signedOut, "the sign-out was not seen; \(story)")
            signedOut = true
            return
        }
        for round in 0 ..< 80 {
            say("settle \(round): \(rig.sync.status) reading \(rig.isReading) sleeps \(rig.clock.pending) held \(rig.server.held.count) opened \(rig.server.opened.count) streams \(rig.server.streams.count) phase \(rig.sync.phase) chains \(rig.chains.leaves) blocked \(rig.server.blocked) idle \(rig.isIdle) log \(model.log.count)")
            await releaseLate(rig.server.held.count)
            await settleStep()
            if !rig.isReading { rig.clock.advance(by: .seconds(8)); await settleStep(); continue }
            deliver(model.log.count + 1)
            await settleStep()
            if rig.chains.working > 0 { rig.clock.advance(by: .seconds(8)); continue }
            if (connections.last?.next ?? 0) >= model.log.count, rig.server.held.isEmpty, rig.server.waitingToBeAsked == 0, rig.isReading, rig.sync.status == .live { break }
        }
        showSomething()
        await settleStep()
        await agentsGoOn()
    }

    /// The words of a turn are sent once and never again, so a frame a connection did not get is only found out by the next that does.
    /// The agents of the open turns say one more word, to the connection that is live: what the app holds of each is exact from then.
    private func agentsGoOn() async {
        for name in ModelServer.names.sorted() where model.chats[name]?.open != nil { speak(name) }
        deliver(0)
        await settleStep()
    }

    /// What the run came to, for whoever compares runs.
    func record() {
        if let path = ProcessInfo.processInfo.environment["SYNC_TRAIL"] { try? trail.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8) }
        if let folder = ProcessInfo.processInfo.environment["SYNC_TRAILS"] { try? trail.joined(separator: "\n").write(toFile: "\(folder)/\(seed).txt", atomically: true, encoding: .utf8) }
        if let path = ProcessInfo.processInfo.environment["SYNC_HASHES"] { Self.append("\(seed) \(trailHash)\n", to: path) }
    }

    func verify() {
        guard !signedOut else { return }
        let copy = rig.copy
        for name in ModelServer.names {
            let held = copy.thread(name)?.value
            guard model.visible(name), let chat = model.chats[name] else {
                #expect(held == nil, "\(name) is not the person's but is held (cursor \(copy.thread(name)?.cursor.value ?? -1), the copy's server \(copy.me()?.value.server.id ?? "-"), model \(model.id), model chat \(model.chats[name] != nil)); \(story)")
                continue
            }
            if let held {
                #expect(held.title == chat.title && held.last.seq == chat.messages.count && held.activity == chat.activity, "\(name) differs: held \(held.title) \(held.last.seq) \(held.activity ?? -1), server \(chat.title) \(chat.messages.count) \(chat.activity); \(story)")
                #expect((held.agent != nil) == chat.agent, "\(name) agent differs; \(story)")
                #expect(held.isUnread == model.unread(name), "\(name) unread differs (held read \(held.lastReadSeq ?? -1) of \(held.last.seq), server read \(chat.read) of \(chat.messages.count)); \(story)")
                #expect(held.turn?.turnID == chat.open, "\(name) turn differs: held \(held.turn?.turnID ?? "-"), server \(chat.open ?? "-"); \(story)")
                #expect(held.turn != nil || !rig.sync.lane.threads().contains(name), "\(name) has no turn open but the lane holds words of one; \(story)")
                let heard = rig.sync.spoken(in: name)
                let said = chat.words.joined()
                let shown = heard.filter { !$0.text.isEmpty }.map { [$0.turnID, $0.text] }
                if chat.wordsLost {
                    #expect(shown.isEmpty || said.hasPrefix(shown.first?.last ?? ""), "\(name) shows words of a turn whose words the server forgot: heard \(heard.map(\.text)), server \(said); \(story)")
                } else {
                    #expect(shown == (said.isEmpty ? [] : [[chat.open ?? "", said]]), "\(name) words differ: heard \(heard.map(\.text)), server \(said); \(story)")
                }
                if chat.open != nil { reach.note(said.isEmpty ? "a turn open with no words" : "words compared") }
                reach.note("a thread compared")
            }
        }
        #expect(rig.sync.status == .live, "the engine says \(rig.sync.status) with the replay over; \(story)")
        for channel in ModelServer.channels where model.present[channel] == true {
            guard let held = copy.channel(channel)?.value else { reach.note("a channel not held"); continue }
            #expect(held.name == model.channelNames[channel], "\(channel) is named \(held.name), the server says \(model.channelNames[channel] ?? "-"); \(story)")
            #expect(held.unread == model.channelUnread(channel), "\(channel) unread \(held.unread ?? false), the server says \(model.channelUnread(channel)); \(story)")
            reach.note("a channel compared")
        }
        for channel in channels.sorted() where model.present[channel] == true { verify(list: channel) }
        for channel in ModelServer.channels where model.present[channel] != true {
            #expect(copy.channel(channel) == nil && copy.threads(in: channel) == nil, "\(channel) was lost but is held; \(story)")
        }
        for name in threads where model.visible(name) { verify(messagesOf: name) }
        verifySends()
    }

    private func verify(list channel: String) {
        guard let list = rig.copy.threads(in: channel) else { Issue.record("the list of \(channel), which a screen has open, is not held; \(story)"); return }
        let expected = model.chats.keys.filter { model.chats[$0]?.channel == channel && model.visible($0) }
            .sorted { (model.chats[$0]?.activity ?? 0) > (model.chats[$1]?.activity ?? 0) }
        #expect(list.threads.map(\.id) == Array(expected.prefix(list.threads.count)), "the list of \(channel) holds \(list.threads.map(\.id)), server \(expected); \(story)")
        #expect(list.next != nil || list.threads.count >= min(expected.count, ModelServer.page), "the list of \(channel) holds \(list.threads.map(\.id)) next \(list.next ?? "-"), the server has \(expected); is shorter than a page; \(story)")
        if list.next == nil { #expect(list.threads.count == expected.count, "the whole list of \(channel) is not held; \(story)") }
        reach.note("a list compared")
        guard let members = rig.copy.members(of: channel)?.value else { return }
        #expect(members.map { "\($0.id) \($0.left)" }.sorted() == [ada, bob].map { "\($0) \($0 == bob && model.left[channel] == true)" }.sorted(), "the members of \(channel) differ; \(story)")
        reach.note("members compared")
    }

    private func verify(messagesOf name: String) {
        guard let chat = model.chats[name] else { return }
        guard rig.copy.thread(name) != nil else { Issue.record("\(name), which a screen has open, is not held; \(story)"); return }
        let held = rig.copy.messages(in: name, limit: 1000)
        let expected = chat.messages.enumerated().map { ($0.offset + 1, $0.element.text) }
        for message in held {
            let held = try? JSONSerialization.jsonObject(with: SailJSON.encode(message)) as? NSDictionary
            let said = try? JSONSerialization.jsonObject(with: SailJSON.encode(Wire.decode(ChannelMessage.self, model.messageObject(name, message.seq)))) as? NSDictionary
            #expect(held != nil && held == said, "\(name).\(message.seq) is not as the server has it: held \(String(describing: held)), server \(String(describing: said)); \(story)")
        }
        let seqs = held.map(\.seq)
        #expect(zip(seqs, seqs.dropFirst()).allSatisfy { $1 - $0 == 1 }, "\(name) has a hole; \(story)")
        #expect(held.last?.seq == chat.messages.count, "\(name) does not reach its newest message (range \(String(describing: rig.copy.held(in: name)?.value)), thread \(String(describing: rig.copy.thread(name)?.value.last.seq)), read known \(rig.copy.readIsKnown(thread: name))); \(story)")
        #expect(held.map { $0.text ?? "" } == held.map { message in expected[message.seq - 1].1 }, "\(name) differs in words; \(story)")
        #expect(held.map(\.clientID?.rawValue) == held.map { chat.messages[$0.seq - 1].clientID }, "\(name) differs in client ids; \(story)")
        reach.note("messages compared")
    }

    private func verifySends() {
        let texts = model.chats.values.flatMap(\.messages).filter { $0.author == ada }.map(\.text)
        #expect(Set(texts).count == texts.count, "a message was stored twice; \(story)")
        for text in sent where !texts.contains(text) {
            let shown = ModelServer.names.lazy.compactMap { [rig] name in rig.copy.pending(in: name).first { $0.text == text }.map { (name, $0) } }.first
            guard let (name, pending) = shown else { Issue.record("\(text) was sent, is not stored and is not shown; \(story)"); continue }
            #expect(pending.notSent != nil || !model.visible(name), "\(text) is shown as sent in \(name), is not stored and the thread is there; \(story)")
        }
        for (name, chat) in model.chats.sorted(by: { $0.key < $1.key }) {
            let order = chat.messages.compactMap { sent.firstIndex(of: $0.text) }
            #expect(order == order.sorted(), "\(name) stored what was sent out of the order it was sent in; \(story)")
        }
        for name in ModelServer.names where model.visible(name) {
            let unsent = rig.copy.pending(in: name).filter { $0.notSent == nil }
            #expect(unsent.isEmpty, "\(name) still shows \(unsent.map { "\($0.text) stored \(model.stored[$0.clientID.rawValue].map { "\($0.thread).\($0.seq)" } ?? "no")" }) as sent; \(story)")
        }
        reach.note("sends checked")
    }
}

private let seeds: [UInt64] = {
    let named = ProcessInfo.processInfo.environment["SYNC_SEED"]?.split(separator: "-").compactMap { UInt64($0) } ?? []
    return named.count == 2 ? Array(named[0] ... named[1]) : named.isEmpty ? Array(1 ... 320) : named
}()

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5))) struct StreamModelTests {
    @Test func whatTheCopyHoldsIsWhatTheServerHasOnceTheEngineIsQuietWhateverTheTransportDid() async throws {
        let reach = Reach()
        for seed in seeds {
            let play = Play(seed: seed, reach: reach)
            for _ in 0 ..< 3 where !play.signedOut {
                await play.run(steps: 40)
                play.verify()
            }
            play.record()
            play.rig.sync.stop()
            await play.drain()
        }
        let floors = [
            "a channel churn": 122,
            "a channel compared": 2039,
            "a clean close": 148,
            "a cursor the server cannot resume": 30,
            "a drop": 219,
            "a join": 360,
            "a late answer given": 573,
            "a list compared": 1021,
            "a refused connection": 109,
            "a relaunch": 36,
            "a reopened file": 359,
            "a request answered 429": 118,
            "a request answered 500": 96,
            "a request never arrived": 301,
            "a reset of a scope": 125,
            "a reset of all": 47,
            "a send": 483,
            "a server restart": 25,
            "a server that forgot the words of a turn": 24,
            "a sign-out": 9,
            "a silence": 128,
            "a stop and a start": 368,
            "a thread compared": 1407,
            "a thread read answered across a turn's end": 24,
            "a thread read held mid-turn": 119,
            "a thread started by the person": 349,
            "a trimmed log": 93,
            "a turn ended": 31,
            "a turn opened": 155,
            "a word heard": 429,
            "a word nobody heard": 720,
            "a word of a turn that ended": 72,
            "a word shed": 33,
            "an answer lost": 272,
            "an ask answered": 190,
            "an ask asked again": 244,
            "an ask of an open turn": 608,
            "an unreadable frame": 195,
            "members compared": 1021,
            "messages compared": 848,
            "sends checked": 748,
            "too many streams": 42,
            "words compared": 127,
            "words compared between steps": 28,
        ]
        print("StreamModelTests ran \(seeds.count) seeds")
        if ProcessInfo.processInfo.environment["SYNC_REACH"] != nil { print(reach.counts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")) }
        for (what, floor) in floors.sorted(by: { $0.key < $1.key }) {
            #expect(reach.counts[what, default: 0] >= floor, "\(what) reached \(reach.counts[what, default: 0]) times, below \(floor)")
        }
    }
}
#endif
