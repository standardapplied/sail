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
        // A second showing paints from the store and asks nothing.
        home.stop()
        let again = feed(session)
        again.start()
        #expect(again.facts.needsYou.state == .read && again.facts.working.state == .read)
        #expect(await server.asked.count == asked.count)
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
        // The failure's own draw asks nothing again: it waits for the person.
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

    @Test func countsPastNinetyNineAreSaidShort() {
        #expect(HomeFacts.counted(7) == "7" && HomeFacts.counted(99) == "99" && HomeFacts.counted(100) == "99+" && HomeFacts.counted(50, more: true) == "50+")
    }
}
