import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneAgents
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo
import SailSession
import Testing

/// The Agents page's feed on the demo's server: it holds the agents and routines while it shows and lets them go with it, draws
/// again for its own kinds alone, and offers the acts the person's sign-in allows: none to a viewer, Resume all to an admin.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct AgentsFeedTests {
    private func started(_ mode: DemoAgents.Mode = .busy) async -> PhoneSession {
        let server = DemoServer(goldens: Goldens.root, scripts: [DemoAgents(mode: mode)])
        let session = PhoneSession(client: SailClient(transport: server, token: "demo"))
        session.start()
        await Self.until(session) { session.store.me != nil }
        return session
    }

    @Test func thePageHoldsTheAgentsWhileItShowsAndLetsThemGo() async {
        let session = await started()
        var feed: AgentsFeed? = AgentsFeed(session: session, page: .all) { AgentsStanding(admin: true, writes: true) }
        feed?.start()
        await Self.until(session) { session.store.routines?.value != nil && session.store.companyAgents?.list != nil }
        feed?.redraw()
        let groups = feed?.panel.sections.map(\.group)
        #expect(groups == [.needsYou, .working, .scheduled, .paused, .idle, .coding])
        feed = nil
        #expect(session.store.routines == nil && session.store.companyAgents == nil, "gone, it lets go of what it held")
    }

    @Test func anAgentsPageReadsItsRunsAndAViewerTakesNoAct() async {
        let session = await started()
        let feed = AgentsFeed(session: session, page: .one(DemoAgents.Known.chief)) { AgentsStanding(admin: false, writes: false) }
        feed.start()
        await Self.until(session) {
            session.store.routineRuns[DemoAgents.Known.chief]?.read.value != nil && session.store.routines?.value != nil && session.store.companyAgents?.list != nil
        }
        feed.redraw()
        guard case let .listed(rows, more)? = feed.agent?.runs else { Issue.record("no runs"); return }
        #expect(rows.count == AgentsFeed.firstRuns && more)
        #expect(feed.agent?.acts == [], "a viewer takes no act")
        #expect(feed.agent?.now.first?.thread == DemoThreads.Known.chiefOfStaff, "its desk is one tap away")
        #expect(feed.agent?.primary == nil)
    }

    @Test func aHeldCompanyOffersResumeAllToAnAdmin() async {
        let session = await started(.paused)
        let feed = AgentsFeed(session: session, page: .all) { AgentsStanding(admin: true, writes: true) }
        feed.start()
        await Self.until(session) { session.store.companyAgents?.list != nil }
        feed.redraw()
        #expect(feed.panel.banner?.resumes == true && !feed.panel.pausesAll)
    }

    /// A change of threads that leaves every working agent's desk as it was (another thread's turn step) draws nothing; the kinds the
    /// page does not draw from are not heard.
    @Test func anUnrelatedThreadChangeDrawsNothing() async {
        let session = await started()
        let feed = AgentsFeed(session: session, page: .all) { AgentsStanding(admin: true, writes: true) }
        feed.start()
        await Self.until(session) { session.store.routines?.value != nil && session.store.companyAgents?.list != nil }
        let builds = feed.builds
        session.store.onChange(.threads)
        session.store.onChange([.spoken, .messages, .terminals, .inbox])
        #expect(feed.builds == builds)
        session.store.onChange(.agents)
        #expect(feed.builds == builds + 1)
    }

    @Test func aSignInWhoseCapabilitiesCouldNotBeReadOffersNothingAndSaysWhy() async {
        let session = await started()
        let feed = AgentsFeed(session: session, page: .one(DemoAgents.Known.chief)) { .unread("The server is out of reach.") }
        feed.start()
        await Self.until(session) { session.store.routines?.value != nil && session.store.companyAgents?.list != nil }
        feed.redraw()
        #expect(feed.agent?.acts == [] && feed.agent?.primary == nil)
        #expect(feed.agent?.standingUnread == "Sail can’t check what you may change. The server is out of reach.")
    }

    /// A person changed in the company (a role, perhaps the person's): their sign-in is read again and the page drawn with it.
    @Test func aPersonChangedReadsTheStandingAgain() async {
        let session = await started()
        var admin = false
        var reread = 0
        let feed = AgentsFeed(session: session, page: .all, standing: { AgentsStanding(admin: admin, writes: true) }, refreshStanding: {
            reread += 1
            admin = true
        })
        feed.start()
        await Self.until(session) { session.store.companyAgents?.list != nil }
        feed.redraw()
        #expect(!feed.panel.pausesAll)
        session.store.onChange(.people)
        #expect(await Self.eventually { reread == 1 && feed.panel.pausesAll })
    }

    /// Try again checks what the person may do again too: a sign-in whose capabilities could not be read has a way back.
    @Test func tryAgainChecksTheStandingAgain() async {
        let session = await started()
        var reread = 0
        let feed = AgentsFeed(session: session, page: .all, standing: { AgentsStanding(admin: false, writes: true) }, refreshStanding: { reread += 1 })
        feed.start()
        feed.tryAgain()
        #expect(await Self.eventually { reread == 1 })
    }

    /// A pull ends once its read lands, and the page gone leaves no hold of the agents' list behind.
    @Test func aPullEndsWhenItsReadLandsAndLeavesNoHold() async {
        let session = await started()
        var feed: AgentsFeed? = AgentsFeed(session: session, page: .all) { AgentsStanding(admin: true, writes: true) }
        feed?.start()
        await Self.until(session) { session.store.companyAgents?.list != nil }
        await feed?.refresh()
        #expect(session.store.companyAgents?.list != nil)
        feed = nil
        #expect(session.store.companyAgents == nil, "gone, the page held nothing more after its pull")
    }

    @Test func standingIsTheSignInsCapabilities() {
        let admin = Whoami(role: .known(.admin), capabilities: [.known(.read), .known(.write), .known(.admin)])
        #expect(AgentsStanding(admin) == AgentsStanding(admin: true, writes: true))
        #expect(AgentsStanding(Whoami(role: .known(.viewer), capabilities: [.known(.read)])) == AgentsStanding(admin: false, writes: false))
        #expect(AgentsStanding(nil) == AgentsStanding(admin: false, writes: false))
    }

    /// Waits, yielding, until `condition` holds: counted in turns of 10 ms, not on the wall clock, as the other suites' waits are.
    static func eventually(_ seconds: Double = 10, _ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0 ..< Int(seconds * 100) {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Waits, with no clock, until `holds` after a change the session tells; the suite's time limit bounds it.
    static func until(_ session: PhoneSession, _ holds: @escaping @MainActor () -> Bool) async {
        guard !holds() else { return }
        let waiting = Waiting()
        await withCheckedContinuation { (held: CheckedContinuation<Void, Never>) in
            waiting.subscription = session.subscribe(to: SessionStore.Changed(rawValue: ~0)) { _ in
                guard let subscription = waiting.subscription, holds() else { return }
                subscription.cancel()
                waiting.subscription = nil
                held.resume()
            }
        }
    }

    private final class Waiting {
        var subscription: Subscription?
    }
}

enum Goldens {
    static let root = DemoGoldens(
        root: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "SailKit/Tests/Goldens")
    )
}
