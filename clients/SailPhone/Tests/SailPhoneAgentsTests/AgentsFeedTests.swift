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
        await Self.until(session) { session.store.routineRuns?.read.value != nil && session.store.routines?.value != nil }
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

    @Test func standingIsTheSignInsCapabilities() {
        let admin = Whoami(role: .known(.admin), capabilities: [.known(.read), .known(.write), .known(.admin)])
        #expect(AgentsStanding(admin) == AgentsStanding(admin: true, writes: true))
        #expect(AgentsStanding(Whoami(role: .known(.viewer), capabilities: [.known(.read)])) == AgentsStanding(admin: false, writes: false))
        #expect(AgentsStanding(nil) == AgentsStanding(admin: false, writes: false))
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
