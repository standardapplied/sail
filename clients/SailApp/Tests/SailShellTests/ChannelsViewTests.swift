import AppKit
import Foundation
import SailAPI
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
import SailPanels
import SailRenderer
import SailSession
@testable import SailShell
import SailTerminal
import Testing

/// The Channels section over the store, the store over a desk the test answers and a clock it
/// holds: what each part draws, and when.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ChannelsViewTests {
    /// The main surface as wide as the channels drive's narrow window leaves beside the rail and the side panel, the thread at its
    /// least, and the least window's.
    static let card = ThreadPane.least, leastCard = ChannelsView.least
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
        /// A view of the window outside the channel's place that takes the keys: where a test holds them elsewhere.
        let elsewhere: NSView
        private let changes = WaitQueue<Int>()

        /// `view`, else one made, in a window `width` wide.
        init(width: Double = ChannelsViewTests.card, look: Look = .light, view made: ChannelsView? = nil) throws {
            let clock = clock
            store = SessionStore(client: SailClient(transport: desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
            view = try made ?? ChannelsView(shell: ShellModel(defaults: Support.defaults()), look: look, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts), terminals: try ChannelsViewTests.terminals(look), defaults: Support.defaults(), company: CompanyServer())
            view.now = { ChannelsViewTests.now }
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            elsewhere = ElsewhereKeys()
            view.addSubview(elsewhere)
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

        /// The next requests, which must be `lines`, each asked once by a task of its own: nothing orders them on their way to
        /// the server, so they reach the desk in whatever order and each is told by its line.
        func asked(together lines: Set<String>, sourceLocation: SourceLocation = #_sourceLocation) async throws -> [String: StreamDesk.Asked] {
            var asked: [String: StreamDesk.Asked] = [:]
            while asked.count < lines.count {
                let next = try #require(await desk.asked.next(), "never asked: \(lines.subtracting(asked.keys).sorted())", sourceLocation: sourceLocation)
                try #require(lines.contains(next.line) && asked[next.line] == nil, "\(next.line) was asked", sourceLocation: sourceLocation)
                asked[next.line] = next
            }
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
            await until { view.channelsPanel.said(of: view.chosen ?? "") != [PanelWords.loading] }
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

    /// The Inbox is a destination of the rail's: signed out, showing it leaves the welcome and the rail offers Terminals alone;
    /// signed in, it shows in a channel's place, chosen on the rail, and the rail's Terminals, Inbox and Home each move the place,
    /// each chosen in its turn; the account chooses none.
    @Test func theInboxIsTheRailsAndItsButtonChoosesIt() throws {
        let (shell, _, _) = try Self.shell()
        shell.show(.inbox)
        #expect(!shell.welcome.isHidden && shell.channels.welcomes && !shell.channels.inboxChosen && shell.currentPlace == nil, "signed out, the Inbox is not the welcome")
        #expect(shell.model.offered == [.terminals] && shell.model.chosen == nil)
        shell.flow.show(AccountModelTests.someone)
        #expect(shell.model.offered == [.home, .inbox, .tasks, .terminals, .configure])
        shell.show(.inbox)
        #expect(shell.section == .work && shell.channels.inboxChosen && !shell.channels.isHidden && shell.channels.place == .inbox(nil))
        #expect(shell.model.chosen == .inbox)
        shell.choose(destination: .terminals)
        #expect(!shell.channels.inboxChosen && shell.channels.terminalsChosen && shell.channels.place == .terminals(nil) && shell.model.chosen == .terminals)
        shell.choose(destination: .inbox)
        #expect(shell.channels.inboxChosen && !shell.channels.terminalsChosen && shell.channels.place == .inbox(nil) && shell.model.chosen == .inbox)
        shell.choose(destination: .home)
        #expect(shell.channels.destination == .home && shell.model.chosen == .home)
        shell.show(.account)
        #expect(shell.section == .account && shell.channels.isHidden && !shell.accountPane.isHidden && shell.model.chosen == nil)
    }

    /// Signed in, the store starts and reads the person; signed out while it waits to connect
    /// again, it stops, its wait ended, and asks nothing more however long it would have waited.
    @Test func signingInStartsTheStoreAndSigningOutStopsIt() async throws {
        let (shell, desk, clock) = try Self.shell()
        shell.flow.show(AccountModelTests.someone)
        let store = try #require(shell.sessions)
        #expect(shell.channels.store === store && store.connection == .connecting)
        let me = try #require(await desk.asked.next())
        #expect(me.line == "GET /v1/me")
        shell.flow.show(AccountModelTests.someone)
        #expect(shell.sessions === store, "a check that finds the same person makes no store of its own")
        me.answer(try Wire.answer("me", seq: 0))
        #expect(try #require(await desk.asked.next()).line == Self.threads, "the channel shown was not opened")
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

    /// Sign In Again holds the channels under the new session: the old store stopped, nothing more
    /// asked of it, and a new one started that asks as the new session.
    @Test func signingInAgainStartsAStoreOnTheNewSession() async throws {
        let (shell, desk, _) = try Self.shell(others: try Desk(Self.signingIn), vault: MemoryVaultOf(Self.held))
        shell.flow.show(AccountModelTests.someone)
        let old = try #require(shell.sessions)
        let me = try #require(await desk.asked.next())
        #expect(me.line == "GET /v1/me" && me.request.headers["Authorization"] == "Bearer tok-uday")
        me.answer(try Wire.answer("me", seq: 0))
        #expect(try #require(await desk.asked.next()).line == Self.threads, "the channel shown was not opened")
        _ = try #require(await desk.opened.next())
        try #require(shell.flow.signInAgain { _ in })
        await shell.flow.underWay?.value
        let new = try #require(shell.sessions)
        try #require(new !== old, "Sign In Again kept the store of the session it replaced")
        #expect(old.connection == .stopped && shell.channels.store === new && new.connection == .connecting)
        let again = try #require(await desk.asked.next())
        #expect(again.line == "GET /v1/me" && again.request.headers["Authorization"] == "Bearer sess_golden14")
        await Task.yield()
        let requests = desk.requests.withLock { $0 }
        #expect(requests.first == "GET /v1/me" && requests.last == "GET /v1/me" && requests.count == 4 && desk.asked.count == 0, "\(requests)")
        #expect(Set(requests.dropFirst().dropLast()) == ["OPEN /v1/stream?after=0", Self.threads], "\(requests)")
    }

    /// A store the server signed out while the account still stands (who is signed in cannot be
    /// asked) is not started again on the same session, which would only be refused again: the
    /// person is read once a sign-in. The threads' place says the sign-in ended and offers Sign In
    /// Again, which signs in again from Account; that new sign-in starts a store on its session.
    @Test func aSignedOutStoreWaitsForANewSignIn() async throws {
        let (shell, desk, _) = try Self.shell(others: try Desk(["passkey-login-start", "passkey-login-finish"]), vault: MemoryVaultOf(Self.held))
        shell.flow.memory.reached(AccountFlowTests.plane)
        shell.flow.show(AccountModelTests.someone)
        let old = try #require(shell.sessions)
        try await Self.refuseEveryRead(desk)
        let reads = { desk.requests.withLock { $0 }.filter { $0 == "GET /v1/me" }.count }
        #expect(reads() == 1 && old.connection == .signedOut && shell.sessions === old && shell.flow.standing != nil, "\(reads()) reads of the person on one session")
        let panel = shell.channels.channelsPanel
        #expect(panel.said(of: shell.channels.chosen ?? "") == [PanelWords.cannotList] && shell.channels.header?.connection == nil)
        let signIn = try #require(panel.note())
        #expect(signIn.action == "Sign in again" && signIn.press == .signInAgain)
        panel.press(signIn)
        #expect(shell.section == .account)
        await shell.flow.underWay?.value
        let new = try #require(shell.sessions)
        try #require(new !== old, "the new sign-in kept the signed-out store")
        let again = try #require(await desk.asked.next())
        #expect(again.line == "GET /v1/me" && again.request.headers["Authorization"] == "Bearer sess_golden14")
        again.answer(try Wire.answer("refusal-invalid-bearer-token", in: "http", seq: 0))
        try await Self.refuseEveryRead(desk)
        #expect(reads() == 2 && new.connection == .signedOut && shell.sessions === new, "\(reads()) reads of the person on two sessions")
    }

    /// Lets the main actor run until quiet, a bounded number of turns, refusing every read of the
    /// person as a session the server ended.
    static func refuseEveryRead(_ desk: StreamDesk) async throws {
        for _ in 0 ..< 500 {
            await Task.yield()
            while desk.asked.count > 0, let asked = await desk.asked.next() {
                asked.answer(try Wire.answer("refusal-invalid-bearer-token", in: "http", seq: 0))
            }
        }
    }

    /// The network back ends the wait before the next connection: the person is read again at once,
    /// the clock not moved.
    @Test func theNetworkBackReconnectsAtOnce() async throws {
        let (shell, desk, clock) = try Self.shell()
        shell.flow.show(AccountModelTests.someone)
        let store = try #require(shell.sessions)
        let me = try #require(await desk.asked.next())
        me.answer(try Wire.answer("me", seq: 0))
        #expect(try #require(await desk.asked.next()).line == Self.threads, "the channel shown was not opened")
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
        let rows = bench.view.channelsPanel.rows
        #expect(rows.map(\.row) == [ChannelRow(name: "app", unread: true), ChannelRow(name: "web")])
        #expect(rows.map(\.id) == [Wire.channel, web])
        #expect(bench.view.channelsPanel.chosen == Wire.channel && bench.store.openChannel == Wire.channel)
        let drawn = bench.view.draws
        bench.view.channelsPanel.onChoose(Wire.channel)
        #expect(bench.view.draws == drawn && bench.desk.gets == ["GET /v1/me", Self.threads, Self.members])
        bench.view.channelsPanel.choose(web)
        #expect(bench.store.openChannel == web && bench.view.chosen == web)
        #expect(try #require(await bench.desk.asked.next()).line == "GET /v1/channels/\(web)/threads?limit=50")
    }

    /// Two channels kept open: the one not chosen is listed in the store, whichever is chosen; a thread of the one not chosen,
    /// chosen in the side panel, chooses its channel and opens it there, the other listed in its place.
    @Test func aThreadOfAnotherChannelChoosesItsChannel() async throws {
        let bench = try Bench()
        let web = "00000000-0000-7000-8000-000000000008", other: [String: Any] = ["id": web, "name": "web", "agents_paused": false]
        try await bench.launch(channels: [Self.app, other])
        try await bench.answerChannel()
        bench.view.channelsPanel.setOpen(Wire.channel, true)
        bench.view.channelsPanel.setOpen(web, true)
        try await bench.asked("GET /v1/channels/\(web)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: 0))
        try await bench.asked("GET /v1/channels/\(web)/members").answer(try Wire.answer("channel-members", seq: 0))
        await bench.until { bench.store.threads[web] != nil }
        #expect(bench.store.listed == [web] && bench.view.channelsPanel.opened == [Wire.channel, web])
        bench.view.channelsPanel.onOpen(.thread(Wire.thread), web)
        #expect(bench.view.chosen == web && bench.store.openChannel == web && bench.store.openThread == Wire.thread)
        #expect(bench.view.place == .channel(web, part: .threads, thread: Wire.thread) && bench.view.channelsPanel.chosen == web)
        #expect(bench.store.listed == [Wire.channel], "the channel left, still open in the panel, is listed")
    }

    /// Choosing another channel lets go of the thread shown, its read answered or not, so no thread of one channel stands beside
    /// another's list; one that was read shows at once from what was kept when it is chosen again.
    @Test(arguments: [false, true])
    func anotherChannelLetsGoOfTheThreadShown(_ read: Bool) async throws {
        let bench = try Bench()
        let web = "00000000-0000-7000-8000-000000000008", other: [String: Any] = ["id": web, "name": "web", "agents_paused": false]
        try await bench.launch(channels: [Self.app, other])
        try await bench.answerChannel()
        bench.view.channelsPanel.choose(Wire.thread)
        let thread = try await bench.asked("GET /v1/threads/\(Wire.thread)")
        if read {
            thread.answer(try Wire.answer("thread", seq: 0))
            try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 0))
            await bench.until { bench.view.pane.header != nil }
        }
        bench.view.channelsPanel.choose(web)
        #expect(bench.store.openThread == nil && bench.view.pane.showing == .none && bench.view.pane.stated == ChannelsView.chooseAThread)
        if !read {
            thread.answer(try Wire.answer("thread", seq: 0))
            #expect(try #require(await bench.desk.asked.next()).line == "GET /v1/channels/\(web)/threads?limit=50")
            return
        }
        try await bench.asked("GET /v1/channels/\(web)/threads?limit=50").answer(try Wire.answer("channel-threads", seq: 0) { $0["threads"] = [] })
        try await bench.asked("GET /v1/channels/\(web)/members").answer(try Wire.answer("channel-members", seq: 0))
        bench.view.channelsPanel.choose(Wire.channel)
        bench.view.channelsPanel.choose(Wire.thread)
        #expect(bench.view.pane.header?.facts.title == "Launch checklist" && !bench.view.pane.conversation.lines.isEmpty, "the thread was not kept")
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
        await bench.until { bench.view.channelsPanel.rows.first?.row.agentsPaused == true }
        #expect(bench.view.channelsPanel.rows.first?.row == ChannelRow(name: "app", unread: false, agentsPaused: true) && bench.view.channelsPanel.rows.first?.row.status == Status(.paused, said: "Agents paused"))
        #expect(bench.desk.gets == asked)
    }

    /// Terminals on the rail shows Terminals in the channel's place, this Mac's terminals listed under its name in its own side
    /// panel, the channel staying chosen behind it; the Inbox shows with no side panel, and the channel's row in Home's panel
    /// shows the channel.
    @Test func terminalsRowShowsTerminalsAndTheChannelStaysChosen() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        bench.view.show(.terminals)
        #expect(bench.view.terminalsChosen && bench.view.place == .terminals(nil) && bench.view.chosen == Wire.channel)
        #expect(bench.view.shell.chosen == .terminals && bench.view.terminalsPanel.mac == TerminalsWords.mac && bench.view.terminalsPanel.rows.isEmpty)
        #expect(!bench.view.terminals.isHidden && bench.view.pane.isHidden && bench.view.header?.isHidden == true)
        bench.view.show(.inbox)
        #expect(!bench.view.terminalsChosen && bench.view.inboxChosen && bench.view.place == .inbox(nil) && bench.view.terminals.isHidden)
        #expect(bench.view.shell.chosen == .inbox && bench.view.destination == .inbox)
        bench.view.channelsPanel.onChoose(Wire.channel)
        #expect(!bench.view.terminalsChosen && !bench.view.inboxChosen && bench.view.place == .channel(Wire.channel, part: .threads, thread: nil) && bench.view.terminals.isHidden)
        #expect(bench.view.shell.chosen == .home && bench.view.channelsPanel.chosen == Wire.channel)
    }

    /// The channel's threads load under it until the first are read, then the rows, newest first, the unread one new.
    @Test func theListShowsSkeletonRowsThenTheRows() async throws {
        let bench = try Bench()
        try await bench.launch()
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == [PanelWords.loading])
        try await bench.answerChannel { page in
            page["threads"] = [try? Self.row("t-old", "Old", activity: 3), try? Self.row("t-new", "New", activity: 9, seq: 3)].compactMap(\.self)
        }
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == ["New, new", "Old"])
        #expect(bench.view.header?.model.members.count == 2 && bench.view.channelsPanel.newThreadOff == nil)
    }

    @Test func anEmptyChannelSaysSo() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel { $0["threads"] = [] }
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == [PanelWords.noThreads])
    }

    /// A failed read says why, and Try Again reads the channel again.
    @Test func aFailedReadSaysWhyAndTriesAgain() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.asked(Self.threads).reply(.failure(.unreachable("gone")))
        await bench.until { bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == [PanelWords.cannotList] }
        #expect(bench.view.header?.model.members == .unknown && bench.view.header?.model.members.said == "", "a count of members never read")
        let again = try #require(bench.view.channelsPanel.note(Wire.channel))
        #expect(again.action == "Try again")
        bench.view.channelsPanel.press(again)
        try await bench.answerChannel()
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == ["Launch checklist, new"])
    }

    /// The person's read failed: Home's side panel says so in place of every channel's threads, and Try Again reads the person
    /// again, then their channel.
    @Test func aFailedReadOfThePersonSaysWhyAndTriesAgain() async throws {
        let bench = try Bench()
        bench.store.start()
        try await bench.asked("GET /v1/me").reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.me] != nil }
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == [PanelWords.cannotList])
        let again = try #require(bench.view.channelsPanel.note())
        #expect(again.action == "Try again")
        bench.view.channelsPanel.press(again)
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0))
        try await bench.answerChannel()
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == ["Launch checklist, new"] && bench.view.channelsPanel.note() == nil)
    }

    /// A channel's row writes a new thread in it, and its menu's Environment shows the channel's Environment.
    @Test func aChannelsRowWritesANewThreadAndOpensItsEnvironment() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        bench.view.channelsPanel.onNewThreadIn(Wire.channel)
        #expect(bench.view.pane.showing == .composing(channel: Wire.channel, sent: nil) && bench.view.part == .threads)
        bench.view.channelsPanel.act(.environment, on: Wire.channel)
        #expect(bench.view.part == .environment && bench.view.chosen == Wire.channel)
    }

    /// A person with no channel is told so in the one empty state. Regression cover: the first read tells the panel too, so this
    /// held before the person's read drew it.
    @Test func noChannelSaysSo() async throws {
        let bench = try Bench()
        try await bench.launch(channels: [])
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "").isEmpty && bench.view.channelsPanel.lines.isEmpty && bench.view.noChannels != nil)
        #expect(bench.view.header == nil && bench.desk.gets == ["GET /v1/me"])
    }

    /// The last channel taken away while it shows, whether the stream says so or the person is read
    /// again without it: the list says there is no channel, and none of its rows stays. The stream's
    /// removal (`readAgain` false) is regression cover, as it tells the threads too; the read again
    /// tells only the person, which drew nothing here before.
    @Test(arguments: [false, true])
    func theLastChannelGoneSaysThereIsNone(readAgain: Bool) async throws {
        let bench = try Bench()
        let stream = try await bench.launch()
        try await bench.answerChannel()
        if readAgain {
            stream.write(try Wire.frame("thread-removed") { data in
                var object = data["object"] as? [String: Any] ?? [:]
                object["channel"] = nil
                data["object"] = object
            })
            try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 30) { $0["channels"] = [] })
        } else {
            stream.write(try Wire.frame("channel-removed"))
        }
        await bench.until { bench.store.me?.channels.isEmpty == true }
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "").isEmpty && bench.view.noChannels != nil && bench.view.header == nil)
        #expect(bench.view.chosen == nil && bench.view.channelsPanel.rows.isEmpty)
    }

    /// The channel chosen stays chosen when the store is made again for a new sign-in, and gives way
    /// to the first when the new store's person has no such channel.
    @Test(arguments: [true, false])
    func theChosenChannelOutlivesTheStore(kept: Bool) async throws {
        let bench = try Bench()
        let web = "00000000-0000-7000-8000-000000000008", other: [String: Any] = ["id": web, "name": "web", "agents_paused": false]
        try await bench.launch(channels: [Self.app, other])
        try await bench.answerChannel()
        bench.view.channelsPanel.choose(web)
        _ = try await bench.asked("GET /v1/channels/\(web)/threads?limit=50")
        bench.store.stop()
        let clock = HeldClock()
        let next = SessionStore(client: SailClient(transport: bench.desk, token: "tok"), sleep: { try await clock.sleep($0) }, uptime: { clock.now })
        bench.view.store = next
        next.start()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0) { $0["channels"] = kept ? [Self.app, other] : [Self.app] })
        await Self.until(next) { next.openChannel != nil }
        let opened = kept ? web : Wire.channel
        #expect(next.openChannel == opened && bench.view.chosen == opened && bench.view.channelsPanel.chosen == opened)
        #expect(try #require(await bench.desk.asked.next()).line == "GET /v1/channels/\(opened)/threads?limit=50")
    }

    /// The rows' times are said again only while the section is in a window: taken out of it, its
    /// timer ends; released while it showed, its timer ends at its next tick.
    @Test func theTimesTimerEndsWhenTheSectionLeavesItsWindowOrGoes() throws {
        let bench = try Bench()
        let ticking = try #require(bench.view.ages)
        bench.window.contentView = nil
        #expect(bench.view.ages == nil && !ticking.isValid)
        weak var gone: ChannelsView?
        let orphan = try autoreleasepool {
            let view = ChannelsView(shell: ShellModel(defaults: Support.defaults()), look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts), terminals: try Self.terminals(.light), defaults: Support.defaults(), company: CompanyServer())
            view.shown()
            gone = view
            return try #require(view.ages)
        }
        try #require(gone == nil, "the section was not released")
        orphan.fire()
        #expect(!orphan.isValid)
    }

    /// A thread the store opens, not the panel, is the panel's open row and the rest gives way to it,
    /// and choosing it so opens nothing again; the open thread taken away, nothing is chosen and
    /// the thread's place says it is gone.
    @Test func theThreadTheStoreOpensIsChosen() async throws {
        let bench = try Bench()
        let stream = try await bench.launch(at: 2)
        try await bench.answerChannel(at: 2)
        var chosen = 0
        let open = bench.view.channelsPanel.onOpen
        bench.view.channelsPanel.onOpen = { id, channel in
            chosen += 1
            open(id, channel)
        }
        bench.store.open(thread: Wire.thread)
        #expect(bench.view.channelsPanel.open == Wire.thread && bench.view.pane.showing == .thread(Wire.thread) && bench.view.pane.stated == nil && chosen == 0)
        try await bench.asked("GET /v1/threads/\(Wire.thread)").answer(try Wire.answer("thread", seq: 2))
        try await bench.asked("GET /v1/threads/\(Wire.thread)/messages?limit=50").answer(try Wire.answer("thread-messages", seq: 2))
        await bench.until { bench.store.thread != nil }
        stream.write(try Wire.frame("thread-removed") { data in
            var object = data["object"] as? [String: Any] ?? [:]
            object["id"] = Wire.thread
            data["object"] = object
            data["thread_id"] = Wire.thread
        })
        await bench.until { bench.store.openThread == nil }
        #expect(bench.view.channelsPanel.open == nil && bench.view.pane.showing == .gone && bench.view.pane.stated == ThreadWords.gone && chosen == 0)
        #expect(bench.desk.gets.filter { $0.hasPrefix("GET /v1/threads/") }.count == 2 && bench.desk.asked.count == 0)
    }

    /// The list read again after a break, and failing, keeps its rows and ends in a line that says
    /// the read failed; pressing it reads the list again, and its rows come back whole.
    @Test func aListReadAgainThatFailsKeepsItsRowsAndTriesAgain() async throws {
        let bench = try Bench()
        let stream = try await bench.launch()
        try await bench.answerChannel()
        stream.writer.finish()
        await bench.until { bench.store.connection == .reconnecting }
        bench.store.reconnectNow()
        try await bench.asked("GET /v1/me").answer(try Wire.answer("me", seq: 0))
        try await bench.asked(Self.threads).reply(.failure(.unreachable("gone")))
        await bench.until { bench.store.failed[.channel(Wire.channel)] != nil }
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == ["Launch checklist, new", PanelWords.readFailed])
        bench.view.channelsPanel.press(try #require(bench.view.channelsPanel.note(Wire.channel)))
        #expect(bench.store.failed[.channel(Wire.channel)] == nil, "choosing the failed row asked nothing again")
        try await bench.answerChannel()
        await bench.until { bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == ["Launch checklist, new"] }
    }

    /// While older threads are left, the list ends in Show more; pressing it, with no more held, reads the next page, and no
    /// thread is opened.
    @Test func theRowAtTheEndReadsOlderThreads() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel { $0["next"] = "MjU" }
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == ["Launch checklist, new", PanelWords.showMore])
        bench.view.channelsPanel.press(try #require(bench.view.channelsPanel.note(Wire.channel)))
        try await bench.asked("GET /v1/channels/\(Wire.channel)/threads?before=MjU&limit=50").answer(try Wire.answer("channel-threads", seq: 0) { page in
            page["threads"] = [try? Self.row("t-older", "Older", activity: 1)].compactMap(\.self)
        })
        await bench.until { bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == ["Launch checklist, new", "Older"] }
        #expect(bench.view.channelsPanel.open == nil)
    }

    /// Choosing a row opens its thread in place of "Choose a thread", and asks nothing of reading it
    /// while its window is not the key one.
    @Test func choosingARowOpensItsThreadUnread() async throws {
        let bench = try Bench()
        try await bench.launch()
        try await bench.answerChannel()
        #expect(bench.view.pane.stated == ChannelsView.chooseAThread && bench.view.pane.showing == .none)
        bench.view.channelsPanel.choose(Wire.thread)
        #expect(bench.store.openThread == Wire.thread && bench.view.channelsPanel.open == Wire.thread && bench.view.pane.showing == .thread(Wire.thread))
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
        await bench.until { bench.view.channelsPanel.rows.first?.row.unread == false }
        let asked = bench.desk.gets, panels = bench.view.draws.panels
        stream.write(try Wire.frame("message-added", id: 30) { frame in
            var message = frame["object"] as? [String: Any] ?? [:]
            message["event"] = 30
            frame["object"] = message
        })
        await bench.until { bench.view.channelsPanel.said(of: bench.view.chosen ?? "").first == "Checklist, new" }
        #expect(bench.view.channelsPanel.said(of: bench.view.chosen ?? "") == ["Checklist, new", "Top"] && bench.view.channelsPanel.rows.first?.row.unread == true)
        #expect(bench.desk.gets == asked && bench.view.draws.panels > panels)
    }

    /// Each part is drawn again only for what touched it: an agent's words, an open thread's or its
    /// messages draw nothing here; the person's read, the channels' threads and the connection each draw the side panel, which
    /// says a sign-in the server ended, and the connection the header too.
    @Test func eachPartIsDrawnForWhatTouchedItAlone() throws {
        let bench = try Bench()
        let view = bench.view, before = view.draws
        for changed: SessionStore.Changed in [.spoken, .thread, .messages, [], [.spoken, .thread, .messages]] {
            view.changed(changed)
        }
        #expect(view.draws == before)
        view.changed(.connection)
        #expect(view.draws.header == before.header + 1 && view.draws.panels == before.panels + 1)
        view.changed(.threads)
        #expect(view.draws.panels == before.panels + 2)
        view.changed(.me)
        #expect(view.draws.panels == before.panels + 3)
    }

    /// The store's connection as the header says it: nothing while live, connecting or stopped.
    @Test(arguments: [
        (SessionStore.Connection.live, ChannelConnection.live), (.connecting, .live), (.stopped, .live), (.reconnecting, .reconnecting),
        (.signedOut, .signedOut), (.needsUpdate, .needsUpdate),
    ])
    func theHeaderSaysTheConnection(connection: SessionStore.Connection, said: ChannelConnection) {
        #expect(ChannelConnection(connection) == said)
    }

    /// Waits for the store's wait before it connects again: the first, half a second; the
    /// silence it watches a stream for comes before it.
    static func waitToReconnect(_ clock: HeldClock) async throws {
        while try #require(await clock.sleeps.next()) != .milliseconds(500) {}
    }

    /// The recorded passkey sign-in, which keeps the session `sess_golden14` for uday, and who it is.
    static let signingIn = ["passkey-login-start", "passkey-login-finish", "whoami"]
    /// The session held before a test signs in again.
    static let held = PasskeySession(sessionToken: "tok-uday", fde: "uday", expiresAt: Date(timeIntervalSinceNow: AccountModelTests.month))

    /// Waits, as `store` tells each change, until `condition` holds.
    static func until(_ store: SessionStore, _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        let changes = WaitQueue<Int>(), drawn = store.onChange
        store.onChange = { changed in
            drawn(changed)
            changes.put(0)
        }
        while !condition() {
            guard await changes.next() != nil else {
                Issue.record("what the test waited for never happened", sourceLocation: sourceLocation)
                return
            }
        }
    }

    /// The shell, signed in by a test with ``AccountModelTests/someone``: the channels' calls reach the desk returned, the inbox's
    /// too where `inbox`, every other call `others`, or is refused without; its store waits on the clock returned; its terminals
    /// stand on `host`, else on a host no one serves.
    static func shell(
        others: Desk? = nil, inbox: Bool = false, vault: any TokenVault = OneSession(fde: "uday", lasts: AccountModelTests.month), defaults: UserDefaults? = nil,
        host: LocalHost? = nil
    ) throws -> (ShellApp, StreamDesk, HeldClock) {
        let desk = StreamDesk()
        let shell = try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in Signs() }, connect: { _ in ChannelsOnly(desk: desk, others: others, inbox: inbox) }, vault: vault,
            defaults: defaults ?? Support.defaults(), host: host ?? Self.noHost()
        )
        let clock = HeldClock()
        shell.makeSessions = { SessionStore(client: $0, sleep: { try await clock.sleep($0) }, uptime: { clock.now }) }
        shell.setBadge = { _ in }
        return (shell, desk, clock)
    }

    /// A host of this Mac's that no one serves and that is never started: a section's terminals that are never listed.
    static func noHost() -> LocalHost {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-no-host-\(UUID().uuidString.prefix(8))")
        return LocalHost(binary: nil, address: .unix(path: folder.appending(path: "host.sock").path), log: folder.appending(path: "host.log").path, copies: folder)
    }

    /// The Terminals place in `look` on `host`, else on a host no one serves, its kept terminals in `defaults`, its home `home`.
    static func terminals(_ look: Look, host: LocalHost? = nil, defaults: UserDefaults? = nil, home: String = "/Users/uday") throws -> TerminalsView {
        TerminalsView(
            host: host ?? noHost(), fonts: try TerminalFonts(directory: LookTests.fonts), look: look, mono: try LabelFont(directory: LookTests.fonts),
            titleFont: try TitleFont(directory: LookTests.fonts), defaults: defaults ?? Support.defaults(), home: home
        )
    }
}

/// A control plane that hands the channels' calls and stream to the desk a test answers, the inbox's too where `inbox`, and
/// every other call to `others`, or refuses it as unreached without: no other part of the app is under test.
struct ChannelsOnly: Transport {
    let desk: StreamDesk
    var others: Desk?
    var inbox = false

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        let channels = request.path == "/v1/me" || ["/v1/channels/", "/v1/threads/"].contains(where: request.path.hasPrefix)
        guard channels || inbox && request.path.hasPrefix("/v1/inbox") else {
            guard let others else { throw .unreachable("not a channels call") }
            return try await others.send(request)
        }
        return try await desk.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await desk.open(request)
    }
}

/// A view that takes the keys and nothing else.
final class ElsewhereKeys: NSView {
    override var acceptsFirstResponder: Bool {
        true
    }
}
