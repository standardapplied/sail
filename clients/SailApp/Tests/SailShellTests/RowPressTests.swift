import AppKit
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
import SailTestPasskey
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

    /// harbor's page for uday: dock, pier and quay, and each of `more`, his and running unless
    /// `stopped`; each of `counts` answered with that many of his live sessions; New Session asked of
    /// `asking`; the create row open while `creating`, or `underWay` being created; `lastStarted` the
    /// harness he last started.
    static func page(
        more: [String] = [], counts: [String: Int] = [:], stopped: Set<String> = [], asking: String? = nil, creating: Bool = false, underWay: String? = nil,
        lastStarted: String? = nil
    ) throws -> WorkspacesModel.Page {
        var model = WorkspacesModel(person: WorkspacesViewTests.uday, on: .mac)
        model.lastStarted = lastStarted
        let harbor = ProjectSummary(name: "harbor", containerStatus: .known(.running), template: .known(.ready))
        let request = model.projectsListed(.success(ProjectList(projects: [harbor], total: 1))) ?? 0
        let rows = (["dock", "pier", "quay"] + more).map { WorkspaceRow(name: $0, instance: "harbor-" + $0, state: .known(stopped.contains($0) ? .stopped : .running), owner: "uday") }
        model.listed(.success(WorkspaceList(project: "harbor", workspaces: rows)), request: request, at: Date())
        if creating || underWay != nil { model.beginCreate() }
        if let underWay {
            model.type(underWay)
            _ = model.sendCreate()
        }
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
    /// still the view under the pointer, in the window, and asks for the create; the count drew
    /// dock's row alone.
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
        let applied = project.list.appliedRows
        project.render(try Self.page(counts: ["dock": 2], creating: true))
        project.layoutSubtreeIfNeeded()
        #expect(Self.said("dock", in: project).contains("2 sessions"), "dock's count is not drawn: \(Self.said("dock", in: project))")
        #expect(project.list.appliedRows == applied + 1, "a count on dock made \(project.list.appliedRows - applied) rows: the create row drawn again")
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
        var model = WorkspacesModel(person: WorkspacesViewTests.uday, on: .mac, chosen: "harbor")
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
    /// action of the row as it is now, not the one it was made with, its square, its state's words and
    /// its + in flight drawn as now, the + in the words' place; a row whose + went gives way.
    @Test func aKeptPlusActsForItsRowAsItIsNow() throws {
        let mono = try LabelFont(directory: LookTests.fonts), panel = LeftPanel(look: .light, mono: mono)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        var acts: [String] = []
        let dock = { (act: String, state: RunState, plus: String?, asking: String?) in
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
        try #require(made.square?.paint?.hollow == true && made.note?.isHidden == true, "running dock's square is filled or its state said")
        panel.list.apply([.item(dock("now", .stopped, NewSessionWords.newSession, nil))], changed: ["dock"])
        #expect(try cell() === made && made.plus === plus && plus.window === window, "dock's row was made again around its +")
        #expect(made.square?.paint?.hollow == false && made.note?.stringValue == "Stopped" && made.note?.isHidden == false, "kept dock still draws itself running")
        _ = plus.sendAction(plus.action, to: plus.target)
        #expect(acts == ["now"], "the kept + did \(acts)")
        panel.list.apply([.item(dock("asking", .stopped, NewSessionWords.newSession, NewSessionWords.asking))], changed: ["dock"])
        #expect(try cell() === made && plus.busyWord == NewSessionWords.asking, "kept dock's + says \(plus.busyWord ?? "nothing")")
        #expect(!plus.isHidden && made.note?.isHidden == true, "the + in flight does not take the place of dock's state's words")
        panel.list.apply([.item(dock("bare", .stopped, nil, nil))], changed: ["dock"])
        #expect(try cell().map { $0 !== made && $0.plus == nil } == true, "a row whose + went kept it")
        let local = { (act: String, quiet: Bool, note: String?) in
            SailList.Item(
                id: "dock", name: "dock", voice: "dock",
                content: SidebarRowCell("dock", lead: .glyph(.folder, quiet: quiet), note: note, plus: LocalWords.newShell, look: .light, mono: mono, onPlus: { acts.append(act) }), height: 28
            )
        }
        panel.list.apply([.item(local("found", false, nil))], changed: ["dock"])
        let folder = try #require(try cell())
        panel.list.apply([.item(local("closed to Sail", false, nil))], changed: ["dock"])
        #expect(try cell() === folder && folder.plus?.window === window, "this Mac's folder row was made again around its +")
        _ = folder.plus.map { $0.sendAction($0.action, to: $0.target) }
        #expect(acts.last == "closed to Sail", "the kept + of this Mac's row did \(acts)")
        panel.list.apply([.item(local("noted", false, "not shared"))], changed: ["dock"])
        #expect(try cell().map { $0 !== folder && $0.note?.stringValue == "not shared" } == true, "a folder row given a note kept the row drawn without it")
        let noted = try #require(try cell())
        panel.list.apply([.item(local("quiet", true, "not shared"))], changed: ["dock"])
        #expect(try cell() !== noted, "a folder row drawn quiet kept its loud glyph")
        let drawn: [(what: String, cell: @MainActor () -> SidebarRowCell)] = [
            ("a chevron", { SidebarRowCell("dock", lead: .glyph(.folder, quiet: false), disclosure: false, plus: LocalWords.newShell, look: .light, mono: mono) }),
            ("a template's words", { SidebarRowCell("dock", lead: .glyph(.folder, quiet: false), template: .building, plus: LocalWords.newShell, look: .light, mono: mono) }),
            ("the stale ink", {
                let cell = SidebarRowCell("dock", lead: .glyph(.folder, quiet: false), plus: LocalWords.newShell, look: .light, mono: mono)
                cell.stale = true
                return cell
            }),
        ]
        for (what, made) in drawn {
            panel.list.apply([.item(local("found", false, nil))], changed: ["dock"])
            let plain = try #require(try cell())
            panel.list.apply([.item(SailList.Item(id: "dock", name: "dock", voice: "dock", content: made(), height: 28))], changed: ["dock"])
            #expect(try cell() !== plain, "a folder row given \(what) kept the row drawn without it")
        }
    }

    /// A workspace's state or a template's in words stands at the row's trailing edge, where its +
    /// stands in its place while shown; only a note the row was given stands before the +.
    @Test func aStatesWordsGiveTheirPlaceToThePlus() throws {
        let mono = try LabelFont(directory: LookTests.fonts)
        let rows = [
            ("a stopped workspace", SidebarRowCell("dock", lead: .state(.stopped), plus: LocalWords.newShell, look: .light, mono: mono)),
            ("a template building", SidebarRowCell("demo", template: .building, plus: LocalWords.newShell, look: .light, mono: mono)),
        ]
        for (what, cell) in rows {
            cell.frame = NSRect(x: 0, y: 0, width: 220, height: TilePaint.side)
            cell.layoutSubtreeIfNeeded()
            let note = try #require(cell.note), plus = try #require(cell.plus)
            let words = note.alignmentRect(forFrame: note.frame), box = plus.alignmentRect(forFrame: plus.frame)
            #expect(!note.isHidden && plus.isHidden && abs(words.maxX - cell.bounds.maxX) < 0.5 && abs(box.maxX - cell.bounds.maxX) < 0.5,
                    "\(what): its words end at \(words.maxX), its + at \(box.maxX), in \(cell.bounds)")
            cell.asking = LocalWorkspaceView.opening
            #expect(note.isHidden && !plus.isHidden, "\(what): with its + shown its words are \(note.isHidden ? "hidden" : "shown")")
        }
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

    /// The buttons drawn in row `name`, shown or not.
    static func held(_ name: String, in project: ProjectView) throws -> [SailButton] {
        WorkspacesViewTests.found(SailButton.self, in: try #require(project.list.row(name)?.view, "no row \(name)"))
    }

    /// What each of `buttons` does when pressed, and Copy Name in the ⋯'s menu.
    static func acts(of buttons: [SailButton], in project: ProjectView) -> [ProjectView.Act] {
        var acts: [ProjectView.Act] = []
        project.on = { acts.append($0) }
        for button in buttons {
            if let menu = button.menu {
                menu.items.firstIndex { $0.title == "Copy Name" }.map(menu.performActionForItem)
            } else {
                _ = button.sendAction(button.action, to: button.target)
            }
        }
        return acts
    }

    /// The mouse-down on pier's ⋯, the pointer still there; an answer lists bay above it (another
    /// Mac's new workspace) and counts pier's sessions: pier's row moves down a row, made over where
    /// it now stands. The press is cancelled, not sent elsewhere: the pressed point is now dock's row,
    /// which never had the mouse-down, and pier's ⋯ is no longer under it, so nothing fires; pier's
    /// kept buttons, at pier's new place, act for pier; dock's act for dock alone.
    @Test func aPressOnARowThatMovesIsCancelledAndNoRowActsForAnother() throws {
        let (project, window) = try Self.shown(pointing: "pier")
        defer { window.orderOut(nil) }
        let list = project.list
        let more = try Self.more("pier", in: project), kept = try Self.held("pier", in: project)
        let at = more.convert(NSPoint(x: more.bounds.midX, y: more.bounds.midY), to: nil)
        try #require(Hover.hit(in: window, at: at)?.isDescendant(of: more) == true, "a mouse-down on pier's ⋯ lands elsewhere")
        list.pointer = { at }
        var acted: [ProjectView.Act] = []
        project.on = { acted.append($0) }
        project.render(try Self.page(more: ["bay"], counts: ["pier": 2]))
        project.layoutSubtreeIfNeeded()
        #expect(Self.said("pier", in: project).contains("2 sessions") && list.row("bay") != nil, "bay is not listed or pier's count not drawn: \(Self.said("pier", in: project))")
        let pier = try #require(list.entries.firstIndex { SailList.id($0) == "pier" }), dock = try #require(list.row("dock")?.view)
        let landed = Hover.hit(in: window, at: at)
        #expect(landed?.isDescendant(of: more) != true && landed?.isDescendant(of: dock) == true, "the pressed point lands on \(landed.map { "\(type(of: $0))" } ?? "nothing"), not dock's row")
        #expect(acted.filter { if case .chose = $0 { false } else { true } }.isEmpty, "the answer fired \(acted)")
        let now = try Self.held("pier", in: project)
        #expect(now.count == kept.count && zip(now, kept).allSatisfy { $0 === $1 } && list.row(at: list.convert(NSPoint(x: more.bounds.midX, y: more.bounds.midY), from: more)) == pier, "pier's buttons were made again or left its row")
        #expect(Self.acts(of: now, in: project) == [.open("pier"), .newSession("pier"), .copyName("pier")], "pier's kept buttons act for another row")
        #expect(Self.acts(of: try Self.held("dock", in: project), in: project) == [.open("dock"), .newSession("dock"), .copyName("dock")], "dock's buttons act for another row")
    }

    /// Rows that move under a still pointer are lit as it is over them now: bay listed above dock,
    /// under the pointer, moves dock down; bay, under the pointer now, is lit and dock is not.
    @Test func aRowShiftedFromUnderTheStillPointerGivesItsHoverToTheRowNowThere() throws {
        let (project, window) = try Self.shown(pointing: "dock")
        defer { window.orderOut(nil) }
        let list = project.list, dock = try #require(list.row("dock")?.view)
        let at = list.convert(NSPoint(x: 20, y: list.rect(ofRow: try #require(list.entries.firstIndex { SailList.id($0) == "dock" })).midY), to: nil)
        list.pointer = { at }
        project.render(try Self.page(more: ["bay"]))
        project.layoutSubtreeIfNeeded()
        let bay = try #require(list.row("bay")?.view)
        #expect(list.row("dock")?.view === dock && Hover.of(bay)?.inside == true && Hover.of(dock)?.inside == false, "bay under the pointer lit \(Hover.of(bay)?.inside == true), dock moved away lit \(Hover.of(dock)?.inside == true)")
    }

    /// An answer that changes only what dock's ⋯ menu holds (its last harness's Start again) keeps
    /// its ⋯ and gives it the new menu.
    @Test func aMenuOnlyChangeShowsInTheKeptMore() throws {
        let (project, window) = try Self.shown(pointing: "dock")
        defer { window.orderOut(nil) }
        let more = try Self.more("dock", in: project), again = NewSessionWords.quickStart("Claude Code")
        try #require(more.menu?.items.contains { $0.title == again } == false, "dock's menu holds \(again) before")
        project.render(try Self.page(lastStarted: "Claude Code"))
        project.layoutSubtreeIfNeeded()
        let titles = more.menu?.items.map(\.title) ?? []
        #expect(try Self.more("dock", in: project) === more && titles.contains(again), "dock's kept ⋯ offers \(titles)")
    }

    /// A count while a create is under way leaves the creating row as it is: its spinner, its
    /// progress line and their turns, not started again.
    @Test func aCountLeavesTheCreateUnderWayTurning() throws {
        let reduced = Motion.shared.reduced
        defer { Motion.shared.reduced = reduced }
        Motion.shared.reduced = false
        let (project, window) = try WorkspacesViewTests.project(width: 1000, key: true)
        defer { window.orderOut(nil) }
        project.render(try Self.page(underWay: "bay"))
        project.layoutSubtreeIfNeeded()
        let row = try #require(project.list.row(ProjectView.creatingID)?.view as? SailRowView, "no row for the create under way")
        let line = try #require(row.line), spinner = try #require(WorkspacesViewTests.found(Spinner.self, in: row).first)
        let grow = try #require(line.bar.animation(forKey: "grow")), turn = try #require(spinner.ring.arc.animation(forKey: SpinnerRing.turnKey))
        project.render(try Self.page(counts: ["dock": 2], underWay: "bay"))
        project.layoutSubtreeIfNeeded()
        #expect(Self.said("dock", in: project).contains("2 sessions"), "dock's count is not drawn: \(Self.said("dock", in: project))")
        #expect(project.list.row(ProjectView.creatingID)?.view === row && row.line === line && WorkspacesViewTests.found(Spinner.self, in: row).first === spinner, "the creating row's line or spinner was made again")
        #expect(line.bar.animation(forKey: "grow") === grow && spinner.ring.arc.animation(forKey: SpinnerRing.turnKey) === turn, "the creating row's line or spinner started again")
    }

    /// A name half typed, part of it selected and Create under the pointer; an answer arrives: the
    /// field keeps the keys and the selection, never given them again, and Create keeps its hover.
    @Test func anAnswerLeavesAHalfTypedNameItsKeysSelectionAndCreatesHover() async throws {
        let (view, window, _) = try await WorkspacesViewTests.listed()
        defer { window.orderOut(nil) }
        view.project.on(.newWorkspace)
        let editor = try #require(window.firstResponder as? NSTextView, "the field never took the keys")
        editor.insertText("half-name", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.selectedRange = NSRange(location: 2, length: 3)
        view.layoutSubtreeIfNeeded()
        let create = try #require(WorkspacesViewTests.found(CreateRow.self, in: view.project.list).first?.create, "the create row is not drawn")
        Hover.put(over: create, true)
        var given = 0
        window.onFirstResponder = { _ in given += 1 }
        await view.refresh()
        view.layoutSubtreeIfNeeded()
        window.onFirstResponder = { _ in }
        #expect(window.firstResponder === editor && given == 0, "the answer gave the keys \(given) times, to \(String(describing: window.firstResponder))")
        #expect(editor.selectedRange == NSRange(location: 2, length: 3) && view.project.field.field.stringValue == "half-name", "the field holds \(view.project.field.field.stringValue), \(editor.selectedRange) selected")
        #expect(create.window === window && Hover.of(create)?.inside == true, "Create lost its hover to the answer")
    }

    /// A list's row whose on-row action shows another icon, or whose list now keeps ⏎'s room, has
    /// its buttons made again: the new icon, the keycap's room.
    @Test func aRowsButtonsAreMadeAgainForAnotherIconOrTheReturnKey() throws {
        let list = SailList(rowStyle: .list, look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        list.frame = NSRect(x: 0, y: 0, width: 600, height: 200)
        window.contentView?.addSubview(list)
        let dock = { (icon: LineIcon) in
            SailList.Item(id: "dock", name: "dock", voice: "dock", content: NSTextField(labelWithString: "dock"), actions: [
                SailList.Action("Open") {}, SailList.Action("Again", icon: icon) {}, SailList.Action("Copy Name", onRow: false) {},
            ])
        }
        let buttons = { try WorkspacesViewTests.found(SailButton.self, in: #require(list.rowView(atRow: 0, makeIfNecessary: false))) }
        list.returnKeyShown = false
        list.entries = [.item(dock(.plus))]
        list.choose("dock")
        #expect(window.makeFirstResponder(list))
        list.layoutSubtreeIfNeeded()
        let open = try #require(try buttons().first { $0.title == "Open" }), bare = open.intrinsicContentSize.width
        list.returnKeyShown = true
        list.apply([.item(dock(.plus))], changed: ["dock"])
        list.layoutSubtreeIfNeeded()
        let keyed = try #require(try buttons().first { $0.title == "Open" })
        #expect(keyed.keyEquivalent == "\r" && keyed.intrinsicContentSize.width > bare, "Open keeps no room for ⏎: \(keyed.intrinsicContentSize.width) pt, \(bare) pt without")
        list.apply([.item(dock(.refresh))], changed: ["dock"])
        list.layoutSubtreeIfNeeded()
        let icons = try buttons().compactMap(\.icon)
        #expect(icons.contains(.refresh) && !icons.contains(.plus), "the row's buttons show \(icons)")
    }
}
