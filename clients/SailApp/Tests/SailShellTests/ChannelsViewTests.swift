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

/// The Channels section over the store, the store over a desk the test answers and a clock it
/// holds: what each part draws, and when.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ChannelsViewTests {
    /// A card as wide as the drive's 1024 pt window leaves, and the least window's.
    static let card = 1024.0 - Rail.width - 4, leastCard = Double(ShellApp.leastFrame.width) - Rail.width - 4
    /// Five minutes and a second after the recorded threads' newest line.
    static let now = Date(timeIntervalSince1970: Double(Goldens.pinnedMilliseconds) / 1000 + 301)
    static let threads = "GET /v1/channels/\(Wire.channel)/threads?limit=50", members = "GET /v1/channels/\(Wire.channel)/members"

    /// The section, shown in a window never ordered in, over a store on a desk and a held clock; each
    /// change the store tells is drawn, then counted for ``until(_:)``.
    @MainActor final class Bench {
        let desk = StreamDesk(), clock = HeldClock()
        let store: SessionStore
        let view: ChannelsView
        let window: NSWindow
        private let changes = WaitQueue<Int>()

        init(width: Double = ChannelsViewTests.card, look: Look = .light) throws {
            let clock = clock
            store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
            view = ChannelsView(look: look, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
            view.now = { ChannelsViewTests.now }
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            view.store = store
            let drawn = store.onChange
            store.onChange = { [changes] changed in
                drawn(changed)
                changes.put(0)
            }
            view.shown()
        }

        func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
            while !condition() {
                guard await changes.next() != nil else {
                    Issue.record("what the test waited for never happened", sourceLocation: sourceLocation)
                    return
                }
            }
        }

        func asked(_ line: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> StreamDesk.Asked {
            let asked = try #require(await desk.asked.next(), "nothing more was asked", sourceLocation: sourceLocation)
            #expect(asked.line == line, sourceLocation: sourceLocation)
            return asked
        }

        /// The store started and the person read at `cursor`, with `channels`; the stream open and
        /// live; the first channel's reads asked.
        @discardableResult
        func launch(at cursor: Int = 0, channels: [[String: Any]] = [ChannelsViewTests.app]) async throws -> StreamDesk.Opened {
            store.start()
            try await asked("GET /v1/me").answer(try Wire.answer("me", seq: cursor) { $0["channels"] = channels })
            let opened = try #require(await desk.opened.next())
            opened.write(Wire.hello(), Wire.live(cursor: cursor))
            await until { store.connection == .live }
            return opened
        }

        /// The first page of the channel's threads and its members answered, at `cursor`.
        func answerChannel(at cursor: Int = 0, _ change: (inout [String: Any]) -> Void = { _ in }) async throws {
            try await asked(ChannelsViewTests.threads).answer(try Wire.answer("channel-threads", seq: cursor, change))
            try await asked(ChannelsViewTests.members).answer(try Wire.answer("channel-members", seq: cursor))
            await until { view.threads.body.map { $0 != .loading } ?? false }
            view.layoutSubtreeIfNeeded()
        }
    }

    static let app: [String: Any] = ["id": Wire.channel, "name": "app", "agents_paused": false, "unread": true]

    /// A thread of the recorded page as `id`, its activity, its newest line's seq and the seq read.
    static func row(_ id: String, _ title: String, activity: Int, seq: Int = 2, read: Int = 2) throws -> [String: Any] {
        let page = try Goldens.object("wire/channel-threads.json")
        let body = (page["response"] as? [String: Any])?["body"] as? [String: Any]
        var thread = try #require((body?["threads"] as? [[String: Any]])?.first)
        var last = thread["last"] as? [String: Any] ?? [:]
        last["seq"] = seq
        thread["id"] = id
        thread["title"] = title
        thread["activity"] = activity
        thread["last"] = last
        thread["last_read_seq"] = read
        return thread
    }

    @Test func theRailOffersChannelsOnlyWithTheSwitch() throws {
        for on in [false, true] {
            let (shell, _, _) = try Self.shell(channels: on)
            #expect(shell.rail.items == (on ? [.channels, .workspaces, .sessions, .account] : [.workspaces, .sessions, .account]))
            #expect((shell.rail.button(.channels) != nil) == on)
        }
    }

    /// Signed in, the store starts and reads the person; signed out while it waits to connect
    /// again, it stops, its wait ended, and asks nothing more however long it would have waited;
    /// with the switch off, nothing is held or asked.
    @Test func signingInStartsTheStoreAndSigningOutStopsIt() async throws {
        let (off, offDesk, _) = try Self.shell(channels: false)
        off.flow.show(AccountPaneTests.someone)
        #expect(off.sessions == nil && offDesk.requests.withLock { $0 }.isEmpty)
        let (shell, desk, clock) = try Self.shell(channels: true)
        shell.flow.show(AccountPaneTests.someone)
        let store = try #require(shell.sessions)
        #expect(shell.channels.store === store && store.connection == .connecting)
        let me = try #require(await desk.asked.next())
        #expect(me.line == "GET /v1/me")
        shell.flow.show(AccountPaneTests.someone)
        #expect(shell.sessions === store, "a check that finds the same person makes no store of its own")
        me.answer(try Wire.answer("me", seq: 0))
        try #require(await desk.opened.next()).writer.finish()
        try await Self.waitToReconnect(clock)
        #expect(store.connection == .reconnecting && clock.sleeping == 1)
        shell.flow.show(nil)
        #expect(shell.sessions == nil && shell.channels.store == nil && store.connection == .stopped && clock.sleeping == 0)
        let asked = desk.requests.withLock { $0 }
        clock.advance(by: .seconds(60))
        await Task.yield()
        #expect(desk.requests.withLock { $0 } == asked && desk.asked.count == 0, "asked after the sign-out: \(desk.requests.withLock { $0 })")
    }

    /// The network back ends the wait before the next connection: the person is read again at once,
    /// the clock not moved.
    @Test func theNetworkBackReconnectsAtOnce() async throws {
        let (shell, desk, clock) = try Self.shell(channels: true)
        shell.flow.show(AccountPaneTests.someone)
        let store = try #require(shell.sessions)
        let me = try #require(await desk.asked.next())
        me.answer(try Wire.answer("me", seq: 0))
        try #require(await desk.opened.next()).writer.finish()
        try await Self.waitToReconnect(clock)
        #expect(store.connection == .reconnecting)
        shell.reached()
        #expect(try #require(await desk.asked.next()).line == "GET /v1/me")
    }

    /// The sidebar says the store's sidebar, in its order; the first channel opens when shown;
    /// choosing it again opens nothing, and choosing another opens that one.
    @Test func theSidebarIsTheStoresAndAChannelOpensOnce() async throws {
        let bench = try Bench()
        let web = "00000000-0000-7000-8000-000000000008", other: [String: Any] = ["id": web, "name": "web", "agents_paused": false]
        try await bench.launch(channels: [Self.app, other])
        try await bench.answerChannel()
        let rows = bench.view.sidebar.rows
        #expect(rows.map(\.row) == [ChannelRow(name: "app", unread: true), ChannelRow(name: "web"), .thisMac()])
        #expect(rows.map(\.id) == [Wire.channel, web, ChannelsSidebar.thisMac])
        #expect(bench.view.sidebar.list.chosen == Wire.channel && bench.store.openChannel == Wire.channel)
        let drawn = bench.view.draws
        bench.view.sidebar.onChoose(Wire.channel)
        #expect(bench.view.draws == drawn && bench.desk.gets == ["GET /v1/me", Self.threads, Self.members])
        bench.view.sidebar.list.choose(web)
        #expect(bench.store.openChannel == web && bench.view.chosen == web)
        #expect(try #require(await bench.desk.asked.next()).line == "GET /v1/channels/\(web)/threads?limit=50")
    }

    /// A channel whose agents are paused says so at its row's end, from the stream alone.
    @Test func aPausedChannelSaysSoFromTheStream() async throws {
        let bench = try Bench()
        let stream = try await bench.launch()
        try await bench.answerChannel()
        let asked = bench.desk.gets
        stream.write(try Wire.frame("channel-changed") { data in
            var object = data["object"] as? [String: Any] ?? [:]
            object["agents_paused"] = true
            data["object"] = object
        })
        await bench.until { bench.view.sidebar.rows.first?.row.agentsPaused == true }
        #expect(bench.view.sidebar.rows.first?.row == ChannelRow(name: "app", unread: false, agentsPaused: true) && bench.view.sidebar.rows.first?.row.note == "Agents paused")
        #expect(bench.desk.gets == asked)
    }

    /// This Mac's row opens the This Mac workbench, and the channel shown stays chosen.
    @Test func thisMacOpensTheWorkbenchAndTheChannelStaysChosen() async throws {
        let bench = try Bench()
        var opened = 0
        bench.view.onThisMac = { opened += 1 }
        try await bench.launch()
        try await bench.answerChannel()
        bench.view.sidebar.list.choose(ChannelsSidebar.thisMac)
        #expect(opened == 1 && bench.view.sidebar.list.chosen == Wire.channel)
    }

    /// Skeleton rows until the first are read, then the rows, newest first, the unread one new.
    @Test func theListShowsSkeletonRowsThenTheRows() async throws {
        let bench = try Bench()
        try await bench.launch()
        #expect(bench.view.threads.body == .loading && !bench.view.threads.skeleton.isHidden && bench.view.threads.said.isEmpty)
        try await bench.answerChannel { page in
            page["threads"] = [try? Self.row("t-old", "Old", activity: 3), try? Self.row("t-new", "New", activity: 9, seq: 3)].compactMap(\.self)
        }
        #expect(bench.view.threads.skeleton.isHidden && bench.view.threads.said == ["New, new", "Old"])
        #expect(bench.view.threads.header?.members.members.count == 2 && bench.view.threads.header?.newThread.isEnabled == false)
    }

    @Test func anEmptyChannelSaysSo() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel { $0["threads"] = [] }
        #expect(bench.view.threads.body == .empty && bench.view.threads.said == [ThreadsPane.empty] && bench.view.threads.skeleton.isHidden)
    }

    /// A failed read says why, and Try Again reads the channel again.
    @Test func aFailedReadSaysWhyAndTriesAgain() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.asked(Self.threads).reply(.failure(.unreachable("gone")))
        await bench.until { bench.view.threads.body == .failed(.unreachable("gone")) }
        let state = try #require(bench.view.threads.state)
        #expect(bench.view.threads.said == [ThreadsPane.failed] && bench.view.threads.skeleton.isHidden)
        let again = try #require(state.actions.first)
        #expect(again.title == "Try Again")
        again.performClick(nil)
        try await bench.answerChannel()
        #expect(bench.view.threads.said == ["Launch checklist, new"] && bench.view.threads.state == nil)
    }

    /// While older threads are left, the list ends in the row that reads them; choosing it reads the
    /// next page, and the chosen thread stays chosen.
    @Test func theRowAtTheEndReadsOlderThreads() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel { $0["next"] = "MjU" }
        #expect(bench.view.threads.said == ["Launch checklist, new", ThreadsPane.older])
        bench.view.threads.list.choose(ThreadsPane.more)
        try await bench.asked("GET /v1/channels/\(Wire.channel)/threads?before=MjU&limit=50").answer(try Wire.answer("channel-threads", seq: 0) { page in
            page["threads"] = [try? Self.row("t-older", "Older", activity: 1)].compactMap(\.self)
        })
        await bench.until { bench.view.threads.said == ["Launch checklist, new", "Older"] }
        #expect(bench.view.threads.list.chosen == nil)
    }

    /// Choosing a row opens its thread, and asks nothing of reading it.
    @Test func choosingARowOpensItsThreadUnread() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        #expect(!bench.view.rest.isHidden)
        bench.view.threads.list.choose(Wire.thread)
        #expect(bench.store.openThread == Wire.thread && bench.view.threads.list.chosen == Wire.thread && bench.view.rest.isHidden)
        #expect(try #require(await bench.desk.asked.next()).line == "GET /v1/threads/\(Wire.thread)")
        #expect(!bench.desk.requests.withLock { $0 }.contains { $0.hasPrefix("POST") })
    }

    /// A message heard on the stream moves its thread to the top and marks it and its channel
    /// unread, and nothing is read for it.
    @Test func aStreamEventMovesARowUpAndMarksItUnreadWithoutARead() async throws {
        let bench = try Bench()
        let stream = try await bench.launch(at: 2)
        try await bench.answerChannel(at: 2) { page in
            page["threads"] = [try? Self.row("t-top", "Top", activity: 4), try? Self.row(Wire.thread, "Checklist", activity: 3, seq: 0, read: 0)].compactMap(\.self)
        }
        stream.write(try Wire.frame("channel-changed"))
        await bench.until { bench.view.sidebar.rows.first?.row.unread == false }
        let asked = bench.desk.gets, threads = bench.view.draws.threads
        stream.write(try Wire.frame("message-added", id: 30))
        await bench.until { bench.view.threads.said.first == "Checklist, new" }
        #expect(bench.view.threads.said == ["Checklist, new", "Top"] && bench.view.sidebar.rows.first?.row.unread == true)
        #expect(bench.desk.gets == asked && bench.view.draws.threads > threads)
    }

    /// Each part is drawn again only for what touched it: an agent's words, an open thread's or its
    /// messages draw nothing here.
    @Test func eachPartIsDrawnForWhatTouchedItAlone() throws {
        let bench = try Bench()
        let view = bench.view, before = view.draws
        for changed: SessionStore.Changed in [.spoken, .thread, .messages, [], [.spoken, .thread, .messages]] {
            view.changed(changed)
        }
        #expect(view.draws == before)
        view.changed(.connection)
        #expect(view.draws.header == before.header + 1 && view.draws.threads == before.threads && view.draws.sidebar == before.sidebar)
        view.changed(.threads)
        #expect(view.draws.threads == before.threads + 1 && view.draws.sidebar == before.sidebar)
        view.changed(.me)
        #expect(view.draws.sidebar == before.sidebar + 1 && view.draws.threads == before.threads + 1)
    }

    /// The sidebar's drag edge, and its hairline, are on its trailing side: its left right to left.
    @Test(arguments: [false, true])
    func theSidebarsEdgeIsItsTrailingSide(rightToLeft: Bool) throws {
        let bench = try Bench()
        let sidebar = bench.view.sidebar
        sidebar.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
        bench.view.layoutSubtreeIfNeeded()
        let inside = Double(sidebar.bounds.width) - SidePanel.edge / 2, trailing = rightToLeft ? SidePanel.edge / 2 : inside, leading = rightToLeft ? inside : SidePanel.edge / 2
        let at = { (x: Double) in sidebar.superview.map { sidebar.convert(NSPoint(x: x, y: SidePanel.header + RowStyle.sidebar.height / 2), to: $0) } ?? .zero }
        #expect(sidebar.hitTest(at(trailing)) === sidebar && sidebar.hitTest(at(leading)) !== sidebar)
    }

    /// The store's connection as the header says it: nothing while live, connecting or stopped.
    @Test(arguments: [
        (SessionStore.Connection.live, ChannelConnection.live), (.connecting, .live), (.stopped, .live), (.reconnecting, .reconnecting),
        (.signedOut, .signedOut), (.needsUpdate, .needsUpdate),
    ])
    func theHeaderSaysTheConnection(connection: SessionStore.Connection, said: ChannelConnection) {
        #expect(ChannelConnection(connection) == said)
    }

    /// The header keeps the connection's room whatever it says: its members and New Thread stand
    /// where they stood; and a dropped stream says Reconnecting until it is live again.
    @Test func theHeadersControlsStayAsTheConnectionChanges() async throws {
        let bench = try Bench()
        let stream = try await bench.launch()
        try await bench.answerChannel()
        let header = try #require(bench.view.threads.header)
        let stood = [header.members.button.frame, header.newThread.frame]
        stream.writer.finish()
        await bench.until { header.connection == .reconnecting }
        bench.view.layoutSubtreeIfNeeded()
        #expect(bench.view.threads.header === header && [header.members.button.frame, header.newThread.frame] == stood && header.connection.said == "Reconnecting")
    }

    /// Times are said again as of the time it is now.
    @Test func theTimesAreSaidAgain() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        let times = { () -> [String] in
            guard case let .rows(rows, _, _)? = bench.view.threads.body else { return [] }
            return rows.map(\.row.time)
        }
        #expect(times() == ["5 min ago"])
        bench.view.now = { ChannelsViewTests.now.addingTimeInterval(60) }
        bench.view.drawThreads()
        #expect(times() == ["6 min ago"])
    }

    /// The columns: the threads keep their least width at the least window's 416 pt card, the
    /// sidebar giving way, and the three always fill the card.
    @Test(arguments: [416.0, 600, 960, 1600])
    func theColumnsFillTheCardAndTheThreadsKeepTheirLeast(width: Double) {
        let columns = ChannelsView.columns(width, sidebar: SidePanel.width.standard)
        #expect(columns.threads >= ChannelsView.threadsWidth.least && columns.sidebar >= 0 && columns.rest >= 0)
        #expect(abs(columns.sidebar + columns.threads + columns.rest - width) < 0.001)
        #expect(columns.threads <= ChannelsView.threadsWidth.standard)
        if width >= ChannelsView.threadsWidth.least + SidePanel.width.standard { #expect(columns.sidebar == SidePanel.width.standard) }
    }

    /// Skeleton, rows and a failure never move a column or the list's place, in either direction,
    /// at the least window and a wide one; a second layout pass lays nothing out again.
    @Test(arguments: [false, true])
    func transientStatesMoveNothingElse(rightToLeft: Bool) async throws {
        for width in [Self.leastCard, Self.card] {
            let bench = try Bench(width: width)
            bench.view.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
            try await bench.launch()
            bench.view.layoutSubtreeIfNeeded()
            let stood = { [bench.view.sidebar.frame, bench.view.threads.frame, bench.view.threads.scroll.frame] }
            let loading = stood()
            try await bench.asked(Self.threads).reply(.failure(.unreachable("gone")))
            await bench.until { bench.view.threads.state != nil }
            bench.view.layoutSubtreeIfNeeded()
            #expect(stood() == loading, "\(width) pt: failed moved \(loading) to \(stood())")
            bench.store.retry(.channel(Wire.channel))
            try await bench.answerChannel()
            #expect(stood() == loading, "\(width) pt: the rows moved \(loading) to \(stood())")
            #expect(bench.view.threads.frame.width >= ChannelsView.threadsWidth.least)
            let room = try #require(bench.view.rest.superview)
            #expect(room.clipsToBounds && bench.view.bounds.contains(room.frame), "\(width) pt: the rest's room \(room.frame) is not cut to its column")
            let sidebar = bench.view.sidebar.frame, threads = bench.view.threads.frame
            #expect(rightToLeft ? sidebar.minX >= threads.maxX : sidebar.maxX <= threads.minX, "\(width) pt: the sidebar \(sidebar) is not before the threads \(threads)")
            let passes = LayoutPasses.ran
            bench.view.layoutSubtreeIfNeeded()
            #expect(LayoutPasses.said(since: passes) == nil, "\(width) pt: a pass asked for another: \(LayoutPasses.said(since: passes) ?? "")")
        }
    }

    /// A channel's long name is cut in its header before the connection's room, at the drive's
    /// window; there and at the least window its controls stand whole inside the threads' column, in
    /// both looks.
    @Test(arguments: [Look.light, .dark])
    func aLongNameIsCutAndTheControlsStayWhole(look: Look) async throws {
        for width in [Self.leastCard, Self.card] {
            let bench = try Bench(width: width, look: look)
            var long = Self.app
            long["name"] = String(repeating: "harbour-", count: 8)
            try await bench.launch(channels: [long])
            try await bench.answerChannel()
            let header = try #require(bench.view.threads.header)
            let pane = bench.view.threads.bounds
            for control in [header.members.button as NSView, header.newThread] {
                #expect(pane.contains(control.convert(control.bounds, to: bench.view.threads)), "\(width) pt: \(control) leaves the threads \(pane)")
            }
            #expect(header.look == look)
            if width == Self.card {
                #expect(header.title.frame.width > 0 && header.title.frame.maxX <= header.arrangement.room.minX && header.title.tooltip?.onlyWhenCut == true)
            }
        }
    }

    /// Waits for the store's wait before it connects again: the first, half a second; the
    /// silence it watches a stream for comes before it.
    static func waitToReconnect(_ clock: HeldClock) async throws {
        while try #require(await clock.sleeps.next()) != .milliseconds(500) {}
    }

    /// The shell, Channels offered or not, signed in by a test with ``AccountPaneTests/someone``:
    /// the channels' calls reach the desk returned, every other call is refused; its store waits on
    /// the clock returned.
    static func shell(channels: Bool) throws -> (ShellApp, StreamDesk, HeldClock) {
        let desk = StreamDesk(), defaults = ReattachTests.defaults()
        defaults.set(channels, forKey: ShellApp.channelsKey)
        let shell = try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in Signs() }, connect: { _ in ChannelsOnly(desk: desk) }, vault: OneSession(fde: "uday", lasts: AccountPaneTests.month),
            defaults: defaults
        )
        let clock = HeldClock()
        shell.makeSessions = { SessionStore(client: $0, sleep: { try await clock.sleep($0) }, uptime: { clock.now }) }
        return (shell, desk, clock)
    }
}

/// A control plane that hands the channels' calls and stream to the desk a test answers, and
/// refuses every other call as unreached: no other part of the app is under test.
struct ChannelsOnly: Transport {
    let desk: StreamDesk

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        guard request.path == "/v1/me" || ["/v1/channels/", "/v1/threads/"].contains(where: request.path.hasPrefix) else { throw .unreachable("not a channels call") }
        return try await desk.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await desk.open(request)
    }
}
