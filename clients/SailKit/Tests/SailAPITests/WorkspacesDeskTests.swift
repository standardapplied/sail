import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The desk over a control plane answering with goldens: what it asks, what it leaves in the model
/// for a view to draw, and what it drops.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct WorkspacesDeskTests {
    static let uday = WorkspacesModel.Person(handle: "uday", admin: false, confirmed: true, controlPlane: preview)
    static let tried = Date(timeIntervalSince1970: 1_795_000_000)
    /// The route of harbor's workspaces; the chosen project's running workspaces are then each asked
    /// for their sessions, under it, whenever those answers come.
    static let workspaces = "/v1/projects/harbor/workspaces"

    /// A desk for uday on an iPhone, `open` its open projects, asking a server of `exchanges`; and
    /// every change it told, as a stream to wait on.
    static func desk(_ exchanges: [String], open: [String] = []) throws -> (WorkspacesDesk, RecordedServer, AsyncStream<Void>) {
        let server = RecordedServer(try exchanges.map { try Exchange($0) })
        let desk = WorkspacesDesk(model: WorkspacesModel(person: uday, on: .iPhone(.faceID), expanded: open)) { tried }
        desk.client = SailClient(transport: server, token: "sess_golden14")
        let (changes, told) = AsyncStream.makeStream(of: Void.self)
        desk.onChange = { told.yield() }
        return (desk, server, changes)
    }

    static func projects(_ desk: WorkspacesDesk) -> [WorkspacesModel.Project] {
        guard case let .shown(panel, _) = desk.model.screen else { return [] }
        return panel.projects
    }

    static func until(_ changes: AsyncStream<Void>, _ holds: () -> Bool) async {
        for await _ in changes where holds() { return }
    }

    @Test func theProjectsAreListedAndAnOpenProjectsWorkspacesAfterThem() async throws {
        let (desk, server, changes) = try Self.desk(["projects", "workspaces"], open: ["harbor"])
        #expect(desk.model.screen == .loading)
        desk.askProjects()
        await Self.until(changes) { Self.projects(desk).first?.holds?.yours.isEmpty == false }
        let harbor = try #require(Self.projects(desk).first { $0.name == "harbor" })
        #expect(harbor.expanded)
        #expect(harbor.holds?.yours.map(\.name).contains("dock") == true)
        let asked = await server.requests.map(\.path)
        #expect(asked.first == "/v1/projects")
        #expect(asked.contains(Self.workspaces))
        #expect(asked.dropFirst().allSatisfy { $0.hasPrefix(Self.workspaces) })
        #expect(desk.triedAt == nil)
    }

    /// What a refresh and a test await ends with everything it asked for landed: the projects, the
    /// open project's workspaces and the sessions of the person's running ones, with no wait after.
    @Test func theProjectsAskedEndWithTheirWorkspacesListedAndTheirSessionsCounted() async throws {
        let (desk, server, _) = try Self.desk(["projects", "workspaces"], open: ["harbor"])
        await desk.askProjects().value
        _ = desk.model.choose("harbor")
        await desk.askProjects().value
        let harbor = try #require(Self.projects(desk).first { $0.name == "harbor" })
        #expect(harbor.holds?.yours.map(\.name).contains("dock") == true)
        let asked = await server.requests.map(\.path)
        #expect(asked.contains(Self.workspaces))
        #expect(asked.contains { $0.hasPrefix(Self.workspaces + "/") && $0.hasSuffix("/sessions") }, "no running workspace's sessions were asked for: \(asked)")
    }

    @Test func aControlPlaneThatDoesNotAnswerIsSaidAndWhenItWasTriedKept() async throws {
        let (desk, _, _) = try Self.desk([])
        await desk.askProjects().value
        guard case .unreachable = desk.model.screen else {
            Issue.record("the screen is \(desk.model.screen), not unreachable")
            return
        }
        #expect(desk.triedAt == Self.tried)
    }

    @Test func nothingIsAskedWithNoOneSignedIn() async throws {
        let (desk, server, _) = try Self.desk(["projects"])
        desk.client = nil
        await desk.askProjects().value
        desk.toggle("harbor")
        #expect(await server.requests.isEmpty)
        #expect(Self.projects(desk).isEmpty)
    }

    @Test func anAnswerAskedForSomeoneSignedInBeforeIsDropped() async throws {
        let (desk, server, _) = try Self.desk(["projects"])
        let asked = desk.askProjects()
        desk.era += 1
        await asked.value
        #expect(await server.requests.count == 1)
        #expect(desk.model.screen == .loading)
    }

    @Test func aTapOpensAProjectAskingItsWorkspacesOnceAndAnotherShutsIt() async throws {
        let (desk, server, changes) = try Self.desk(["projects", "workspaces"])
        var kept: [[String]] = []
        desk.onExpanded = { kept.append($0) }
        await desk.askProjects().value
        #expect(Self.projects(desk).first { $0.name == "harbor" }?.expanded == false)
        desk.toggle("harbor")
        await Self.until(changes) { Self.projects(desk).first { $0.name == "harbor" }?.holds?.yours.isEmpty == false }
        desk.toggle("harbor")
        #expect(Self.projects(desk).first { $0.name == "harbor" }?.expanded == false)
        desk.toggle("harbor")
        #expect(kept == [["harbor"], [], ["harbor"]])
        #expect(await server.requests.map(\.path).filter { $0 == Self.workspaces }.count == 1)
    }

    @Test func aFailureIsHandedBackAsOneAndAnAnswerAsItself() async {
        let failed = await WorkspacesDesk.result { () async throws(SailError) -> Int in throw SailError.unreachable("down") }
        let answered = await WorkspacesDesk.result { () async throws(SailError) in 7 }
        #expect(failed == .failure(.unreachable("down")))
        #expect(answered == .success(7))
    }
}
