import Foundation
import SailAPI
import SailPhoneShell
import SailSession
import Testing
@testable import SailPhoneChannels
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

/// Home on the demo's wire: what needs the person and what is at work read once across every channel (never once a channel), the
/// sections in their order, each thread in one of them, the counts as the heads say them, and the states of a read that fails.
@MainActor
struct HomeTests {
    private func session(_ mode: HomeScript.Mode = .busy, inbox: DemoInbox.Mode = .full) async -> (PhoneSession, DemoServer) {
        let server = DemoServer(goldens: Support.goldens, inbox: DemoInbox(inbox), scripts: [HomeScript(mode: mode)])
        let (session, _) = await Support.session(flaky: Flaky(server))
        return (session, server)
    }

    private func feed(_ session: PhoneSession, recents: [Recent] = []) -> HomeFeed {
        HomeFeed(session: session, recents: { recents })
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

    @Test func homeReadsWhatNeedsThePersonAndWhatIsAtWorkOnceAcrossEveryChannel() async {
        let (session, server) = await session()
        let home = feed(session)
        home.start()
        #expect(await Support.eventually { home.facts.needsYou.state == .read && home.facts.working.state == .read })
        let asked = await server.asked.map(\.route)
        #expect(asked.filter { $0.hasPrefix("GET /v1/running") }.count == 1)
        #expect(asked.filter { $0.hasPrefix("GET /v1/inbox") }.count == 1)
        #expect(!asked.contains { $0.contains("/threads?") }, "no channel's threads are read for Home")
        #expect(home.facts.phase == .ready && !home.facts.channels.isEmpty)
        let settled = await Self.settled(server)
        home.stop()
        let again = feed(session)
        again.start()
        #expect(again.facts.needsYou.state == .read && again.facts.working.state == .read)
        #expect(await Self.settled(server) == settled)
        session.stop()
    }

    @Test func eachThreadStandsInOneSectionAndEachSectionShowsAHandful() async {
        let (session, _) = await session()
        let recents = [Recent(kind: .thread, place: Support.ship, title: "Ship terminal header", subtitle: "# app"),
                       Recent(kind: .thread, place: DemoThreads.Known.designSpec, title: "Update the design spec", subtitle: "# design")]
        let home = feed(session, recents: recents)
        home.start()
        #expect(await Support.eventually { home.facts.working.state == .read && home.facts.needsYou.state == .read })
        let facts = home.facts
        let needs = facts.needsYou.rows.map(\.id), working = facts.working.rows.map(\.id), recent = facts.recent.map(\.id)
        #expect(Set(needs).isDisjoint(with: working) && Set(needs + working).isDisjoint(with: recent))
        #expect(facts.needsYou.rows.count <= HomeFacts.shown && facts.working.rows.count <= HomeFacts.shown)
        #expect(working.contains(Support.ship) && !recent.contains(Support.ship), "a thread at work is Working's, not Recent's")
        #expect(recent == [DemoThreads.Known.designSpec])
        #expect(facts.needsYou.rows.allSatisfy { $0.mark == .needsYou && $0.channel != nil })
        let ship = facts.working.rows.first { $0.id == Support.ship }
        #expect(ship?.detail == "Claude Code · Running the terminal suites")
        session.stop()
    }

    @Test func nothingNeedingThePersonLeavesWhatIsAtWork() async {
        let (session, _) = await session(.busy, inbox: .empty)
        let home = feed(session)
        home.start()
        #expect(await Support.eventually { home.facts.needsYou.state == .read && home.facts.working.state == .read })
        #expect(home.facts.needsYou.isEmpty && !home.facts.working.rows.isEmpty)
        session.stop()
    }

    @Test func aReadThatFailsIsSaidOnceAndTryAgainAsksIt() async {
        let (session, server) = await session(.failed)
        let home = feed(session)
        home.start()
        #expect(await Support.eventually {
            if case .failed = home.facts.working.state, case .failed = home.facts.needsYou.state { return true }
            return false
        })
        await Support.settle { home.drawn }
        let asked = await server.asked.filter { $0.route.hasPrefix("GET /v1/running") }.count
        #expect(asked == 1)
        home.retry(.running)
        var again = 0
        for _ in 0 ..< 500 where again < 2 {
            again = await server.asked.filter { $0.route.hasPrefix("GET /v1/running") }.count
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(again == 2)
        session.stop()
    }

    @Test func manyAtWorkArePagedAndTheHeadSaysSo() async {
        let (session, _) = await session(.long)
        let home = feed(session)
        home.start()
        #expect(await Support.eventually { home.facts.working.state == .read })
        #expect(session.store.runningThreads?.threads.count == 50 && session.store.runningThreads?.more == true, "one page, never all 120")
        #expect(home.facts.working.count == "50+" && home.facts.working.more && home.facts.working.rows.count == HomeFacts.shown)
        session.store.moreRunning()
        #expect(await Support.eventually { session.store.runningThreads?.threads.count == 100 })
        session.stop()
    }

    /// A section read empty takes its skeleton away with no row moving: Home eases on where each section stands, not on its rows
    /// alone, so what is under it does not jump up.
    @Test func aSectionReadEmptyChangesWhatHomeEasesOn() {
        let reading = HomeFacts(phase: .ready, needsYou: .reading, working: .reading, recent: [], channels: [])
        let empty = HomeFacts.Part(state: .read, rows: [], count: nil, more: false, retry: nil)
        let read = HomeFacts(phase: .ready, needsYou: empty, working: empty, recent: [], channels: [])
        #expect(reading.shape.order == read.shape.order)
        #expect(reading.shape != read.shape)
        #expect(HomeFacts.loading.shape != reading.shape)
    }

    @Test func countsPastNinetyNineAreSaidShort() {
        #expect(HomeFacts.counted(7) == "7" && HomeFacts.counted(99) == "99" && HomeFacts.counted(100) == "99+" && HomeFacts.counted(50, more: true) == "50+")
    }

    /// With 120 at work and 50 held, the 50 held ending reads on: Working never says it is empty while pages are left.
    @Test func workingReadsOnWhenWhatIsHeldEndsAndNeverEmptiesWhilePagesAreLeft() async throws {
        let (session, server) = await session(.long)
        let home = feed(session)
        home.start()
        #expect(await Support.eventually { home.facts.working.state == .read })
        let held = session.store.runningThreads?.threads ?? []
        #expect(held.count == 50)
        for (index, thread) in held.enumerated() { await server.emit(try Self.changed(Self.turned(thread, nil), at: 100_000 + index)) }
        var emptied = false
        let refilled = await Support.eventually {
            emptied = emptied || home.facts.working.isEmpty
            return home.facts.working.rows.count == HomeFacts.shown && !home.facts.working.rows.contains { row in held.contains { $0.id == row.id } }
        }
        #expect(refilled && !emptied)
        session.stop()
    }

    /// One agent's step changing redraws one row: the facts are told once, and every other row is as it was.
    @Test func aStepChangingChangesOneRow() async throws {
        let (session, server) = await session()
        let home = feed(session)
        home.start()
        #expect(await Support.eventually { home.facts.working.state == .read && home.facts.needsYou.state == .read })
        _ = await Self.settled(server)
        let before = home.facts, told = home.shown
        let ship = try #require(session.store.runningThreads?.threads.first { $0.id == Support.ship })
        let turn = try #require(ship.turn)
        let step = ChannelThread.Turn(turnID: turn.turnID, agent: turn.agent, since: turn.since, doing: "Writing the summary", words: turn.words, nextIndex: turn.nextIndex)
        await server.emit(try Self.changed(Self.turned(ship, step), at: 100_000))
        #expect(await Support.eventually { home.shown > told })
        let after = home.facts
        #expect(home.shown == told + 1)
        let rows = { (facts: HomeFacts) in facts.needsYou.rows + facts.working.rows + facts.recent }
        let changed = zip(rows(before), rows(after)).filter { $0 != $1 }
        #expect(rows(before).map(\.id) == rows(after).map(\.id) && changed.count == 1 && changed.first?.1.detail == "Claude Code · Writing the summary")
        #expect(before.channels == after.channels)
        session.stop()
    }

    /// Off screen, Home listens to nothing: a change draws nothing until it shows again.
    @Test func homeOffScreenWorksOutNothing() async throws {
        let (session, server) = await session()
        let home = feed(session)
        home.show(true)
        #expect(await Support.eventually { home.facts.working.state == .read })
        home.show(false)
        let drawn = home.drawn
        let disk = try #require(session.store.runningThreads?.threads.first { $0.id == DemoThreads.id(731) })
        await server.emit(try Self.changed(Self.turned(disk, nil), at: 100_000))
        #expect(await Support.eventually { session.store.runningThreads?.threads.contains { $0.id == disk.id } == false })
        #expect(home.drawn == drawn)
        home.show(true)
        #expect(home.drawn == drawn + 1 && !home.facts.working.rows.contains { $0.id == disk.id })
        session.stop()
    }

    /// A place of Recent the store learns is gone (taken away by an event) is not shown.
    @Test func aRecentThreadTakenAwayIsNotShown() async throws {
        let (session, server) = await session()
        let spec = DemoThreads.Known.designSpec
        let home = feed(session, recents: [Recent(kind: .thread, place: spec, title: "Update the design spec", subtitle: "# design")])
        home.start()
        #expect(await Support.eventually { home.facts.recent.map(\.id) == [spec] })
        let read = try await server.send(HTTPRequest(method: .get, path: "/v1/threads/\(spec)"))
        var thread = try #require(try JSONSerialization.jsonObject(with: read.body) as? [String: Any])
        thread["schema_version"] = nil
        await server.emit(DemoServer.sse("change", id: 100_000, ["schema_version": 1, "type": "thread.removed", "channel_id": thread["channel_id"] ?? "", "thread_id": spec, "object": thread]))
        #expect(await Support.eventually { home.facts.recent.isEmpty })
        session.stop()
    }

    /// With more needing the person than a page holds, answering the handful held reads on: Needs you never says nothing does while
    /// the server has more.
    @Test func needsYouReadsOnWhenWhatIsHeldIsAnswered() async throws {
        let server = DemoServer(goldens: Support.goldens, scripts: [PagedNeeds(goldens: Support.goldens)])
        let (session, _) = await Support.session(flaky: Flaky(server))
        let home = feed(session)
        home.start()
        #expect(await Support.eventually { home.facts.needsYou.rows.count == HomeFacts.shown })
        #expect(home.facts.needsYou.more)
        for (index, need) in PagedNeeds.first.enumerated() {
            await server.emit(DemoServer.sse("change", id: 2_000_000 + index, [
                "schema_version": 1, "type": "inbox.removed", "channel_id": PagedNeeds.channel, "thread_id": need.thread,
                "object": ["id": need.item, "inbox_open": 5 - index, "inbox_needs_you": 5 - index],
            ]))
        }
        var quiet = false
        let refilled = await Support.eventually {
            quiet = quiet || home.facts.needsYou.isEmpty
            return home.facts.needsYou.rows.map(\.id) == [PagedNeeds.second.thread]
        }
        #expect(refilled && !quiet)
        session.stop()
    }

    /// A list that is all reviews, which Home leaves out, while the server counts none needing the person: one read, and nothing
    /// needs them.
    @Test func reviewsAloneCostOneRead() async throws {
        let server = DemoServer(goldens: Support.goldens, scripts: [Reviews(goldens: Support.goldens, needing: 0)])
        let (session, _) = await Support.session(flaky: Flaky(server))
        let home = feed(session)
        home.start()
        #expect(await Support.eventually { home.facts.needsYou.state == .read })
        _ = await Self.settled(server)
        #expect(await server.asked.filter { $0.route.hasPrefix("GET /v1/inbox") }.count == 1)
        #expect(home.facts.needsYou.isEmpty)
        session.stop()
    }

    /// A list of reviews page after page while the server counts seven needing the person: Home reads on at most
    /// ``HomeFacts/pagesReadOn`` pages, then says the count with Show all, never a skeleton for ever.
    @Test func readingOnIsCappedAndSaysTheServersCount() async throws {
        let server = DemoServer(goldens: Support.goldens, scripts: [Reviews(goldens: Support.goldens, needing: 7)])
        let (session, _) = await Support.session(flaky: Flaky(server))
        let home = feed(session)
        home.start()
        _ = await Self.settled(server)
        #expect(await server.asked.filter { $0.route.hasPrefix("GET /v1/inbox") }.count == 1 + HomeFacts.pagesReadOn)
        #expect(home.facts.needsYou.state == .read && home.facts.needsYou.rows.isEmpty && home.facts.needsYou.count == "7" && home.facts.needsYou.more)
        session.stop()
    }
}

/// The demo's inbox in two pages, five asks then one, for Needs you reading on.
struct PagedNeeds: DemoScript {
    static let channel = "00000000-0000-7000-8000-000000000001"
    static let first = (0 ..< 5).map { (item: DemoThreads.id(441 + $0), thread: DemoThreads.id(801 + $0)) }
    static let second = (item: DemoThreads.id(446), thread: DemoThreads.id(806))
    let goldens: DemoGoldens

    func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        guard request.method == .get, request.path.hasPrefix("/v1/inbox"), !request.path.contains("state=done") else { return nil }
        let later = request.path.contains("before=")
        guard let recorded = try? goldens.exchange("inbox", in: "wire").object(), let template = (recorded["items"] as? [[String: Any]])?.first else { return nil }
        let items = (later ? [Self.second] : Self.first.reversed()).map { need -> [String: Any] in
            var item = template
            (item["id"], item["thread_id"], item["channel_id"], item["kind"], item["state"]) = (need.item, need.thread, Self.channel, "ask", "open")
            return item
        }
        var page: [String: Any] = ["items": items, "inbox_open": 6, "inbox_needs_you": 6, "schema_version": 1]
        if !later { page["next"] = "P2" }
        guard let body = try? JSONSerialization.data(withJSONObject: page) else { return nil }
        return HTTPResponse(status: 200, headers: ["seq": "1000000"], body: body)
    }
}

/// The demo's inbox as page after page of 50 reviews, which Home leaves out, the server counting `needing` items that need the person.
struct Reviews: DemoScript {
    let goldens: DemoGoldens
    let needing: Int

    func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        guard request.method == .get, request.path.hasPrefix("/v1/inbox"), !request.path.contains("state=done") else { return nil }
        let page = request.path.split(separator: "before=R").dropFirst().first.flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
        guard let recorded = try? goldens.exchange("inbox", in: "wire").object(), let template = (recorded["items"] as? [[String: Any]])?.first else { return nil }
        let items = (0 ..< 50).reversed().map { index -> [String: Any] in
            var item = template
            let id = DemoThreads.id(500_000 - page * 50 - (49 - index))
            (item["id"], item["thread_id"], item["kind"], item["state"]) = (id, id, "review", "open")
            return item
        }
        let body: [String: Any] = ["items": items, "next": "R\(page + 1)", "inbox_open": 99, "inbox_needs_you": needing, "schema_version": 1]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        return HTTPResponse(status: 200, headers: ["seq": "1000000"], body: data)
    }
}
