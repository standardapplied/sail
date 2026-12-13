import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import Testing

/// The person's inbox in the Channels section over the store, the store over recorded answers a test gives through the real path and
/// a clock it holds, in a window never ordered in: the sidebar's count with the inbox closed, the Inbox shown in place of the channel
/// and let go when left, what its rows say of each kind and state, what each row offers and what its writes ask, a write under way,
/// refused and not known, the next page, its reads failed, and a row opening its thread.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct InboxPaneTests {
    typealias Bench = ChannelsViewTests.Bench
    static let bob = ThreadPaneTests.bob
    static let first = "GET /v1/inbox?limit=50"
    static let ask = "00000000-0000-7000-8000-000000000030", mention = "00000000-0000-7000-8000-000000000028"
    /// Where the person is: the calendar a snooze's day and time are told in.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }()

    /// An item of the person's inbox in the recorded channel: `id` of `kind` saying `text` in `thread`, `ago` seconds before the
    /// section's now, in `state`, snoozed until `until`.
    static func item(
        _ id: String, _ kind: String, _ text: String, thread: String = Wire.thread, ago: Double = 240, state: String = "open", until: String? = nil, options: [String]? = nil
    ) -> [String: Any] {
        var item: [String: Any] = [
            "id": id, "kind": kind, "text": text, "thread_id": thread, "channel_id": Wire.channel, "state": state,
            "at": ChannelsViewTests.now.addingTimeInterval(-ago).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
        ]
        item["snoozed_until"] = until
        item["options"] = options
        return item
    }

    /// The section launched as Bob, its sidebar's Inbox chosen, and its first page answered with `items` at `cursor`, `next` the
    /// token of a page after, `open` the person's count.
    @discardableResult
    static func inTheInbox(_ bench: Bench, _ items: [[String: Any]], next: String? = nil, open: Int? = nil, at cursor: Int = 5) async throws -> StreamDesk.Opened {
        let opened = try await ThreadPaneTests.launch(bench, as: bob)
        bench.view.inbox.calendar = calendar
        bench.view.sidebar.list.choose(ChannelsSidebar.inbox)
        try await bench.asked(first).answer(try Wire.answer("inbox", seq: cursor) { body in
            body["items"] = items
            body["next"] = next
            body["inbox_open"] = open ?? items.count { ($0["state"] as? String) == "open" }
        })
        await bench.until { said(bench) != ["reading"] }
        bench.view.layoutSubtreeIfNeeded()
        return opened
    }

    static func said(_ bench: Bench) -> [String] {
        bench.view.inbox.inbox.said
    }

    /// The list's item of `id`.
    static func row(_ bench: Bench, _ id: String) throws -> SailList.Item {
        let found = bench.view.inbox.inbox.list.entries.lazy.compactMap { entry -> SailList.Item? in
            if case let .item(item) = entry, item.id == id { item } else { nil }
        }.first
        return try #require(found, "no row of \(id): \(said(bench))")
    }

    /// The action of `title` on `id`'s row run, as its menu runs it.
    static func run(_ title: String, on id: String, _ bench: Bench) throws {
        let actions = try row(bench, id).actions
        let action = try #require(actions.first { $0.title == title }, "\(id)'s row offers \(actions.map(\.title)), not \(title)")
        action.run()
    }

    /// The `until` a snooze asked, as an instant, or its word.
    static func until(_ asked: StreamDesk.Asked) throws -> String {
        let body = try JSONSerialization.jsonObject(with: asked.request.body ?? Data()) as? [String: Any]
        return try #require(body?["until"] as? String)
    }

    static func instant(_ words: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: words) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: words)
    }

    /// The sidebar's Inbox counts the person's open items from their read and from every inbox event, with no inbox open and
    /// nothing read for it; at none it says no count.
    @Test func theSidebarCountsOpenItemsWithTheInboxClosed() async throws {
        let bench = try Bench()
        let stream = try await ThreadPaneTests.launch(bench, as: Self.bob)
        #expect(bench.view.sidebar.inboxOpen == 0 && bench.view.sidebar.list.entries.count == 3, "the Inbox, app and This Mac")
        stream.write(try Wire.frame("inbox-added", id: 8) { frame in
            frame["object"] = Self.item(Self.mention, "mention", "Bob, look at this.").merging(["inbox_open": 1]) { $1 }
        })
        await bench.until { bench.view.sidebar.inboxOpen == 1 }
        stream.write(try Wire.frame("inbox-removed", id: 9) { $0["object"] = ["id": Self.mention, "inbox_open": 0] })
        await bench.until { bench.view.sidebar.inboxOpen == 0 }
        #expect(bench.store.inbox == nil && bench.desk.asked.count == 0 && !bench.view.inboxChosen)
    }

    /// The Inbox chosen shows the inbox across the channel's header and both columns, its head over skeleton rows until its first
    /// page answers, the sidebar's Inbox chosen; a channel chosen lets it go and shows the channel again; chosen again, it is read
    /// again.
    @Test func theInboxShowsInPlaceOfTheChannelAndLeavingItLetsItGo() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        let view = bench.view
        view.sidebar.list.choose(ChannelsSidebar.inbox)
        #expect(view.inboxChosen && view.sidebar.list.chosen == ChannelsSidebar.inbox && bench.store.inbox != nil && Self.said(bench) == ["reading"])
        #expect(view.header?.isHidden == true && view.threads.isHidden && view.pane.isHidden && view.board.isHidden && !view.inbox.isHidden)
        #expect(!view.inbox.inbox.skeleton.isHidden)
        view.layoutSubtreeIfNeeded()
        #expect(view.inbox.frame.minX == view.threads.frame.minX && view.inbox.frame.maxX == view.pane.frame.maxX && view.inbox.frame.minY == 0)
        try await bench.asked(Self.first).answer(try Wire.answer("inbox", seq: 5) { body in
            body["items"] = []
            body["inbox_open"] = 0
        })
        await bench.until { Self.said(bench) == [InboxWords.empty] }
        view.sidebar.onChoose(Wire.channel)
        #expect(!view.inboxChosen && bench.store.inbox == nil && view.inbox.isHidden && view.header?.isHidden == false && !view.threads.isHidden && !view.pane.isHidden)
        #expect(view.sidebar.list.chosen == Wire.channel)
        view.showInbox()
        _ = try await bench.asked(Self.first)
    }

    /// The head drawn over the skeleton rows while the inbox is first read is drawn again with its count once the items come: what
    /// shows is what the list says, not the head of the first read.
    @Test func theHeadDrawnSaysItsCountOnceTheItemsCome() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?"), Self.item(Self.mention, "mention", "Ada: look", ago: 300)])
        let list = bench.view.inbox.inbox.list
        let row = try #require(list.rowView(atRow: 0, makeIfNecessary: true))
        let head = try #require(FilePaneTests.descendants(of: row).compactMap { $0 as? HeadCell }.first)
        #expect(Self.said(bench).first == "Inbox 2" && head.accessibilityLabel() == "Inbox, 2")
    }

    /// The rows in the inbox's order, open under Inbox and snoozed under Snoozed, each head counting its rows once every one is read:
    /// each leads with its kind's glyph and says what the item says, its channel, how long ago it came and, while snoozed, until
    /// when; its kind's word is its glyph's, said on hover and with the row to VoiceOver, snoozed or not; an item of a kind the app
    /// does not know shows no glyph and says its channel alone. Each row offers Mark Done and every snooze but the one it has; an agent's question or approval, which
    /// is answered in its thread, offers its snoozes alone, and no answer is offered for an approval.
    @Test func eachRowSaysItsKindChannelAndSnooze() async throws {
        let bench = try Bench()
        let tomorrow = "2026-11-12T09:00:00.000Z"
        try await Self.inTheInbox(bench, [
            Self.item("a1", "approval", "Claude Code wants to run a command", options: ["allow", "allow_always", "deny"]),
            Self.item("a2", "ask", "Which region?", ago: 300),
            Self.item("a3", "review", "Ready for your review: Ship it", ago: 400),
            Self.item("a4", "mention", "Ada: look\nhere", ago: 500),
            Self.item("a5", "digest", "Something new", ago: 600),
            Self.item("a6", "waits", "Waits on you: Deploy", ago: 650),
            Self.item("s1", "mention", "Ada: the numbers", ago: 700, state: "snoozed", until: "next_reply"),
            Self.item("s2", "review", "Ready for your review: The notes", ago: 800, state: "snoozed", until: tomorrow),
        ])
        let at = try #require(Self.instant(tomorrow)), now = ChannelsViewTests.now
        let words = InboxLine.Snoozed(.instant(at), now: now, calendar: Self.calendar).said
        #expect(Self.said(bench) == [
            "Inbox 6", "Claude Code wants to run a command · # app · Approval", "Which region? · # app · Question", "Ready for your review: Ship it · # app · Review",
            "Ada: look here · # app · Mention", "Something new · # app", "Waits on you: Deploy · # app · Waiting on you", "Snoozed 2",
            "Ada: the numbers · # app · Mention · Snoozed until the next reply", "Ready for your review: The notes · # app · Review · \(words)",
        ])
        let glyphs = try ["a1", "a2", "a3", "a4", "a5", "a6", "s1", "s2"].map { try #require(Self.row(bench, $0).content as? InboxRowCell).glyph.status?.glyph }
        #expect(glyphs == [.approval, .question, .review, .mention, nil, .waitsOnYou, .mention, .review])
        let first = try #require(Self.row(bench, "a1").content as? InboxRowCell), snoozed = try #require(Self.row(bench, "s1").content as? InboxRowCell)
        #expect(first.line.time == "4 min" && first.line.place == "# app" && first.glyph.tip == "Approval" && first.glyph.accessibilityValue() as? String == "Approval")
        #expect(snoozed.line.place == "# app · until the next reply" && snoozed.line.time == "11 min" && snoozed.glyph.tip == "Mention")
        let every = ["Mark Done", "Snooze for an Hour", "Snooze Until Tomorrow", "Snooze Until the Next Reply"]
        for done in ["a3", "a4", "a5", "a6", "s2"] {
            #expect(try Self.row(bench, done).actions.map(\.title) == every, "\(done)")
        }
        for answered in ["a1", "a2"] {
            let row = try Self.row(bench, answered)
            #expect(row.actions.map(\.title) == Array(every.dropFirst()) && !row.actions.contains(where: \.onRow), "\(answered)")
        }
        #expect(try Self.row(bench, "s1").actions.map(\.title) == Array(every.dropLast()))
        #expect(try Self.row(bench, "a2").voice == "Which region? · # app · Question, 5 min")
    }

    /// Each way to snooze asks the server until its own time: an hour on, 9:00 tomorrow where the person is, or the next reply. The
    /// row is shown at once among the snoozed, dimmed, offering nothing and not to be chosen, until the answer places it.
    @Test func eachSnoozeAsksItsOwnUntilAndIsDimmedWhileUnderWay() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?"), Self.item(Self.mention, "mention", "Ada: look", ago: 300)])
        let now = ChannelsViewTests.now
        try Self.run("Snooze for an Hour", on: Self.ask, bench)
        let hour = try await bench.asked("POST /v1/inbox/\(Self.ask):snooze")
        #expect(Self.instant(try Self.until(hour)) == now.addingTimeInterval(3600))
        await bench.until { Self.said(bench).last?.hasSuffix(", pending") == true }
        #expect(Self.said(bench).first == "Inbox 1" && Self.said(bench)[2] == "Snoozed 1")
        let pending = try Self.row(bench, Self.ask)
        #expect(pending.actions.isEmpty && pending.inert && pending.content.alphaValue == Look.dim)
        let asked = try Self.until(hour)
        hour.answer(try Wire.answer("inbox-snoozed", seq: 6) { body in
            body["id"] = Self.ask
            body["snoozed_until"] = asked
            body["inbox_open"] = 1
            body["text"] = "Which region?"
            body["kind"] = "ask"
            body["channel_id"] = Wire.channel
            body["thread_id"] = Wire.thread
            body["at"] = now.addingTimeInterval(-240).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        })
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(Self.said(bench).last?.hasSuffix(", pending") == false && bench.view.sidebar.inboxOpen == 1)
        try Self.run("Snooze Until Tomorrow", on: Self.mention, bench)
        let tomorrow = try await bench.asked("POST /v1/inbox/\(Self.mention):snooze")
        #expect(Self.instant(try Self.until(tomorrow)) == Self.instant("2026-11-12T09:00:00Z"), "now is 09:05 on 11 Nov, in UTC")
        tomorrow.reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { bench.store.inboxWrites[Self.mention]?.failed != nil }
        try Self.run("Snooze Until the Next Reply", on: Self.mention, bench)
        #expect(try Self.until(try await bench.asked("POST /v1/inbox/\(Self.mention):snooze")) == "next_reply")
    }

    /// A refusal is said under the row in the server's words, Discard letting it go; a write whose answer never came is not
    /// confirmed, and Ask Again sends it again as it was; Mark Done answered takes the row out, the sidebar counting what is left.
    @Test func whatBecameOfAWriteIsSaidUnderItsRow() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [Self.item(Self.mention, "mention", "Ada: look"), Self.item(Self.ask, "ask", "Which region?", ago: 300)])
        try Self.run("Mark Done", on: Self.mention, bench)
        try await bench.asked("POST /v1/inbox/\(Self.mention):done").answer(try Wire.answer("refusal-read-only-credential", in: "http", seq: 6) { body in
            body["error"] = ["code": "read_only_credential", "field_errors": [], "message": "This credential is read-only."]
        })
        await bench.until { Self.said(bench).contains("Ada: look · # app · Mention, says This credential is read-only.") }
        bench.view.layoutSubtreeIfNeeded()
        let note = try Self.row(bench, Self.mention + InboxView.noteMark)
        let refused = try #require(note.content as? InboxNote)
        #expect(refused.banner.tone == .error && refused.banner.action?.title == ThreadWords.discard && note.inert)
        refused.banner.action?.performClick(nil)
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(Self.said(bench) == ["Inbox 2", "Ada: look · # app · Mention", "Which region? · # app · Question"])
        try Self.run("Mark Done", on: Self.mention, bench)
        let done = try await bench.asked("POST /v1/inbox/\(Self.mention):done")
        #expect(Self.said(bench) == ["Inbox 1", "Which region? · # app · Question"], "shown at once as the server will take it")
        done.reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { Self.said(bench).contains("Ada: look · # app · Mention, not confirmed") }
        let unknownNote = try Self.row(bench, Self.mention + InboxView.noteMark)
        let unknown = try #require(unknownNote.content as? InboxNote)
        #expect(unknown.banner.tone == .warning && unknown.banner.action?.title == ThreadWords.askAgain)
        unknown.banner.action?.performClick(nil)
        try await bench.asked("POST /v1/inbox/\(Self.mention):done").answer(try Wire.answer("inbox-done", seq: 7) { body in
            body["id"] = Self.mention
            body["inbox_open"] = 1
        })
        await bench.until { Self.said(bench) == ["Inbox 1", "Which region? · # app · Question"] && bench.store.inboxWrites.isEmpty }
        #expect(bench.view.sidebar.inboxOpen == 1)
    }

    /// While a page is left, the heads say no count where the pages read may not hold every row, and Show More ends the list; nothing
    /// asks for the next page by itself, Show More does; its failure is said over the rows and not asked again until Try Again.
    @Test func theNextPageIsAskedByShowMore() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?")], next: "MjU", open: 2)
        #expect(Self.said(bench) == ["Inbox", "Which region? · # app · Question", InboxWords.showMore])
        #expect(bench.desk.asked.count == 0, "nothing asks for the next page by itself")
        let page = "GET /v1/inbox?before=MjU&limit=50"
        bench.view.inbox.inbox.list.choose(InboxView.more)
        #expect(bench.view.inbox.inbox.list.chosen == nil, "the choice let go, so Show More may be chosen again")
        try await bench.asked(page).reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { bench.view.inbox.inbox.banner != nil }
        bench.view.inbox.inbox.list.choose(InboxView.more)
        #expect(bench.desk.asked.count == 0, "a failed page is not asked again by Show More")
        try #require(bench.view.inbox.inbox.banner?.action).performClick(nil)
        try await bench.asked(page).answer(try Wire.answer("inbox-next-page", seq: 5) { body in
            body["items"] = [Self.item(Self.mention, "mention", "Ada: look", ago: 300, state: "snoozed", until: "next_reply")]
            body["inbox_open"] = 1
        })
        await bench.until { Self.said(bench) == ["Inbox 1", "Which region? · # app · Question", "Snoozed 1", "Ada: look · # app · Mention · Snoozed until the next reply"] }
        #expect(bench.view.inbox.inbox.banner == nil)
    }

    /// Show More scrolled into sight asks for the next page, as choosing it does; a layout that brings it into sight asks nothing.
    @Test func showMoreScrolledIntoSightAsksForTheNextPage() async throws {
        let bench = try Bench()
        let items = (0 ..< 30).map { Self.item(String(format: "00000000-0000-7000-8000-0000000001%02d", $0), "mention", "Ada: look \($0)", ago: Double(240 + $0)) }
        try await Self.inTheInbox(bench, items, next: "MjU", open: 31)
        let inbox = bench.view.inbox.inbox
        #expect(bench.desk.asked.count == 0, "nothing asks for the next page by itself")
        inbox.scroll.contentView.scroll(to: NSPoint(x: 0, y: Double(inbox.list.frame.height) - Double(inbox.scroll.contentSize.height)))
        _ = try await bench.asked("GET /v1/inbox?before=MjU&limit=50")
    }

    /// A first read that failed says why with Try Again, which reads it again.
    @Test func aFailedReadSaysWhyAndTryAgainReadsItAgain() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        bench.view.showInbox()
        try await bench.asked(Self.first).reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { Self.said(bench) == [InboxWords.failed] }
        let again = try #require(bench.view.inbox.inbox.state?.actions.first)
        #expect(again.title == "Try Again")
        again.performClick(nil)
        try await bench.asked(Self.first).answer(try Wire.answer("inbox", seq: 5) { body in
            body["items"] = [Self.item(Self.ask, "ask", "Which region?")]
            body["inbox_open"] = 1
        })
        await bench.until { Self.said(bench) == ["Inbox 1", "Which region? · # app · Question"] }
    }

    /// An item clicked opens its thread in its channel's threads, the inbox let go and the channel shown again, the sidebar choosing
    /// the channel; the thread shown before is let go first, so it is not marked read on the way.
    @Test func aRowOpensItsThreadInItsChannel() async throws {
        let bench = try Bench()
        let thread = "00000000-0000-7000-8000-000000000019"
        try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?", thread: thread)])
        let marks = { bench.desk.requests.withLock { $0 }.filter { $0.hasSuffix(":read") }.count }
        let before = marks()
        bench.view.inbox.inbox.list.choose(Self.ask)
        #expect(!bench.view.inboxChosen && bench.store.inbox == nil && bench.store.openThread == thread && bench.view.part == .threads)
        #expect(!bench.view.threads.isHidden && !bench.view.pane.isHidden && bench.view.header?.isHidden == false && bench.view.sidebar.list.chosen == Wire.channel)
        _ = try await bench.asked("GET /v1/threads/\(thread)")
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(marks() == before)
    }

    /// The keys go with what shows: held by the threads' list, they go to the inbox's as it shows, and from it to the threads' as a
    /// row opens its thread; a hidden list gives them up, and a key reaching it while hidden chooses nothing. Held by the sidebar,
    /// they stay there as the Inbox shows.
    @Test func theKeysGoWithWhatShows() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        let view = bench.view, window = bench.window
        window.makeFirstResponder(view.threads.list)
        view.showInbox()
        #expect(window.firstResponder === view.inbox.inbox.list)
        let down = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
            isARepeat: false, keyCode: 125
        ))
        view.threads.list.keyDown(with: down)
        #expect(view.threads.list.chosen == nil && bench.store.openThread == nil, "a hidden list chose a thread")
        try await bench.asked(Self.first).answer(try Wire.answer("inbox", seq: 5) { body in
            body["items"] = [Self.item(Self.ask, "ask", "Which region?")]
            body["inbox_open"] = 1
        })
        await bench.until { Self.said(bench).count == 2 }
        view.inbox.inbox.list.choose(Self.ask)
        #expect(window.firstResponder === view.threads.list && !view.inboxChosen)
        window.makeFirstResponder(view.sidebar.list)
        view.showInbox()
        #expect(window.firstResponder === view.sidebar.list, "the keys held by the sidebar stay there")
    }

    /// The Inbox chosen in the sidebar leaves the keys where the sidebar's click puts them, though the threads' list held them as
    /// the row was chosen; and so does a channel chosen there while the inbox's list holds them.
    @Test func aRowOfTheSidebarMovesNoKeys() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        let view = bench.view, window = bench.window
        window.makeFirstResponder(view.threads.list)
        view.sidebar.list.choose(ChannelsSidebar.inbox)
        #expect(view.inboxChosen && window.firstResponder !== view.inbox.inbox.list)
        window.makeFirstResponder(view.inbox.inbox.list)
        view.sidebar.list.choose(Wire.channel)
        #expect(!view.inboxChosen && window.firstResponder !== view.threads.list)
    }

    /// Shown while the window is closed, the inbox is not read: the store holds it only while it shows, and the window key again
    /// reads it.
    @Test func theInboxIsNotReadWhileTheWindowIsClosed() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: bench.window)
        bench.view.showInbox()
        #expect(bench.view.inboxChosen && bench.store.inbox == nil && bench.desk.asked.count == 0)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: bench.window)
        _ = try await bench.asked(Self.first)
    }

    /// An inbox the server refuses on its read again after a break is let go by the store; shown, it is opened again, and its read
    /// refused again says why in place of the rows, never skeletons for good.
    @Test func anInboxRefusedOnItsReadAgainSaysWhy() async throws {
        let bench = try Bench()
        let stream = try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?")])
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 9) { me in
            me["person"] = ["id": Self.bob, "name": "Bob"]
            me["channels"] = [["id": Wire.channel, "name": "app", "agents_paused": false, "unread": false]]
        })
        try await bench.asked(ChannelsViewTests.threads).answer(try Wire.answer("channel-threads", seq: 9))
        try await bench.asked(ChannelsViewTests.members).answer(try Wire.answer("channel-members", seq: 9))
        try await bench.asked(Self.first).answer(try Wire.answer("refusal-not-found", seq: 9))
        try await bench.asked(Self.first).answer(try Wire.answer("refusal-not-found", seq: 9))
        await bench.until { Self.said(bench) == [InboxWords.failed] }
        #expect(bench.store.inbox != nil && bench.view.inboxChosen)
    }

    /// A snooze's time is said by itself today, after "tomorrow at" tomorrow and after its day at a later one; a snooze until
    /// tomorrow ends at 9:00 of the next day where the person is, whatever their zone and on the day the clocks go forward, and one
    /// for an hour an hour on.
    @Test func aSnoozesTimeIsSaidAndMeasuredWhereThePersonIs() throws {
        func zoned(_ zone: String) throws -> Calendar {
            var calendar = Self.calendar
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            return calendar
        }
        let london = try zoned("Europe/London"), newYork = try zoned("America/New_York")
        let now = try #require(Self.instant("2026-12-14T22:30:00Z"))
        func said(_ hours: Double, _ calendar: Calendar) -> String {
            InboxLine.Snoozed(.instant(now.addingTimeInterval(hours * 3600)), now: now, calendar: calendar).said
        }
        #expect(said(1, london) == "Snoozed until 23:30")
        #expect(said(10.5, london) == "Snoozed until tomorrow at 9:00")
        #expect(said(58.5, london) == "Snoozed until Thu 17 Dec at 9:00")
        #expect(said(1, newYork) == "Snoozed until 18:30", "17:30 in New York, an hour on")
        #expect(InboxLine.Snoozed(.nextReply, now: now, calendar: london) == .nextReply)
        #expect(Snooze.tomorrow.until(now: now, calendar: london) == .instant(try #require(Self.instant("2026-12-15T09:00:00Z"))))
        #expect(Snooze.tomorrow.until(now: now, calendar: newYork) == .instant(try #require(Self.instant("2026-12-15T14:00:00Z"))), "9:00 in New York")
        let beforeTheClocksGoForward = try #require(Self.instant("2027-03-14T03:00:00Z"))
        #expect(
            Snooze.tomorrow.until(now: beforeTheClocksGoForward, calendar: newYork) == .instant(try #require(Self.instant("2027-03-14T13:00:00Z"))),
            "22:00 on 13 Mar in New York: 9:00 on the 14th is in summer time"
        )
        let nightTheyGoForward = try #require(Self.instant("2027-03-14T06:30:00Z"))
        #expect(Snooze.hour.until(now: nightTheyGoForward, calendar: newYork) == .instant(try #require(Self.instant("2027-03-14T07:30:00Z"))), "an hour on, not a clock hour")
        #expect(Snooze.nextReply.until(now: now, calendar: london) == .nextReply)
    }
}
