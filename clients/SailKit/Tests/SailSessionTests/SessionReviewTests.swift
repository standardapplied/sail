import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailSession
import Testing

/// A break, a stop and a thread shown at no cursor: what is held stays until its answer replaces it, nothing the person wrote is lost
/// or doubled, and nothing is done after a stop.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SessionReviewTests {
    /// After a break each piece held stays on screen until its own read answers; one whose read fails keeps its rows, says its
    /// failure, and is read again on Try Again. A list no screen has open is let go once the person is read.
    @Test func whatIsHeldStaysWhileItIsReadAgainAndAPieceWhoseReadFailsKeepsItsRowsAndSaysSo() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: elsewhere)
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        try await breakStream(bench, stream)
        let me = try await bench.asked("GET /v1/me")
        #expect(bench.store.threads[elsewhere] != nil, "a list no screen has open stays until the person is read")
        me.answer(try Wire.answer("me", seq: 30))
        let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        #expect(bench.store.threads[elsewhere] == nil && bench.store.threads[channelID]?.map(\.id) == [threadID])
        list.reply(.failure(.unreachable("gone")))
        try await bench.asked("GET /v1/threads/\(threadID)").reply(.failure(.unreachable("gone")))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.failed == [.channel(channelID): .unreachable("gone"), .thread(threadID): .unreachable("gone")])
        #expect(bench.store.threads[channelID]?.map(\.id) == [threadID] && bench.store.thread?.id == threadID && bench.store.messages.map(\.seq) == [1, 2])
        bench.store.retry(.channel(channelID))
        try await bench.answerChannel(at: 31) { $0["threads"] = [] }
        await bench.until { bench.store.threads[channelID]?.isEmpty == true }
        bench.store.retry(.thread(threadID))
        #expect(bench.store.messages.map(\.seq) == [1, 2], "asked again, its rows stay until the answer")
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 31) { $0["title"] = "Again" })
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 31) { $0["messages"] = [] })
        await bench.until { bench.store.thread?.title == "Again" }
        #expect(bench.store.messages.isEmpty && bench.store.failed.isEmpty)
    }

    /// The read again of the thread open at the break answers after another was opened: neither its answer nor its refusal touches
    /// the thread open now.
    @Test(arguments: [false, true])
    func theReadAgainOfAThreadNoLongerOpenLeavesTheOneOpenNow(_ refused: Bool) async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: threadID)
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        let late = try await bench.asked("GET /v1/threads/\(threadID)")
        bench.store.open(thread: turnThread)
        let other = try await bench.asked("GET /v1/threads/\(turnThread)")
        if refused {
            let gone = try Exchange("refusal-not-found", in: "wire")
            late.answer(HTTPResponse(status: gone.status, body: gone.body))
        } else {
            late.answer(try Wire.answer("thread", seq: 30))
            try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 30))
        }
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.openThread == turnThread && bench.store.thread == nil && bench.store.messages.isEmpty)
        other.answer(try Wire.answer("thread-turn-open", seq: 31))
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 31))
        await bench.until { bench.store.thread != nil }
        #expect(bench.store.thread?.id == turnThread)
    }

    /// A post and a new thread the server took, though their answers were lost with the connection, are in the reads again: their
    /// failed rows go, so nothing shows twice.
    @Test func aPostAndAThreadTheServerTookAreNotLeftFailedBesideThemAfterABreak() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(channel: channelID)
        try await bench.open(thread: threadID)
        let post = try #require(bench.store.post("Ready."))
        try await bench.asked("POST /v1/threads/\(threadID)/messages").reply(.failure(.unreachable("gone")))
        let start = try #require(bench.store.startThread(in: channelID, text: "Ready to ship."))
        try await bench.asked("POST /v1/channels/\(channelID)/threads").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.pending.count == 2 && bench.store.pending.allSatisfy { $0.failed != nil } }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.answerChannel(at: 30) { page in
            let rows = page["threads"] as? [[String: Any]] ?? []
            page["threads"] = rows + [started(start, rows.first)]
        }
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 30))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 30) { page in
            let lines = page["messages"] as? [[String: Any]] ?? []
            page["messages"] = lines + [posted(post, lines.last)]
        })
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.pending.isEmpty)
        #expect(bench.store.messages.map(\.seq) == [1, 2, 3] && bench.store.threads[channelID]?.map(\.id) == [nextThread, threadID])
    }

    @Test func aStopWhileThePersonIsReadSaysNoFailure() async throws {
        let bench = Bench()
        bench.store.start()
        _ = try await bench.asked("GET /v1/me")
        bench.store.stop()
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.failed.isEmpty && bench.store.connection == .stopped)
    }

    /// A stop is final: the store does not start again, and asks nothing.
    @Test func aStoppedStoreDoesNotStartAgain() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.stop()
        bench.store.start()
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.connection == .stopped && bench.desk.asked.count == 0 && bench.gets == ["GET /v1/me"])
    }

    /// A post in flight at a stop, whether its request ends with the stop or its answer still comes, changes nothing after it.
    @Test(arguments: [false, true])
    func aPostInFlightAtAStopChangesNothingAfterIt(_ answered: Bool) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        bench.desk.deaf.withLock { $0 = answered }
        let id = try #require(bench.store.post("Ready."))
        let post = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        bench.store.stop()
        let mark = bench.said.count
        if answered { post.answer(try Wire.answer("message-posted", seq: 9) { $0 = posted(id, $0) }) }
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.pending.map(\.failed) == [nil] && bench.store.messages.map(\.seq) == [1, 2])
        #expect(bench.said[mark...].filter { !$0.isEmpty } == [], "nothing is said after the stop but the store's own work")
    }

    /// An answer to an ask in flight at a stop, whether its request ends with the stop or the server's refusal still comes, leaves no
    /// refusal.
    @Test(arguments: [false, true])
    func anAnswerInFlightAtAStopLeavesNoRefusal(_ answered: Bool) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await openAsk(bench)
        bench.desk.deaf.withLock { $0 = answered }
        bench.store.answer(ask: theAsk, with: .allow)
        let answer = try #require(await bench.desk.asked.next())
        bench.store.stop()
        let mark = bench.said.count
        if answered { answer.answer(try Wire.answer("refusal-answer-already", in: "wire-next", seq: 25)) }
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.refusals.isEmpty && bench.store.answering.isEmpty)
        #expect(bench.said[mark...].filter { !$0.isEmpty } == [], "nothing is said after the stop but the store's own work")
    }

    /// A read in flight at a stop is answered that the sign-in ended: the stopped store is not told it was signed out.
    @Test func anEndedSignInAnsweredAfterAStopIsNotUsed() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.desk.deaf.withLock { $0 = true }
        bench.store.open(channel: channelID)
        let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        bench.store.stop()
        list.reply(.failure(.signIn(.ended)))
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.connection == .stopped)
    }

    /// The same for the reads of who can be added and of a folded work's steps: told no sign-in ended after a stop, though it did.
    @Test(arguments: ["GET /v1/channels/\(channelID)/candidates", "GET /v1/threads/\(turnThread)/steps/\(turnThread)%2E3"])
    func anEndedSignInAnsweredAfterAStopIsNotUsedByARead(_ route: String) async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        bench.desk.deaf.withLock { $0 = true }
        if route.hasSuffix("candidates") { bench.store.readCandidates(of: channelID) } else { bench.store.toggle(steps: "\(turnThread).3") }
        let read = try await bench.asked(route)
        bench.store.stop()
        read.reply(.failure(.signIn(.ended)))
        await bench.until { bench.store.running == 0 }
        #expect(bench.store.connection == .stopped)
    }

    /// A thread seen before shows at once, true at no cursor: nothing is written from it, its composer offers nothing, until its read
    /// answers.
    @Test func aThreadShownAtNoCursorOffersNoWriteUntilItsReadAnswers() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await openAsk(bench)
        bench.store.open(thread: turnThread)
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 21) { thread in
            thread["owner"] = bob
            thread["agent"] = ["id": "claude-code", "for_person": bob, "direct": "owner", "direct_effective": "owner"]
        })
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 21))
        await bench.until { bench.store.thread?.id == turnThread && bench.store.running == 1 }
        #expect(bench.store.threadScreen(now: .now)?.composer == ThreadComposer(canPost: true, sendOrQueue: true, canInterrupt: true, refused: nil, commentsOnly: false))
        bench.store.open(thread: askingThread)
        #expect(askState(bench) == .open)
        bench.store.answer(ask: theAsk, with: .allow)
        bench.store.open(thread: turnThread)
        #expect(bench.store.threadScreen(now: .now)?.composer == ThreadComposer(canPost: false, sendOrQueue: false, canInterrupt: false, refused: nil, commentsOnly: false))
        #expect(bench.store.post("Ready.") == nil)
        bench.store.interrupt()
        #expect(bench.store.pending.isEmpty && bench.store.answering.isEmpty)
        let reads = [try #require(await bench.desk.asked.next()).line, try #require(await bench.desk.asked.next()).line]
        #expect(Set(reads) == ["GET /v1/threads/\(askingThread)", "GET /v1/threads/\(turnThread)"], "each opened thread is read, in either order: two tasks ask")
        #expect(bench.desk.requests.withLock { $0.filter { $0.hasPrefix("POST") } }.isEmpty)
    }

    /// The person's post is answered while its thread, opened again, is shown at no cursor: its row stays until the read places it.
    @Test func aPostAnsweredWhileItsThreadIsShownAtNoCursorStaysUntilTheReadPlacesIt() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Ready."))
        let post = try await bench.asked("POST /v1/threads/\(threadID)/messages")
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        bench.store.open(thread: threadID)
        let read = try await bench.asked("GET /v1/threads/\(threadID)")
        post.answer(try Wire.answer("message-posted", seq: 9) { $0 = posted(id, $0) })
        await bench.until { bench.store.running == 2 }
        #expect(bench.store.outgoing.map(\.clientID) == [id], "the post is not lost while its thread is at no cursor")
        read.answer(try Wire.answer("thread", seq: 9))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 9) { page in
            let lines = page["messages"] as? [[String: Any]] ?? []
            page["messages"] = lines + [posted(id, lines.last)]
        })
        await bench.until { bench.store.outgoing.isEmpty }
        #expect(bench.store.messages.map(\.seq) == [1, 2, 3] && bench.store.pending.isEmpty)
    }

    /// A thread started while its channel's list is read is answered before the list: its row stays at the top until the list holds it.
    @Test func aThreadAnsweredWhileItsChannelIsReadStaysUntilTheListHoldsIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        let id = try #require(bench.store.startThread(in: channelID, text: "Ready to ship."))
        try await bench.asked("POST /v1/channels/\(channelID)/threads").answer(try Wire.answer("thread-created", seq: 5) { $0 = started(id, $0) })
        await bench.until { bench.store.running == 2 }
        #expect(bench.store.starting(in: channelID).map(\.clientID) == [id])
        list.answer(try Wire.answer("channel-threads", seq: 3))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 3))
        await bench.until { bench.store.threads[channelID] != nil }
        #expect(bench.store.starting(in: channelID).map(\.clientID) == [id])
        stream.write(try Wire.frame("thread-added") { $0["object"] = started(id, $0["object"]) })
        await bench.until { bench.store.starting(in: channelID).isEmpty }
        #expect(bench.store.threads[channelID]?.map(\.id) == [nextThread, threadID])
    }

    /// Try Again after an older page failed asks that page again: the thread, its divider and its rows stay.
    @Test func aRetryAfterAnOlderPageFailedAsksThatPageAgainAndKeepsTheThread() async throws {
        let bench = Bench()
        _ = try await bench.launch()
        bench.store.open(thread: threadID)
        try await bench.asked("GET /v1/threads/\(threadID)").answer(try Wire.answer("thread", seq: 5))
        try await bench.asked("GET /v1/threads/\(threadID)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 5) { page in
            page["messages"] = (page["messages"] as? [[String: Any]])?.filter { $0["seq"] as? Int == 2 }
            page["last_read_seq"] = 1
        })
        await bench.until { bench.store.thread != nil && bench.store.running == 1 }
        #expect(bench.store.unreadFrom == 2)
        bench.store.older()
        try await bench.asked("GET /v1/threads/\(threadID)/messages?before_seq=2&limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.thread(threadID)] != nil }
        bench.store.retry(.thread(threadID))
        #expect(bench.store.unreadFrom == 2 && bench.store.messages.map(\.seq) == [2])
        try await bench.asked("GET /v1/threads/\(threadID)/messages?before_seq=2&limit=50").answer(try Wire.answer("thread-messages", seq: 5))
        await bench.until { bench.store.messages.count == 2 }
        #expect(bench.store.failed.isEmpty && bench.store.unreadFrom == 2)
    }

    /// A post's answer says the channel's `unread`, and only that: a shared change of the channel below it, heard after, still
    /// renames it, and the person's own event below it does not take back what the answer said of `unread`.
    @Test func aChannelChangeBelowAPostsAnswerStillRenamesItButDoesNotUnreadIt() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: true)
        try await bench.open(thread: threadID)
        let id = try #require(bench.store.post("Ready."))
        try await bench.asked("POST /v1/threads/\(threadID)/messages").answer(try Wire.answer("message-posted", seq: 9) { answer in
            answer = posted(id, answer)
            answer["author"] = bob
        })
        await bench.until { bench.store.pending.isEmpty }
        #expect(bench.store.me?.channels.first?.unread == false)
        stream.write(try Wire.frame("channel-changed", id: 7) { change in
            var channel = change["object"] as? [String: Any] ?? [:]
            (channel["unread"], channel["read_up_to"], channel["name"], channel["agents_paused"]) = (nil, nil, "shipping", true)
            change["object"] = channel
        })
        await bench.until { bench.store.cursor == Cursor(7) }
        let renamed = try #require(bench.store.me?.channels.first)
        #expect(renamed.name == "shipping" && renamed.agentsPaused && renamed.unread == false)
        stream.write(try Wire.frame("channel-added", id: 8) { added in
            var channel = added["object"] as? [String: Any] ?? [:]
            channel["unread"] = true
            added["object"] = channel
        })
        await bench.until { bench.store.cursor == Cursor(8) }
        #expect(bench.store.me?.channels.first?.unread == false)
    }

    /// A list whose read again failed is held at no cursor: an older page asked of it asks nothing and leaves its failure said,
    /// and Try Again reads it.
    @Test func aListWhoseReadAgainFailedAsksNoPageAndKeepsItsFailure() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(channel: channelID)
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").answer(try Wire.answer("channel-threads-first-page", seq: 0))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 0))
        await bench.until { bench.store.threads[channelID] != nil }
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50").reply(.failure(.unreachable("gone")))
        _ = try #require(await bench.desk.opened.next())
        bench.store.more(channel: channelID)
        #expect(bench.store.failed == [.channel(channelID): .unreachable("gone")])
        bench.store.retry(.channel(channelID))
        try await bench.answerChannel(at: 31)
        await bench.until { bench.store.failed.isEmpty && bench.store.running == 1 }
        #expect(bench.gets.filter { $0.contains("before=") }.isEmpty)
    }

    /// A thread whose read again failed is held at no cursor: a word past the next asks nothing and leaves its failure said, and Try
    /// Again reads it.
    @Test func aThreadWhoseReadAgainFailedTakesNoWordsAndKeepsItsFailure() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.asked("GET /v1/threads/\(turnThread)").reply(.failure(.unreachable("gone")))
        let again = try #require(await bench.desk.opened.next())
        again.write(Wire.hello(), Wire.live(cursor: 30), words(3, " late"), try Wire.frame("channel-changed", id: 31))
        await bench.until { bench.store.cursor == Cursor(31) }
        #expect(bench.store.failed == [.thread(turnThread): .unreachable("gone")] && bench.desk.asked.count == 0)
        bench.store.retry(.thread(turnThread))
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 31))
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 31))
        await bench.until { bench.store.threadScreen(now: .now)?.composer.canPost == true }
        #expect(bench.store.failed.isEmpty)
    }

    /// The read for missed words holds only the thread, not its messages: it moves no cursor, so a message below its `Seq`, heard
    /// after it, still joins.
    @Test func aMessageBelowTheReadForMissedWordsStillJoins() async throws {
        let bench = Bench()
        let stream = try await bench.launch(at: 9)
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn", at: 9)
        stream.write(words(3, " late"))
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 11))
        await bench.until { bench.store.running == 1 }
        stream.write(try Wire.frame("message-added", id: 10) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            (message["thread_id"], message["seq"], message["id"], message["event"]) = (turnThread, 6, "\(turnThread).6", 10)
            frame["object"] = message
        })
        await bench.until { bench.store.cursor == Cursor(10) }
        #expect(bench.store.messages.map(\.seq) == [1, 2, 3, 4, 5, 6])
    }

    /// The read for missed words that fails says nothing: Try Again would ask an older page, and the next word past it asks again.
    @Test func aFailedReadForMissedWordsSaysNothingAndTheNextWordAsksAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await bench.open(thread: turnThread, "thread-turn-open", "thread-messages-turn")
        stream.write(words(3, " late"))
        try await bench.asked("GET /v1/threads/\(turnThread)").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.running == 1 }
        #expect(bench.store.failed.isEmpty)
        stream.write(words(4, " later"))
        _ = try await bench.asked("GET /v1/threads/\(turnThread)")
    }

    /// A thread taken away for everyone, heard while a list is read, reads the person once: its replay on the list's answer, after
    /// the person was read past it, asks nothing.
    @Test func aThreadRemovedForEveryoneReplayedOnAListsAnswerDoesNotReadThePersonAgain() async throws {
        let bench = Bench()
        let stream = try await bench.launch(unread: true)
        bench.store.open(channel: channelID)
        let list = try await bench.asked("GET /v1/channels/\(channelID)/threads?limit=50")
        stream.write(try Wire.frame("thread-removed", id: 5) { removed in
            var object = removed["object"] as? [String: Any] ?? [:]
            object["channel"] = nil
            removed["object"] = object
        })
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 6) { me in
            me["channels"] = [["id": channelID, "name": "app", "agents_paused": false, "unread": true]]
        })
        await bench.until { bench.store.cursor == Cursor(5) && bench.store.running == 2 }
        list.answer(try Wire.answer("channel-threads", seq: 3))
        try await bench.asked("GET /v1/channels/\(channelID)/members").answer(try Wire.answer("channel-members", seq: 3))
        await bench.until { bench.store.threads[channelID] != nil }
        #expect(!bench.store.asking.contains(.me) && bench.gets.filter { $0 == "GET /v1/me" }.count == 2)
    }

    /// An older page's failure stays said while the read for missed words is asked, and Try Again still asks that page.
    @Test func theReadForMissedWordsLeavesAnOlderPagesFailure() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        bench.store.open(thread: turnThread)
        try await bench.asked("GET /v1/threads/\(turnThread)").answer(try Wire.answer("thread-turn-open", seq: 0))
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 0) { page in
            page["messages"] = (page["messages"] as? [[String: Any]])?.filter { $0["seq"] as? Int == 5 }
        })
        await bench.until { bench.store.thread != nil && bench.store.running == 1 }
        bench.store.older()
        try await bench.asked("GET /v1/threads/\(turnThread)/messages?before_seq=5&limit=50").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.thread(turnThread)] != nil }
        stream.write(words(3, " late"))
        _ = try await bench.asked("GET /v1/threads/\(turnThread)")
        #expect(bench.store.failed == [.thread(turnThread): .unreachable("gone")])
    }

    /// A refusal, and the answer pressed on an ask settled since, are let go by a break: the thread read again says where it stands.
    @Test func aBreakLetsGoOfRefusalsAndOfWhatWasPressedOnAnAskSettledSince() async throws {
        let bench = Bench()
        let stream = try await bench.launch()
        try await openAsk(bench)
        bench.store.answer(ask: theAsk, with: .allow)
        try #require(await bench.desk.asked.next()).answer(try Wire.answer("refusal-answer-already", in: "wire-next", seq: 25))
        await bench.until { bench.store.refusals[theAsk] != nil }
        #expect(bench.store.pressed[theAsk] != nil)
        try await breakStream(bench, stream)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30))
        try await bench.asked("GET /v1/threads/\(askingThread)").answer(try Wire.answer("thread", seq: 30) { thread in
            thread["id"] = askingThread
            thread["channel_id"] = elsewhere
        })
        try await bench.asked("GET /v1/threads/\(askingThread)/messages?limit=50").answer(try Wire.answer("thread-messages-ask", seq: 30))
        _ = try #require(await bench.desk.opened.next())
        #expect(bench.store.refusals.isEmpty && bench.store.pressed[theAsk] == nil)
    }
}

/// Ends the stream and lets the wait before the next connection pass: the person is asked next.
@MainActor
func breakStream(_ bench: Bench, _ stream: StreamDesk.Opened) async throws {
    #expect(await bench.clock.sleeps.next() == SessionStore.silence)
    stream.writer.finish()
    bench.clock.advance(by: try #require(await bench.clock.sleeps.next()))
}
