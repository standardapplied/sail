import Foundation
import SailAPI
import SailDesign
import SailKitTestSupport
@testable import SailSession
import Testing

private let threads = "POST /v1/channels/\(channelID)/threads"

/// A post or a new thread whose answer never came may be the server's already: it is said not confirmed, never not sent, through
/// every later refusal that does not settle it, sent again only under its client id, and shown once when the server has it,
/// whoever let it go meanwhile.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionNotKnownTests {
    @Test func aPostNotKnownSaysSoThroughARefusalOfItsRetryAndOneRefusedAtOnceSaysWhy() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Ready."))
        let first = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        first.reply(.failure(.unexpected(route: "POST /v1/threads/\(threadID)/messages", status: 502)))
        await bench.until { bench.store.outgoing.first?.failed != nil }
        #expect(mine(bench) == ThreadLine(key: .mine(id), facts: .message(.mine(by: "Bob", at: "just now", text: "Ready.", sending: .unconfirmed, grouped: false))))
        bench.store.retry(id)
        let again = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        #expect(again.request.body == first.request.body)
        again.answer(try slowDown())
        await bench.until { bench.store.outgoing.first?.failed != nil }
        #expect(mine(bench) == ThreadLine(key: .mine(id), facts: .message(.mine(by: "Bob", at: "just now", text: "Ready.", sending: .unconfirmed, grouped: false))), "a refusal of the retry alone says nothing of the first")
        let other = try #require(bench.store.post("Again."))
        try await bench.asked("POST /v1/threads/\(threadID)/messages").answer(try slowDown())
        await bench.until { bench.store.outgoing.last?.failed != nil }
        #expect(mine(bench) == ThreadLine(key: .mine(other), facts: .message(.mine(by: "Bob", at: "just now", text: "Again.", sending: .failed("Slow down."), grouped: true))))
    }

    /// A post that failed, and one whose outcome is not known, says how long ago it was sent, on the store's clock, however long it
    /// stands; not "just now".
    @Test func aPostStandingSaysWhenItWasSent() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        bench.clock.advance(by: .seconds(30))
        let id = try #require(bench.store.post("Ready."))
        try await bench.asked("POST /v1/threads/\(threadID)/messages").answer(try slowDown())
        await bench.until { bench.store.outgoing.first?.failed != nil }
        bench.clock.advance(by: .seconds(180))
        #expect(mine(bench) == ThreadLine(key: .mine(id), facts: .message(.mine(by: "Bob", at: "3 min ago", text: "Ready.", sending: .failed("Slow down."), grouped: false))))
        let other = try #require(bench.store.post("Again."))
        try await bench.asked("POST /v1/threads/\(threadID)/messages").reply(.failure(.unexpected(route: "POST /v1/threads/\(threadID)/messages", status: 502)))
        await bench.until { bench.store.outgoing.last?.failed != nil }
        bench.clock.advance(by: .seconds(60))
        #expect(mine(bench) == ThreadLine(key: .mine(other), facts: .message(.mine(by: "Bob", at: "1 min ago", text: "Again.", sending: .unconfirmed, grouped: true))))
    }

    /// Let go, a post not known is not sent again, and when the server has it after all it is a message as any other, once.
    @Test func aPostNotKnownThatIsLetGoIsTheServersMessageOnceWhenItComes() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Ready."))
        try await bench.asked("POST /v1/threads/\(threadID)/messages").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outgoing.first?.failed != nil }
        bench.store.discard(id)
        #expect(bench.store.pending.isEmpty && mine(bench)?.key == .message("\(threadID).2"))
        let me = try #require(bench.store.me?.person.id)
        stream.write(try Wire.frame("message-added", id: 9) { $0["object"] = posted(id, $0["object"]).merging(["author": me]) { $1 } })
        await bench.until { bench.store.cursor == Cursor(9) }
        let came = Ago.said(ScreensTests.now.timeIntervalSince(try #require(bench.store.messages.last?.at)))
        #expect(mine(bench) == ThreadLine(key: .message("\(threadID).3"), facts: .message(.mine(by: "Bob", at: came, text: "Ready.", sending: .sent, grouped: false))))
        #expect(bench.store.threadScreen(now: ScreensTests.now)?.lines.filter { $0 == mine(bench) }.count == 1 && bench.desk.asked.count == 0)
    }

    /// The row of a new thread: not confirmed, to ask again, while it may be the server's, through a refusal of its retry alone;
    /// not started, to let go, when its first answer was a refusal.
    @Test func aNewThreadNotKnownSaysNotConfirmedAndOneRefusedAtOnceNotStarted() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship.", title: "Launch"))
        let first = try await bench.asked(threads)
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        let unconfirmed = ThreadRowFacts(key: .starting(id), row: TwoLineRow(title: "Launch", time: "", detail: "Not confirmed", keepsGlyphSlot: true), offer: .askAgain)
        #expect(top(bench) == unconfirmed)
        bench.store.retry(id)
        #expect(top(bench) == ThreadRowFacts(key: .starting(id), row: TwoLineRow(title: "Launch", time: "", detail: "Starting", keepsGlyphSlot: true)))
        let again = try await bench.asked(threads)
        #expect(again.request.body == first.request.body)
        again.answer(try slowDown())
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        #expect(top(bench) == unconfirmed && bench.store.starting(in: channelID).first?.mayBeTaken == true, "a refusal of the retry alone says nothing of the first")
        let other = try #require(bench.store.startThread(in: channelID, text: "Plan the offsite."))
        try await bench.asked(threads).answer(try slowDown())
        await bench.until { bench.store.starting(in: channelID).last?.failed != nil }
        let refused = ThreadRowFacts(key: .starting(other), row: TwoLineRow(title: "Plan the offsite.", time: "", detail: "Not started", keepsGlyphSlot: true), offer: .discard)
        #expect(bench.store.channelScreen(channelID, now: .now)?.rows?.prefix(2) == [unconfirmed, refused])
        bench.store.discard(other)
        #expect(bench.store.pending.map(\.clientID) == [id] && bench.desk.asked.count == 0)
    }

    /// A new thread let go while not known, or on its way and then not known, is not let go: it is sent again under its client id,
    /// at once when it had failed and at each reconnect. Started, the list holds it once; refused as not found, which settles
    /// nothing, it stays not confirmed and is not asked again by itself.
    @Test(arguments: [true, false], [true, false])
    func aNewThreadNotKnownThatIsLetGoIsSentAgainUntilTheServerAnswers(_ started: Bool, _ onItsWay: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship."))
        let first = try await bench.asked(threads)
        if onItsWay {
            bench.store.discard(id)
            first.reply(.failure(.unreachable("gone")))
        } else {
            first.reply(.failure(.unexpected(route: threads, status: 502)))
            await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
            bench.store.discard(id)
            let again = try await bench.asked(threads)
            #expect(again.request.body == first.request.body)
            again.reply(.failure(.unreachable("gone")))
        }
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        #expect(top(bench)?.row == TwoLineRow(title: "Ready to ship.", time: "", detail: "Not confirmed", keepsGlyphSlot: true))
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": true]]
        })
        try await bench.answerChannel()
        let reopened = try #require(await bench.desk.opened.next())
        reopened.write(Wire.hello(), Wire.live(cursor: 0))
        let last = try await bench.asked(threads)
        #expect(last.request.body == first.request.body)
        if started {
            last.answer(try Wire.answer("thread-created", seq: 5) { $0 = SailSessionTests.started(id, $0) })
            await bench.until { bench.store.pending.isEmpty }
            reopened.write(try Wire.frame("thread-added") { $0["object"] = SailSessionTests.started(id, $0["object"]) })
            await bench.until { bench.store.cursor == Cursor(4) }
            #expect(bench.store.channelScreen(channelID, now: .now)?.rows?.map(\.key) == [.thread(nextThread), .thread(threadID)])
        } else {
            last.answer(try Wire.answer("refusal-not-found", seq: 9))
            await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
            bench.clock.advance(by: .milliseconds(500))
            await bench.until { bench.store.running == 1 }
            #expect(top(bench)?.row.detail == "Not confirmed" && top(bench)?.offer == .askAgain, "not found says nothing of the first attempt")
        }
        #expect(bench.desk.asked.count == 0)
    }

    /// A new thread not known that is let go as another thread is opened: its asking again and the thread's read are two requests
    /// of their own, which nothing orders on their way to the server or back. Whichever is answered first, the new thread is
    /// started once, under its client id, and the thread opened is read.
    @Test(arguments: [true, false])
    func aNewThreadNotKnownLetGoAsAThreadIsOpenedIsStartedOnceWhicheverIsAnsweredFirst(_ readFirst: Bool) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship.", title: "Launch"))
        let first = try await bench.asked(threads)
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        bench.store.discard(id)
        bench.store.open(thread: threadID)
        let read = "GET /v1/threads/\(threadID)"
        let asked = try await bench.asked(together: [threads, read])
        let again = try #require(asked[threads])
        #expect(again.request.body == first.request.body)
        for readNow in [readFirst, !readFirst] {
            if readNow {
                try #require(asked[read]).answer(try Wire.answer("thread", seq: 0))
                try await bench.asked("\(read)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0))
                await bench.until { bench.store.thread != nil }
            } else {
                again.answer(try Wire.answer("thread-created", seq: 5) { $0 = SailSessionTests.started(id, $0) })
                await bench.until { bench.store.pending.isEmpty }
            }
        }
        #expect(bench.store.channelScreen(channelID, now: .now)?.rows?.map(\.key) == [.thread(nextThread), .thread(threadID)])
        #expect(bench.store.openThread == threadID && bench.store.thread?.id == threadID && bench.store.messages.count == 2 && bench.store.writable)
        #expect(bench.desk.requests.withLock { $0 }.filter { $0 == threads }.count == 2 && bench.desk.asked.count == 0)
    }

    /// The asking again by itself while the stream stays up: one request after each wait, the reconnect's and then twice the last
    /// each time, or the wait a rate refusal asks when that is longer; none while one is on its way; none once the server answered.
    /// The waits here add up to under the 45 s of silence that would end the stream.
    @Test(arguments: [true, false])
    func whatIsLeftNotKnownIsAskedAgainOnWaitsThatGrowWhileTheStreamStaysUp(_ thread: Bool) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        let route = thread ? threads : "POST /v1/channels"
        let id = try #require(thread ? bench.store.startThread(in: channelID, text: "Ready to ship.") : bench.store.createChannel(named: "design"))
        let first = try await bench.asked(route)
        first.reply(.failure(.unexpected(route: route, status: 502)))
        await bench.until { bench.store.pending.first?.failed != nil }
        bench.store.discard(id)
        try await bench.asked(route).reply(.failure(.unreachable("gone")))
        let waits: [Duration] = [.milliseconds(500), .seconds(1), .seconds(20), .seconds(4), .seconds(8)]
        for (index, wait) in waits.enumerated() {
            while try #require(await bench.clock.sleeps.next()) != wait {}
            #expect(bench.desk.asked.count == 0, "nothing is asked before its wait is over")
            bench.clock.advance(by: wait)
            let again = try await bench.asked(route)
            #expect(again.request.body == first.request.body)
            if index == waits.count - 1 {
                again.answer(try thread ? Wire.answer("thread-created", seq: 5) { $0 = SailSessionTests.started(id, $0) } : Wire.answer("channel-created", seq: 7) { $0["id"] = madeChannel })
            } else {
                again.answer(try slowDown(retryAfter: index == 1 ? 20 : nil))
            }
        }
        await bench.until { bench.store.pending.isEmpty && bench.store.running == 1 }
        #expect(bench.desk.requests.withLock { $0.filter { $0.hasPrefix("POST") } }.count == 7 && bench.desk.asked.count == 0)
        #expect(thread ? bench.store.threads[channelID]?.map(\.id) == [nextThread, threadID] : bench.store.me?.channels.map(\.id) == [channelID, madeChannel])
    }

    @Test func theWaitsGrowToTheirCeiling() {
        let waits = (0 ..< 13).map { ReconnectWaits.standard.wait(after: $0, ceiling: SessionStore.resendCeiling) }
        #expect(waits == [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(32), .seconds(64), .seconds(128), .seconds(256)] + Array(repeating: .seconds(300), count: 3))
        #expect(ReconnectWaits.standard.wait(after: 1_000, ceiling: .seconds(300)) == .seconds(300))
    }

    /// What ends a wait before its request: the person's own retry, their letting go again, a screen attending to it, a stop, a
    /// dropped stream, and their leaving the channel, which lets the thread go.
    enum Ending: CaseIterable, Sendable {
        case retry, discard, attend, stop, drop, channelRemoved
    }

    @Test(arguments: Ending.allCases)
    func aWaitThatIsOvertakenAsksNothingOfItsOwn(_ ending: Ending) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship."))
        try await bench.asked(threads).reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        bench.store.discard(id)
        try await bench.asked(threads).reply(.failure(.unreachable("gone")))
        while try #require(await bench.clock.sleeps.next()) != .milliseconds(500) {}
        switch ending {
        case .retry, .discard:
            if ending == .retry { bench.store.retry(id) } else { bench.store.discard(id) }
            try await bench.asked(threads).reply(.failure(.unreachable("gone")))
            while try #require(await bench.clock.sleeps.next()) != .seconds(1) {}
            let waiting = bench.store.running
            bench.clock.advance(by: .milliseconds(500))
            await bench.until { bench.store.running < waiting }
            #expect(bench.desk.asked.count == 0, "the wait overtaken asks nothing: one chain an attempt")
            bench.clock.advance(by: .milliseconds(500))
            _ = try await bench.asked(threads)
            #expect(bench.desk.asked.count == 0)
            return
        case .attend: bench.store.attend(id)
        case .stop: bench.store.stop()
        case .drop:
            stream.writer.finish()
            await bench.until { bench.store.connection == .reconnecting }
        case .channelRemoved:
            stream.write(try Wire.frame("channel-removed", id: 9) { $0["channel_id"] = channelID })
            await bench.until { bench.store.cursor == Cursor(9) }
            #expect(bench.store.pending.isEmpty)
        }
        let before = bench.store.running
        bench.clock.advance(by: .milliseconds(500))
        await bench.until { bench.store.running < before }
        #expect(bench.desk.asked.count == 0 && bench.desk.requests.withLock { $0.filter { $0.hasPrefix("POST") } }.count == 2)
    }

    /// A new thread left on its way that the server then refuses made nothing: its row says so and keeps its words.
    @Test func aNewThreadLeftOnItsWayThenRefusedKeepsItsRowAndItsWords() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship.", title: "Launch"))
        let first = try await bench.asked(threads)
        bench.store.discard(id)
        first.answer(try slowDown())
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil && bench.store.running == 1 }
        #expect(top(bench) == ThreadRowFacts(key: .starting(id), row: TwoLineRow(title: "Launch", time: "", detail: "Not started", keepsGlyphSlot: true), offer: .discard))
        #expect(bench.store.starting(in: channelID).map(\.text) == ["Ready to ship."] && bench.desk.asked.count == 0)
    }

    /// A new channel let go on its way is done with when the server answers: made, it is the person's, once.
    @Test func aNewChannelLetGoOnItsWayIsThePersonsOnceItIsMade() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let id = try #require(bench.store.createChannel(named: "design"))
        let create = try await bench.asked("POST /v1/channels")
        bench.store.discard(id)
        #expect(bench.store.pending.map(\.unattended) == [true])
        create.answer(try Wire.answer("channel-created", seq: 7) { $0.merge(["id": madeChannel, "name": "design"]) { $1 } })
        await bench.until { bench.store.pending.isEmpty }
        #expect(bench.store.me?.channels.map(\.name) == ["app", "design"] && bench.store.sidebar().count == 2)
    }

    /// A create not known stays not known through a refusal of its retry alone, and is settled by its name being taken, which
    /// the server finds only after finding nothing under the client id.
    @Test func aChannelNotKnownStaysSoThroughARefusalOfTheRetryAloneAndIsSettledByItsNameTaken() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        let id = try #require(bench.store.createChannel(named: "design"))
        try await bench.asked("POST /v1/channels").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.outcome(of: id) != .underWay }
        bench.store.retry(id)
        try await bench.asked("POST /v1/channels").answer(try slowDown())
        await bench.until { bench.store.outcome(of: id) != .underWay }
        #expect(bench.store.outcome(of: id) == .unconfirmed("Slow down."))
        #expect(bench.store.sidebar().contains(.creating(id, name: "design", unconfirmed: true)))
        bench.store.retry(id)
        try await bench.asked("POST /v1/channels").answer(try Wire.answer("refusal-client-id-reused", seq: 3) { $0 = taken($0) })
        await bench.until { bench.store.outcome(of: id) != .underWay }
        #expect(bench.store.outcome(of: id) == .refused("Channel name 'design' is already taken."))
    }

    /// A new thread left stays with its channel, said once, while another channel is opened and its own again.
    @Test func aNewThreadLeftStaysWithItsChannelWhileAnotherIsOpen() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(channel: channelID)
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship."))
        try await bench.asked(threads).reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        bench.store.discard(id)
        try await bench.asked(threads).reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: channelID).first?.failed != nil }
        try await bench.open(channel: elsewhere)
        #expect(bench.store.starting(in: elsewhere).isEmpty && bench.store.pending.map(\.clientID) == [id])
        bench.store.open(channel: channelID)
        #expect(bench.store.channelScreen(channelID, now: .now)?.rows?.filter { $0.key == .starting(id) }.map(\.row.detail) == ["Not confirmed"])
    }

    @Test func onlyAConflictSettlesARetryAndOnlyWhatPassesIsAskedAgainByItself() {
        #expect(SailError.refused(Refusal(code: .known(.conflict), message: "taken")).settlesARetry)
        for code in [ErrorCode.invalidRequest, .rateLimited, .forbidden, .notFound, .internal, .invalidBearerToken] {
            #expect(!SailError.refused(Refusal(code: .known(code), message: "no")).settlesARetry, "\(code)")
        }
        #expect(!SailError.unreachable("gone").settlesARetry && !SailError.unsendable("x").settlesARetry)
        #expect(SailError.unreachable("gone").passes && SailError.unexpected(route: "POST /v1/channels", status: 502).passes)
        #expect(SailError.refused(Refusal(code: .known(.rateLimited), message: "slow")).passes && SailError.refused(Refusal(code: .known(.internal), message: "boom")).passes)
        for code in [ErrorCode.notFound, .forbidden, .invalidRequest, .conflict] {
            #expect(!SailError.refused(Refusal(code: .known(code), message: "no")).passes, "\(code)")
        }
        #expect(!SailError.unsendable("x").passes)
    }
}

/// The server's refusal of a request for the rate it came at, which says nothing of any other; with the seconds it asks to be
/// waited for, when it says them.
func slowDown(retryAfter: Int? = nil) throws -> HTTPResponse {
    let refusal = try Wire.answer("refusal-client-id-reused", seq: 9) { body in
        body["error"] = ["code": "rate_limited", "message": "Slow down.", "field_errors": [] as [Any]]
    }
    return HTTPResponse(status: 429, headers: refusal.headers.merging(retryAfter.map { ["retry-after": String($0)] } ?? [:]) { $1 }, body: refusal.body)
}

/// The last line of the open thread: the person's own newest.
@MainActor
private func mine(_ bench: Bench) -> ThreadLine? {
    bench.store.threadScreen(now: ScreensTests.now)?.lines.last
}

/// The first row of the channel's list.
@MainActor
private func top(_ bench: Bench) -> ThreadRowFacts? {
    bench.store.channelScreen(channelID, now: .now)?.rows?.first
}
