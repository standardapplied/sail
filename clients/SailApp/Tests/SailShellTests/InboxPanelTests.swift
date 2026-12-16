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

/// The Inbox's side panel and the main surface beside it: the model alone, its rows given (which row the keys stand on, Return, and
/// which thread opens as the item open leaves); and over the store, the store over recorded answers a test gives through the real
/// path and a clock it holds, in a window never ordered in: the count with the inbox closed, the Inbox shown and let go when left,
/// what its rows say of each kind and state and what each offers, its writes, the next page, its reads failed, and a row's thread
/// shown in the main surface with the Inbox still chosen.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct InboxPanelTests {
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

    /// The section launched as Bob, the Inbox chosen, and its first page answered with `items` at `cursor`, `next` the token of a
    /// page after, `open` the person's count.
    @discardableResult
    static func inTheInbox(_ bench: Bench, _ items: [[String: Any]], next: String? = nil, open: Int? = nil, at cursor: Int = 5) async throws -> StreamDesk.Opened {
        let opened = try await ThreadPaneTests.launch(bench, as: bob)
        bench.view.inboxPanel.calendar = calendar
        bench.view.show(.inbox)
        try await bench.asked(first).answer(try Wire.answer("inbox", seq: cursor) { body in
            body["items"] = items
            body["next"] = next
            body["inbox_open"] = open ?? items.count { ($0["state"] as? String) == "open" }
        })
        await bench.until { said(bench).last != PanelWords.loading }
        return opened
    }

    static func said(_ bench: Bench) -> [String] {
        bench.view.inboxPanel.said
    }

    static func row(_ bench: Bench, _ id: String) throws -> InboxRowFacts {
        try #require(bench.view.inboxPanel.rows.first { $0.id == id }, "no row of \(id): \(said(bench))")
    }

    static func instant(_ words: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: words) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: words)
    }

    /// The `until` a snooze asked, as an instant, or its word.
    static func until(_ asked: StreamDesk.Asked) throws -> String {
        let body = try JSONSerialization.jsonObject(with: asked.request.body ?? Data()) as? [String: Any]
        return try #require(body?["until"] as? String)
    }

    /// A row of the model alone: `id` of `kind` in thread `t<id>`.
    static func facts(_ id: String, _ kind: InboxKind = .ask, pending: Bool = false) -> InboxRowFacts {
        InboxRowFacts(
            id: id, channel: "c", thread: "t\(id)", kind: kind, line: InboxLine(kind: kind, thread: nil, text: id, channel: "app", snoozed: nil, time: "1 min"), snoozed: false,
            snoozes: Snooze.allCases, pending: pending
        )
    }

    /// The model alone with `rows`, and what it asked to open, in order.
    static func model(_ rows: [InboxRowFacts]) -> (InboxPanelModel, Opens) {
        let model = InboxPanelModel(), opens = Opens()
        model.onChoose = { thread, byItself in
            opens.asked.append(thread)
            opens.byItself.append(byItself)
            model.opened(thread)
        }
        model.show(.items(rows, more: false, failed: nil), count: rows.count)
        return (model, opens)
    }

    final class Opens {
        var asked: [InboxThread?] = []
        var byItself: [Bool] = []
    }

    /// A click or Return opens a row's thread; ↑ and ↓ move only the keys, over every row but one whose write is under way, and
    /// Return then opens the row they stand on; a row under way opens nothing.
    @Test func theKeysWalkTheRowsAndReturnOpens() {
        let (model, opens) = Self.model([Self.facts("a"), Self.facts("b", pending: true), Self.facts("c")])
        #expect(model.walked == ["a", "c"] && model.open == nil && model.chosen == nil && model.keyed == nil)
        model.choose("a")
        #expect(opens.asked == [InboxThread(item: "a", channel: "c", thread: "ta")] && model.chosen == "a" && model.keyed == "a")
        model.key("c")
        #expect(model.keyed == "c" && model.chosen == "a" && opens.asked.count == 1, "the keys move, nothing opens")
        model.openKeyed()
        #expect(opens.asked.last == InboxThread(item: "c", channel: "c", thread: "tc") && model.chosen == "c")
        model.choose("b")
        #expect(opens.asked.count == 2 && model.chosen == "c", "a row under way opens nothing")
    }

    /// The item open leaving the list opens the row now in its place, the last where it was last, and none once the list is empty;
    /// a mention whose thread's reading took it out stays open, unless the person marked it done; a read under way or failed moves
    /// nothing, nor one that does not hold the item open before.
    @Test func theItemOpenLeavingOpensTheNext() {
        let (model, opens) = Self.model([Self.facts("a"), Self.facts("b"), Self.facts("c")])
        model.choose("b")
        model.show(.items([Self.facts("a"), Self.facts("c")], more: false, failed: nil), count: 2)
        #expect(model.open?.item == "c" && opens.asked.count == 2, "the row in its place")
        #expect(opens.byItself == [false, true], "a choice is the person's, the row in its place the list's own")
        model.show(.items([Self.facts("a")], more: false, failed: nil), count: 1)
        #expect(model.open?.item == "a", "the last, where it was last")
        model.show(.reading, count: 1)
        #expect(model.open?.item == "a" && opens.asked.count == 3, "a read under way moves nothing")
        model.show(.items([Self.facts("a")], more: false, failed: nil), count: 1)
        model.show(.empty, count: 0)
        #expect(model.open == nil && opens.asked.last == .some(nil), "none once the list is empty")

        let (read, readOpens) = Self.model([Self.facts("m", .mention), Self.facts("n", .mention)])
        read.choose("m")
        read.show(.items([Self.facts("n", .mention)], more: false, failed: nil), count: 1)
        #expect(read.open?.item == "m" && read.chosen == nil && readOpens.asked.count == 1, "its reading took it out: its thread stays")
        read.choose("n")
        read.done("n")
        read.show(.empty, count: 0)
        #expect(read.open == nil && readOpens.asked.last == .some(nil), "marked done, it goes")

        let (pending, pendingOpens) = Self.model([Self.facts("a"), Self.facts("b"), Self.facts("c", pending: true), Self.facts("d")])
        pending.choose("b")
        pending.show(.items([Self.facts("a"), Self.facts("c", pending: true), Self.facts("d")], more: false, failed: nil), count: 3)
        #expect(pending.open?.item == "d" && pendingOpens.asked.count == 2, "a row under way is passed over")
        pending.show(.items([Self.facts("a"), Self.facts("c", pending: true)], more: false, failed: nil), count: 2)
        #expect(pending.open?.item == "a", "none after it: the last before it")

        let (unsaved, unsavedOpens) = Self.model([Self.facts("a"), Self.facts("b")])
        unsaved.holdsUnsaved = { true }
        unsaved.choose("a")
        unsaved.show(.items([Self.facts("b")], more: false, failed: nil), count: 1)
        #expect(unsaved.open?.item == "a" && unsavedOpens.asked.count == 1, "a thread holding unsaved text stays")
    }

    /// The item open leaving while its thread holds an unsaved file moves nothing and asks nothing: the question is the person's
    /// to start. Its thread showing in the Inbox, a click elsewhere asks with the thread where it shows, the Inbox still chosen.
    @Test func anUnsavedFileInTheInboxsThreadIsNeverAskedAboutUnbidden() async throws {
        let (bench, _, _, _, _) = try await ThreadFilesTests.unsaved()
        let view = bench.view, panel = view.inboxPanel
        let open = InboxThread(item: "x", channel: ThreadPaneTests.agents, thread: ThreadPaneTests.asking)
        view.showInbox(open)
        #expect(view.inboxChosen && panel.open == open && !view.pane.isHidden && bench.window.attachedSheet == nil, "the thread open stays: nothing to leave")
        panel.show(.items([Self.facts("x"), Self.facts("y")], more: false, failed: nil), count: 2)
        panel.show(.items([Self.facts("y")], more: false, failed: nil), count: 1)
        #expect(bench.window.attachedSheet == nil && panel.open == open && view.inboxChosen, "the item left: nothing asked, nothing moved")
        panel.choose("y")
        #expect(bench.window.attachedSheet != nil && view.inboxChosen && !view.pane.isHidden, "asked where the thread shows")
        try ThreadFilesTests.answer("Cancel", in: bench)
        #expect(await Support.until { bench.window.attachedSheet == nil })
        #expect(panel.open == open && panel.keyed == "x" && bench.store.openThread == ThreadPaneTests.asking && view.inboxChosen)
    }

    /// The Inbox with no item open, from a thread it shows, lets the thread go; from Home, it holds the thread open behind. The
    /// Inbox chosen again after Home opened another thread shows no item open; a new store, none either.
    @Test func noItemOpenAndTheThreadBehind() async throws {
        let bench = try Bench()
        let thread = "00000000-0000-7000-8000-000000000019"
        try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?", thread: thread)])
        let view = bench.view, panel = view.inboxPanel
        panel.choose(Self.ask)
        #expect(bench.store.openThread == thread && view.place == .inbox(InboxThread(item: Self.ask, channel: Wire.channel, thread: thread)))
        view.showInbox(nil)
        #expect(panel.open == nil && bench.store.openThread == nil && view.pane.isHidden && view.place == .inbox(nil))
        view.showHome()
        view.channelsPanel.choose(Wire.thread)
        #expect(bench.store.openThread == Wire.thread && !view.inboxChosen)
        view.showInbox(nil)
        #expect(view.inboxChosen && bench.store.openThread == Wire.thread && view.pane.isHidden, "the thread held behind")
        view.showInbox(InboxThread(item: Self.ask, channel: Wire.channel, thread: thread))
        view.showHome()
        view.channelsPanel.choose(Wire.thread)
        view.showInbox()
        #expect(view.inboxChosen && panel.open == nil, "another thread opened meanwhile: none open")
        view.showInbox(InboxThread(item: Self.ask, channel: Wire.channel, thread: thread))
        view.store = bench.store
        #expect(panel.open != nil, "the same store keeps it")
        view.store = nil
        #expect(panel.open == nil, "another store: none open")
    }

    /// Where the Inbox with an item open can be gone back to: as it is while its channel is the person's, the Inbox alone once it
    /// is not; said as the Inbox and the thread's title, and listed by the jump field as a thread.
    @Test func anInboxThreadIsAPlaceOfItsOwn() async throws {
        let (shell, bench, _) = try await TerminalsShellTests.shell()
        let open = InboxThread(item: Self.ask, channel: Wire.channel, thread: Wire.thread)
        let gone = InboxThread(item: Self.ask, channel: "00000000-0000-7000-8000-000000000099", thread: Wire.thread)
        #expect(shell.restorable(.inbox(open)) == .inbox(open) && shell.restorable(.inbox(gone)) == .inbox(nil))
        let title = try #require(bench.store.threads[Wire.channel]?.first { $0.id == Wire.thread }?.title)
        #expect(shell.words(of: .inbox(open)) == [InboxWords.inbox, title] && shell.words(of: .inbox(nil)) == [InboxWords.inbox])
        shell.show(.inbox(open))
        shell.settle()
        shell.show(.channel(Wire.channel, part: .board, thread: nil))
        shell.settle()
        #expect(shell.recentTargets().first == JumpTarget(.thread, title, context: InboxWords.inbox, place: .inbox(open)))
        shell.goBack(nil)
        shell.settle()
        #expect(shell.currentPlace == .inbox(open) && shell.channels.inboxChosen && bench.store.openThread == Wire.thread)
    }

    /// The window moved by itself (the Inbox's next item opening as the one open left) takes the place in force in Back's
    /// history, as the window settles; a move of the person's after it still adds one.
    @Test func aMoveByItselfTakesThePlaceInForceAsTheWindowSettles() async throws {
        let (shell, _, _) = try await TerminalsShellTests.shell()
        let app = WindowPlace.channel(Wire.channel, part: .threads, thread: nil), board = WindowPlace.channel(Wire.channel, part: .board, thread: nil)
        shell.show(app)
        shell.settle()
        shell.show(.inbox(nil))
        shell.settle()
        shell.channels.movedByItself = true
        shell.show(board)
        shell.settle()
        #expect(Array(shell.model.history.entries.suffix(2)) == [app, board] && !shell.channels.movedByItself)
        shell.show(.inbox(nil))
        shell.settle()
        #expect(Array(shell.model.history.entries.suffix(3)) == [app, board, .inbox(nil)])
    }

    /// The person's open items are counted from their read and from every inbox event, with no inbox open and nothing read for
    /// it.
    @Test func theOpenItemsAreCountedWithTheInboxClosed() async throws {
        let bench = try Bench()
        let stream = try await ThreadPaneTests.launch(bench, as: Self.bob)
        #expect(bench.store.me?.inboxOpen == 0)
        stream.write(try Wire.frame("inbox-added", id: 8) { frame in
            frame["object"] = Self.item(Self.mention, "mention", "Bob, look at this.").merging(["inbox_open": 1]) { $1 }
        })
        await bench.until { bench.store.me?.inboxOpen == 1 }
        stream.write(try Wire.frame("inbox-removed", id: 9) { $0["object"] = ["id": Self.mention, "inbox_open": 0] })
        await bench.until { bench.store.me?.inboxOpen == 0 }
        #expect(bench.store.inbox == nil && bench.desk.asked.count == 0 && !bench.view.inboxChosen)
    }

    /// The Inbox chosen lays its side panel, which says it reads, while the main surface shows no thread; empty, the panel and the
    /// main surface say nothing needs the person; a channel chosen lets the inbox go and shows the channel again; chosen again, it is
    /// read again.
    @Test func theInboxLaysItsPanelAndLeavingItLetsItGo() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        let view = bench.view
        view.show(.inbox)
        #expect(view.inboxChosen && view.shell.chosen == .inbox && view.shell.showsSidePanel && bench.store.inbox != nil)
        #expect(Self.said(bench) == [InboxWords.inbox, PanelWords.loading] && view.inboxState == nil)
        #expect(view.header?.isHidden == true && view.pane.isHidden && view.board.isHidden)
        try await bench.asked(Self.first).answer(try Wire.answer("inbox", seq: 5) { body in
            body["items"] = []
            body["inbox_open"] = 0
        })
        await bench.until { Self.said(bench) == [InboxWords.inbox, InboxWords.empty] }
        #expect(view.inboxState?.title.stringValue == InboxWords.empty && view.place == .inbox(nil))
        view.channelsPanel.onChoose(Wire.channel)
        #expect(!view.inboxChosen && bench.store.inbox == nil && view.inboxState == nil && view.header?.isHidden == false && !view.pane.isHidden)
        view.showInbox()
        _ = try await bench.asked(Self.first)
    }

    /// The Open list's rows in the inbox's order, those that need the person under Needs you, then those for their review under For
    /// review, each head counting its rows once every one is read; the Snoozed list's, until when each is snoozed. Each says what the
    /// item says, its channel, its kind's word and while snoozed until when; an item of a kind the app does not know says its channel
    /// alone. Each may be marked done and snoozed every way but the one it has; an agent's question or approval, answered in its
    /// thread, may only be snoozed.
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
        let at = try #require(Self.instant(tomorrow))
        let words = InboxLine.Snoozed(.instant(at), now: ChannelsViewTests.now, calendar: Self.calendar).said
        #expect(Self.said(bench) == [
            "Inbox 6", "Needs you 5", "Claude Code wants to run a command · # app · Approval", "Which region? · # app · Question", "Ada: look here · # app · Mention",
            "Something new · # app", "Waits on you: Deploy · # app · Waiting on you", "For review 1", "Ready for your review: Ship it · # app · Review",
        ])
        let first = try Self.row(bench, "a1")
        #expect(first.line.time == "4 min" && first.line.place == "# app" && first.line.status?.said == "Approval")
        for done in ["a3", "a4", "a5", "a6"] {
            #expect(try Self.row(bench, done).marksDone && Self.row(bench, done).snoozes == Snooze.allCases, "\(done)")
        }
        for answered in ["a1", "a2"] {
            #expect(try !Self.row(bench, answered).marksDone, "\(answered)")
        }
        #expect(try Self.row(bench, "a2").voice == "Which region? · # app · Question, 5 min")
        bench.view.inboxPanel.choose(.snoozed)
        #expect(Self.said(bench) == [
            "Inbox 6", "Ada: the numbers · # app · Mention · Snoozed until the next reply", "Ready for your review: The notes · # app · Review · \(words)",
        ])
        let snoozed = try Self.row(bench, "s1")
        #expect(snoozed.line.place == "# app · until the next reply" && snoozed.line.time == "11 min" && snoozed.snoozed)
        #expect(try Self.row(bench, "s2").marksDone && Self.row(bench, "s2").snoozes == Snooze.allCases && snoozed.snoozes == [.hour, .tomorrow])
        #expect(bench.desk.asked.count == 0, "the snoozed are of the list held")
    }

    /// Each way to snooze asks the server until its own time: an hour on, 9:00 tomorrow where the person is, or the next reply. The
    /// row is shown at once among the snoozed, pending and walked by no key, until the answer places it.
    @Test func eachSnoozeAsksItsOwnUntilAndIsPendingWhileUnderWay() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?"), Self.item(Self.mention, "mention", "Ada: look", ago: 300)])
        let now = ChannelsViewTests.now, panel = bench.view.inboxPanel
        panel.snooze(Self.ask, .hour)
        let hour = try await bench.asked("POST /v1/inbox/\(Self.ask):snooze")
        #expect(Self.instant(try Self.until(hour)) == now.addingTimeInterval(3600))
        await bench.until { !Self.said(bench).contains { $0.hasPrefix("Which region?") } }
        #expect(Self.said(bench) == ["Inbox 2", "Needs you 1", "Ada: look · # app · Mention"] && panel.walked == [Self.mention])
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
        #expect(Self.said(bench) == ["Inbox 1", "Needs you 1", "Ada: look · # app · Mention"])
        panel.snooze(Self.mention, .tomorrow)
        let tomorrow = try await bench.asked("POST /v1/inbox/\(Self.mention):snooze")
        #expect(Self.instant(try Self.until(tomorrow)) == Self.instant("2026-11-12T09:00:00Z"), "now is 09:05 on 11 Nov, in UTC")
        tomorrow.reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { bench.store.inboxWrites[Self.mention]?.failed != nil }
        panel.snooze(Self.mention, .nextReply)
        #expect(try Self.until(try await bench.asked("POST /v1/inbox/\(Self.mention):snooze")) == "next_reply")
    }

    /// The item open moved between Open and Snoozed, snoozed by the person or its snooze ended by the server, stays open: it is still
    /// in the inbox, only on the other list.
    @Test func theItemOpenSnoozedOrWokenStaysOpen() async throws {
        let bench = try Bench()
        let stream = try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?"), Self.item(Self.mention, "mention", "Ada: look", ago: 300)])
        let panel = bench.view.inboxPanel, opened = InboxThread(item: Self.ask, channel: Wire.channel, thread: Wire.thread)
        panel.choose(Self.ask)
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)")
        panel.snooze(Self.ask, .nextReply)
        let snooze = try await bench.asked("POST /v1/inbox/\(Self.ask):snooze")
        #expect(!panel.rows.contains { $0.id == Self.ask } && panel.open == opened, "snoozed, shown at once on Snoozed")
        let snoozed = Self.item(Self.ask, "ask", "Which region?", state: "snoozed", until: "next_reply")
        snooze.answer(try Wire.answer("inbox-snoozed", seq: 6) { $0 = snoozed.merging(["inbox_open": 1, "schema_version": 1]) { $1 } })
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(panel.open == opened)
        panel.choose(.snoozed)
        #expect(panel.rows.map(\.id) == [Self.ask])
        stream.write(try Wire.frame("inbox-changed", id: 7) { frame in
            frame["object"] = Self.item(Self.ask, "ask", "Which region?").merging(["inbox_open": 2]) { $1 }
            (frame["channel_id"], frame["thread_id"]) = (Wire.channel, Wire.thread)
        })
        await bench.until { panel.rows.isEmpty }
        #expect(panel.open == opened, "woken, it is open again on Open")
    }

    /// A refusal is said under its row in the server's words, Discard letting it go; a write whose answer never came is not
    /// confirmed, and Ask again sends it again as it was; Mark done is shown at once and, answered, the count is what is left.
    @Test func whatBecameOfAWriteIsSaidUnderItsRow() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [Self.item(Self.mention, "mention", "Ada: look"), Self.item(Self.ask, "ask", "Which region?", ago: 300)])
        let panel = bench.view.inboxPanel
        panel.done(Self.mention)
        try await bench.asked("POST /v1/inbox/\(Self.mention):done").answer(try Wire.answer("refusal-read-only-credential", in: "http", seq: 6) { body in
            body["error"] = ["code": "read_only_credential", "field_errors": [], "message": "This credential is read-only."]
        })
        await bench.until { Self.said(bench).contains("Ada: look · # app · Mention, says This credential is read-only.") }
        #expect(try Self.row(bench, Self.mention).outcome == .refused("This credential is read-only."))
        panel.discard(Self.mention)
        await bench.until { bench.store.inboxWrites.isEmpty }
        #expect(Self.said(bench) == ["Inbox 2", "Needs you 2", "Ada: look · # app · Mention", "Which region? · # app · Question"])
        panel.done(Self.mention)
        let done = try await bench.asked("POST /v1/inbox/\(Self.mention):done")
        #expect(Self.said(bench) == ["Inbox 2", "Needs you 1", "Which region? · # app · Question"], "shown at once as the server will take it")
        done.reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { Self.said(bench).contains("Ada: look · # app · Mention, not confirmed") }
        #expect(try Self.row(bench, Self.mention).outcome == .unconfirmed)
        panel.again(Self.mention)
        try await bench.asked("POST /v1/inbox/\(Self.mention):done").answer(try Wire.answer("inbox-done", seq: 7) { body in
            body["id"] = Self.mention
            body["inbox_open"] = 1
        })
        await bench.until { Self.said(bench) == ["Inbox 1", "Needs you 1", "Which region? · # app · Question"] && bench.store.inboxWrites.isEmpty }
    }

    /// While a page is left, a head says no count and Show more ends the list; nothing asks for the next page by itself, Show more
    /// does; its failure is said after the rows and not asked again by Show more, only by Try again.
    @Test func theNextPageIsAskedByShowMore() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?")], next: "MjU", open: 2)
        let panel = bench.view.inboxPanel
        #expect(Self.said(bench) == ["Inbox 2", "Needs you", "Which region? · # app · Question", InboxWords.showMore])
        #expect(bench.desk.asked.count == 0, "nothing asks for the next page by itself")
        let page = "GET /v1/inbox?before=MjU&limit=50"
        panel.more()
        try await bench.asked(page).reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { Self.said(bench).last == InboxWords.readFailed }
        panel.more()
        #expect(bench.desk.asked.count == 0, "a failed page is not asked again by Show more")
        panel.tryAgain()
        try await bench.asked(page).answer(try Wire.answer("inbox-next-page", seq: 5) { body in
            body["items"] = [Self.item(Self.mention, "mention", "Ada: look", ago: 300, state: "snoozed", until: "next_reply")]
            body["inbox_open"] = 1
        })
        await bench.until { Self.said(bench) == ["Inbox 2", "Needs you 1", "Which region? · # app · Question"] }
        panel.choose(.snoozed)
        #expect(Self.said(bench) == ["Inbox 2", "Ada: look · # app · Mention · Snoozed until the next reply"])
    }

    /// Done on the switch reads the items marked done as a list of their own, each titled by its thread over its words, new where its
    /// thread holds something unread, offering Reopen and no Mark done or snooze; the item open stays open as the list changes. Reopen
    /// takes it out at once and, answered, the list is empty and says so in the main surface too; Open reads the active list again.
    @Test func doneListsTheItemsMarkedDoneAndReopenPutsOneBack() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?")])
        let panel = bench.view.inboxPanel, opened = InboxThread(item: Self.ask, channel: Wire.channel, thread: Wire.thread)
        panel.choose(Self.ask)
        #expect(panel.open == opened)
        _ = try await bench.asked("GET /v1/threads/\(Wire.thread)")
        panel.choose(.snoozed)
        #expect(Self.said(bench) == ["Inbox 1", InboxWords.noneSnoozed] && panel.open == opened && bench.desk.asked.count == 0)
        panel.choose(.done)
        #expect(panel.tab == .done && Self.said(bench) == [InboxWords.inbox + " 1", PanelWords.loading] && panel.open == opened)
        let item = { (body: inout [String: Any]) in
            var items = body["items"] as? [[String: Any]] ?? []
            (items[0]["channel_id"], items[0]["thread_id"]) = (Wire.channel, Wire.thread)
            body["items"] = items
        }
        try await bench.asked("GET /v1/inbox?state=done&limit=50").answer(try Wire.answer("inbox-done-page", seq: 6, item))
        await bench.until { panel.rows.count == 1 }
        let done = try Self.row(bench, Self.mention)
        #expect(done.line.title == "Ship the inbox" && done.line.text == "Bob, the inbox is ready to try." && done.unread && done.voice.contains(", \(PanelWords.new), "))
        #expect(done.reopens && !done.marksDone && done.snoozes.isEmpty && panel.open == opened, "the item open stays open")
        panel.reopen(Self.mention)
        let reopen = try await bench.asked("POST /v1/inbox/\(Self.mention):reopen")
        #expect(panel.rows.isEmpty && Self.said(bench).last == InboxWords.noneDone, "shown at once as the server will take it")
        reopen.answer(try Wire.answer("inbox-reopened", seq: 7) { ($0["channel_id"], $0["thread_id"]) = (Wire.channel, Wire.thread) })
        await bench.until { bench.store.inboxWrites.isEmpty && panel.count == 2 }
        #expect(Self.said(bench) == ["Inbox 2", InboxWords.noneDone])
        panel.opened(nil)
        bench.view.changed(.inbox)
        #expect(bench.view.inboxState?.title.stringValue == InboxWords.noneDone)
        panel.choose(.open)
        try await bench.asked(Self.first).answer(try Wire.answer("inbox", seq: 8) { ($0["items"], $0["inbox_open"]) = ([Self.item(Self.ask, "ask", "Which region?")], 1) })
        await bench.until { Self.said(bench) == ["Inbox 1", "Needs you 1", "Which region? · # app · Question"] }
    }

    /// A reopen the server refuses (the item snoozed since, or its cause ended) is said under its row in the server's words, the
    /// row shown as it was.
    @Test func aRefusedReopenIsSaidUnderItsRow() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [])
        let panel = bench.view.inboxPanel
        panel.choose(.done)
        try await bench.asked("GET /v1/inbox?state=done&limit=50").answer(try Wire.answer("inbox-done-page", seq: 6))
        await bench.until { panel.rows.count == 1 }
        panel.reopen(Self.mention)
        let words = "This item cannot be reopened: its cause has ended."
        try await bench.asked("POST /v1/inbox/\(Self.mention):reopen").answer(try Wire.answer("refusal-inbox-done-ask", seq: 0) { body in
            body["error"] = ["code": "conflict", "field_errors": [], "message": words]
        })
        await bench.until { bench.view.inboxPanel.rows.first?.outcome == .refused(words) }
        #expect(Self.said(bench).last?.hasSuffix(", says \(words)") == true)
    }

    /// Show more, scrolled into sight or pressed, reads each page once: asked again while it is under way, nothing more is read; the
    /// page answered, the next is read.
    @Test func showMoreReadsEachPageOnce() async throws {
        let bench = try Bench()
        try await Self.inTheInbox(bench, [Self.item(Self.ask, "ask", "Which region?")], next: "MjU", open: 3)
        let panel = bench.view.inboxPanel
        panel.more()
        panel.more()
        try await bench.asked("GET /v1/inbox?before=MjU&limit=50").answer(try Wire.answer("inbox-next-page", seq: 5) { body in
            body["items"] = [Self.item(Self.mention, "mention", "Ada: look", ago: 300)]
            body["next"] = "Mzc"
            body["inbox_open"] = 3
        })
        await bench.until { panel.rows.count == 2 }
        #expect(bench.desk.asked.count == 0, "asked once")
        panel.more()
        _ = try await bench.asked("GET /v1/inbox?before=Mzc&limit=50")
        panel.more()
        #expect(bench.desk.asked.count == 0, "the page under way is not asked again")
    }

    /// Entering the Inbox, by the rail, View ▸ Show Inbox or the jump field and Back, gives its list the keys, the Inbox shown
    /// already too; landing on it after a sign-in does not.
    @Test func enteringTheInboxGivesItsListTheKeys() async throws {
        let (shell, _, _) = try await TerminalsShellTests.shell()
        let panel = shell.channels.inboxPanel
        let before = panel.keysAsked
        shell.choose(destination: .inbox)
        #expect(panel.keysAsked == before + 1 && shell.channels.inboxChosen, "the rail")
        shell.showInbox(nil)
        #expect(panel.keysAsked == before + 2, "View ▸ Show Inbox, the Inbox shown already")
        shell.choose(destination: .home)
        shell.show(WindowPlace.inbox(nil))
        #expect(panel.keysAsked == before + 3 && shell.channels.inboxChosen, "the jump field, Back and Forward")
        shell.choose(destination: .home)
        shell.channels.showInbox(movingKeys: false)
        #expect(panel.keysAsked == before + 3 && shell.channels.inboxChosen, "a landing")
    }

    /// A first read that failed says why, and Try again reads it again.
    @Test func aFailedReadSaysWhyAndTryAgainReadsItAgain() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        bench.view.showInbox()
        try await bench.asked(Self.first).reply(.failure(.unreachable("The server could not be reached.")))
        await bench.until { Self.said(bench) == [InboxWords.inbox, InboxWords.failed] }
        #expect(bench.view.inboxPanel.shows == .failed(.unreachable("The server could not be reached.")))
        bench.view.inboxPanel.tryAgain()
        try await bench.asked(Self.first).answer(try Wire.answer("inbox", seq: 5) { body in
            body["items"] = [Self.item(Self.ask, "ask", "Which region?")]
            body["inbox_open"] = 1
        })
        await bench.until { Self.said(bench) == ["Inbox 1", "Needs you 1", "Which region? · # app · Question"] }
        #expect(bench.view.inboxState?.title.stringValue == InboxWords.chooseAnItem)
    }

    /// A row chosen opens its thread in the main surface, over all of it, the Inbox still chosen and its inbox still held, the place
    /// the Inbox with that thread, its channel chosen in Home; the thread shown before is let go first, so it is not marked read on
    /// the way. Marked done, the item leaves and the next row's thread opens; the last gone, the main surface says nothing needs the
    /// person, and no thread is open.
    @Test func aRowsThreadShowsInTheMainSurfaceAndTheNextFollows() async throws {
        let bench = try Bench()
        let thread = "00000000-0000-7000-8000-000000000019"
        let stream = try await Self.inTheInbox(bench, [Self.item(Self.mention, "mention", "Ada: look", thread: thread), Self.item(Self.ask, "ask", "Which region?", ago: 300)])
        let view = bench.view, panel = view.inboxPanel
        let marks = { bench.desk.requests.withLock { $0 }.filter { $0.hasSuffix(":read") }.count }
        let before = marks()
        panel.choose(Self.mention)
        let opened = InboxThread(item: Self.mention, channel: Wire.channel, thread: thread)
        #expect(view.inboxChosen && bench.store.inbox != nil && bench.store.openThread == thread && panel.open == opened && panel.chosen == Self.mention)
        #expect(!view.pane.isHidden && view.header?.isHidden == true && view.inboxState == nil && view.place == .inbox(opened) && view.chosen == Wire.channel)
        _ = try await bench.asked("GET /v1/threads/\(thread)")
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(marks() == before)
        panel.done(Self.mention)
        #expect(bench.store.openThread == Wire.thread && panel.open?.item == Self.ask, "the next row's thread")
        let done = "POST /v1/inbox/\(Self.mention):done"
        try #require(try await bench.asked(together: [done, "GET /v1/threads/\(Wire.thread)"])[done]).answer(try Wire.answer("inbox-done", seq: 6) { body in
            body["id"] = Self.mention
            body["inbox_open"] = 1
        })
        await bench.until { bench.store.inboxWrites.isEmpty }
        stream.write(try Wire.frame("inbox-removed", id: 9) { $0["object"] = ["id": Self.ask, "inbox_open": 0] })
        await bench.until { Self.said(bench) == [InboxWords.inbox, InboxWords.empty] }
        #expect(panel.open == nil && bench.store.openThread == nil && view.pane.isHidden && view.inboxState?.title.stringValue == InboxWords.empty)
    }

    /// Shown while the window is off screen, the inbox is not read: the store holds it only while it shows, and the window back
    /// reads it.
    @Test func theInboxIsNotReadWhileTheWindowIsOffScreen() async throws {
        let bench = try Bench()
        try await ThreadPaneTests.launch(bench, as: Self.bob)
        bench.view.away(true)
        bench.view.showInbox()
        #expect(bench.view.inboxChosen && bench.store.inbox == nil && bench.desk.asked.count == 0)
        bench.view.away(false)
        _ = try await bench.asked(Self.first)
    }

    /// An inbox the server refuses on its read again after a break is let go by the store; shown, it is opened again, and its read
    /// refused again says why in place of the rows.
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
        await bench.until { Self.said(bench).last == InboxWords.failed }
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
