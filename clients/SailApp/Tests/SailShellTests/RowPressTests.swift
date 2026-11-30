import AppKit
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// A press on a row's ⋯ or + outlives the list's answers: a project's list, and the side panel's,
/// draws an answer by making again only the rows it changes, each where it stands, so the control a
/// mouse-down landed on is still in the window under the pointer when its mouse-up comes, and acts
/// for its row as it is now. A unit test
/// sends no mouse event through the window (`ViewTests`' rules): AppKit's own tracking holds the
/// view the mouse-down landed on, and so do these tests; the drive's real click on ⋯ while a count
/// arrives is the same press through AppKit.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct RowPressTests {
    init() {
        ExitWatch.install()
    }

    /// harbor's page for uday: dock, pier and quay, his and running unless `stopped`; each of
    /// `counts` answered with that many of his live sessions; New Session asked of `asking`; the
    /// create row open while `creating`.
    static func page(counts: [String: Int] = [:], stopped: Set<String> = [], asking: String? = nil, creating: Bool = false) throws -> WorkspacesModel.Page {
        var model = WorkspacesModel(person: WorkspacesViewTests.uday)
        let harbor = ProjectSummary(name: "harbor", containerStatus: .known(.running), template: .known(.ready))
        let request = model.projectsListed(.success(ProjectList(projects: [harbor], total: 1))) ?? 0
        let rows = ["dock", "pier", "quay"].map { WorkspaceRow(name: $0, instance: "harbor-" + $0, state: .known(stopped.contains($0) ? .stopped : .running), owner: "uday") }
        model.listed(.success(WorkspaceList(project: "harbor", workspaces: rows)), request: request, at: Date())
        if creating { model.beginCreate() }
        for (workspace, count) in counts {
            let sessions = (0 ..< count).map { RunnerSession(name: "app-\($0)", live: true, attached: 0, writer: "", opener: "uday", command: [], createdAt: Date(), endedReason: nil) }
            model.sessionsListed(RunnerSessions(sessions: sessions), project: "harbor", workspace: workspace, request: model.askingSessions(of: workspace))
        }
        model.askingAgentsIn = asking.map { (project: "harbor", workspace: $0) }
        var page: WorkspacesModel.Page?
        if case let .shown(_, .project(shown)) = model.screen { page = shown }
        return try #require(page, "harbor's page is not shown")
    }

    /// harbor's list drawn in a key window 1000 pt wide and laid out, then the pointer over
    /// `pointed`'s row: before its layout the list has no row there for the pointer to be over.
    static func shown(pointing pointed: String) throws -> (ProjectView, NSWindow) {
        let (project, window) = try WorkspacesViewTests.project(width: 1000, key: true)
        project.render(try Self.page())
        project.layoutSubtreeIfNeeded()
        project.list.point(at: pointed)
        project.layoutSubtreeIfNeeded()
        let row = try #require(project.list.row(pointed)?.view, "no row \(pointed)")
        try #require(Hover.of(row)?.inside == true, "\(pointed) is not lit under the pointer")
        return (project, window)
    }

    /// Row `name`'s buttons as shown: ⋯ (the one with a menu) among them.
    static func buttons(_ name: String, in project: ProjectView) throws -> [SailButton] {
        let row = try #require(project.list.row(name)?.view, "no row \(name)")
        row.layoutSubtreeIfNeeded()
        return WorkspacesViewTests.found(SailButton.self, in: row).filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    static func more(_ name: String, in project: ProjectView) throws -> SailButton {
        try #require(try buttons(name, in: project).first { $0.menu != nil }, "\(name) shows no ⋯")
    }

    /// What VoiceOver reads of row `name`: its sessions among its words.
    static func said(_ name: String, in project: ProjectView) -> String {
        project.list.row(name)?.view.accessibilityLabel() ?? ""
    }

    /// The mouse-down on dock's ⋯ and on its +, the pointer over them; a session count answered on
    /// `counted` (another row, or dock itself); the mouse-up: each is still the view under the
    /// pointer, in the window and lit, so AppKit's tracking ends the press as its click; + then asks
    /// for New Session in dock, and ⋯ opens dock's menu as it is now.
    @Test(arguments: ["pier", "dock"])
    func aPressOnARowsControlOutlivesACount(_ counted: String) throws {
        let (project, window) = try Self.shown(pointing: "dock")
        defer { window.orderOut(nil) }
        var acts: [ProjectView.Act] = []
        project.on = { acts.append($0) }
        let more = try Self.more("dock", in: project), plus = try #require(project.plus("dock") as? SailButton, "dock shows no +")
        var pressed: [(control: SailButton, at: NSPoint)] = []
        for control in [more, plus] {
            Hover.put(over: control, true)
            let at = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
            try #require(Hover.hit(in: window, at: at)?.isDescendant(of: control) == true, "a mouse-down on dock's \(control.title) lands elsewhere")
            pressed.append((control, at))
        }
        project.render(try Self.page(counts: [counted: 2]))
        project.layoutSubtreeIfNeeded()
        #expect(Self.said(counted, in: project).contains("2 sessions"), "\(counted)'s count is not drawn: \(Self.said(counted, in: project))")
        for (control, at) in pressed {
            #expect(control.window === window && Hover.hit(in: window, at: at)?.isDescendant(of: control) == true, "a count on \(counted) took dock's \(control.title) from under the press")
            #expect(Hover.of(control)?.inside == true, "a count on \(counted) put out dock's \(control.title) under the pointer")
        }
        #expect(more.target === MenuOpener.shared && more.action == #selector(MenuOpener.open(_:)), "dock's ⋯ opens no menu")
        let menu = try #require(more.menu), copy = try #require(menu.items.firstIndex { $0.title == "Copy Name" }, "dock's menu: \(menu.items.map(\.title))")
        menu.performActionForItem(at: copy)
        _ = plus.sendAction(plus.action, to: plus.target)
        #expect(acts.filter { if case .chose = $0 { false } else { true } } == [.copyName("dock"), .newSession("dock")], "the presses did \(acts)")
    }

    /// The mouse-down on Create in the open create row; a count on dock; the mouse-up: Create is
    /// still the view under the pointer, in the window, and asks for the create.
    @Test func aPressOnCreateOutlivesACount() throws {
        let (project, window) = try WorkspacesViewTests.project(width: 1000, key: true)
        defer { window.orderOut(nil) }
        project.render(try Self.page(creating: true))
        project.layoutSubtreeIfNeeded()
        var acts: [ProjectView.Act] = []
        project.on = { acts.append($0) }
        let create = try #require(WorkspacesViewTests.found(CreateRow.self, in: project.list).first?.create, "the create row is not drawn")
        let at = create.convert(NSPoint(x: create.bounds.midX, y: create.bounds.midY), to: nil)
        try #require(Hover.hit(in: window, at: at)?.isDescendant(of: create) == true, "a mouse-down on Create lands elsewhere")
        project.render(try Self.page(counts: ["dock": 2], creating: true))
        project.layoutSubtreeIfNeeded()
        #expect(Self.said("dock", in: project).contains("2 sessions"), "dock's count is not drawn: \(Self.said("dock", in: project))")
        #expect(create.window === window && Hover.hit(in: window, at: at)?.isDescendant(of: create) == true, "a count on dock took Create from under the press")
        _ = create.sendAction(create.action, to: create.target)
        #expect(acts == [.create], "the press did \(acts)")
    }

    /// An answer that changes one row draws that row alone, where it stands: the list is not filled
    /// again and one row is made over; every other row keeps its row view, its content, its buttons
    /// and the pointer's hover; the changed row keeps its row view and says its count.
    @Test func aCountRedrawsItsRowAloneAndTheOthersKeepTheirViewsAndHover() throws {
        let (project, window) = try Self.shown(pointing: "pier")
        defer { window.orderOut(nil) }
        let list = project.list
        let pier = try #require(list.row("pier")?.view), dock = try #require(list.row("dock")?.view)
        let pierLine = WorkspacesViewTests.found(WorkspaceLine.self, in: pier).first, pierButtons = try Self.buttons("pier", in: project)
        try #require(!pierButtons.isEmpty, "the pointer over pier shows no buttons")
        try #require(Hover.of(pier)?.inside == true, "pier is not lit under the pointer")
        let (fills, applied) = (list.fills, list.appliedRows)
        project.render(try Self.page(counts: ["dock": 2]))
        project.layoutSubtreeIfNeeded()
        #expect(list.fills == fills && list.appliedRows == applied + 1, "a count filled the list \(list.fills - fills) times and made \(list.appliedRows - applied) rows")
        #expect(list.row("pier")?.view === pier && list.row("dock")?.view === dock, "a count on dock made a row view again")
        let buttonsNow = try Self.buttons("pier", in: project)
        #expect(buttonsNow.count == pierButtons.count && zip(buttonsNow, pierButtons).allSatisfy { $0 === $1 }, "pier's buttons were made again")
        #expect(pierLine != nil && WorkspacesViewTests.found(WorkspaceLine.self, in: pier).first === pierLine, "pier's line was made again")
        #expect(Hover.of(pier)?.inside == true, "pier lost the pointer's hover to dock's count")
        #expect(Self.said("dock", in: project).contains("2 sessions"), "dock says \(Self.said("dock", in: project))")
    }

    /// A row whose buttons change is drawn with its new ones where it stands: quay stopped offers
    /// Start and Open, and dock's + is in flight while what can start in it is asked.
    @Test func aRowsNewButtonsAreDrawnWhereItStands() throws {
        let (project, window) = try Self.shown(pointing: "quay")
        defer { window.orderOut(nil) }
        let quay = try #require(project.list.row("quay")?.view)
        project.render(try Self.page(stopped: ["quay"], asking: "dock"))
        project.layoutSubtreeIfNeeded()
        let offered = try Self.buttons("quay", in: project).map(\.title)
        #expect(project.list.row("quay")?.view === quay && offered.contains("Start and Open"), "stopped quay offers \(offered)")
        project.list.point(at: "dock")
        project.layoutSubtreeIfNeeded()
        let said = (project.plus("dock") as? SailButton)?.accessibilityLabel()
        #expect(said == "\(NewSessionWords.asking), busy", "dock's + says \(said ?? "nothing")")
    }

    /// The mouse-down on pier's + in the side panel, the pointer over it; harbor listed again with
    /// pier stopped (from another Mac, say), which changes pier's own row where it stands, the last,
    /// and still offers its +; the mouse-up: the + is still the view under the pointer, in the window
    /// and lit, the row says pier is stopped, and the + asks for New Session in pier.
    @Test func aPressOnASidePanelRowsPlusOutlivesItsRowChanging() throws {
        var model = WorkspacesModel(person: WorkspacesViewTests.uday, chosen: "harbor")
        let harbor = ProjectSummary(name: "harbor", containerStatus: .known(.running), template: .known(.ready))
        let listed = model.projectsListed(.success(ProjectList(projects: [harbor], total: 1)))
        let rows = ["dock", "pier"].map { WorkspaceRow(name: $0, instance: "harbor-" + $0, state: .known(.running), owner: "uday") }
        model.listed(.success(WorkspaceList(project: "harbor", workspaces: rows)), request: try #require(listed), at: Date())
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        window.orderFront(nil)
        var asked: [String] = []
        panel.onNewSession = { asked.append(LeftPanel.id($0, $1)) }
        panel.render(model.panel)
        panel.layoutSubtreeIfNeeded()
        panel.list.point(at: "harbor/pier")
        panel.layoutSubtreeIfNeeded()
        let plus = try #require(panel.plus("harbor", "pier") as? SailButton, "pier shows no + under the pointer")
        Hover.put(over: plus, true)
        let at = plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: nil)
        try #require(Hover.hit(in: window, at: at)?.isDescendant(of: plus) == true, "a mouse-down on pier's + lands elsewhere")
        let (fills, applied) = (panel.list.fills, panel.list.appliedRows)
        let stopped = rows.map { WorkspaceRow(name: $0.name, instance: $0.instance, state: .known($0.name == "pier" ? .stopped : .running), owner: "uday") }
        model.listed(.success(WorkspaceList(project: "harbor", workspaces: stopped)), request: model.listAgain(), at: Date())
        panel.render(model.panel)
        panel.layoutSubtreeIfNeeded()
        let said = panel.list.row("harbor/pier")?.view.accessibilityLabel() ?? ""
        #expect(panel.list.fills == fills && panel.list.appliedRows == applied + 1 && said.contains("stopped"), "pier stopped made \(panel.list.appliedRows - applied) rows in \(panel.list.fills - fills) fills; pier says \(said)")
        #expect(plus.window === window && Hover.hit(in: window, at: at)?.isDescendant(of: plus) == true, "pier stopped took its + from under the press")
        #expect(Hover.of(plus)?.inside == true && !plus.isHiddenOrHasHiddenAncestor, "pier stopped put out its + under the pointer")
        _ = plus.sendAction(plus.action, to: plus.target)
        #expect(asked == ["harbor/pier"], "the press asked New Session in \(asked)")
    }

    /// A side panel's workspace row made over where it stands keeps its + and presses it into the
    /// action of the row as it is now, not the one it was made with, its square and its + in flight
    /// drawn as now; a row whose + went gives way.
    @Test func aKeptPlusActsForItsRowAsItIsNow() throws {
        let mono = try LabelFont(directory: LookTests.fonts), panel = LeftPanel(look: .light, mono: mono)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        var acts: [String] = []
        let dock = { (act: String, state: PillState, plus: String?, asking: String?) in
            SailList.Item(id: "dock", name: "dock", voice: "dock", content: {
                let cell = SidebarRowCell("dock", lead: .state(state), plus: plus, look: .light, mono: mono, onPlus: { acts.append(act) })
                cell.asking = asking
                return cell
            }(), height: 28)
        }
        let cell = { try WorkspacesViewTests.found(SidebarRowCell.self, in: #require(panel.list.row("dock")?.view)).first }
        panel.list.entries = [.item(dock("first", .running, NewSessionWords.newSession, nil))]
        panel.layoutSubtreeIfNeeded()
        let made = try #require(try cell()), plus = try #require(made.plus)
        try #require(made.square?.hollow == false, "running dock's square is hollow")
        panel.list.apply([.item(dock("now", .stopped, NewSessionWords.newSession, nil))], changed: ["dock"])
        #expect(try cell() === made && made.plus === plus && plus.window === window, "dock's row was made again around its +")
        #expect(made.square?.hollow == true, "kept dock still draws its square running")
        _ = plus.sendAction(plus.action, to: plus.target)
        #expect(acts == ["now"], "the kept + did \(acts)")
        panel.list.apply([.item(dock("asking", .stopped, NewSessionWords.newSession, NewSessionWords.asking))], changed: ["dock"])
        #expect(try cell() === made && plus.busyWord == NewSessionWords.asking, "kept dock's + says \(plus.busyWord ?? "nothing")")
        panel.list.apply([.item(dock("bare", .stopped, nil, nil))], changed: ["dock"])
        #expect(try cell().map { $0 !== made && $0.plus == nil } == true, "a row whose + went kept it")
        let local = { (act: String, quiet: Bool) in
            SailList.Item(id: "dock", name: "dock", voice: "dock", content: SidebarRowCell("dock", lead: .glyph(.folder, quiet: quiet), plus: LocalWords.newShell, look: .light, mono: mono, onPlus: { acts.append(act) }), height: 28)
        }
        panel.list.apply([.item(local("found", false))], changed: ["dock"])
        let folder = try #require(try cell())
        panel.list.apply([.item(local("closed to Sail", false))], changed: ["dock"])
        #expect(try cell() === folder && folder.plus?.window === window, "this Mac's folder row was made again around its +")
        _ = folder.plus.map { $0.sendAction($0.action, to: $0.target) }
        #expect(acts.last == "closed to Sail", "the kept + of this Mac's row did \(acts)")
        panel.list.apply([.item(local("quiet", true))], changed: ["dock"])
        #expect(try cell() !== folder, "a folder row drawn quiet kept its loud glyph")
    }

    /// A changed row whose height changed is drawn at its new height, not made over where it stood
    /// at its old one.
    @Test func aRowThatChangesHeightIsDrawnAtItsNewHeight() throws {
        let mono = try LabelFont(directory: LookTests.fonts), panel = LeftPanel(look: .light, mono: mono)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        let dock = { (height: Double) in SailList.Item(id: "dock", name: "dock", voice: "dock", content: SidebarRowCell("dock", lead: .words, look: .light, mono: mono), height: height) }
        let list = panel.list
        list.entries = [.item(dock(28))]
        panel.layoutSubtreeIfNeeded()
        let was = list.rect(ofRow: 0).height
        list.apply([.item(dock(40))], changed: ["dock"])
        panel.layoutSubtreeIfNeeded()
        let drawn = list.rect(ofRow: 0).height, wanted = list.tableView(list, heightOfRow: 0)
        #expect(drawn == wanted && drawn > was, "dock grown from \(was) pt to \(wanted) pt is drawn \(drawn) pt high")
    }

    /// The same rows drawn again in another look or at another width are drawn anew in it: names in
    /// the dark look's ink, the create row's buttons in the dark look, and narrow rows without the
    /// owner's column.
    @Test func anotherLookOrWidthDrawsEveryRowInIt() throws {
        let (project, window) = try Self.shown(pointing: "dock")
        defer { window.orderOut(nil) }
        project.render(try Self.page(creating: true))
        project.layoutSubtreeIfNeeded()
        project.look = .dark
        project.layoutSubtreeIfNeeded()
        let create = WorkspacesViewTests.found(CreateRow.self, in: project.list).first?.create
        #expect(create?.look == .dark, "the create row kept its Create in the light look")
        let ink = WorkspaceLine.name("dock", strong: false, look: .dark).attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let inks = WorkspacesViewTests.lines(project.list).map { $0.title.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor }
        #expect(inks.count == 3 && inks.allSatisfy { $0 == ink }, "the rows' names after a change of look: \(inks)")
        window.setContentSize(NSSize(width: WorkspacesViewTests.narrowestCard, height: 640))
        project.layoutSubtreeIfNeeded()
        let lines = WorkspacesViewTests.lines(project.list)
        #expect(project.narrow && lines.count == 3 && lines.allSatisfy { $0.whose == nil }, "narrow rows keep the owner's column")
    }
}
