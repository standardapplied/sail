import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailPhoneSessionDemo
import SailPhoneTerminalsDemo
import Testing
@testable import SailPhoneTerminals

/// The Terminals' list of sandboxes: every one the kit lists, in its order, with its quiet line, what its head and its menu offer, and what is
/// asked of one from the ask to its answer or its refusal.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SandboxesTests {
    /// A hub whose list asks `transport`, for a person standing as `standing`.
    private static func hub(_ transport: any Transport, standing: AgentsStanding = AgentsStanding(admin: false, writes: true)) -> TerminalsHub {
        let client = SailClient(transport: transport, token: "t")
        let hub = TerminalsHub(links: FakeLinks(), reach: { Reach(handle: "sam", client: client) }, holds: Holds())
        hub.list.standing = { standing }
        return hub
    }

    private static func demo(_ write: TerminalsScript.Write = .ok) async throws -> TerminalsHub {
        let hub = hub(DemoServer(goldens: DemoTests.goldens, scripts: [TerminalsScript(mode: .every, write: write)]))
        await hub.list.refresh()?.value
        try #require(hub.list.sandboxes.count == 4)
        return hub
    }

    private static func facts(_ hub: TerminalsHub, _ thread: String) throws -> SandboxFacts {
        SandboxFacts(try #require(hub.list.group(thread)), acts: hub.list.acts(of: thread))
    }

    private static let kept = "00000000-0000-7000-8000-000000000046", running = "00000000-0000-7000-8000-000000000056"
    private static let stopped = DemoThreads.Known.launchChecklist, keptStopped = DemoThreads.Known.darkMode, starting = DemoThreads.Known.backups

    @Test func everyListedSandboxIsInTheKitsOrderWithWhatAppliesToItInItsLine() async throws {
        let hub = try await Self.demo()
        #expect(hub.list.sandboxes.map(\.id) == [Self.kept, Self.keptStopped, Self.running, Self.starting])
        #expect(hub.list.group(Self.stopped) == nil, "the server sends one stopped and not kept, and the list leaves it out")
        #expect(hub.list.sandboxes.map(\.rows.count) == [3, 0, 2, 0])
        #expect(try hub.list.sandboxes.map { try Self.facts(hub, $0.id).line } == [
            "Kept · acme · This server", "Kept · Stopped · data · This server", "acme · cloud-eu-1", "Starting… · acme · This server",
        ])
    }

    @Test func aRunningSandboxOfWhichNothingIsKnownHasNoLine() async throws {
        let (bench, _) = await Bench.make([])
        let group = try #require(bench.hub.list.sandboxes.first)
        #expect(group.rows.isEmpty && SandboxFacts(group, acts: []).line == nil)
    }

    @Test func startStandsAtAStoppedSandboxsHeadAloneAndTheMenuOffersWhatTheKitDoes() async throws {
        let hub = try await Self.demo()
        #expect(try hub.list.sandboxes.map { try Self.facts(hub, $0.id).starts } == [false, true, false, false])
        #expect(try hub.list.sandboxes.map { try Self.facts(hub, $0.id).acts } == [[.stopKeeping], [.start, .stopKeeping], [.keep], [.keep]])
    }

    @Test func aViewerIsOfferedNothingOfASandboxNorAWorkspace() async throws {
        let server = DemoServer(goldens: DemoTests.goldens, scripts: [TerminalsScript(mode: .every)])
        for standing in [AgentsStanding(admin: false, writes: false), .unread("Not reachable.")] {
            let hub = Self.hub(server, standing: standing)
            await hub.list.refresh()?.value
            #expect(hub.list.sandboxes.count == 4 && !hub.createsWorkspaces && !hub.startsTerminals, "two run, and neither is offered a terminal")
            #expect(try hub.list.sandboxes.allSatisfy { try Self.facts(hub, $0.id).acts.isEmpty })
        }
        let writer = Self.hub(server)
        #expect(writer.createsWorkspaces && !writer.startsTerminals, "no sandbox is read yet")
        await writer.list.refresh()?.value
        #expect(writer.startsTerminals)
        #expect(Self.hub(server, standing: .unread("Not reachable.")).standingUnread == "Sail can’t check what you may change. Not reachable.")
        #expect(Self.hub(server, standing: AgentsStanding(admin: false, writes: false)).standingUnread == nil && writer.standingUnread == nil)
    }

    /// What the head's long press and its VoiceOver actions are both drawn from, and whose sandbox Start says it starts.
    @Test func aHeadOffersItsActsThenItsThreadAndStartNamesItsThread() async throws {
        let hub = try await Self.demo()
        #expect(try Self.facts(hub, Self.keptStopped).offers.map(\.words) == ["Start", "Stop keeping", "Open thread"])
        #expect(try Self.facts(hub, Self.keptStopped).offers.map(\.act) == [.start, .stopKeeping, nil])
        #expect(try Self.facts(hub, Self.running).offers.map(\.words) == ["Keep sandbox", "Open thread"])
        #expect(try SandboxFacts(#require(hub.list.group(Self.kept)), acts: []).offers.map(\.words) == ["Open thread"], "one who may do nothing still opens it")
        #expect(SandboxHead.startSaid("Launch checklist") == "Start Launch checklist")
    }

    @Test func aStartOnItsWayStandsOffAndSaysSoUntilTheServerAnswers() async throws {
        let desk = StreamDesk()
        let hub = Self.hub(desk)
        let read = hub.list.refresh()
        try #require(await desk.asked.next()).answer(try Self.listing)
        await read?.value
        #expect(try Self.facts(hub, "a") == .init(line: "Kept · Stopped", acts: [.start, .stopKeeping], busy: false))
        hub.ask(.start, of: "a")
        #expect(try Self.facts(hub, "a") == .init(line: "Kept · Starting…", acts: [.start, .stopKeeping], busy: true), "Start stays, standing off")
        hub.ask(.keep, of: "a")
        let asked = try #require(await desk.asked.next())
        #expect(asked.line == "POST /v1/threads/a/computer:start")
        let recorded = try DemoTests.goldens.exchange("thread-computer-start")
        var started = try recorded.object()
        started["computer"] = (started["computer"] as? [String: Any] ?? [:]).merging(["keep_alive": true]) { $1 }
        asked.answer(try recorded.with(body: started).response)
        #expect(await Wait.until { hub.list.group("a")?.busy == nil })
        #expect(try Self.facts(hub, "a") == .init(line: "Kept · Starting…", acts: [.stopKeeping], busy: false))
        #expect(desk.requests.withLock { $0 } == ["GET /v1/terminals", "POST /v1/threads/a/computer:start"], "one ask of a sandbox at a time")
    }

    private static var listing: HTTPResponse {
        get throws {
            let sandbox: [String: Any] = ["thread_id": "a", "channel_id": "c1", "title": "A", "thread_state": "quiet", "computer": ["state": "stopped"], "keep_alive": true, "sessions": []]
            return HTTPResponse(status: 200, headers: ["seq": "10"], body: try JSONSerialization.data(withJSONObject: ["terminals": [sandbox], "schema_version": 1]))
        }
    }

    @Test func aSandboxKeptStandsFirstAndIsThenOfferedToBeKeptNoLonger() async throws {
        let hub = try await Self.demo()
        hub.ask(.keep, of: Self.starting)
        #expect(await Wait.until { hub.list.group(Self.starting)?.kept == true })
        #expect(try Self.facts(hub, Self.starting) == .init(line: "Kept · Starting… · acme · This server", acts: [.stopKeeping], busy: false))
        #expect(hub.list.sandboxes.prefix(3).map(\.id) == [Self.kept, Self.starting, Self.keptStopped], "among the kept, it stands by how it stands, as the server lists them")
        hub.ask(.stopKeeping, of: Self.starting)
        #expect(await Wait.until { hub.list.group(Self.starting)?.kept == false })
    }

    @Test func aStoppedSandboxKeptNoLongerLeavesTheList() async throws {
        let hub = try await Self.demo()
        hub.ask(.stopKeeping, of: Self.keptStopped)
        #expect(hub.list.group(Self.keptStopped)?.busy == .stopKeeping, "it stands while it is asked")
        #expect(await Wait.until { hub.list.group(Self.keptStopped) == nil })
        #expect(hub.list.sandboxes.map(\.id) == [Self.kept, Self.running, Self.starting])
    }

    @Test func aRefusedStartIsSaidInTheServersWordsUntilDismissed() async throws {
        let hub = try await Self.demo(.refused)
        hub.ask(.start, of: Self.keptStopped)
        #expect(await Wait.until { hub.list.group(Self.keptStopped)?.refusal != nil })
        let refusal = try #require(hub.list.group(Self.keptStopped)?.refusal)
        #expect(refusal.act == .start && refusal.problem.said.hasPrefix("You have 4 computers running"))
        #expect(try Self.facts(hub, Self.keptStopped) == .init(line: "Kept · Stopped · data · This server", acts: [.start, .stopKeeping], busy: false), "it may be asked again")
        hub.list.dismissRefusal(thread: Self.keptStopped)
        #expect(try #require(hub.list.group(Self.keptStopped)).refusal == nil)
    }
}
