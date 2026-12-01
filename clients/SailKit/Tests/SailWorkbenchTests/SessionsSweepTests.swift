import Foundation
import SailAPI
import SailKitTestSupport
import SailWorkbench
import Synchronization
import Testing

/// The sweep that finds every live session of the person's: what it asks, the bound on requests in
/// flight, a stale sweep's answers dropped, and a failure kept to its own workspace.
@Suite(.timeLimit(.minutes(1))) struct SessionsSweepTests {
    static let start = Date(timeIntervalSince1970: 1_794_960_000)

    static func row(_ name: String, _ state: WorkspaceState = .running, owner: String? = "dana") -> WorkspaceRow {
        WorkspaceRow(name: name, instance: "i-\(name)", state: .known(state), owner: owner)
    }

    static func listing(_ chat: String) -> RunnerSessions {
        let agent = RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "default", login: "inside")
        return RunnerSessions(sessions: [], chats: [ChatRow(name: chat, live: true, state: .known(.idle), opener: "dana", agent: agent, createdAt: start)])
    }

    /// A server of projects and their workspaces, each listing its sessions as one chat named after
    /// it; the calls named in `failing` refused. `holding`, each call waits until the test lets it
    /// go or the caller cancels it, so the test sees how many are in flight at once.
    final class Server: SessionsSource {
        struct State {
            var inFlight = 0, most = 0, done = 0, calls = 0
            var held: [Int: CheckedContinuation<Void, Never>] = [:]
            var cancelled: Set<Int> = []
            var asked: [String] = []
        }

        let state = Mutex(State())
        let lists: [String: [WorkspaceRow]]
        let failing: Set<String>
        let holding: Bool

        init(_ lists: [String: [WorkspaceRow]], failing: Set<String> = [], holding: Bool = false) {
            self.lists = lists
            self.failing = failing
            self.holding = holding
        }

        func projects() async throws(SailError) -> ProjectList {
            try await call("projects") { ProjectList(projects: lists.keys.sorted().map { ProjectSummary(name: $0, containerStatus: .known(.running)) }, total: lists.count) }
        }

        func workspaces(of project: String) async throws(SailError) -> WorkspaceList {
            try await call(project) { WorkspaceList(project: project, workspaces: lists[project] ?? []) }
        }

        func sessions(in project: String, workspace: String) async throws(SailError) -> RunnerSessions {
            try await call("\(project)/\(workspace)") { SessionsSweepTests.listing("chat-\(workspace)") }
        }

        private func call<Answer>(_ name: String, _ answer: () -> Answer) async throws(SailError) -> Answer {
            let id = state.withLock {
                $0.inFlight += 1
                $0.most = max($0.most, $0.inFlight)
                $0.asked.append(name)
                $0.calls += 1
                return $0.calls
            }
            if holding { await hold(id) }
            state.withLock {
                $0.inFlight -= 1
                $0.done += 1
            }
            guard !Task.isCancelled else { throw .unreachable("\(name) was cancelled") }
            guard !failing.contains(name) else { throw .unreachable("\(name) did not answer") }
            return answer()
        }

        private func hold(_ id: Int) async {
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiter in
                    let gone = state.withLock { state in
                        if !state.cancelled.contains(id) { state.held[id] = waiter }
                        return state.cancelled.contains(id)
                    }
                    if gone { waiter.resume() }
                }
            } onCancel: {
                state.withLock { state in
                    state.cancelled.insert(id)
                    return state.held.removeValue(forKey: id)
                }?.resume()
            }
        }

        var held: Int {
            state.withLock { $0.held.count }
        }

        /// Lets every held call go.
        func release() {
            state.withLock { state in
                state.held.values.forEach { $0.resume() }
                state.held = [:]
            }
        }
    }

    /// What a sweep found, in the order it was told.
    final class Found: Sendable {
        let places = Mutex<[Place]>([])

        func take(_ place: Place, _: RunnerSessions) {
            places.withLock { $0.append(place) }
        }

        var all: [Place] {
            places.withLock { $0 }
        }
    }

    @Test func asksOnlyTheRunningWorkspacesThePersonOwns() {
        let list = WorkspaceList(project: "harbor", workspaces: [
            Self.row("dock"), Self.row("pier", .stopped), Self.row("quay", owner: "mara"), Self.row("slip", owner: nil), Self.row("berth"),
        ])
        #expect(SessionsSweep.asked(list, for: "dana") == [.workspace(project: "harbor", name: "dock"), .workspace(project: "harbor", name: "berth")])
        #expect(SessionsSweep.asked(list, for: "mara") == [.workspace(project: "harbor", name: "quay")])
    }

    @Test func listsTheProjectsThenTheirWorkspacesThenEachRunningOnesSessions() async {
        let server = Server(["harbor": [Self.row("dock"), Self.row("pier", .frozen)], "lighthouse": [Self.row("site")]])
        let found = Found()
        #expect(await SessionsSweep.run(for: "dana", through: server) { found.take($0, $1) }, "every listing answered, yet the sweep was not whole")
        let asked = server.state.withLock { $0.asked }
        #expect(asked.first == "projects")
        #expect(Set(asked) == ["projects", "harbor", "lighthouse", "harbor/dock", "lighthouse/site"])
        #expect(Set(found.all) == [.workspace(project: "harbor", name: "dock"), .workspace(project: "lighthouse", name: "site")])
    }

    /// Six projects of one running workspace each: never more than four requests at once, and four
    /// at once while six wait, so the bound is what holds them back.
    @Test func neverHasMoreThanFourRequestsInFlight() async {
        let lists = Dictionary(uniqueKeysWithValues: (1 ... 6).map { ("p\($0)", [Self.row("w\($0)")]) })
        let server = Server(lists, holding: true)
        let found = Found()
        let sweep = Task { await SessionsSweep.run(for: "dana", through: server) { found.take($0, $1) } }
        await until { server.held == 1 }
        server.release()
        await until { server.held >= 4 }
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(server.held == 4)
        while server.state.withLock({ $0.done < 13 }) {
            server.release()
            await Task.yield()
        }
        _ = await sweep.value
        #expect(server.state.withLock { $0.most } == SessionsSweep.inFlight)
        #expect(found.all.count == 6)
    }

    @Test func aFailedListingHoldsBackItsOwnWorkspaceAlone() async {
        let server = Server(["harbor": [Self.row("dock"), Self.row("pier")], "lighthouse": [Self.row("site")], "ferry": [Self.row("deck")]], failing: ["harbor/pier", "lighthouse"])
        let found = Found()
        #expect(await !SessionsSweep.run(for: "dana", through: server) { found.take($0, $1) }, "a failed listing was taken as an answer")
        #expect(Set(found.all) == [.workspace(project: "harbor", name: "dock"), .workspace(project: "ferry", name: "deck")])
    }

    /// Each project's workspaces are handed on as they land; a project whose listing fails is not.
    @Test func eachProjectsWorkspacesAreHandedOn() async {
        let server = Server(["harbor": [Self.row("dock")], "lighthouse": [Self.row("site")], "ferry": [Self.row("deck")]], failing: ["ferry"])
        let lists = Mutex<[String]>([])
        await SessionsSweep.run(for: "dana", through: server) { list in lists.withLock { $0.append(list.project) } } found: { _, _ in }
        #expect(Set(lists.withLock { $0 }) == ["harbor", "lighthouse"])
    }

    /// The person's own workspaces the newest sweep listed, running first, each part by project then
    /// name; another's left out; a new sweep keeps them until it ends, then has its own.
    @Test func theChoicesAreThePersonsOwnRunningFirst() {
        var sweep = SessionsSweep()
        _ = sweep.start(at: Self.start)
        sweep.listed(WorkspaceList(project: "lighthouse", workspaces: [Self.row("site"), Self.row("attic", .stopped)]), for: "dana")
        sweep.listed(WorkspaceList(project: "harbor", workspaces: [Self.row("pier", .stopped), Self.row("quay"), Self.row("dock"), Self.row("slip", owner: "mara")]), for: "dana")
        sweep.answered(.workspace(project: "harbor", name: "dock"))
        let said = { sweep.choices.map { "\($0.names.project) · \($0.names.name)" } }
        #expect(said() == ["harbor · dock", "harbor · quay", "lighthouse · site", "harbor · pier", "lighthouse · attic"])
        sweep.ended(whole: true)
        _ = sweep.start(at: Self.start)
        sweep.listed(WorkspaceList(project: "harbor", workspaces: [Self.row("slip")]), for: "dana")
        #expect(said().count == 5, "a new sweep under way forgot what the last one found")
        #expect(sweep.workspace(last: nil) == .workspace(project: "harbor", name: "dock"), "the + forgot the last sweep's workspace")
        sweep.ended(whole: true)
        #expect(said() == ["harbor · slip"])
        #expect(sweep.workspace(last: nil) == nil)
    }

    /// Ruling 1: a new session with no workspace in front goes to the last workspace when the newest
    /// sweep listed its sessions, else to the first it listed by project then name, never elsewhere.
    @Test func theLastWorkspaceOnlyWhenTheSweepListedIt() {
        let dock = Place.workspace(project: "harbor", name: "dock"), pier = Place.workspace(project: "harbor", name: "pier")
        let site = Place.workspace(project: "lighthouse", name: "site"), gone = Place.workspace(project: "harbor", name: "slip")
        var sweep = SessionsSweep()
        _ = sweep.start(at: Self.start)
        #expect(sweep.workspace(last: dock) == nil, "a workspace no sweep listed was chosen")
        for place in [site, pier, dock] {
            sweep.answered(place)
        }
        #expect(sweep.workspace(last: pier) == pier)
        #expect(sweep.workspace(last: gone) == dock, "a remembered workspace the sweep did not list was chosen")
        #expect(sweep.workspace(last: nil) == dock)
    }

    /// Scenario 6 through the server's own routes: pier's sessions cannot be listed, dock's chat is
    /// found, and both are the person's own to move a new chat to.
    @Test func throughTheServersRoutesAFailedWorkspaceHoldsBackItselfAlone() async throws {
        let desk = try ChatDesk("chat-items")
        desk.lists(["dock", "pier"], failing: ["pier"])
        let found = Mutex<[Place: [String]]>([:])
        let whole = await SessionsSweep.run(for: "uday", through: SailClient(transport: desk, token: "tok") {}) { place, listing in
            found.withLock { $0[place] = listing.liveChats(for: "uday").map(\.name) }
        }
        #expect(!whole, "a sessions listing that failed was taken as an answer")
        #expect(found.withLock { $0 } == [.workspace(project: "harbor", name: "dock"): desk.chats])
    }

    @Test func aFailedProjectsListingFindsNothing() async {
        let server = Server(["harbor": [Self.row("dock")]], failing: ["projects"])
        let found = Found()
        #expect(await !SessionsSweep.run(for: "dana", through: server) { found.take($0, $1) }, "a failed projects listing was taken as none")
        #expect(found.all.isEmpty)
        #expect(server.state.withLock { $0.asked } == ["projects"])
    }

    @Test func onlyTheNewestSweepsAnswersAreTaken() {
        var sweep = SessionsSweep()
        let first = sweep.start(at: Self.start)
        #expect(sweep.takes(first))
        let second = sweep.start(at: Self.start)
        #expect(!sweep.takes(first))
        #expect(sweep.takes(second))
    }

    @Test func sweepsAgainOnceTheLastIsAMinuteOld() {
        var sweep = SessionsSweep()
        #expect(sweep.due(at: Self.start))
        _ = sweep.start(at: Self.start)
        #expect(!sweep.due(at: Self.start))
        #expect(!sweep.due(at: Self.start.addingTimeInterval(59.9)))
        #expect(sweep.due(at: Self.start.addingTimeInterval(60)))
        #expect(sweep.due(at: Self.start.addingTimeInterval(3600)))
    }

    /// A workspace's Open with every live session in a tab already chooses the newest's, chat or
    /// terminal; none held, none.
    @Test func theNewestHeldSessionIsTheOneOpenChooses() {
        let dock = Place.workspace(project: "harbor", name: "dock")
        let agent = RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "default", login: "inside")
        let shell = RunnerSession(name: "ws-1", live: true, attached: 0, writer: "", opener: "dana", command: ["bash", "-l"], createdAt: Self.start, endedReason: nil)
        let chat = ChatRow(name: "chat-1", live: true, state: .known(.idle), opener: "dana", agent: agent, createdAt: Self.start.addingTimeInterval(5))
        let older = ChatRow(name: "chat-0", live: true, state: .known(.idle), opener: "dana", agent: agent, createdAt: Self.start.addingTimeInterval(-5))
        let listing = RunnerSessions(sessions: [shell], chats: [chat, older])
        var bench = Workbench()
        #expect(bench.newestHeld(in: listing, for: "dana") == nil)
        let made = bench.adopt(listing: listing, in: dock, for: "dana")
        #expect(bench.newestHeld(in: listing, for: "dana") == made.last)
        #expect(bench.panes[made.last!]?.session == "chat-1")
        #expect(bench.newestHeld(in: listing, for: "mara") == nil)
    }

    /// Ruling 1 without the whole sweep: the last workspace lands once its own sessions are listed;
    /// with none remembered, or the remembered one listed stopped, the first running workspace by
    /// project then name lands once the first round is over and its sessions are listed; nothing
    /// lands before; at the end, none when every listing answered, else unread, never none.
    @Test func aLandingNeedsOneAnswerNotTheWholeSweep() {
        let dock = Place.workspace(project: "harbor", name: "dock"), site = Place.workspace(project: "lighthouse", name: "site")
        var sweep = SessionsSweep()
        _ = sweep.start(at: Self.start)
        #expect(sweep.landing(last: dock, at: Self.start) == nil)
        #expect(sweep.landing(last: nil, at: Self.start) == nil)
        sweep.listed(WorkspaceList(project: "lighthouse", workspaces: [Self.row("site")]), for: "dana")
        sweep.answered(site)
        #expect(sweep.landing(last: nil, at: Self.start) == nil, "landed before every project's workspaces were listed")
        #expect(sweep.landing(last: dock, at: Self.start) == nil, "landed before the last workspace answered")
        sweep.listed(WorkspaceList(project: "harbor", workspaces: [Self.row("dock")]), for: "dana")
        sweep.rounded()
        #expect(sweep.landing(last: nil, at: Self.start) == nil, "landed before the first workspace by name answered")
        #expect(sweep.landing(last: dock, at: Self.start) == nil, "landed before the last workspace answered")
        sweep.answered(dock)
        #expect(sweep.landing(last: dock, at: Self.start) == .workspace(dock))
        #expect(sweep.landing(last: nil, at: Self.start) == .workspace(dock))
        _ = sweep.start(at: Self.start)
        sweep.listed(WorkspaceList(project: "harbor", workspaces: [Self.row("dock", .stopped)]), for: "dana")
        sweep.listed(WorkspaceList(project: "lighthouse", workspaces: [Self.row("site")]), for: "dana")
        sweep.answered(site)
        #expect(sweep.landing(last: dock, at: Self.start) == nil, "landed before the first round was over")
        sweep.rounded()
        #expect(sweep.landing(last: dock, at: Self.start) == .workspace(site), "a stopped last workspace held the landing")
        _ = sweep.start(at: Self.start)
        sweep.ended(whole: true)
        #expect(sweep.landing(last: dock, at: Self.start) == SessionsSweep.Landing.none)
        _ = sweep.start(at: Self.start)
        sweep.ended(whole: false)
        #expect(sweep.landing(last: dock, at: Self.start) == .unread, "a listing that did not answer was said as none")
    }

    /// The owner's ruling (1 Dec): the same workspaces answered in two orders land in the same one,
    /// the first running by project then name; a project whose listing failed holds back no other.
    @Test func theLandingIsTheSameWhicheverAnswersFirst() {
        let dock = Place.workspace(project: "harbor", name: "dock"), site = Place.workspace(project: "lighthouse", name: "site")
        let harbor = WorkspaceList(project: "harbor", workspaces: [Self.row("pier"), Self.row("dock"), Self.row("berth", .stopped)])
        let lighthouse = WorkspaceList(project: "lighthouse", workspaces: [Self.row("site")])
        enum Answer { case listed(WorkspaceList), answered(Place) }
        let orders: [[Answer]] = [
            [.listed(harbor), .answered(.workspace(project: "harbor", name: "pier")), .listed(lighthouse), .answered(site), .answered(dock)],
            [.listed(lighthouse), .answered(site), .listed(harbor), .answered(dock), .answered(.workspace(project: "harbor", name: "pier"))],
        ]
        for order in orders {
            var sweep = SessionsSweep()
            _ = sweep.start(at: Self.start)
            var landed: SessionsSweep.Landing?
            for (at, answer) in order.enumerated() {
                switch answer {
                case let .listed(list): sweep.listed(list, for: "dana")
                case let .answered(place): sweep.answered(place)
                }
                if at == 2 { sweep.rounded() }
                landed = landed ?? sweep.landing(last: nil, at: Self.start)
            }
            #expect(landed == .workspace(dock), "landed in \(String(describing: landed))")
        }
        var failed = SessionsSweep()
        _ = failed.start(at: Self.start)
        failed.listed(lighthouse, for: "dana")
        failed.rounded()
        failed.answered(site)
        #expect(failed.landing(last: dock, at: Self.start) == .workspace(site), "harbor's failed listing held the landing")
    }

    /// A project whose workspaces never answer holds a landing ``SessionsSweep/landingWait`` from
    /// the sweep's start at most: then it counts as failed and the workspaces known land by the rule;
    /// with none known, nothing is said yet. A stopped sweep's wait does not run out.
    @Test func aProjectThatNeverAnswersHoldsTheLandingNoLongerThanItsWait() {
        let dock = Place.workspace(project: "harbor", name: "dock"), site = Place.workspace(project: "quay", name: "site")
        let waited = Self.start.addingTimeInterval(SessionsSweep.landingWait)
        var sweep = SessionsSweep()
        #expect(sweep.waitLeft(at: Self.start) == nil)
        _ = sweep.start(at: Self.start)
        #expect(sweep.waitLeft(at: Self.start.addingTimeInterval(1)) == SessionsSweep.landingWait - 1)
        #expect(sweep.landing(last: nil, at: waited) == nil, "landed with no workspace known")
        sweep.listed(WorkspaceList(project: "harbor", workspaces: [Self.row("dock")]), for: "dana")
        sweep.answered(dock)
        #expect(sweep.landing(last: nil, at: waited.addingTimeInterval(-0.1)) == nil, "landed before the wait was out")
        #expect(sweep.landing(last: nil, at: waited) == .workspace(dock), "quay's listing held the landing past its wait")
        #expect(sweep.landing(last: site, at: waited) == .workspace(dock), "a last workspace in quay held the landing past its wait")
        #expect(sweep.waitLeft(at: waited.addingTimeInterval(60)) == 0)
        sweep.stop()
        #expect(sweep.waitLeft(at: waited) == nil && sweep.landing(last: nil, at: waited) == nil, "a stopped sweep's wait ran out")
    }

    /// The first round is told once, after every project's workspaces listing answered or failed;
    /// with no project, at once, and the sweep is whole.
    @Test func theFirstRoundIsToldOnceEveryProjectsWorkspacesAnswered() async {
        let server = Server(["harbor": [Self.row("dock")], "lighthouse": [Self.row("site")], "ferry": [Self.row("deck")]], failing: ["ferry"])
        let told = Mutex<[[String]]>([])
        await SessionsSweep.run(for: "dana", through: server) { _ in } rounded: {
            told.withLock { $0.append(server.state.withLock { state in state.asked.filter { !$0.contains("/") } }) }
        } found: { _, _ in }
        #expect(told.withLock { $0.map(Set.init) } == [["projects", "harbor", "lighthouse", "ferry"]], "\(told.withLock { $0 })")
        let none = Mutex(0)
        #expect(await SessionsSweep.run(for: "dana", through: Server([:])) { _ in } rounded: { none.withLock { $0 += 1 } } found: { _, _ in }, "a person with no project was not listed whole")
        #expect(none.withLock { $0 } == 1)
    }

    /// The owner's ruling (1 Dec): a session closed here is never adopted by a sweep; Open, which
    /// names none closed, opens it.
    @Test func aSessionClosedHereIsNotAdopted() {
        let dock = Place.workspace(project: "harbor", name: "dock")
        var bench = Workbench()
        #expect(bench.adopt(listing: Self.listing("chat-1"), in: dock, for: "dana", closed: ["chat-1"]).isEmpty, "a session closed here was adopted")
        #expect(bench.adopt(listing: Self.listing("chat-1"), in: dock, for: "dana").count == 1)
    }

    /// A sweep cancelled while its requests hang lets each go and asks nothing more.
    @Test func aCancelledSweepAsksNothingMore() async {
        let lists = Dictionary(uniqueKeysWithValues: (1 ... 6).map { ("p\($0)", [Self.row("w\($0)")]) })
        let server = Server(lists, holding: true)
        let sweep = Task { await SessionsSweep.run(for: "dana", through: server) { _, _ in } }
        await until { server.held == 1 }
        server.release()
        await until { server.held == 4 }
        sweep.cancel()
        #expect(await !sweep.value)
        #expect(server.state.withLock { ($0.inFlight, $0.asked.count) } == (0, 5), "a cancelled sweep kept a request in flight or asked more")
    }

    /// Fifty running workspaces in ten projects, each request one round trip: the landing can say
    /// where after 3 round trips (9 requests answered) with the last workspace in the ninth project,
    /// after 4 (13) with none remembered, never the whole sweep's 61 requests in 16 round trips.
    @Test func fiftyWorkspacesLandInFourRoundTripsAtMost() async {
        let lists = Dictionary(uniqueKeysWithValues: (1 ... 10).map { project in ("p\(project)", (1 ... 5).map { Self.row("w\($0)") }) })
        for (last, most) in [(Place.workspace(project: "p9", name: "w5"), 3), (nil, 4)] {
            let server = Server(lists, holding: true)
            let sweep = Mutex(SessionsSweep())
            _ = sweep.withLock { $0.start(at: Self.start) }
            let run = Task {
                await SessionsSweep.run(for: "dana", through: server, first: last) { list in sweep.withLock { $0.listed(list, for: "dana") } } rounded: {
                    sweep.withLock { $0.rounded() }
                } found: { place, _ in sweep.withLock { $0.answered(place) } }
            }
            var trips = 0
            await until { server.held == 1 }
            while sweep.withLock({ $0.landing(last: last, at: Self.start) }) == nil, trips <= most {
                server.release()
                trips += 1
                await until { server.held == SessionsSweep.inFlight }
            }
            #expect(trips == most, "round trips to a landing")
            #expect(server.state.withLock { $0.done } == 1 + SessionsSweep.inFlight * (most - 1), "requests answered before the landing")
            run.cancel()
            _ = await run.value
        }
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0 ..< 100_000 where !condition() {
            await Task.yield()
        }
        #expect(condition(), "waited 100000 turns for a condition")
    }
}
