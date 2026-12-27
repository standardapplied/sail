import Foundation
import SailAPI
import SailPhoneShell
import SailSession
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

/// Home on the demo's wire: its tiles said from what the store holds, its reads made once across every channel (never once a channel)
/// and painted from the store when it shows again, its sections in their order, each failing alone, and its folds kept per company.
@MainActor
struct HomeTests {
    private func session(
        _ mode: HomeScript.Mode = .busy, artifacts: DemoArtifacts.Mode = .kinds, company: DemoCompany = DemoCompany()
    ) async -> (PhoneSession, DemoServer) {
        let server = DemoServer(goldens: Support.goldens, company: company, scripts: [HomeScript(mode: mode), DemoArtifacts(mode: artifacts)])
        let (session, _) = await Support.session(flaky: Flaky(server))
        return (session, server)
    }

    private func feed(_ session: PhoneSession, recents: [Recent] = [], defaults: UserDefaults? = nil) -> HomeFeed {
        HomeFeed(session: session, recents: { recents }, defaults: defaults)
    }

    /// Every section of `facts` read.
    private static func read(_ facts: HomeFacts) -> Bool {
        facts.phase == .ready && facts.agents.state == .read && facts.artifacts.state == .read
    }

    /// How many requests the server was asked once nothing more is asked for 200 turns of the main actor in a row: counted in turns,
    /// never on the wall clock.
    static func settled(_ server: DemoServer) async -> Int {
        var (count, still) = (await server.asked.count, 0)
        for _ in 0 ..< 100_000 where still < 200 {
            await Task.yield()
            let now = await server.asked.count
            (count, still) = (now, now == count ? still + 1 : 0)
        }
        return count
    }

    /// `thread` as the server encodes it.
    static func encoded(_ value: some Encodable) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        return try JSONSerialization.jsonObject(with: encoder.encode(value)) as? [String: Any] ?? [:]
    }

    /// A `thread.changed` of `thread` at `event`, as the stream sends it.
    static func changed(_ thread: ChannelThread, at event: Int) throws -> [UInt8] {
        DemoServer.sse("change", id: event, ["schema_version": 1, "type": "thread.changed", "channel_id": thread.channelID, "thread_id": thread.id, "object": try encoded(thread)])
    }

    /// `thread` with its turn as given.
    static func turned(_ thread: ChannelThread, _ turn: ChannelThread.Turn?) -> ChannelThread {
        ChannelThread(
            id: thread.id, clientID: thread.clientID, channelID: thread.channelID, title: thread.title, visibility: thread.visibility, owner: thread.owner,
            participants: thread.participants, last: thread.last, activity: thread.activity, lastReadSeq: thread.lastReadSeq, computer: thread.computer,
            createdAt: thread.createdAt, direct: thread.direct, agent: thread.agent, agents: thread.agents, channel: thread.channel, turn: turn, ask: thread.ask,
            task: thread.task, done: thread.done, queue: thread.queue, parentThreadID: thread.parentThreadID, spawnDepth: thread.spawnDepth,
            childrenCount: thread.childrenCount, childrenRunning: thread.childrenRunning, routine: thread.routine, latestArtifact: thread.latestArtifact
        )
    }

    @Test func homeReadsOnceAcrossEveryChannelAndPaintsFromTheStoreWhenItShowsAgain() async {
        let (session, server) = await session()
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually { Self.read(home.facts) })
        let asked = await server.asked.map(\.route)
        #expect(asked.filter { $0.hasPrefix("GET /v1/running") }.count == 1)
        #expect(asked.filter { $0.hasPrefix("GET /v1/artifacts") } == ["GET /v1/artifacts?limit=50"])
        #expect(asked.filter { $0.hasPrefix("GET /v1/company/agents") }.count == 1)
        #expect(!asked.contains { $0.hasPrefix("GET /v1/inbox") }, "a tile's count is the person's, read with them")
        #expect(!asked.contains { $0.contains("/threads?") }, "no channel's threads are read for Home")
        let settled = await Self.settled(server)
        home.show(false)
        home.show(true)
        #expect(Self.read(home.facts), "shown again, Home paints at once")
        _ = await Self.settled(server)
        let again = await server.asked.map(\.route).dropFirst(settled)
        #expect(Array(again) == ["GET /v1/company/agents"], "only the agents' list, held while Home shows, is read again")
        session.stop()
    }

    @Test func eachTileSaysWhatTheStoreHoldsAtZeroToo() {
        let lit = HomeFacts.tiles(needsYou: 2, working: 3, unread: 1, recent: 8)
        #expect(lit.map(\.count) == ["2 waiting", "3 agents", "In 1 channel", "8 threads"])
        #expect(lit.map(\.lit) == [true, false, false, false], "only what needs the person is lit")
        let quiet = HomeFacts.tiles(needsYou: 0, working: 0, unread: 0, recent: 0)
        #expect(quiet.map(\.count) == ["All clear", "None at work", "All read", "None yet"])
        #expect(quiet.allSatisfy { !$0.lit })
        #expect(HomeFacts.tiles(needsYou: 120, working: 1, unread: 4, recent: 1).map(\.count) == ["99+ waiting", "1 agent", "In 4 channels", "1 thread"])
        #expect(HomeFacts.tiles(needsYou: 0, working: nil, unread: 0, recent: 0).map(\.count)[1] == HomeWords.counting, "not known yet, said as nothing")
        #expect(HomeFacts.tiles(needsYou: 0, working: 0, unread: 4, unreadThreads: 12, recent: 0).map(\.count)[2] == "12 threads", "the server's count of unread threads wins")
        #expect(HomeFacts.tiles(needsYou: 0, working: 0, unread: 4, unreadThreads: 1, recent: 0).map(\.count)[2] == "1 thread")
        #expect(HomeFacts.tiles(needsYou: 0, working: 0, unread: 4, unreadThreads: 0, recent: 0).map(\.count)[2] == "All read")
        #expect(HomeFacts.tiles(needsYou: 0, working: 0, unread: 4, unreadThreads: 1_000, recent: 0).map(\.count)[2] == "99+ threads")
    }

    @Test func theTilesCountTheServersCountsTheChannelsAndThisDevicesThreads() async throws {
        let (session, _) = await session()
        let recents = [Recent(kind: .thread, place: Support.ship, title: "Ship terminal header", subtitle: "# app"),
                       Recent(kind: .terminal, place: "t1", title: "zsh", subtitle: "Mac"),
                       Recent(kind: .thread, place: DemoThreads.Known.designSpec, title: "Update the design spec", subtitle: "# design")]
        let home = feed(session, recents: recents)
        home.show(true)
        #expect(await Support.eventually { Self.read(home.facts) })
        let me = try #require(session.store.me)
        let unread = me.channels.filter { $0.unread == true }.count
        #expect(home.facts.tiles.map(\.tile) == HomeFacts.Tile.allCases)
        #expect(home.facts.tiles.map(\.count) == HomeFacts.tiles(needsYou: me.inboxNeedsYou ?? 0, working: max(me.runningTurns ?? 0, HomeFacts.atWork(session.store).count), unread: unread, unreadThreads: me.unreadThreads, recent: 2).map(\.count))
        session.stop()
    }

    @Test func agentsNeedingThePersonComeFirstThenThoseAtWorkAndOnlyAFew() async {
        let (session, _) = await session()
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually { home.facts.agents.state == .read })
        let rows = home.facts.agents.rows
        #expect(!rows.isEmpty && rows.count <= HomeFacts.fewShown)
        let rank = { (stands: HomeFacts.AgentLine.Stands) -> Int in
            switch stands {
            case .needsYou: 0
            case .working: 1
            case .quiet: 2
            }
        }
        #expect(rows.map { rank($0.stands) } == rows.map { rank($0.stands) }.sorted())
        session.stop()
    }

    @Test func artifactsAreTheNewestFewThePersonMaySee() async throws {
        let (session, _) = await session()
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually { home.facts.artifacts.state == .read })
        let held = try #require(session.store.artifacts[SessionStore.everyArtifact])
        #expect(home.facts.artifacts.rows.map(\.id) == Array(held.prefix(HomeFacts.fewShown)).map(\.id))
        #expect(held.map(\.updatedAt) == held.map(\.updatedAt).sorted(by: >))
        session.stop()
    }

    /// A section whose read fails says so inside itself, with Try again, and the rest of Home is as it would be.
    @Test func aSectionThatFailsSaysSoAloneAndTryAgainAsksIt() async {
        let (session, server) = await session(artifacts: .failed)
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually {
            if case .failed = home.facts.artifacts.state { return home.facts.agents.state == .read }
            return false
        })
        #expect(home.facts.phase == .ready && !home.facts.channels.isEmpty)
        _ = await Self.settled(server)
        let before = await server.asked.filter { $0.route.hasPrefix("GET /v1/artifacts") }.count
        #expect(before == 1, "a failure is not asked again by the draw it starts")
        home.retry(.artifacts(SessionStore.everyArtifact))
        _ = await Self.settled(server)
        #expect(await server.asked.filter { $0.route.hasPrefix("GET /v1/artifacts") }.count == 2)
        session.stop()
    }

    /// The person's folds are theirs on this device for this company: kept as they fold, read back by a Home made anew.
    @Test func foldsAreKeptForTheCompanyAndComeBack() async throws {
        let (session, _) = await session()
        let defaults = Support.defaults()
        let home = feed(session, defaults: defaults)
        home.show(true)
        #expect(await Support.eventually { home.facts.phase == .ready })
        #expect(home.folds.folded.isEmpty)
        home.toggle(.agents)
        home.toggle(.artifacts)
        home.toggle(.artifacts)
        #expect(home.folds.folded == [.agents])
        let company = try #require(session.store.me?.server.id)
        #expect(HomeFolds.read(company: company, from: defaults).folded == [.agents])
        #expect(HomeFolds.read(company: company + "-other", from: defaults).folded.isEmpty, "another company's Home is its own")
        let again = feed(session, defaults: defaults)
        again.show(true)
        #expect(again.folds.folded == [.agents])
        session.stop()
    }

    @Test func foldsReadBackLeaveOutWhatThisVersionDoesNotKnow() {
        let defaults = Support.defaults()
        defaults.set(["agents", "boards", "channels"], forKey: HomeFolds.key(company: "c1"))
        #expect(HomeFolds.read(company: "c1", from: defaults).folded == [.agents, .channels])
        HomeFolds().write(company: "c1", to: defaults)
        #expect(defaults.object(forKey: HomeFolds.key(company: "c1")) == nil, "nothing folded keeps nothing")
    }

    /// A company of many channels shows a handful and Show all; one more than a handful is shown whole, never "Show all 9".
    @Test func manyChannelsShowAHandfulThenShowAll() async {
        let (session, _) = await session(company: .many)
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually { home.facts.phase == .ready })
        let facts = home.facts
        #expect(facts.channels.count == 15)
        let shown = facts.shownChannels(every: false)
        #expect(shown.lines.map(\.id) == Array(facts.channels.prefix(HomeFacts.channelsShown)).map(\.id) && shown.more)
        #expect(facts.shownChannels(every: true).lines.count == 15 && !facts.shownChannels(every: true).more)
        var nine = facts
        nine.channels = Array(facts.channels.prefix(HomeFacts.channelsShown + 1))
        #expect(nine.shownChannels(every: false).lines.count == HomeFacts.channelsShown + 1 && !nine.shownChannels(every: false).more)
        session.stop()
    }

    /// One agent's step changing draws nothing new on Home, and the agents' section, grouped from the whole list, is not worked out again.
    @Test func aStepChangingWorksOutTheAgentsSectionNotAgain() async throws {
        let (session, server) = await session()
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually { Self.read(home.facts) })
        _ = await Self.settled(server)
        let before = home.facts, sections = home.agentsDrawn, drawn = home.drawn
        let ship = try #require(session.store.runningThreads?.threads.first { $0.id == Support.ship })
        let turn = try #require(ship.turn)
        let step = ChannelThread.Turn(turnID: turn.turnID, agent: turn.agent, since: turn.since, doing: "Writing the summary", words: turn.words, nextIndex: turn.nextIndex)
        await server.emit(try Self.changed(Self.turned(ship, step), at: 100_000))
        #expect(await Support.eventually { home.drawn > drawn })
        #expect(home.agentsDrawn == sections)
        #expect(home.facts == before, "a step is not drawn on Home")
        session.stop()
    }

    /// An artifact deleted by anyone leaves the section; one published joins it at the top.
    @Test func anArtifactDeletedLeavesTheSectionAndOnePublishedJoinsIt() async throws {
        let (session, server) = await session()
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually { home.facts.artifacts.state == .read })
        let first = try #require(home.facts.artifacts.rows.first)
        await server.emit(DemoServer.sse("change", id: 100_000, ["schema_version": 1, "type": "artifact.deleted", "object": ["id": first.id, "scope": "company"]]))
        #expect(await Support.eventually { !home.facts.artifacts.rows.contains { $0.id == first.id } })
        let held = try #require(session.store.artifacts[SessionStore.everyArtifact]?.first)
        let at = Date().addingTimeInterval(60)
        let published = Artifact(
            id: "art_home_new", title: "Renewal summary", kind: .known(.doc), mimeType: "text/markdown", filename: "renewal.md", contentHash: held.contentHash,
            sizeBytes: 3, scope: .known(.company), ownerID: held.ownerID, createdBy: held.createdBy, createdAt: at, updatedAt: at
        )
        await server.emit(DemoServer.sse("change", id: 100_001, ["schema_version": 1, "type": "artifact.published", "object": try Self.encoded(published)]))
        #expect(await Support.eventually { home.facts.artifacts.rows.first?.id == "art_home_new" })
        #expect(home.facts.artifacts.rows.first?.kindName == ArtifactWords.name(of: .known(.doc)))
        session.stop()
    }

    /// Off screen, Home listens to nothing: a change draws nothing until it shows again.
    @Test func homeOffScreenWorksOutNothing() async throws {
        let (session, server) = await session()
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually { Self.read(home.facts) })
        home.show(false)
        let drawn = home.drawn
        let disk = try #require(session.store.runningThreads?.threads.first { $0.id == DemoThreads.id(731) })
        await server.emit(try Self.changed(Self.turned(disk, nil), at: 100_000))
        #expect(await Support.eventually { session.store.runningThreads?.threads.contains { $0.id == disk.id } == false })
        #expect(home.drawn == drawn)
        home.show(true)
        #expect(home.drawn == drawn + 1)
        session.stop()
    }

    /// The Recent list says the threads of this device's places, as the store holds them where it does, and leaves out one the store
    /// learned is gone.
    @Test func recentListsThisDevicesThreadsAndLeavesOutOneTakenAway() async throws {
        let (session, server) = await session()
        let spec = DemoThreads.Known.designSpec
        let recents = [Recent(kind: .thread, place: spec, title: "Update the design spec", subtitle: "# design"),
                       Recent(kind: .terminal, place: "t1", title: "zsh", subtitle: "Mac")]
        #expect(RecentFacts.rows(recents, session.store, now: Date()).map(\.id) == [spec])
        let read = try await server.send(HTTPRequest(method: .get, path: "/v1/threads/\(spec)"))
        var thread = try #require(try JSONSerialization.jsonObject(with: read.body) as? [String: Any])
        thread["schema_version"] = nil
        await server.emit(DemoServer.sse("change", id: 100_000, ["schema_version": 1, "type": "thread.removed", "channel_id": thread["channel_id"] ?? "", "thread_id": spec, "object": thread]))
        #expect(await Support.eventually { RecentFacts.rows(recents, session.store, now: Date()).isEmpty })
        session.stop()
    }

    /// The drawer's Recents marks the threads whose agent's turn is open, as the store holds them, and never a terminal; the mark goes
    /// as the turn closes.
    @Test func theDrawersRecentsMarkTheThreadsAtWorkAndNoTerminal() async throws {
        let (session, server) = await session()
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually { Self.read(home.facts) })
        let disk = try #require(session.store.runningThreads?.threads.first { $0.id == DemoThreads.id(731) })
        let spec = DemoThreads.Known.designSpec
        let recents = [Recent(kind: .thread, place: disk.id, title: "Disk alerts", subtitle: "# ops"),
                       Recent(kind: .thread, place: spec, title: "Update the design spec", subtitle: "# design"),
                       Recent(kind: .terminal, place: disk.id, title: "zsh", subtitle: "Mac")]
        #expect(RecentWork.working(recents, session.store, now: Date()) == [disk.id])
        await server.emit(try Self.changed(Self.turned(disk, nil), at: 100_000))
        #expect(await Support.eventually { RecentWork.working(recents, session.store, now: Date()).isEmpty })
        session.stop()
    }

    /// The Unread list reads the server's unread threads across channels, once a showing, and pages on.
    @Test func unreadListsTheServersUnreadThreadsAndReadsThemAgainWhenShownAgain() async throws {
        let (session, server) = await session()
        let list = AcrossFeed(session: session, list: .unread)
        list.show(true)
        #expect(await Support.eventually { list.facts.phase == .rows })
        #expect(!list.facts.rows.isEmpty)
        let held = try #require(session.store.unreadThreads)
        #expect(list.facts.rows.map(\.id) == held.threads.map(\.id))
        #expect(held.threads.allSatisfy { $0.last.seq > ($0.lastReadSeq ?? 0) })
        _ = await Self.settled(server)
        list.show(false)
        list.show(true)
        #expect(list.facts.phase == .rows, "shown again, it paints what is held")
        _ = await Self.settled(server)
        #expect(await server.asked.filter { $0.route.hasPrefix("GET /v1/threads?filter=unread") }.count == 2)
        session.stop()
    }

    /// A thread at work whose channel's members are not read yet names its newest message's author where it can (a harness by its
    /// name) and never "Someone": an author nobody names says no name.
    @Test func theWorkingListNamesNoOneItCannotName() async throws {
        let (session, _) = await session()
        let list = AcrossFeed(session: session, list: .working)
        list.show(true)
        #expect(await Support.eventually { list.facts.phase == .rows })
        let steps = try #require(list.facts.rows.first { $0.id == DemoThreads.Known.driveSteps })
        #expect(steps.listLine == "Claude Code: Running the terminal suites.")
        #expect(!list.facts.rows.contains { $0.listLine?.hasPrefix(SessionStore.someone) == true })
        session.stop()
    }

    /// The Working list is the threads at work Home holds, in the server's order, their time how long each turn has run.
    @Test func workingListsTheThreadsAtWorkHomeHolds() async {
        let (session, _) = await session(.long)
        let list = AcrossFeed(session: session, list: .working)
        list.show(true)
        #expect(await Support.eventually { list.facts.phase == .rows })
        #expect(list.facts.rows.map(\.id) == HomeFacts.atWork(session.store).map(\.id))
        #expect(list.facts.next != nil, "120 at work, one page held")
        session.stop()
    }
}
