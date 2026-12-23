import AppKit
import Foundation
import SailAPI
import SailChat
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailPanels
import SailSession
@testable import SailShell
import Testing

/// The thread pane over the store, the store over recorded answers a test gives through the real path and a clock it holds, in a
/// window never ordered in: what it draws of a thread, and what the person's posts, answers, stops and new threads ask.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ThreadPaneTests {
    typealias Bench = ChannelsViewTests.Bench
    static let agents = "00000000-0000-7000-8000-000000000008", turn = "00000000-0000-7000-8000-000000000009", asking = "00000000-0000-7000-8000-000000000014"
    static let ada = "fde_00000000000000000000000000000001", bob = "fde_00000000000000000000000000000002"
    static let theAsk = "\(asking).2"

    /// The section launched as `person`, its channel `channel`, live; the channel's threads and members answered from `page` and
    /// `members` of `folder`.
    @discardableResult
    static func launch(
        _ bench: Bench, as person: String = bob, channel: String = Wire.channel, page: String = "channel-threads", members: (name: String, folder: String) = ("channel-members", "wire"),
        _ change: (inout [String: Any]) -> Void = { _ in }
    ) async throws -> StreamDesk.Opened {
        bench.store.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { me in
            me["person"] = ["id": person, "name": person == ada ? "Ada Lovelace" : "Bob"]
            me["channels"] = [["id": channel, "name": channel == agents ? "agents" : "app", "agents_paused": false, "unread": true]]
        })
        let opened = try #require(await bench.desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 0))
        try await bench.asked("GET /v1/channels/\(channel)/threads?limit=50").answer(try Wire.answer(page, seq: 0, change))
        try await bench.asked("GET /v1/channels/\(channel)/members").answer(try Wire.answer(members.name, in: members.folder, seq: 0))
        await bench.until { bench.view.channelsPanel.said(of: bench.view.chosen ?? "") != [PanelWords.loading] }
        return opened
    }

    /// Thread `id` chosen and read from `thread` and `messages`, the page as `change` leaves it.
    static func open(
        _ bench: Bench, _ id: String = Wire.thread, thread: String = "thread", messages: String = "thread-messages", at cursor: Int = 7, _ change: (inout [String: Any]) -> Void = { _ in }
    ) async throws {
        bench.view.channelsPanel.choose(id)
        try await bench.asked("GET /v1/threads/\(id)").answer(try Wire.answer(thread, seq: cursor))
        try await bench.asked("GET /v1/threads/\(id)/messages?limit=50").answer(try Wire.answer(messages, seq: cursor, change))
        await bench.until { bench.view.pane.header != nil && bench.store.thread?.id == id && !bench.store.messages.isEmpty }
        bench.view.layoutSubtreeIfNeeded()
    }

    /// The messages of the recorded ask's thread up to its open ask, the person read to its first.
    static func askOpen(_ page: inout [String: Any]) {
        page["messages"] = (page["messages"] as? [[String: Any]] ?? []).filter { ($0["seq"] as? Int ?? 0) <= 2 }.map { message in
            var message = message, ask = message["ask"] as? [String: Any]
            ask?["answered"] = nil
            message["ask"] = ask
            return message
        }
        page["last_read_seq"] = 2
    }

    /// The thread with an agent working in it, the turn's text not heard yet: the person's message alone.
    static func turnOpen(_ page: inout [String: Any]) {
        page["messages"] = (page["messages"] as? [[String: Any]] ?? []).filter { $0["seq"] as? Int == 1 }
        page["last_read_seq"] = 1
    }

    static func pane(_ bench: Bench) -> ThreadPane {
        bench.view.pane
    }

    static func view<View: NSView>(_ bench: Bench, _ key: ThreadLine.Key, as _: View.Type = View.self) throws -> View {
        try #require(bench.view.pane.conversation.views[key] as? View, "no \(View.self) for \(key): \(bench.view.pane.conversation.lines.map(\.key))")
    }

    /// A thread seen before paints from what the store kept the moment it is chosen again, before any request is answered; shown
    /// so, in a key window and at its newest message, it is not marked read until its read answers, as the mark would cover messages
    /// its page has not shown yet: its read is all that is asked.
    @Test func aThreadSeenBeforePaintsAtOnceAskingNothingFirst() async throws {
        let bench = try Bench()
        try await Self.launch(bench) { $0["threads"] = [try? ChannelsViewTests.row(Wire.thread, "Launch checklist", activity: 7), try? ChannelsViewTests.row("t-other", "Other", activity: 3)].compactMap(\.self) }
        try await Self.open(bench)
        let lines = bench.view.pane.conversation.lines.filter { $0.key != .new }
        bench.view.channelsPanel.choose("t-other")
        _ = try await bench.asked("GET /v1/threads/t-other")
        #expect(bench.view.pane.conversation.lines.isEmpty && bench.view.pane.header == nil)
        let asked = bench.desk.requests.withLock { $0.count }
        bench.view.pane.seen = { _ in true }
        bench.view.channelsPanel.choose(Wire.thread)
        #expect(bench.view.pane.conversation.lines == lines && !lines.isEmpty && bench.view.pane.header?.facts.title == "Launch checklist", "the New divider waits for the read")
        try await bench.asked("GET /v1/threads/\(Wire.thread)").answer(try Wire.answer("thread", seq: 8) { $0["last_read_seq"] = 1 })
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 8))
        _ = try await bench.asked("POST /v1/threads/\(Wire.thread):read")
        let since = bench.desk.requests.withLock { Array($0.dropFirst(asked)) }
        #expect(since == ["GET /v1/threads/\(Wire.thread)", "GET /v1/threads/\(Wire.thread)/messages?limit=50", "POST /v1/threads/\(Wire.thread):read"], "\(since)")
    }

    /// A thread read for the first time stands its conversation's skeleton (``ThreadLoader``) over the conversation's foot, in the
    /// chat's column, never inside the conversation. Read within
    /// 150 ms, the conversation takes its place at once; read later, it fades in as the skeleton fades out.
    @Test(arguments: [0.1, 0.4]) func aThreadBeingReadStandsItsSkeletonUntilItsRead(waited: Double) async throws {
        let bench = try Bench()
        try await Self.launch(bench) { $0["threads"] = [try? ChannelsViewTests.row(Wire.thread, "Launch checklist", activity: 7)].compactMap(\.self) }
        let pane = Self.pane(bench), clock = Tick()
        pane.loader.clock = { clock.now }
        bench.view.channelsPanel.choose(Wire.thread)
        let asked = try await bench.asked("GET /v1/threads/\(Wire.thread)")
        await bench.until { pane.loader.stands }
        bench.view.layoutSubtreeIfNeeded()
        #expect(!pane.loader.isHidden && pane.conversation.lines.isEmpty && pane.header == nil && pane.loader.superview === pane)
        #expect(pane.loader.frame.maxY <= pane.conversation.frame.maxY && pane.loader.frame.height == SkeletonMeasure.height(of: ThreadLoader.rows) + SkeletonMeasure.slowLine)
        #expect(pane.loader.hitTest(NSPoint(x: pane.loader.frame.midX, y: pane.loader.frame.midY)) == nil, "the conversation under it keeps its clicks")
        clock.now += waited
        try asked.answer(try Wire.answer("thread", seq: 7))
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 7))
        await bench.until { pane.header != nil && !pane.conversation.lines.isEmpty }
        // The loader's own word, not the animation on the layer, which a slow machine may have finished and let go by now.
        let fades = pane.loader.arrival != nil
        #expect(fades == (waited >= Look.Timing.skeletonDelay), "only a loader that showed hands over by a fade")
        #expect(waited >= Look.Timing.skeletonDelay || !pane.loader.stands, "a fast read leaves nothing standing")
    }

    /// A clock a test moves by hand.
    @MainActor final class Tick {
        var now = Date(timeIntervalSince1970: 0)
    }

    /// A thread open in the channel's threads stands under one header row, its own, led by `# app`, which shows the channel's page;
    /// the channel's header, with its switch and its members, stands only over that page.
    @Test func aThreadHasOneHeaderRowWhoseChannelGoesToTheChannelsPage() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let view = bench.view
        #expect(view.header?.isHidden == false && view.pane.header == nil, "the channel's page shows its header")
        try await Self.open(bench)
        let thread = try #require(view.pane.header)
        #expect(view.header?.isHidden == true && view.pane.frame == view.bounds, "a second header row stands over the thread's")
        #expect(thread.channel == "# app")
        thread.onChannel()
        await bench.until { view.pane.header == nil }
        #expect(view.place == .channel(Wire.channel, part: .threads, thread: nil) && view.header?.isHidden == false)
        view.channelsPanel.onNewThread()
        let writing = try #require(view.pane.header)
        #expect(view.header?.isHidden == true && writing.channel == "# app", "a new thread stands under its own header too")
        writing.onChannel()
        #expect(view.pane.showing == .none && view.header?.isHidden == false, "the channel's button does nothing while a new thread is written")
    }

    /// The main actor run a bounded number of turns, so that whatever a call set going has asked what it would.
    static func settle() async {
        for _ in 0 ..< 200 {
            await Task.yield()
        }
    }

    /// The conversation draws the store's screen line for line, each by its component, under the thread's header.
    @Test func theLinesAreTheScreensEachByItsComponent() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        try await Self.open(bench)
        let screen = try #require(bench.store.threadScreen(now: ChannelsViewTests.now))
        let pane = bench.view.pane
        #expect(pane.conversation.lines == screen.lines && pane.conversation.lines.map(\.key) == [.new, .message("\(Wire.thread).1"), .message("\(Wire.thread).2")])
        for line in screen.lines {
            guard case let .message(facts) = line.facts else { continue }
            #expect(try Self.view(bench, line.key, as: MessageRow.self).facts == facts)
        }
        #expect(pane.header?.facts == screen.head && pane.actions.drawers.isEmpty && pane.actions.controls.isEmpty && pane.actions.task != nil && pane.state == nil)
    }

    /// A reply shows at once in the pending strength, the composer emptied, and is the person's own message once the server has it.
    @Test func aPostShowsAtOncePendingThenSent() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.ada)
        try await Self.open(bench)
        let composer = bench.view.pane.composer
        composer.text = "Ready."
        composer.sendPressed()
        let id = try #require(bench.store.pending.first?.clientID)
        #expect(composer.text.isEmpty && bench.view.pane.conversation.lines.last == ThreadLine(key: .mine(id), facts: .message(.mine(by: "Ada Lovelace", at: "just now", text: "Ready.", sending: .pending, grouped: true))))
        #expect(try Self.view(bench, .mine(id), as: MessageRow.self).mine?.pending == true)
        let post = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(post.request.body)["when"] as? String == "now")
        post.answer(try Wire.answer("message-posted", seq: 8) { message in
            message["seq"] = 3
            message["id"] = "\(Wire.thread).3"
            message["text"] = "Ready."
            message["client_id"] = id.rawValue
        })
        await bench.until { bench.store.pending.isEmpty }
        let came = Ago.said(ChannelsViewTests.now.timeIntervalSince(try #require(bench.store.messages.last?.at)))
        #expect(bench.view.pane.conversation.lines.last == ThreadLine(key: .message("\(Wire.thread).3"), facts: .message(.mine(by: "Ada Lovelace", at: came, text: "Ready.", sending: .sent, grouped: true))))
        #expect(try Self.view(bench, .message("\(Wire.thread).3"), as: MessageRow.self).mine?.pending == false)
    }

    /// A post whose answer never came says it is not known whether it was sent, never that it was not, with Try Again, which sends
    /// it again under the same client id; one the server then refuses in words says why.
    @Test func aPostNotKnownSaysSoAndTriesAgainUnderItsClientID() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.ada)
        try await Self.open(bench)
        bench.view.pane.composer.text = "Ready."
        bench.view.pane.composer.sendPressed()
        let id = try #require(bench.store.pending.first?.clientID)
        try await bench.asked("POST /v1/threads/\(Wire.thread)/messages").reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { bench.store.pending.first?.failed != nil }
        let row = try Self.view(bench, .mine(id), as: MessageRow.self)
        #expect(row.facts == .mine(by: "Ada Lovelace", at: "just now", text: "Ready.", sending: .unconfirmed, grouped: true) && row.reason?.string == "Not known whether it was sent.")
        #expect(bench.view.pane.said.last == "Ready., not confirmed")
        let again = try #require(row.again)
        again.performClick(nil)
        let retried = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
        #expect(try object(retried.request.body)["client_id"] as? String == id.rawValue)
        retried.answer(try Wire.answer("refusal-client-id-reused", seq: 9))
        await bench.until { bench.store.pending.first?.failed != nil }
        let refused = try Self.view(bench, .mine(id), as: MessageRow.self)
        #expect(refused.reason?.string == "Client id 'msg-2' was already used for another message." && bench.view.pane.said.last == "Ready., not sent")
    }

    /// While the agent's turn is open, Return queues the reply after its step and the composer says Queue; Stop stops the turn.
    @Test func returnQueuesWhileATurnIsOpenAndStopStopsIt() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.ada, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.open(bench, Self.turn, thread: "thread-turn-open", messages: "thread-messages-turn", at: 9, Self.turnOpen)
        let composer = bench.view.pane.composer
        #expect(composer.send.title == "Queue" && !composer.stop.isHidden && composer.notice.isHidden)
        composer.text = "Run it again."
        _ = composer.textView(composer.field, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let post = try await bench.asked("POST /v1/threads/\(Self.turn)/messages")
        #expect(try object(post.request.body)["when"] as? String == "after_this_step")
        composer.stopPressed()
        _ = try await bench.asked("POST /v1/threads/\(Self.turn):interrupt")
    }

    /// The recorded thread with its turn open and Codex queued behind it, answering Ada's message.
    static func queued(_ thread: inout [String: Any]) {
        let agent = thread["agent"] as? [String: Any] ?? [:]
        thread["agents"] = [agent, agent.merging(["id": "codex"]) { $1 }]
        thread["queue"] = [["agent": "codex", "message": "\(turn).1", "author": ada, "text_preview": "<@codex> review when ready", "at": "2026-11-27T09:00:00.000Z"]]
    }

    /// The turn's thread chosen and read with Codex queued in it.
    static func openQueued(_ bench: Bench) async throws {
        bench.view.channelsPanel.choose(turn)
        try await bench.asked("GET /v1/threads/\(turn)").answer(try Wire.answer("thread-turn-open", seq: 9, queued))
        try await bench.asked("GET /v1/threads/\(turn)/messages?limit=50").answer(try Wire.answer("thread-messages-turn", seq: 9, turnOpen))
        await bench.until { bench.view.pane.header != nil && bench.store.thread?.id == turn && !bench.store.messages.isEmpty }
        bench.view.layoutSubtreeIfNeeded()
    }

    /// An agent queued behind the open turn has its row between the conversation and the composer, in the composer's column; its
    /// owner's Run now is sent, said under way, and the row goes with the answer, the conversation taking its room; the header's
    /// members say who works and who is next.
    @Test func aQueuedAgentsRowStandsOverTheComposerAndRunNowIsSentFromIt() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.ada, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.openQueued(bench)
        let pane = bench.view.pane, row = ThreadQueueRow(agent: "codex", words: "Codex CLI is next: “@Codex CLI review when ready”", offers: [.runNow, .remove])
        #expect(pane.queue.rows == [row] && !pane.queue.isHidden)
        #expect(pane.header?.members?.agents == [.init(id: "claude-code", name: "Claude Code", state: .working), .init(id: "codex", name: "Codex CLI", state: .next)])
        let box = pane.composer.box.convert(pane.composer.box.bounds, to: pane)
        #expect(pane.queue.frame.minX == box.minX && pane.queue.frame.width == box.width, "the rows are not in the composer's column: \(pane.queue.frame) over \(box)")
        #expect(abs(Double(pane.queue.frame.height) - ThreadQueueMeasure.row - ThreadQueueMeasure.foot) < 0.01)
        #expect(pane.queue.frame.maxY == pane.composer.frame.minY && pane.conversation.frame.maxY == pane.queue.frame.minY)
        pane.queue.onAsk(.runNow, "codex")
        let run = try await bench.asked("POST /v1/threads/\(Self.turn)/queue/codex:run-now")
        #expect(pane.queue.rows.map(\.underWay) == [.runNow])
        run.answer(try Wire.answer("thread-turn-open", seq: 12) { thread in
            Self.queued(&thread)
            thread["queue"] = nil
            thread["turn"] = ["turn_id": "\(Self.turn).2", "agent": "codex", "since": "2026-11-27T09:00:00.000Z"]
        })
        await bench.until { pane.queue.rows.isEmpty }
        bench.view.layoutSubtreeIfNeeded()
        #expect(pane.queue.isHidden && pane.conversation.frame.maxY == pane.composer.frame.minY)
        #expect(pane.header?.members?.agents.map(\.state) == [nil, .working])
    }

    /// Someone who may not direct the queued agent sees its row and is offered nothing; a refusal is said under a row's words,
    /// which makes it taller by the lines it takes.
    @Test func aQueuedAgentsRowOffersNothingToSomeoneWhoMayNotDirectIt() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.bob, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.openQueued(bench)
        #expect(bench.view.pane.queue.rows == [ThreadQueueRow(agent: "codex", words: "Codex CLI is next: “@Codex CLI review when ready”")])
        let refused = ThreadQueueRow(agent: "codex", words: "Codex is next", offers: [.runNow, .remove], failed: "Only this thread’s owner directs its agent. Ask them to stop it, or start a thread of your own.")
        let wide = ThreadQueueBar.height(of: refused, width: 760), narrow = ThreadQueueBar.height(of: refused, width: 300)
        #expect(wide == ThreadQueueMeasure.row + ThreadQueueMeasure.failed.lineHeight + ThreadQueueMeasure.failedFoot && narrow > wide)
        #expect(ThreadQueueBar.height(of: ThreadQueueRow(agent: "codex", words: "Codex is next"), width: 300) == ThreadQueueMeasure.row)
    }

    /// Someone who may not direct the thread's agent is offered no Queue and no Stop while its turn is open: Return posts their
    /// reply, and the composer says theirs is a comment.
    @Test func whoMayNotDirectTheAgentRepliesAsACommentAndIsToldSo() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.bob, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.open(bench, Self.turn, thread: "thread-turn-open", messages: "thread-messages-turn", at: 9, Self.turnOpen)
        let composer = bench.view.pane.composer
        #expect(composer.send.title == "Send" && composer.stop.isHidden)
        #expect(!composer.notice.isHidden && composer.notice.stringValue == "Only this thread’s owner directs its agent. Your reply is a comment, and the agent does not see it.")
        composer.text = "Looks red to me."
        _ = composer.textView(composer.field, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let post = try await bench.asked("POST /v1/threads/\(Self.turn)/messages")
        #expect(try object(post.request.body)["when"] as? String == "now")
    }

    /// An agent's words as they come redraw its speaking line alone: no other line is made or drawn again, nor the header, nor the
    /// list.
    @Test func wordsRedrawOnlyTheSpeakingLine() async throws {
        let bench = try Bench()
        let stream = try await Self.launch(bench, as: Self.ada, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.open(bench, Self.turn, thread: "thread-turn-open", messages: "thread-messages-turn", at: 9, Self.turnOpen)
        let pane = bench.view.pane
        let before = (draws: pane.conversation.draws, header: pane.draws.header, screens: pane.draws.screens, panels: bench.view.draws.panels, views: pane.conversation.views)
        #expect(pane.conversation.lines.last?.facts == .message(.speaking(by: "Claude Code", text: "done", grouped: false)))
        stream.write(try Wire.frame("words") { $0["index"] = 1; $0["text"] = " and more" })
        await bench.until { bench.store.spoken?.text == "done and more" }
        #expect(pane.conversation.lines.last?.facts == .message(.speaking(by: "Claude Code", text: "done and more", grouped: false)))
        #expect(pane.conversation.draws.lines == before.draws.lines && pane.conversation.draws.speaking == before.draws.speaking + 1)
        #expect(pane.conversation.draws.made == before.draws.made + 1 && pane.draws.header == before.header && bench.view.draws.panels == before.panels)
        #expect(pane.draws.screens == before.screens, "the words derived the whole screen again")
        for (key, view) in before.views where key != .speaking {
            #expect(pane.conversation.views[key] === view, "\(key) was made again")
        }
    }

    /// The person asked presses Allow: the card holds it while the answer is on its way, then says who allowed it; the same card.
    @Test func anAskIsAnsweredOnItsCard() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.ada, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.open(bench, Self.asking, thread: "thread-ask-open", messages: "thread-messages-ask", at: 23, Self.askOpen)
        let card = try Self.view(bench, .message(Self.theAsk), as: AskCard.self)
        #expect(card.facts.about == "Claude Code, for Ada Lovelace · wants to run a command" && card.facts.state == .open && card.buttons.map(\.title) == ["Allow", "Don’t allow"])
        bench.view.pane.composer.text = "Go on."
        #expect(bench.view.pane.composer.send.kind == .secondary, "Allow is the one primary while the ask waits")
        try #require(card.buttons.first).performClick(nil)
        let answer = try await bench.asked("POST /v1/threads/\(Self.asking)/messages/\(Self.asking)%2E2:answer")
        #expect(card.facts.state == .sending(.allow) && card.buttons.first?.held == true && card.buttons.last?.isEnabled == false)
        answer.answer(try Wire.answer("ask-answered", in: "wire-next", seq: 27))
        await bench.until { bench.store.answering.isEmpty }
        #expect(try Self.view(bench, .message(Self.theAsk), as: AskCard.self) === card && card.facts.state == .answered("Ada Lovelace allowed it."))
        #expect(card.buttons.allSatisfy(\.isHidden) && card.sentence.isHidden == false)
    }

    /// A change of look paints an ask's card in it, the same card, rather than making it again, so nothing the person chose on it is lost.
    @Test func aChangeOfLookPaintsAnAsksCardWhereItStands() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.ada, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.open(bench, Self.asking, thread: "thread-ask-open", messages: "thread-messages-ask", at: 23, Self.askOpen)
        let card = try Self.view(bench, .message(Self.theAsk), as: AskCard.self), row = try Self.view(bench, .message("\(Self.asking).1"), as: MessageRow.self)
        bench.view.look = .dark
        #expect(try Self.view(bench, .message(Self.theAsk), as: AskCard.self) === card && card.look == .dark)
        #expect(try Self.view(bench, .message("\(Self.asking).1"), as: MessageRow.self) !== row)
    }

    /// An answer the server refuses says its words on the card, which stays open to answer again.
    @Test func aRefusedAnswerSaysItsWordsOnTheCard() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.ada, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.open(bench, Self.asking, thread: "thread-ask-open", messages: "thread-messages-ask", at: 23, Self.askOpen)
        let card = try Self.view(bench, .message(Self.theAsk), as: AskCard.self)
        try #require(card.buttons.first).performClick(nil)
        try await bench.asked("POST /v1/threads/\(Self.asking)/messages/\(Self.asking)%2E2:answer").answer(try Wire.answer("refusal-answer-already", in: "wire-next", seq: 27))
        await bench.until { bench.store.refusals[Self.theAsk] != nil }
        #expect(card.facts.state == .open, "\(card.facts.state)")
        #expect(card.facts.refused == "Sam answered this already.", "\(card.facts.refused ?? "none")")
        #expect(!card.refusal.isHidden && card.buttons.first?.isEnabled == true)
    }

    /// Someone the ask does not ask reads it open, with no buttons.
    @Test func onlyWhomTheAskAsksAnswersIt() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.bob, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.open(bench, Self.asking, thread: "thread-ask-open", messages: "thread-messages-ask", at: 23, Self.askOpen)
        let card = try Self.view(bench, .message(Self.theAsk), as: AskCard.self)
        #expect(card.facts.state == .open && card.buttons.isEmpty && card.facts.about == "Claude Code, for Ada Lovelace · wants to run a command")
        #expect(bench.view.pane.header?.status == Status(.waiting, said: "Waits on Ada Lovelace"))
    }

    /// The New divider stands before the first message unread when the thread was opened.
    @Test func theNewDividerStandsBeforeTheFirstUnread() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        try await Self.open(bench) { $0["last_read_seq"] = 1 }
        let keys = bench.view.pane.conversation.lines.map(\.key)
        #expect(keys == [.message("\(Wire.thread).1"), .new, .message("\(Wire.thread).2")])
        let new = try Self.view(bench, .new, as: MessageRow.self), first = try Self.view(bench, .message("\(Wire.thread).1"), as: MessageRow.self)
        #expect(new.frame.minY > first.frame.maxY && new.frame.height == TextStyle.eyebrow.lineHeight)
    }

    /// Older messages are read once the top of the conversation is in sight, and join above.
    @Test func olderMessagesAreReadWhenTheTopIsInSight() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        try await Self.open(bench) { page in page["messages"] = (page["messages"] as? [[String: Any]])?.filter { $0["seq"] as? Int == 2 } }
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?before_seq=2&limit=50").answer(try Wire.answer("thread-messages", seq: 7))
        await bench.until { bench.store.messages.count == 2 }
        #expect(bench.view.pane.conversation.lines.first?.key == .message("\(Wire.thread).1"))
    }

    /// The thread is marked read only while its window is key and the pane shows it, and again as a newer message comes.
    @Test func theThreadIsReadOnlyWhileItsWindowIsKeyAndItShows() async throws {
        let bench = try Bench()
        let stream = try await Self.launch(bench)
        var key = false
        bench.view.pane.seen = { _ in key }
        try await Self.open(bench)
        #expect(!bench.desk.requests.withLock { $0 }.contains { $0.hasSuffix(":read") } && bench.desk.asked.count == 0)
        key = true
        bench.view.pane.cameIntoSight()
        let read = try await bench.asked("POST /v1/threads/\(Wire.thread):read")
        #expect(try object(read.request.body)["seq"] as? Int == 2)
        read.answer(try Wire.answer("thread-read", seq: 8))
        stream.write(try Wire.frame("message-added", id: 9) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            message["seq"] = 3
            message["id"] = "\(Wire.thread).3"
            frame["object"] = message
        })
        #expect(try object(try await bench.asked("POST /v1/threads/\(Wire.thread):read").request.body)["seq"] as? Int == 3)
        bench.view.isHidden = true
        stream.write(try Wire.frame("message-added", id: 10) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            message["seq"] = 4
            message["id"] = "\(Wire.thread).4"
            frame["object"] = message
        })
        await bench.until { bench.store.messages.count == 4 }
        bench.store.toggle(steps: "steps-4")
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)/steps/steps-4")
    }

    /// New Thread writes a thread in the pane: its title, its first message; the row stands at the top of the list at once and the
    /// thread opens once the server has it.
    @Test func newThreadStartsAThreadAndOpensIt() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        try await Self.open(bench)
        bench.view.channelsPanel.onNewThread()
        let pane = bench.view.pane
        #expect(pane.showing == .composing(channel: Wire.channel, sent: nil) && !pane.title.isHidden && pane.header?.facts.title == ChannelWords.newThread)
        pane.title.field.stringValue = "Launch"
        pane.composer.text = "Ready to ship."
        pane.composer.sendPressed()
        let sent = try #require(pane.starting?.sent)
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "").first == "Launch" && pane.composer.send.isEnabled == false)
        bench.view.channelsPanel.choose(sent.rawValue)
        #expect(bench.store.openThread == nil && pane.showing == .composing(channel: Wire.channel, sent: sent), "the row of a thread not started yet is written, no thread open")
        let start = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(try object(start.request.body)["title"] as? String == "Launch" && object(start.request.body)["text"] as? String == "Ready to ship.")
        start.answer(try Wire.answer("thread-created", seq: 9) { thread in
            thread["id"] = "t-new"
            thread["client_id"] = sent.rawValue
            thread["title"] = "Launch"
            thread["activity"] = 9
        })
        _ = try await bench.asked("GET /v1/threads/t-new")
        #expect(bench.store.openThread == "t-new" && pane.showing == .thread("t-new") && pane.title.isHidden && bench.view.channelsPanel.said(of: bench.view.chosen ?? "").first == "Launch")
    }

    /// New Thread lets go of the thread open, so its row is no longer the one chosen and can be chosen again.
    @Test func aNewThreadWrittenLetsGoOfTheOpenThreadWhoseRowCanBeChosenAgain() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        try await Self.open(bench)
        let panel = bench.view.channelsPanel
        #expect(panel.open == Wire.thread)
        panel.onNewThread()
        #expect(bench.store.openThread == nil && panel.open == nil && bench.view.pane.starting == nil)
        panel.choose(Wire.thread)
        #expect(bench.store.openThread == Wire.thread && panel.open == Wire.thread, "the row could not be chosen")
    }

    /// The new thread's title, hidden once another thread is chosen, gives up the keys it held, which no one sees it take.
    @Test func aNewThreadsTitleHoldsNoKeysOnceItIsHidden() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        bench.view.channelsPanel.onNewThread()
        let pane = bench.view.pane
        #expect(bench.window.makeFirstResponder(pane.title.field) && KeyHolder.isFirst(pane.title.field))
        bench.view.channelsPanel.choose(Wire.thread)
        #expect(pane.title.isHidden && !KeyHolder.isFirst(pane.title.field), "the hidden title holds the keys: \(String(describing: bench.window.firstResponder))")
    }

    /// The row of a thread not started, chosen over an open thread, lets the thread go and is the row chosen.
    @Test func theRowOfAThreadNotStartedIsChosenOverTheOpenThread() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let (sent, first) = try await Self.startLaunch(bench)
        first.answer(try Self.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        try await Self.open(bench)
        bench.view.channelsPanel.choose(sent.rawValue)
        #expect(bench.store.openThread == nil && bench.view.channelsPanel.open == sent.rawValue && bench.view.pane.starting?.sent == sent)
        bench.view.channelsPanel.choose(Wire.thread)
        #expect(bench.store.openThread == Wire.thread && bench.view.channelsPanel.open == Wire.thread)
    }

    /// A new thread written shows nothing of the thread before it: no banner over it, no read mark for it once the window is key, and
    /// a composer made again in a new look is still the new thread's, its words locked while they are on their way.
    @Test func aNewThreadWrittenKeepsNothingOfTheThreadBefore() async throws {
        let bench = try Bench()
        let stream = try await Self.launch(bench, as: Self.ada)
        var key = false
        bench.view.pane.seen = { _ in key }
        try await Self.open(bench) { $0["last_read_seq"] = 1 }
        try await Self.failRead(bench, stream)
        let pane = bench.view.pane
        #expect(pane.banner != nil)
        bench.view.channelsPanel.onNewThread()
        #expect(pane.banner == nil && pane.showing == .composing(channel: Wire.channel, sent: nil))
        key = true
        pane.cameIntoSight()
        await Self.settle()
        #expect(!bench.desk.requests.withLock { $0 }.contains { $0.hasSuffix(":read") }, "the thread before was marked read from a new thread")
        _ = try await Self.startLaunch(bench)
        bench.view.look = .dark
        #expect(!pane.composer.field.isEditable && !pane.title.isEnabled, "the words on their way were unlocked")
    }

    /// The checklist and another thread listed; the checklist read, the other chosen and left unanswered, then the checklist
    /// chosen again: painted from what was kept, its read not answered yet.
    static func backBeforeTheRead(_ bench: Bench) async throws {
        try await Self.launch(bench, as: Self.ada) { $0["threads"] = [try? ChannelsViewTests.row(Wire.thread, "Launch checklist", activity: 7), try? ChannelsViewTests.row("t-other", "Other", activity: 3)].compactMap(\.self) }
        try await Self.open(bench)
        bench.view.channelsPanel.choose("t-other")
        _ = try await bench.asked("GET /v1/threads/t-other")
        bench.view.channelsPanel.choose(Wire.thread)
    }

    /// Until the thread's read answers, the composer keeps what is typed and sends nothing, Return included; then it sends it.
    @Test func aThreadNotReadYetSendsNothingAndKeepsWhatIsTyped() async throws {
        let bench = try Bench()
        try await Self.backBeforeTheRead(bench)
        let composer = bench.view.pane.composer
        composer.text = "Draft."
        _ = composer.textView(composer.field, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(!composer.send.isEnabled && composer.text == "Draft." && bench.store.pending.isEmpty && bench.view.pane.drafts[Wire.thread] == "Draft.")
        try await bench.asked("GET /v1/threads/\(Wire.thread)").answer(try Wire.answer("thread", seq: 7))
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 7))
        await bench.until { composer.send.isEnabled }
        #expect(composer.text == "Draft.")
        composer.sendPressed()
        _ = try await bench.asked("POST /v1/threads/\(Wire.thread)/messages")
    }

    /// An ask's card takes no press until its thread's read answers, and then takes one.
    @Test func anAskTakesNoPressUntilItsThreadIsRead() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.ada, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.open(bench, Self.asking, thread: "thread-ask-open", messages: "thread-messages-ask", at: 23, Self.askOpen)
        bench.view.channelsPanel.choose(Self.turn)
        _ = try await bench.asked("GET /v1/threads/\(Self.turn)")
        bench.view.channelsPanel.choose(Self.asking)
        let card = try Self.view(bench, .message(Self.theAsk), as: AskCard.self)
        #expect(!card.facts.answerable && card.buttons.allSatisfy { !$0.isEnabled })
        try #require(card.buttons.first).performClick(nil)
        #expect(bench.store.answering.isEmpty)
        try await bench.asked("GET /v1/threads/\(Self.asking)").answer(try Wire.answer("thread-ask-open", seq: 23))
        try await bench.asked("GET /v1/threads/\(Self.asking)/messages?limit=50").answer(try Wire.answer("thread-messages-ask", seq: 23, Self.askOpen))
        await bench.until { card.facts.answerable }
        #expect(card.buttons.first?.isEnabled == true && (try? Self.view(bench, .message(Self.theAsk), as: AskCard.self)) === card)
    }

    /// A stopped store takes nothing more from the pane: no post, no stop, no answer.
    @Test func aStoppedStoreTakesNothingFromThePane() async throws {
        let bench = try Bench()
        try await Self.launch(bench, as: Self.ada, channel: Self.agents, page: "channel-threads-ask", members: ("channel-members-agents", "wire-next"))
        try await Self.open(bench, Self.asking, thread: "thread-ask-open", messages: "thread-messages-ask", at: 23, Self.askOpen)
        bench.store.stop()
        let composer = bench.view.pane.composer, card = try Self.view(bench, .message(Self.theAsk), as: AskCard.self)
        composer.text = "Still there?"
        #expect(!composer.send.isEnabled && composer.stop.isHidden && !card.facts.answerable && composer.text == "Still there?")
        _ = composer.textView(composer.field, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        await Self.settle()
        #expect(bench.desk.requests.withLock { $0 }.filter { $0.hasPrefix("POST") } == [], "Return sent from a stopped store")
    }

    /// A store replaced is stopped first, as the shell stops it, and its stop is drawn: nothing more is sent through it, not even the
    /// read mark that drawing would make in a key window with a newer message in sight.
    @Test func aStoreStoppedAsItIsReplacedSendsNothingMore() async throws {
        let bench = try Bench()
        let stream = try await Self.launch(bench)
        try await Self.open(bench)
        stream.write(try Wire.frame("message-added", id: 9) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            (message["seq"], message["id"]) = (3, "\(Wire.thread).3")
            frame["object"] = message
        })
        await bench.until { bench.store.messages.count == 3 }
        bench.view.pane.seen = { _ in true }
        bench.store.stop()
        bench.view.store = SessionStore(client: SailClient(transport: StreamDesk(), token: "tok"))
        await Self.settle()
        #expect(bench.desk.requests.withLock { $0 }.filter { $0.hasPrefix("POST") } == [], "sent through the store replaced")
    }

    /// Once the store no longer asks the server, the side panel's New Thread is off, saying why, and a new thread being written sends
    /// nothing: Send is not offered, and a press starts nothing.
    @Test func aStoppedStoreStartsNoThread() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let panel = bench.view.channelsPanel
        #expect(panel.newThreadOff == nil)
        panel.onNewThread()
        bench.view.pane.composer.text = "Ready to ship."
        bench.store.stop()
        #expect(panel.newThreadOff == "Sail is not reaching your server." && !bench.view.pane.composer.send.isEnabled)
        bench.view.pane.composer.sendPressed()
        await Self.settle()
        #expect(bench.store.pending.isEmpty && bench.view.pane.starting == nil && bench.desk.requests.withLock { $0 }.filter { $0.hasPrefix("POST") } == [])
    }

    /// A new thread whose answer never came may be started: its words are locked to those sent and Send asks again with them under
    /// the same client id, so a lost answer cannot make it twice; a refusal of a retry for its rate unlocks nothing.
    @Test func aNewThreadNotKnownKeepsItsWordsAndItsClientIDThroughARefusalOfItsRetry() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let (sent, first) = try await Self.startLaunch(bench)
        let pane = bench.view.pane
        #expect(!pane.title.isEnabled && !pane.composer.field.isEditable, "on its way, its words are the ones sent")
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        for _ in 1 ... 2 {
            #expect(pane.composer.notice.stringValue == Self.notKnown && !pane.composer.notice.isHidden)
            #expect(!pane.title.isEnabled && !pane.composer.field.isEditable && pane.composer.send.isEnabled && bench.view.channelsPanel.said(of: bench.view.chosen ?? "").first == "Launch")
            #expect(bench.view.channelsPanel.facts(sent.rawValue)?.row.detail == "Not confirmed")
            pane.title.field.stringValue = "Launch today"
            pane.composer.text = "Ready to ship today."
            pane.composer.sendPressed()
            let again = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
            #expect(again.request.body == first.request.body && pane.starting?.sent == sent && bench.store.pending.count == 1)
            #expect(pane.title.field.stringValue == "Launch" && pane.composer.text == "Ready to ship.", "the words stay the ones sent")
            again.answer(try Self.slowDown())
            await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        }
    }

    /// A new thread refused at once made nothing: sent again as it was it is the same thread, and with other words another,
    /// under another client id, in place of the one refused. Those words, once sent, are no draft: when their answer never
    /// comes and the person starts a new thread again, the composer is empty, so nothing writes them a second time.
    @Test func otherWordsAfterARefusalAreAnotherThreadAndNoDraftOnceSent() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let (sent, first) = try await Self.startLaunch(bench)
        let pane = bench.view.pane
        first.answer(try Self.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        #expect(pane.composer.notice.stringValue == "Slow down." && pane.title.isEnabled && pane.composer.field.isEditable)
        #expect(bench.view.channelsPanel.facts(sent.rawValue)?.row.detail == "Not started")
        pane.composer.sendPressed()
        let same = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(same.request.body == first.request.body, "refused and sent again as it was, it is the same thread")
        same.answer(try Self.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        pane.composer.text = "Ready to ship today."
        pane.composer.sendPressed()
        let other = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        let second = try #require(pane.starting?.sent)
        #expect(try object(other.request.body)["client_id"] as? String == second.rawValue && second != sent && bench.store.pending.map(\.text) == ["Ready to ship today."])
        other.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        bench.view.channelsPanel.onNewThread()
        #expect(pane.showing == .composing(channel: Wire.channel, sent: nil) && pane.composer.text.isEmpty && pane.title.field.stringValue.isEmpty)
        #expect((pane.drafts["\u{0}" + Wire.channel] ?? "").isEmpty && !pane.composer.send.isEnabled)
        let again = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(again.request.body == other.request.body && bench.store.pending.count == 1)
    }

    static let notKnown = "Not known whether it was started. Send asks again; Sail keeps asking if you leave."

    /// The server's refusal of a request for the rate it came at.
    static func slowDown() throws -> HTTPResponse {
        try Wire.answer("refusal-client-id-reused", seq: 9) { $0["error"] = ["code": "rate_limited", "message": "Slow down.", "field_errors": [] as [Any]] }
    }

    /// The new thread written, sent and on its way: the client id it was sent under and its request.
    static func startLaunch(_ bench: Bench) async throws -> (sent: ClientID, asked: StreamDesk.Asked) {
        bench.view.channelsPanel.onNewThread()
        let pane = bench.view.pane
        pane.title.field.stringValue = "Launch"
        pane.composer.text = "Ready to ship."
        pane.composer.sendPressed()
        return (try #require(pane.starting?.sent), try await bench.asked("POST /v1/channels/\(Wire.channel)/threads"))
    }

    /// A new thread left on its way that the server then refuses made nothing, and loses nothing: its row says Not started, and
    /// choosing it writes it here again with its title, its words and the reason, to change and send as another thread.
    @Test func aNewThreadLeftOnItsWayThenRefusedIsWrittenAgainFromItsRow() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let (sent, first) = try await Self.startLaunch(bench)
        let pane = bench.view.pane
        bench.view.channelsPanel.choose(Wire.thread)
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)")
        first.answer(try Self.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "").first == "Launch" && bench.view.channelsPanel.facts(sent.rawValue)?.row.detail == "Not started")
        bench.view.channelsPanel.choose(sent.rawValue)
        #expect(pane.showing == .composing(channel: Wire.channel, sent: sent) && pane.title.field.stringValue == "Launch" && pane.composer.text == "Ready to ship.")
        #expect(pane.composer.notice.stringValue == "Slow down." && pane.title.isEnabled && pane.composer.field.isEditable && pane.composer.send.isEnabled)
        #expect(bench.store.pending.map(\.unattended) == [false], "written here again, it is the person's to send")
        pane.composer.text = "Ready to ship today."
        pane.composer.sendPressed()
        let other = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(try object(other.request.body)["client_id"] as? String != sent.rawValue && bench.store.pending.map(\.text) == ["Ready to ship today."])
    }

    /// A thread not started that the person writes again from its row and leaves stays as its row, and what they were writing
    /// for another new thread is still the channel's draft; choosing the row being written changes nothing they typed.
    @Test func aRowNotStartedWrittenAgainAndLeftStaysAndKeepsTheDraftOfAnother() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let (sent, first) = try await Self.startLaunch(bench)
        let pane = bench.view.pane
        first.answer(try Self.slowDown())
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        bench.view.channelsPanel.onNewThread()
        #expect(pane.composer.text.isEmpty && bench.view.channelsPanel.facts(sent.rawValue)?.row.detail == "Not started", "left, it stays as its row")
        pane.composer.text = "Another thread."
        bench.view.channelsPanel.choose(sent.rawValue)
        #expect(pane.showing == .composing(channel: Wire.channel, sent: sent) && pane.title.field.stringValue == "Launch" && pane.composer.text == "Ready to ship.")
        pane.composer.text = "Ready to ship, edited."
        bench.view.channelsPanel.onOpen(.starting(sent), Wire.channel)
        #expect(pane.composer.text == "Ready to ship, edited.", "the row already written changes nothing")
        bench.view.channelsPanel.choose(Wire.thread)
        #expect(bench.store.pending.map(\.clientID) == [sent] && bench.view.channelsPanel.facts(sent.rawValue)?.row.detail == "Not started")
        bench.view.channelsPanel.onNewThread()
        #expect(pane.showing == .composing(channel: Wire.channel, sent: nil) && pane.composer.text == "Another thread.")
    }

    /// What a row not started offers: Discard, which lets go of one that made nothing, also while it is being written again;
    /// Ask Again, which sends one that may be started again under its client id.
    @Test func aRowNotStartedIsLetGoByItsDiscardAndOneNotConfirmedAskedAgainByItsAskAgain() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let (sent, first) = try await Self.startLaunch(bench)
        let pane = bench.view.pane
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        bench.view.channelsPanel.choose(Wire.thread)
        let start = "POST /v1/channels/\(Wire.channel)/threads"
        let resent = try #require(try await bench.asked(together: [start, "GET /v1/threads/\(Wire.thread)"])[start])
        #expect(resent.request.body == first.request.body)
        resent.answer(try Wire.answer("refusal-not-found", seq: 9))
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        let askAgain = try Self.offer(bench, sent)
        #expect(askAgain.title == "Ask again" && bench.view.channelsPanel.facts(sent.rawValue)?.row.detail == "Not confirmed")
        askAgain.run()
        let again = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(again.request.body == first.request.body && bench.store.pending.count == 1)
        again.answer(try Wire.answer("refusal-client-id-reused", seq: 9) { $0["error"] = ["code": "conflict", "message": "Nothing is held under it.", "field_errors": [] as [Any]] })
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        bench.view.channelsPanel.choose(sent.rawValue)
        #expect(pane.showing == .composing(channel: Wire.channel, sent: sent))
        let discard = try Self.offer(bench, sent)
        #expect(discard.title == "Discard" && bench.view.channelsPanel.facts(sent.rawValue)?.row.detail == "Not started")
        discard.run()
        #expect(bench.store.pending.isEmpty && bench.view.channelsPanel.said(of: bench.view.chosen ?? "").first != "Launch" && pane.showing == .none && bench.store.openThread == nil, "the thread was let go when it was written")
    }

    /// The one thing the row of the thread sent as `sent` offers.
    static func offer(_ bench: Bench, _ sent: ClientID) throws -> (title: String, run: () -> Void) {
        let panel = bench.view.channelsPanel
        let offer = try #require(panel.facts(sent.rawValue)?.offer)
        return (offer == .askAgain ? ThreadWords.askAgain : ThreadWords.discard, { panel.onOffer(sent, offer) })
    }

    /// The server's thread, heard while the words are locked, opens once, and the composer takes words again.
    @Test func aThreadHeardWhileItsWordsAreLockedOpensOnceAndTheComposerTakesWords() async throws {
        let bench = try Bench()
        let stream = try await Self.launch(bench)
        let (sent, first) = try await Self.startLaunch(bench)
        let pane = bench.view.pane
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        #expect(!pane.composer.field.isEditable)
        stream.write(try Wire.frame("thread-added", id: 9) { frame in
            var thread = frame["object"] as? [String: Any] ?? [:]
            thread.merge(["id": "t-new", "client_id": sent.rawValue, "title": "Launch", "activity": 9]) { $1 }
            thread["last"] = (thread["last"] as? [String: Any] ?? [:]).merging(["author": Self.bob]) { $1 }
            frame["object"] = thread
        })
        _ = try await bench.asked("GET /v1/threads/t-new")
        #expect(bench.store.openThread == "t-new" && pane.showing == .thread("t-new") && pane.composer.field.isEditable && pane.composer.text.isEmpty)
        #expect(bench.store.pending.isEmpty && bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == ["Launch", "Launch checklist, new"])
        #expect(bench.desk.requests.withLock { $0 }.filter { $0.hasPrefix("POST") }.count == 1)
    }

    /// A new thread that may be the server's is no draft for the next sign-in, and the store replaced keeps asking for it.
    @Test func aNewThreadNotKnownIsLeftToItsStoreWhenAnotherIsSignedIn() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let (_, first) = try await Self.startLaunch(bench)
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        let clock = HeldClock()
        bench.view.store = SessionStore(client: SailClient(transport: bench.desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
        #expect(bench.view.pane.showing == .none && (bench.view.pane.drafts["\u{0}" + Wire.channel] ?? "").isEmpty)
        #expect(bench.store.pending.map(\.unattended) == [true])
        let again = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        #expect(again.request.body == first.request.body)
    }

    /// A new thread not known that the person leaves (New Thread again, or another thread chosen) is the store's to ask again under
    /// its client id: its words are no draft, so nothing writes it a second time, and the list holds it once when the server
    /// started it. Another thread chosen is read by a request of its own, which reaches the server before the asking again or after.
    @Test(arguments: [true, false])
    func aNewThreadNotKnownThatIsLeftIsAskedAgainAndStartedOnce(_ newThreadAgain: Bool) async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        bench.view.channelsPanel.onNewThread()
        let pane = bench.view.pane
        pane.title.field.stringValue = "Launch"
        pane.composer.text = "Ready to ship."
        pane.composer.sendPressed()
        let sent = try #require(pane.starting?.sent)
        let first = try await bench.asked("POST /v1/channels/\(Wire.channel)/threads")
        first.reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.starting(in: Wire.channel).first?.failed != nil }
        if newThreadAgain {
            bench.view.channelsPanel.onNewThread()
            #expect(pane.showing == .composing(channel: Wire.channel, sent: nil) && pane.composer.text.isEmpty && pane.title.field.stringValue.isEmpty)
            #expect(pane.title.isEnabled && pane.composer.field.isEditable && !pane.composer.send.isEnabled)
        } else {
            bench.view.channelsPanel.choose(Wire.thread)
        }
        #expect((pane.drafts["\u{0}" + Wire.channel] ?? "").isEmpty)
        let start = "POST /v1/channels/\(Wire.channel)/threads"
        let again = try #require(try await bench.asked(together: newThreadAgain ? [start] : [start, "GET /v1/threads/\(Wire.thread)"])[start])
        #expect(again.request.body == first.request.body)
        again.answer(try Wire.answer("thread-created", seq: 9) { thread in
            thread["id"] = "t-new"
            thread["client_id"] = sent.rawValue
            thread["title"] = "Launch"
            thread["activity"] = 9
        })
        await bench.until { bench.store.pending.isEmpty }
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "").filter { $0 == "Launch" }.count == 1 && bench.store.threads[Wire.channel]?.filter { $0.clientID == sent }.count == 1)
        #expect(bench.desk.requests.withLock { $0 }.filter { $0.hasPrefix("POST") }.count == 2)
    }

    /// An older page that failed while the top is in sight is asked once: drawing its failure and the top coming into sight again ask
    /// nothing more; the banner's Try Again asks it once more.
    @Test func aFailedOlderPageIsAskedOnceUntilTryAgain() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        try await Self.open(bench) { page in page["messages"] = (page["messages"] as? [[String: Any]])?.filter { $0["seq"] as? Int == 2 } }
        let older = "GET /v1/threads/\(Wire.thread)/messages?before_seq=2&limit=50"
        try await bench.asked(older).reply(.failure(.unreachable("gone")))
        await bench.until { bench.view.pane.banner != nil }
        bench.view.pane.conversation.onTop()
        await Self.settle()
        #expect(bench.desk.requests.withLock { $0 }.filter { $0 == older }.count == 1 && bench.desk.asked.count == 0, "the failed page was asked again")
        try #require(bench.view.pane.banner?.action).performClick(nil)
        _ = try await bench.asked(older)
    }

    /// A read again after a break that fails keeps the rows under a banner that says why, the composer sending nothing; its Try
    /// Again reads the thread again.
    @Test func aFailedReadAgainKeepsTheRowsUnderABanner() async throws {
        let bench = try Bench()
        let stream = try await Self.launch(bench, as: Self.ada)
        try await Self.open(bench)
        let lines = bench.view.pane.conversation.lines
        try await Self.failRead(bench, stream)
        let banner = try #require(bench.view.pane.banner)
        bench.view.pane.composer.text = "Hello?"
        #expect(bench.view.pane.conversation.lines == lines && !bench.view.pane.conversation.isHidden && !bench.view.pane.composer.send.isEnabled)
        try #require(banner.action).performClick(nil)
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)")
    }

    /// The open thread's read asked again after the connection was lost, and failed: its rows are held. `Wire.thread` of `Wire.channel`,
    /// read as Ada, unless `channel` and `thread` say another, which `page` and `members` answer the reads of.
    static func failRead(
        _ bench: Bench, _ stream: StreamDesk.Opened, channel: String = Wire.channel, thread: String = Wire.thread, page: String = "channel-threads",
        members: (name: String, folder: String) = ("channel-members", "wire")
    ) async throws {
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 7) { me in
            me["person"] = ["id": Self.ada, "name": "Ada Lovelace"]
            me["channels"] = [["id": channel, "name": channel == Self.agents ? "agents" : "app", "agents_paused": false, "unread": true]]
        })
        try await bench.asked("GET /v1/channels/\(channel)/threads?limit=50").answer(try Wire.answer(page, seq: 7))
        try await bench.asked("GET /v1/channels/\(channel)/members").answer(try Wire.answer(members.name, in: members.folder, seq: 7))
        try await bench.asked("GET /v1/threads/\(thread)").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.thread(thread)] != nil }
    }

    /// A change of look paints no composer that does not show: it is painted in the new look when it next shows. The composer is
    /// never made again: one showing is painted where it stands, what was typed in it kept.
    @Test func aChangeOfLookPaintsNothingHidden() async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        let pane = bench.view.pane, composer = pane.composer
        bench.view.look = .dark
        #expect(composer.isHidden && composer.look == .light, "the hidden composer was painted")
        try await Self.open(bench)
        #expect(pane.composer === composer && !composer.isHidden && composer.look == .dark, "shown, the composer is not in the look now")
        composer.text = "Kept."
        bench.view.look = .light
        #expect(pane.composer === composer && composer.text == "Kept." && !composer.isHidden && composer.look == .light)
    }

    /// The watch on its window's key state ends when the section leaves its window.
    @Test func theKeyWatchEndsWithTheWindow() throws {
        let bench = try Bench()
        #expect(bench.view.keyWatch != nil)
        bench.window.contentView = nil
        #expect(bench.view.keyWatch == nil)
    }

    /// What one person wrote stays across a store made again for them, and goes with a store made for another. The thread open in
    /// the store replaced opens again, by itself, once the new store has read the same person (Sign In Again), and stays closed for
    /// another.
    @Test(arguments: [("fde_00000000000000000000000000000002", true), ("fde_00000000000000000000000000000001", false)])
    func whatOnePersonWroteGoesWithTheirStore(_ next: String, _ same: Bool) async throws {
        let bench = try Bench()
        try await Self.launch(bench)
        try await Self.open(bench)
        bench.view.pane.composer.text = "Bob's draft."
        let clock = HeldClock(), changes = WaitQueue<Int>()
        let other = SessionStore(client: SailClient(transport: bench.desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
        bench.view.store = other
        #expect(bench.view.pane.showing == .none)
        let drawn = other.onChange
        other.onChange = { changed in
            drawn(changed)
            changes.put(0)
        }
        other.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { me in
            me["person"] = ["id": next, "name": next == Self.ada ? "Ada Lovelace" : "Bob"]
            me["channels"] = [ChannelsViewTests.app]
        })
        try #require(await bench.desk.opened.next()).write(Wire.hello(), Wire.live(cursor: 0))
        var reads = [ChannelsViewTests.threads: "channel-threads", ChannelsViewTests.members: "channel-members"]
        if same { (reads["GET /v1/threads/\(Wire.thread)"], reads["GET /v1/threads/\(Wire.thread)/messages?limit=50"]) = ("thread", "thread-messages") }
        try await Self.answer(bench, reads)
        #expect(other.openThread == (same ? Wire.thread : nil), "the thread open before was \(same ? "not opened again" : "opened for another person")")
        if !same {
            while other.threads[Wire.channel] == nil || bench.view.channelsPanel.said(of: bench.view.chosen ?? "").isEmpty {
                try #require(await changes.next() != nil)
            }
            bench.view.channelsPanel.choose(Wire.thread)
            try await Self.answer(bench, ["GET /v1/threads/\(Wire.thread)": "thread", "GET /v1/threads/\(Wire.thread)/messages?limit=50": "thread-messages"])
        }
        while bench.view.pane.showing != .thread(Wire.thread) || other.thread == nil {
            try #require(await changes.next() != nil)
        }
        #expect(bench.view.pane.composer.text == (same ? "Bob's draft." : ""))
    }

    /// What one person wrote for a new thread, and whom it names, is not the next person's, even where the next presses New Thread
    /// the moment they are read, before the store's change that read them is drawn.
    @Test func theNextPersonsNewThreadHoldsNothingOfTheLast() async throws {
        let bench = try Bench()
        try await Self.launch(bench, members: ("channel-members-agents", "wire-next"))
        bench.view.channelsPanel.onNewThread()
        let pane = bench.view.pane
        pane.agents.present = { _ in }
        ComposerAgentsTests.type("Bob's thread for @Ad", in: pane.composer)
        ComposerAgentsTests.key(ComposerAgentsTests.enter, in: pane.composer)
        try #require(pane.drafts["\u{0}" + Wire.channel] == "Bob's thread for @Ada Lovelace " && pane.agents.picks.map(\.id) == [Self.ada])
        let clock = HeldClock()
        let other = SessionStore(client: SailClient(transport: bench.desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
        bench.view.store = other
        let drawn = other.onChange
        other.onChange = { changed in
            if changed.contains(.me), pane.showing == .none { bench.view.channelsPanel.onNewThread() }
            drawn(changed)
        }
        other.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { me in
            me["person"] = ["id": Self.ada, "name": "Ada Lovelace"]
            me["channels"] = [ChannelsViewTests.app]
        })
        try #require(await Support.until { other.me != nil })
        try #require(pane.showing == .composing(channel: Wire.channel, sent: nil), "New Thread was not pressed as Ada was read")
        #expect(pane.composer.text.isEmpty && pane.agents.picks.isEmpty && pane.drafts.values.allSatisfy(\.isEmpty))
    }

    /// Each read in `reads` answered from its recorded example at cursor 0, in whatever order they are asked.
    static func answer(_ bench: Bench, _ reads: [String: String]) async throws {
        var reads = reads
        while !reads.isEmpty {
            let asked = try #require(await bench.desk.asked.next(), "never asked: \(reads.keys.sorted())")
            let name = reads.removeValue(forKey: asked.line)
            asked.answer(try Wire.answer(try #require(name, "\(asked.line) was asked"), seq: 0))
        }
    }

    /// At the least window's card and the drive's, the thread keeps its least width, its header line's words and the composer stand
    /// inside it, and a second layout pass lays nothing out again; right to left, the thread stands at the left, mirrored.
    @Test(arguments: [false, true])
    func theThreadKeepsItsLeastAndMirrors(rightToLeft: Bool) async throws {
        for width in [ChannelsViewTests.leastCard, ChannelsViewTests.card] {
            let bench = try Bench(width: width)
            try await Self.launch(bench, as: Self.ada)
            try await Self.open(bench)
            if rightToLeft { Self.direct(bench.view) }
            bench.view.layoutSubtreeIfNeeded()
            let pane = bench.view.pane, header = try #require(pane.header)
            #expect(Double(pane.frame.width) >= ThreadPane.least - 0.5 && near(header.frame.width, pane.frame.width), "\(width) pt: the thread is \(pane.frame.width) pt")
            #expect(pane.bounds.contains(pane.composer.frame) && pane.actions.task != nil, "\(width) pt")
            let passes = LayoutPasses.ran
            bench.view.layoutSubtreeIfNeeded()
            #expect(LayoutPasses.said(since: passes) == nil, "\(width) pt: \(LayoutPasses.said(since: passes) ?? "")")
            if rightToLeft {
                pane.composer.text = "Ready."
                pane.composer.sendPressed()
                let mine = try #require(bench.store.pending.last?.clientID)
                #expect(header.userInterfaceLayoutDirection == .rightToLeft && pane.conversation.views.values.allSatisfy { $0.userInterfaceLayoutDirection == .rightToLeft })
                let row = try Self.view(bench, .mine(mine), as: MessageRow.self), card = try #require(row.mine)
                #expect(row.userInterfaceLayoutDirection == .rightToLeft && card.userInterfaceLayoutDirection == .rightToLeft, "a line made after is mirrored, its card too")
                let aligned = ((card.words.views.first as? Paragraph)?.text.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment
                #expect(aligned == .right, "the person's own words are set from the leading edge, as everyone's are")
            }
        }
    }

    static func direct(_ root: NSView) {
        root.userInterfaceLayoutDirection = .rightToLeft
        root.subviews.forEach(direct)
        root.needsLayout = true
    }
}

private func object(_ data: Data?) throws -> [String: AnyHashable] {
    try JSONSerialization.jsonObject(with: data ?? Data()) as? [String: AnyHashable] ?? [:]
}
