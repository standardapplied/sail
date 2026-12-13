import AppKit
import Foundation
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// Ruling 15: a thread's computer is read by its thread's title wherever a person reads a
/// workspace's name (its page's row, its row under its project, its tab), and addressed by its name
/// everywhere else.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ThreadComputerNamesTests {
    static let computer = "t-00000009"
    static let rows = [
        WorkspaceRow(name: "dock", instance: "harbor-dock", state: .known(.running), owner: "uday"),
        WorkspaceRow(name: computer, instance: "harbor-\(computer)", state: .known(.stopped), owner: "uday", title: "Build check"),
    ]

    init() {
        ExitWatch.install()
    }

    static func item(_ id: String, in list: SailList) throws -> SailList.Item {
        let found = list.entries.compactMap { if case let .item(item) = $0, item.id == id { item } else { nil } }.first
        return try #require(found, "no row \(id)")
    }

    /// Its page's row says its thread's title over its instance, which names it; VoiceOver and
    /// type-select read the title; its id and its actions keep its name. Another row says its name.
    @Test func itsPagesRowSaysItsThreadsTitleOverItsInstance() throws {
        let page = try #require(WorkspacesViewTests.page(Self.rows))
        let project = ProjectView(look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        project.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
        var acted: [ProjectView.Act] = []
        project.on = { acted.append($0) }
        project.render(page)
        let item = try Self.item(Self.computer, in: project.list)
        #expect(item.name == "Build check" && item.voice.hasPrefix("Build check, stopped"), "\(item.name): \(item.voice)")
        let line = try #require(WorkspacesViewTests.found(WorkspaceLine.self, in: item.content).first)
        #expect(line.title.stringValue == "Build check" && line.place.stringValue == "harbor-\(Self.computer)")
        let dock = try #require(WorkspacesViewTests.found(WorkspaceLine.self, in: try Self.item("dock", in: project.list).content).first)
        #expect(dock.title.stringValue == "dock")
        let copy = try #require(item.actions.first { $0.title == "Copy Name" })
        copy.run()
        #expect(acted == [.copyName(Self.computer)])
    }

    /// Its row under its open project says its thread's title, to VoiceOver too; the row is chosen
    /// and opened by its name.
    @Test func itsRowUnderItsProjectSaysItsThreadsTitle() throws {
        var model = WorkspacesModel(person: WorkspacesViewTests.uday, on: .mac, expanded: ["harbor"])
        let harbor = ProjectSummary(name: "harbor", containerStatus: .known(.running), template: .known(.ready))
        let asked = model.projectsListed(.success(ProjectList(projects: [harbor], total: 1)))
        let request = try #require(asked)
        model.listed(.success(WorkspaceList(project: "harbor", workspaces: Self.rows)), request: request, at: Date())
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        panel.frame = NSRect(x: 0, y: 0, width: 300, height: 600)
        var chosen: [String] = []
        panel.onChooseRow = { chosen.append("\($0)/\($1)") }
        panel.render(model.panel)
        let id = LeftPanel.id("harbor", Self.computer)
        let item = try Self.item(id, in: panel.list)
        #expect(item.name == "Build check" && item.voice == "Build check, stopped")
        let cell = try #require(item.content as? SidebarRowCell)
        #expect(cell.label.stringValue == "Build check")
        panel.list.choose(id)
        #expect(chosen == ["harbor/\(Self.computer)"])
    }

    /// A tab in it is called by its thread's title once a sweep lists its project's workspaces;
    /// the tab still holds the computer by its name.
    @Test func aTabInItIsCalledByItsThreadsTitleOnceSwept() async throws {
        let desk = try ChatDesk()
        let (local, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        let bench = try await ReattachTests.workbench(local: local, runner: runner, who: Who("uday"))
        defer { local.stop(); runner.stop() }
        let calls = ChatPaneTests.client(desk)
        bench.chatClient = { calls }
        bench.chatReader = { calls }
        let place = Place.workspace(project: "harbor", name: Self.computer)
        bench.openTab(in: place)
        let tab = try #require(bench.model.tabs.first { bench.model.panes[$0.focused]?.place == place }?.id)
        #expect(bench.model.title(of: tab) == "harbor · \(Self.computer)")
        desk.lists([Self.computer], titles: [Self.computer: "Build check"])
        bench.sweepSessions()
        await bench.sweeping?.value
        #expect(bench.model.title(of: tab) == "harbor · Build check")
        #expect(bench.strip.tabs.contains { $0.label.stringValue == "harbor · Build check" }, "the strip says \(bench.strip.tabs.map(\.label.stringValue))")
        #expect(bench.model.panes.values.contains { $0.place == place })
    }

    /// Someone else's thread's computer, listed with a title as a stray answer may carry it, says
    /// its name on the page, under its project and on its tab: a thread's title is its owner's alone.
    @Test func someoneElsesThreadsComputerSaysItsNameEverywhere() async throws {
        let theirs = [WorkspaceRow(name: Self.computer, instance: "harbor-\(Self.computer)", state: .known(.running), owner: "ana", title: "Build check")]
        let page = try #require(WorkspacesViewTests.page(theirs))
        let project = ProjectView(look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        project.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
        project.render(page)
        let item = try Self.item(Self.computer, in: project.list)
        #expect(item.name == Self.computer && item.voice.hasPrefix("\(Self.computer), running"), "\(item.name): \(item.voice)")
        let line = try #require(WorkspacesViewTests.found(WorkspaceLine.self, in: item.content).first)
        #expect(line.title.stringValue == Self.computer)

        let desk = try ChatDesk()
        let (local, runner) = (try FakeRunnerDoor(thisMac: true), try FakeRunnerDoor(person: "uday"))
        let bench = try await ReattachTests.workbench(local: local, runner: runner, who: Who("uday"))
        defer { local.stop(); runner.stop() }
        let calls = ChatPaneTests.client(desk)
        bench.chatClient = { calls }
        bench.chatReader = { calls }
        let place = Place.workspace(project: "harbor", name: Self.computer)
        bench.openTab(in: place)
        let tab = try #require(bench.model.tabs.first { bench.model.panes[$0.focused]?.place == place }?.id)
        desk.lists([Self.computer], owner: "ana", titles: [Self.computer: "Build check"])
        bench.sweepSessions()
        await bench.sweeping?.value
        #expect(bench.model.title(of: tab) == "harbor · \(Self.computer)" && bench.model.workspaceTitles.isEmpty)
    }
}
