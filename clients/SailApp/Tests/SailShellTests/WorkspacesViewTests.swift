import AppKit
@testable import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import SailTestPasskey
import SailWorkbench
import Testing

/// The Workspaces section drawn from the server's recorded answers: the left panel and a project's
/// list, what a refresh holds (nothing), and the panel hidden under a narrow card.
///
/// One test at a time: each waits, within a bound of the clock, on the one main actor every AppKit
/// test shares, while the sweeps beside it hold that actor; on the owner's Mac on its efficiency
/// cores the suite was red in 10 of 10 runs side by side (listings never shown within 5 s) and
/// green in 3 of 3 one at a time.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct WorkspacesViewTests {
    init() {
        ExitWatch.install()
    }

    static let uday = WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "127.0.0.1")
    static let ana = WorkspacesModel.Person(handle: "ana", admin: false, confirmed: true, controlPlane: "127.0.0.1")

    static func view(
        _ transport: any Transport, width: Double = 1000, chosenLast: String? = nil, ended: Told = Told(), locals: LocalWorkspaces? = nil
    ) throws -> (WorkspacesView, KeyWindow) {
        let view = WorkspacesView(look: .light, title: try TitleFont(directory: LookTests.fonts), mono: try LabelFont(directory: LookTests.fonts), locals: try locals ?? LocalWorkspacesViewTests.locals())
        view.lastChosen = { _ in chosenLast }
        view.person = Self.uday
        view.client = SailClient(transport: transport, token: "tok", ended: ended.tell)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        return (view, window)
    }

    static func listed(_ golden: String = "workspaces-three") async throws -> (WorkspacesView, KeyWindow, RecordedServer) {
        let server = RecordedServer([try Exchange("projects"), try Exchange(golden)])
        let (view, window) = try Self.view(server)
        view.shown()
        try #require(await RunnerTabTests.until { view.text.contains("dock") }, "nothing listed: \(view.text)")
        return (view, window, server)
    }

    /// The narrowest card: the window's least 480 pt, less the rail and the card's margins.
    static let narrowestCard = 480.0 - Rail.width - 4

    /// A project view alone, `width` wide, in a window that is key when `key` says.
    static func project(width: Double, key: Bool = false) throws -> (ProjectView, NSWindow) {
        let project = ProjectView(look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        let frame = NSRect(x: 0, y: 0, width: width, height: 640)
        let window = key ? KeyWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false) : NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = project
        window.orderFront(nil)
        return (project, window)
    }

    /// The page `rows` make of harbor, listed for `person` (uday, an admin), with a folder `refused`
    /// said over it, if any.
    static func page(_ rows: [WorkspaceRow], template: TemplateState = .ready, for person: WorkspacesModel.Person = Self.uday, refused: String? = nil) -> WorkspacesModel.Page? {
        var model = WorkspacesModel(person: person, on: .mac)
        let harbor = ProjectSummary(name: "harbor", containerStatus: .known(.running), template: .known(template))
        let request = model.projectsListed(.success(ProjectList(projects: [harbor], total: 1))) ?? 0
        model.listed(.success(WorkspaceList(project: "harbor", workspaces: rows)), request: request, at: Date())
        if let refused, !model.folderRefused(refused) { return nil }
        guard case let .shown(_, .project(page)) = model.screen else { return nil }
        return page
    }

    /// The list's rows as drawn, each a workspace's line.
    static func lines(_ list: SailList) -> [WorkspaceLine] {
        list.layoutSubtreeIfNeeded()
        let rows = (0 ..< list.numberOfRows).compactMap { list.rowView(atRow: $0, makeIfNecessary: true) }
        for row in rows { row.layoutSubtreeIfNeeded() }
        return rows.flatMap { Self.found(WorkspaceLine.self, in: $0) }
    }

    static func found<Found: NSView>(_ kind: Found.Type, in view: NSView) -> [Found] {
        if let view = view as? Found { return [view] }
        return view.subviews.flatMap { Self.found(kind, in: $0) }
    }

    /// The panel lists the project chosen; the list is yours, then other people's, in words.
    @Test func theListIsSaidAsAPersonReadsIt() async throws {
        let (view, _, _) = try await Self.listed()
        #expect(view.text.contains("Workspaces\nharbor\ndock · running") && view.project.skeleton.lede.isHidden, "\(view.text)")
        #expect(view.text.contains("dock · running") && view.text.contains("pier · stopped"), "\(view.text)")
        #expect(view.panel.list.chosen == "harbor" && view.project.newWorkspace.isEnabled)
        #expect(!view.text.contains("/v1/") && !view.text.contains("sail "))
    }

    /// A listing under way (the section shown again) holds nothing: only a person's action does (#462).
    @Test func aListingUnderWayHoldsNothing() async throws {
        let exchanges = [try Exchange("projects"), try Exchange("workspaces"), try Exchange("projects"), try Exchange("workspaces")]
        let transport = Held(RecordedServer(exchanges), holding: "workspaces", after: 1)
        let (view, _) = try Self.view(transport)
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") }, "\(view.text)")
        let listing = Task { await view.refresh() }
        #expect(await RunnerTabTests.until { transport.routes.filter { $0.contains("workspaces") && !$0.hasSuffix("/sessions") }.count == 2 }, "the listing asked nothing")
        #expect(!view.busy && view.project.newWorkspace.isEnabled, "a listing under way held New Workspace")
        transport.release()
        await listing.value
        #expect(view.project.newWorkspace.isEnabled)
    }

    /// Under a 720 pt card the panel hides and the content takes the width; ⌃⌘S slides it over,
    /// casting the design system's pop shadow in either look (floating layers are shadowed); beside
    /// the content it casts none.
    @Test func aNarrowCardHidesThePanelAndShowSidebarSlidesItOver() async throws {
        let (view, window, _) = try await Self.listed()
        #expect(!view.panel.isHidden && view.panelShadow.isHidden, "the panel beside the content casts a shadow")
        window.setContentSize(NSSize(width: 700, height: 640))
        view.layoutSubtreeIfNeeded()
        #expect(view.panel.isHidden && near(view.project.frame.minX, 0))
        view.toggleSidebar(nil)
        view.layoutSubtreeIfNeeded()
        #expect(!view.panel.isHidden && near(view.project.frame.minX, 0), "the panel slides over the content")
        #expect(!view.panelShadow.isHidden && near(view.panelShadow.frame, view.panel.frame), "the panel over the content casts no shadow: \(view.panelShadow.frame)")
        #expect(view.subviews.firstIndex(of: view.panelShadow) ?? 0 < view.subviews.firstIndex(of: view.panel) ?? 0, "the shadow is drawn over the panel")
        for look in [Look.light, .dark] {
            view.look = look
            view.layoutSubtreeIfNeeded()
            let cast = view.panelShadow.cast.map { Shadowed(y: -Double($0.shadowOffset.height), blur: 2 * Double($0.shadowRadius), alpha: Double($0.shadowOpacity)) }
            let wanted = Look.Shadow.floating.layers(look).map { Shadowed(y: $0.y, blur: $0.blur, alpha: $0.color.alpha) }
            #expect(cast.count == wanted.count && zip(cast, wanted).allSatisfy { near($0.y, $1.y) && near($0.blur, $1.blur) && near($0.alpha, $1.alpha) }, "\(look.palette): \(cast)")
        }
        view.cancelOperation(nil)
        view.layoutSubtreeIfNeeded()
        #expect(view.panel.isHidden, "Escape left the panel over the content")
        view.cancelOperation(nil)
        window.setContentSize(NSSize(width: 1000, height: 640))
        view.layoutSubtreeIfNeeded()
        #expect(!view.panel.isHidden && near(view.project.frame.minX, view.panel.frame.maxX) && view.panelShadow.isHidden)
    }

    /// The section shown in `window` beside a terminal of another section, as the shell holds both.
    static func besideATerminal(_ view: WorkspacesView, in window: NSWindow) -> NSTextView {
        let frame = window.contentLayoutRect
        let shell = NSView(frame: frame), terminal = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        window.contentView = shell
        view.frame = shell.bounds
        shell.addSubview(view)
        shell.addSubview(terminal)
        return terminal
    }

    /// Two projects, harbor and demo, each with a template, and demo with no workspace.
    static let twoProjects = [
        Exchange(method: "GET", path: "/v1/projects", status: 200, body: Data("""
        {"projects": [{"name": "harbor", "container_status": "running", "template": "ready"}, {"name": "demo", "container_status": "running", "template": "ready"}], "total": 2, "schema_version": 1}
        """.utf8)),
        Exchange(method: "GET", path: "/v1/projects/demo/workspaces", status: 200, body: Data(#"{"project": "demo", "workspaces": [], "schema_version": 1}"#.utf8)),
    ]

    /// The create row drawn as it is now: no fill at all, its corner as bare as the card under it.
    static func theCreateRowIsBare(_ row: NSView, in view: WorkspacesView, _ said: String) throws {
        let paint = try #require(view.project.list.row(ProjectView.createID)?.paint)
        let image = try FilesChangeTests.drawn(row, scale: 2)
        let corner = image.colorAt(x: image.pixelsWide - 3, y: image.pixelsHigh - 3)?.alphaComponent ?? 1
        #expect(paint.fill(view.look) == nil && !paint.chosen && corner < 0.01, "\(said): the create row is \(paint), its corner \(corner) opaque")
    }

    /// Opens harbor's create row, types `name` and presses Create; the create held by `transport`.
    static func create(_ name: String, in view: WorkspacesView, _ transport: Held) async {
        view.project.on(.newWorkspace)
        view.project.field.field.stringValue = name
        view.project.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        view.project.on(.create)
        #expect(await RunnerTabTests.until { transport.routes.contains { $0.hasPrefix("POST") } }, "the create was never asked")
    }

    /// N1: a create answered while the person is elsewhere (another section shown, or typing in a
    /// terminal beside it) takes nothing from them: a create can wait up to 60 s for another. The
    /// person's own New Workspace still gives the field the keys from wherever they were.
    @Test(arguments: [true, false])
    func aCreateAnsweredWhileThePersonIsElsewhereMovesNoKeys(_ hidden: Bool) async throws {
        let exchanges = [try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("workspace-create"), try Exchange("workspaces-made")]
        let transport = Held(RecordedServer(exchanges), holding: "POST")
        let (view, window) = try Self.view(transport)
        let terminal = Self.besideATerminal(view, in: window)
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") }, "\(view.text)")
        await Self.create("new", in: view, transport)
        view.isHidden = hidden
        #expect(window.makeFirstResponder(terminal))
        transport.release()
        #expect(await RunnerTabTests.until { !view.busy && !view.text.contains("creating") }, "\(view.text)")
        #expect(window.firstResponder === terminal, "the create's answer took the keys from the terminal (section hidden: \(hidden))")
        guard !hidden else { return }
        view.project.on(.newWorkspace)
        #expect(view.project.fieldHasKeys, "New Workspace, the person's own action, left the field without the keys")
    }

    /// N1: a refusal for a project the person has left keeps no claim on the keys: the person
    /// arrowing in the panel keeps them there, then and on coming back to the refused project.
    @Test func aRefusalInAProjectLeftKeepsNoClaimOnTheKeys() async throws {
        let exchanges = Self.twoProjects + [try Exchange("workspaces-three"), try Exchange("refusal-conflict-workspace-exists")]
        let transport = Held(RecordedServer(exchanges), holding: "POST")
        let (view, window) = try Self.view(transport)
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") }, "\(view.text)")
        await Self.create("dock", in: view, transport)
        view.panel.list.choose("demo")
        #expect(await RunnerTabTests.until { view.text.hasPrefix("Workspaces\ndemo\n") }, "\(view.text)")
        #expect(window.makeFirstResponder(view.panel.list))
        transport.release()
        #expect(await RunnerTabTests.until { !view.busy }, "the create never ended")
        #expect(window.firstResponder === view.panel.list, "harbor's refusal took the keys from the panel while demo is shown")
        view.panel.list.choose("harbor")
        #expect(await RunnerTabTests.until { view.text.contains("exists already") }, "\(view.text)")
        #expect(window.firstResponder === view.panel.list, "coming back to harbor, its old refusal pulled the keys out of the panel")
    }

    /// N1, n9: a create sent by someone signed in before is dropped when its answer comes, though
    /// the new person is shown the same project: it claims no keys and lists nothing for them.
    @Test func aCreateFromBeforeASignInAsSomeoneElseIsDropped() async throws {
        let exchanges = [try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("workspace-create"), try Exchange("workspaces-made")]
        let transport = Held(RecordedServer(exchanges), holding: "POST")
        let (view, window) = try Self.view(transport)
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") }, "\(view.text)")
        await Self.create("new", in: view, transport)
        view.person = Self.ana
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") }, "harbor never listed for ana: \(view.text)")
        let lists = transport.routes.filter { $0.hasPrefix("GET /v1/projects/harbor") && !$0.hasSuffix("/sessions") }.count
        transport.release()
        #expect(await RunnerTabTests.until { !view.busy }, "the create never ended")
        #expect(window.firstResponder !== view.project.list, "the earlier person's create gave the list the keys")
        #expect(transport.routes.filter { $0.hasPrefix("GET /v1/projects/harbor") && !$0.hasSuffix("/sessions") }.count == lists, "the earlier person's create listed harbor again")
    }

    /// n4: a narrow row keeps who may open it, as the note at its end cut short, never dropped.
    @Test func aNarrowRowKeepsWhoMayOpenIt() throws {
        let page = try #require(Self.page([WorkspaceRow(name: "dock", instance: "harbor-dock", state: .known(.running), owner: "uday")], for: Self.ana))
        let (project, window) = try Self.project(width: Self.narrowestCard)
        defer { window.orderOut(nil) }
        project.render(page)
        let notes = project.list.entries.compactMap { entry -> String? in
            guard case let .item(item) = entry else { return nil }
            return item.note
        }
        #expect(notes == ["Only uday or an admin opens it"], "\(notes)")
    }

    /// ⌘N reaches New Workspace from `holder`, what holds the keys: the holder passes it on, and an
    /// enabled New Workspace in view holds it as its key equivalent, which AppKit's walk of the
    /// window's views presses. Pressing it here would run AppKit's own click, which no unit test runs.
    static func commandNReachesNewWorkspace(from holder: NSResponder?, in project: ProjectView) throws -> Bool {
        let passed = try !(holder?.performKeyEquivalent(with: NewSessionPanelTests.key(45, "n", .command)) ?? true)
        let held = [project.newWorkspace, project.newWorkspaceIcon].contains {
            !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled && $0.keyEquivalent == "n" && $0.keyEquivalentModifierMask == .command
        }
        return passed && held
    }

    /// What the foot's keys say, the count aside.
    static func footSays(_ project: ProjectView) -> [String] {
        Self.found(NSTextField.self, in: project.skeleton.foot).filter { $0 !== project.skeleton.count }.map(\.stringValue)
    }

    /// Row `name`'s first action, its Open.
    static func firstAction(_ project: ProjectView, _ name: String) -> SailButton? {
        project.list.layoutSubtreeIfNeeded()
        guard let row = project.list.row(name)?.view else { return nil }
        row.layoutSubtreeIfNeeded()
        return Self.found(SailButton.self, in: row).first
    }

    /// `button` is laid out at its own size, its key's room included or not as it has a key.
    static func laidOut(_ button: SailButton) -> Bool {
        abs(Double(button.alignmentRect(forFrame: button.frame).width - button.intrinsicContentSize.width)) < 0.5
    }

    /// Row `name`'s Open names ⏎, its key, after its label.
    static func openNamesReturn(_ project: ProjectView, _ name: String) -> Bool {
        guard let row = project.list.row(name)?.view else { return false }
        return Self.found(SailButton.self, in: row).contains { $0.title == "Open" && $0.namesKey && $0.keyEquivalent == "\r" }
    }

    /// The foot names a key only while it works, the list holding the keys: none with no row
    /// chosen; on a chosen row of the person's own Return (which opens it, starting it first when
    /// stopped), ⌥⌘T and ⌘N; on someone else's no Return, which presses nothing there; ⌘N only while
    /// a workspace can be made; none again once no row is. Another window taking key status takes
    /// every key: the foot, the row's Open and List Again (after its label and in its tooltip) name
    /// none until the window is key again. The chosen row's Open keeps its key, and so its key's
    /// room, while the list is the window's first responder; a row not chosen has no key on its
    /// Open, which keeps no room and is centred.
    @Test func theFootNamesAKeyOnlyWhileItWorks() throws {
        let rows = [
            WorkspaceRow(name: "dock", instance: "harbor-dock", state: .known(.running), owner: "uday"),
            WorkspaceRow(name: "pier", instance: "harbor-pier", state: .known(.stopped), owner: "uday"),
        ]
        let (project, shown) = try Self.project(width: 1000, key: true)
        let window = try #require(shown as? KeyWindow)
        defer { window.orderOut(nil) }
        project.render(try #require(Self.page(rows)))
        try #require(window.makeFirstResponder(project.list) && project.list.holdsKeys)
        #expect(project.list.chosen == nil && Self.footSays(project).isEmpty, "with no row chosen the foot says \(Self.footSays(project))")
        let tall = project.skeleton.foot.fittingSize.height
        project.list.choose("dock")
        #expect(Self.footSays(project) == ["Open", "New Session", "New"])
        #expect(Self.openNamesReturn(project, "dock") && project.listAgain.namesKey && project.listAgain.tooltip?.chip.showsHint == true)
        #expect(project.skeleton.foot.fittingSize.height == tall, "the keys coming moved the list")
        let dockOpen = try #require(Self.firstAction(project, "dock")), pierOpen = try #require(Self.firstAction(project, "pier"))
        let (_, pierLabel, pierHint) = pierOpen.arrangement()
        #expect(pierOpen.keyEquivalent.isEmpty && pierHint == nil, "\(pierOpen.title) on pier, not chosen, has a key or keeps its room")
        #expect(abs(Double(pierLabel.midX - pierOpen.bounds.midX)) <= 1, "\(pierOpen.title) on pier is not centred: its label \(pierLabel) in \(pierOpen.bounds)")
        #expect(Self.laidOut(dockOpen) && Self.laidOut(pierOpen), "a row's Open was not laid out again as its key came: dock \(dockOpen.frame), pier \(pierOpen.frame)")
        let openWidth = dockOpen.frame.width
        window.key = false
        #expect(Self.footSays(project).isEmpty, "with another window key the foot says \(Self.footSays(project))")
        #expect(Self.firstAction(project, "dock") === dockOpen && dockOpen.keyEquivalent == "\r" && dockOpen.arrangement().hint != nil && dockOpen.frame.width == openWidth,
                "dock's Open gave up its key or its key's room in a window that is not key")
        #expect(!Self.openNamesReturn(project, "dock") && !project.listAgain.namesKey && project.listAgain.tooltip?.chip.showsHint == false, "with another window key a row or a button names its key")
        #expect(window.firstResponder === project.list && project.skeleton.foot.fittingSize.height == tall)
        window.key = true
        #expect(Self.footSays(project) == ["Open", "New Session", "New"] && Self.openNamesReturn(project, "dock") && project.listAgain.tooltip?.chip.showsHint == true, "the window key again, the keys are not named: \(Self.footSays(project))")
        project.list.choose("pier")
        #expect(Self.footSays(project) == ["Open", "New Session", "New"], "Return starts and opens pier")
        let left = try #require(Self.firstAction(project, "dock")), chosen = try #require(Self.firstAction(project, "pier"))
        #expect(left.keyEquivalent.isEmpty && Self.laidOut(left) && chosen.keyEquivalent == "\r" && Self.laidOut(chosen), "an Open was not laid out again as its key went or came: dock \(left.frame), pier \(chosen.frame)")
        project.list.deselectAll(nil)
        #expect(Self.footSays(project).isEmpty, "with the row let go the foot says \(Self.footSays(project))")
        #expect(project.skeleton.foot.fittingSize.height == tall, "the keys going moved the list")

        let building = try #require(Self.page(rows, template: .building))
        project.render(building)
        project.list.choose("dock")
        #expect(Self.footSays(project) == ["Open", "New Session"], "⌘N is named while no workspace can be made")
        project.render(try #require(Self.page(rows, for: Self.ana)))
        project.list.choose("dock")
        #expect(Self.footSays(project) == ["New Session", "New"], "Return is named on a row it presses nothing on")
        let heights = project.skeleton.foot.constraints.filter { $0.firstItem === project.skeleton.foot && $0.firstAttribute == .height }
        #expect(heights.count == 1, "the foot drawn again holds \(heights.count) heights")
    }

    /// The list's own keys, ⏎ and ⌥⌘T, are named only while it holds the keys: with the projects
    /// list holding them (a click on the project already chosen keeps the row chosen) the foot names
    /// ⌘N alone, which reaches New Workspace from there; given back, all three again.
    @Test func theFootNamesTheListsKeysOnlyWhileItHoldsThem() async throws {
        let (view, window, _) = try await Self.listed()
        defer { window.orderOut(nil) }
        view.project.list.choose("dock")
        try #require(window.makeFirstResponder(view.project.list))
        #expect(Self.footSays(view.project) == ["Open", "New Session", "New"])
        try #require(window.makeFirstResponder(view.panel.list))
        #expect(view.project.list.chosen == "dock" && Self.footSays(view.project) == ["New"], "with the projects list holding the keys the foot says \(Self.footSays(view.project))")
        try #require(window.makeFirstResponder(view.project.list))
        #expect(Self.footSays(view.project) == ["Open", "New Session", "New"], "the keys given back, the foot says \(Self.footSays(view.project))")
        try #require(window.makeFirstResponder(view.panel.list))
        #expect(try Self.commandNReachesNewWorkspace(from: window.firstResponder, in: view.project), "⌘N, named, does not reach New Workspace")
    }

    private struct Shadowed {
        let y: Double, blur: Double, alpha: Double
    }

    /// Someone else's row names its owner; the person's own rows leave that column empty, at its
    /// 104 pt, so the columns still line up.
    @Test func anOwnerIsShownOnlyOnSomeoneElsesRow() async throws {
        let (view, _, _) = try await Self.listed()
        view.layoutSubtreeIfNeeded()
        let lines = Self.lines(view.project.list)
        #expect(lines.map(\.title.stringValue) == ["dock", "pier", "quay"])
        for line in lines {
            let whose = try #require(line.whose)
            let words = Self.found(NSTextField.self, in: whose).map(\.stringValue)
            #expect(abs(Double(whose.frame.width) - WorkspaceLine.ownerColumn) < 0.5, "\(line.title.stringValue): the owner's column is \(whose.frame.width) pt")
            #expect(words == (line.title.stringValue == "quay" ? ["ana"] : []), "\(line.title.stringValue)'s owner cell says \(words)")
            #expect(line.ownerTip?.shows != true, "\(line.title.stringValue): a handle shown in full says itself again on hover")
        }
    }

    /// The rows as the frames draw them, at every width they are drawn: the narrowest card, the
    /// least width drawn wide, and the drive's (a 1024 pt window). With a short name and the longest
    /// the server allows (63), each row's line runs to its actions column, its state sits where the
    /// column puts it (the same x on every row: after the name column wide, at the line's end
    /// narrow), a name is cut short before the state, never under it, and nothing wraps; narrow, a row
    /// drops its owner's column and says whose it is in its place.
    @Test func theRowsKeepTheirColumnsAtEveryWidth() throws {
        let long = String(repeating: "w", count: 63), handle = String(repeating: "k", count: 63)
        let page = try #require(Self.page([
            WorkspaceRow(name: "dock", instance: "harbor-dock", state: .known(.running), owner: "uday"),
            WorkspaceRow(name: long, instance: "harbor-" + long, state: .known(.error), owner: "uday"),
            WorkspaceRow(name: "x" + long.dropFirst(), instance: "harbor-x", state: .known(.stopped), owner: handle),
        ]))
        let drive = 1024.0 - Rail.width - 4 - LeftPanel.width.standard
        for (width, narrow) in [(Self.narrowestCard, true), (ProjectView.wide, false), (drive, false)] {
            let (project, window) = try Self.project(width: width)
            defer { window.orderOut(nil) }
            project.render(page)
            project.layoutSubtreeIfNeeded()
            #expect(project.narrow == narrow, "\(width) pt is drawn \(project.narrow ? "narrow" : "wide")")
            let lines = Self.lines(project.list)
            #expect(lines.count == 3, "\(width) pt: \(lines.count) rows drawn")
            var states: [NSRect] = []
            for line in lines {
                let cell = try #require(line.superview)
                let stated = line.stated.map { cell.convert($0.alignmentRect(forFrame: $0.frame), from: $0.superview) }
                #expect((stated == nil) == (line.title.stringValue == "dock"), "\(width) pt: \(line.title.stringValue.prefix(12)) says \(line.stated.map { "\($0)" } ?? "no state")")
                let state = stated ?? NSRect(x: line.frame.maxX, y: 0, width: 0, height: 0)
                let reach = Double(cell.bounds.width) - RowStyle.list.trailing - (narrow ? project.narrowActionsColumn : ProjectView.actionsColumn)
                #expect(near(line.frame.maxX, reach), "\(width) pt: \(line.title.stringValue.prefix(12))'s line ends at \(line.frame.maxX), not at its actions column \(reach)")
                for label in [line.title, line.place] {
                    let words = cell.convert(label.alignmentRect(forFrame: label.frame), from: label.superview)
                    #expect(words.maxX <= state.minX + 0.5 && words.width > 0, "\(width) pt: \(label.stringValue.prefix(12))… ends at \(words.maxX), the state starts at \(state.minX)")
                }
                #expect(line.place.frame.height <= line.title.frame.height + 0.5, "\(width) pt: \(line.place.stringValue.prefix(12)) wraps")
                #expect(state.maxX <= line.frame.maxX + 0.5, "\(width) pt: the state runs past its line")
                #expect((line.whose == nil) == narrow)
                if let whose = line.whose, let label = Self.found(NSTextField.self, in: whose).first {
                    let end = whose.convert(label.alignmentRect(forFrame: label.frame), from: label.superview).maxX
                    #expect(end <= whose.bounds.maxX + 0.5 && label.frame.height <= line.title.frame.height + 0.5, "\(width) pt: the owner runs to \(end) in its \(whose.bounds.width) pt column")
                }
                if stated != nil { states.append(state) }
            }
            let edges = states.map { narrow ? $0.maxX : $0.minX }
            #expect(edges.count == 2 && edges.allSatisfy { near($0, edges[0]) }, "\(width) pt: the states' \(narrow ? "ends" : "starts") are \(edges)")
            if narrow { #expect(lines.map(\.place.stringValue) == ["harbor-dock", "harbor-" + long, handle + "'s"]) }
        }
    }

    /// Narrow, a row still runs to its end: its state sits there whatever the name's length, as the
    /// narrow frame draws it, not just after the name.
    @Test func narrowRowsPutTheirStateAtTheirEnd() throws {
        let page = try #require(Self.page([
            WorkspaceRow(name: "dock", instance: "harbor-dock", state: .known(.stopped), owner: "uday"),
            WorkspaceRow(name: "lighthouse-keeper", instance: "harbor-lighthouse-keeper", state: .known(.stopped), owner: "uday"),
        ]))
        let (project, window) = try Self.project(width: Self.narrowestCard)
        defer { window.orderOut(nil) }
        project.render(page)
        project.layoutSubtreeIfNeeded()
        let ends = try Self.lines(project.list).map { line in
            let cell = try #require(line.superview), stated = try #require(line.stated)
            return Double(cell.convert(stated.alignmentRect(forFrame: stated.frame), from: stated.superview).maxX)
        }
        #expect(ends.count == 2 && abs(ends[0] - ends[1]) < 0.5, "the states end at \(ends)")
        for line in Self.lines(project.list) {
            #expect(line.place.frame.height <= line.title.frame.height, "\(line.place.stringValue) wraps to \(line.place.frame.height) pt")
        }
    }

    /// A row says its state in the kit's words only when it is not running, as the page's Proposed
    /// frame draws it: nothing for a running workspace; "Stopped" and "Paused" in the tertiary ink,
    /// "Error" in crimson, in either look, wide and narrow; the words alone in their column, no
    /// frame, fill or square around them.
    @Test func aRowSaysItsStateOnlyWhenItIsNotRunning() throws {
        let page = try #require(Self.page([
            WorkspaceRow(name: "dock", instance: "harbor-dock", state: .known(.running), owner: "uday"),
            WorkspaceRow(name: "pier", instance: "harbor-pier", state: .known(.stopped), owner: "uday"),
            WorkspaceRow(name: "quay", instance: "harbor-quay", state: .known(.error), owner: "uday"),
            WorkspaceRow(name: "tide", instance: "harbor-tide", state: .known(.frozen), owner: "uday"),
        ]))
        for (width, look) in [(ProjectView.wide, Look.light), (ProjectView.wide, .dark), (Self.narrowestCard, .dark)] {
            let (project, window) = try Self.project(width: width)
            defer { window.orderOut(nil) }
            project.look = look
            project.render(page)
            project.layoutSubtreeIfNeeded()
            let lines = Self.lines(project.list), named = "\(look.palette) \(width) pt"
            let said = lines.map { ($0.stated as? NSTextField)?.stringValue }
            #expect(said == [nil, "Stopped", "Error", "Paused"], "\(named): \(said)")
            for line in lines {
                guard let words = line.stated as? NSTextField else { continue }
                let ink = words.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                #expect(ink == NSColor(words.stringValue == "Error" ? Tint(look.error) : look.textTertiary), "\(named): \(words.stringValue) is drawn in \(String(describing: ink))")
                #expect(!words.isBordered && !words.drawsBackground && words.layer?.borderWidth ?? 0 == 0, "\(named): \(words.stringValue) is framed")
            }
            let columns = project.narrow ? lines.map { $0.arrangedSubviews.count } : lines.map { $0.arrangedSubviews[1].subviews.count }
            #expect(columns == (project.narrow ? [1, 2, 2, 2] : [0, 1, 1, 1]), "\(named): the state columns hold \(columns) views")
        }
    }

    /// The line under the title is one line at every width: a folder of 240 characters takes all
    /// the room the buttons leave, less the design's 20 pt, cut at its tail with the folder's full
    /// path as its tooltip, at 1276 and 1024 pt windows and at the narrowest card.
    @Test func theLedeIsOneLineWhereItFits() throws {
        let name = String(String(repeating: "~/workspace/the-one-upstairs/", count: 9).prefix(240))
        try #require(name.count == 240)
        let deep = LocalWorkspace(path: "/Users/ud/deep", name: "deep", shownPath: name, isHome: false, presence: .found)
        let font = NSFont.interface(.label), line = Double(NSLayoutManager().defaultLineHeight(for: font))
        for width in [1276.0 - Rail.width - 4 - LeftPanel.width.standard, 1024 - Rail.width - 4 - LeftPanel.width.standard, Self.narrowestCard] {
            let (local, shown) = try Self.local(width: width, Self.shells, workspace: deep)
            defer { shown.orderOut(nil) }
            let skeleton = local.skeleton, lede = skeleton.lede, words = skeleton.words.frame, buttons = skeleton.buttons.frame
            let cut = (lede.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.lineBreakMode
            #expect(!lede.isHidden && cut == .byTruncatingTail && lede.maximumNumberOfLines == 1 && lede.tip == deep.path, "\(width) pt: cut \(String(describing: cut)), tip \(lede.tip ?? "none")")
            #expect(abs(Double(lede.frame.height) - line) < line / 2, "\(width) pt: the line is \(lede.frame.height) pt high in \(words.width) pt, not one line")
            #expect(Double(lede.attributedStringValue.size().width) > Double(words.width), "\(width) pt: the name fits whole in \(words.width) pt")
            #expect(abs(Double(buttons.minX - words.maxX) - PageColumn.headGap) < 0.5, "\(width) pt: the words end \(buttons.minX - words.maxX) pt before the buttons")
        }
        let (local, shown) = try Self.local(width: Self.narrowestCard, Self.shells)
        defer { shown.orderOut(nil) }
        #expect(local.narrow && local.newShell.isHidden && !local.newShellIcon.isHidden)
    }

    /// A refused name keeps its box at 250 pt with the refusal under it across the column, and
    /// "Show dock or choose another name." on a line under that; Cancel and Create stay level with
    /// the box at the row's end, clear of both lines. The open row is the design's 89 pt with its
    /// field 12 pt under the hairline. The field holds the keys when it opens, when the refusal
    /// comes back, after a redraw (the app made active again), and as typing takes the refusal away.
    /// The open row is the field alone on the bare card, never the chosen tile, refused or not.
    @Test func aRefusalSaysWhatToDoUnderTheField() async throws {
        let server = RecordedServer([try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("refusal-conflict-workspace-exists")])
        let (view, _) = try Self.view(server, width: 1000)
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") })
        view.project.on(.newWorkspace)
        let typing = try #require(view.window?.firstResponder as? NSTextView, "New Workspace left the field without the keys")
        #expect(typing.delegate === view.project.field.field)
        typing.insertText("dock", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.project.field.field.stringValue == "dock")
        view.project.list.layoutSubtreeIfNeeded()
        let open = try #require(view.project.list.rowView(atRow: 1, makeIfNecessary: true))
        open.layoutSubtreeIfNeeded()
        let openRow = try #require(Self.found(CreateRow.self, in: open).first)
        try Self.theCreateRowIsBare(open, in: view, "open")
        #expect(openRow.create.namesKey, "Create does not name ⏎ while Return in its field creates")
        #expect(view.window?.makeFirstResponder(view.project.list) == true && !openRow.create.namesKey, "Create names ⏎ while Return goes to the list")
        view.project.focusField()
        #expect(openRow.create.namesKey, "Create does not name ⏎ once its field has the keys again")
        let box = open.convert(openRow.field.alignmentRect(forFrame: openRow.field.frame), from: openRow)
        #expect(near(open.frame.height, 89) && near(box.minY, 1 + CreateRow.padding), "the open row is \(open.frame.height) pt, its field at \(box.minY)")
        view.project.on(.create)
        #expect(await RunnerTabTests.until { view.text.contains("exists already") }, "\(view.text)")
        #expect(view.project.fieldHasKeys, "the refusal came back to a field without the keys")
        await view.refresh()
        #expect(view.project.fieldHasKeys, "the projects asked again (the app made active) took the keys from the field")
        view.layoutSubtreeIfNeeded()
        view.project.list.layoutSubtreeIfNeeded()
        let row = try #require(view.project.list.rowView(atRow: 1, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let create = try #require(Self.found(CreateRow.self, in: row).first)
        try Self.theCreateRowIsBare(row, in: view, "refused")
        let showLine = try #require(create.showLine)
        let words = Self.found(NSTextField.self, in: showLine).map(\.stringValue) + Self.found(NSButton.self, in: showLine).map(\.title)
        #expect(Set(words) == ["or choose another name.", "Show dock"], "\(words)")
        let field = create.field.alignmentRect(forFrame: create.field.frame), line = showLine.frame
        let buttons = create.buttons.alignmentRect(forFrame: create.buttons.frame)
        let fieldBox = create.convert(create.field.box, from: create.field)
        #expect(fieldBox.width <= CreateRow.box + 0.5 && near(field.width, min(CreateRow.column, create.bounds.width)), "the box is \(fieldBox.width) pt, the field's lines \(field.width) pt in a \(create.bounds.width) pt row")
        #expect(line.minY >= field.maxY + CreateRow.below - 0.5 && abs(Double(line.minX - field.minX)) < 0.5, "the show line is at \(line), the field \(field)")
        #expect(buttons.minX >= fieldBox.maxX + CreateRow.gap - 0.5, "Cancel starts at \(buttons.minX), the box ends at \(fieldBox.maxX)")
        #expect(buttons.maxY <= line.minY + 0.5 || buttons.minX >= line.maxX + CreateRow.gap - 0.5, "the show line runs under Cancel and Create: \(line), the buttons \(buttons)")
        #expect(buttons.maxY <= field.minY + create.field.size.height + 0.5, "the buttons hang below the box")
        #expect(Double(row.frame.height) >= 1 + Double(line.maxY) - 0.5, "the row (\(row.frame.height) pt) is shorter than its words")
        let show = try #require(Self.found(NSButton.self, in: showLine).first)
        let middle = create.superview?.convert(NSPoint(x: show.bounds.midX, y: show.bounds.midY), from: show) ?? .zero
        #expect(create.hitTest(middle) === show, "a click on Show dock's middle reaches \(String(describing: create.hitTest(middle))), not the button")
        view.project.on(.show("dock"))
        #expect(view.project.list.chosen == "dock")
        let again = try #require(view.window?.firstResponder as? NSTextView, "Show dock took the keys from the field")
        again.insertText("s", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.project.field.field.stringValue == "docks")
        #expect(!view.text.contains("exists already"), "the refusal stayed once the name changed")
        let editor = view.window?.firstResponder as? NSTextView
        #expect(editor?.delegate === view.project.field.field && editor?.selectedRange() == NSRange(location: 5, length: 0), "the name field lost the keys as its refusal went")
    }

    /// The create row's field takes the keys back on a click, after a row of the list had them: its
    /// name is kept and typing goes on.
    @Test func aClickBackInTheCreateFieldTakesTheKeys() async throws {
        let server = RecordedServer([try Exchange("projects"), try Exchange("workspaces-three")])
        let (view, _) = try Self.view(server, width: 1000)
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") })
        view.project.on(.newWorkspace)
        let typing = try #require(view.window?.firstResponder as? NSTextView, "New Workspace left the field without the keys")
        typing.insertText("pi", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.window?.makeFirstResponder(view.project.list)
        #expect(!view.project.fieldHasKeys && view.project.field.field.stringValue == "pi")
        try FilesChangeTests.click(view.project.field.field)
        let again = try #require(view.window?.firstResponder as? NSTextView, "a click in the field did not give it the keys")
        again.insertText("er", replacementRange: again.selectedRange())
        #expect(view.project.fieldHasKeys && view.project.field.field.stringValue == "pier", "the field holds \(view.project.field.field.stringValue) after a click and two keys")
    }

    /// A press on a row's name is the list's, which chooses the row: only a field that can be typed
    /// in takes a press in a row.
    @Test func aPressOnARowsNameIsTheLists() async throws {
        let server = RecordedServer([try Exchange("projects"), try Exchange("workspaces-three")])
        let (view, _) = try Self.view(server, width: 1000)
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") })
        let list = view.project.list
        view.layoutSubtreeIfNeeded()
        (0 ..< list.numberOfRows).forEach { _ = list.view(atColumn: 0, row: $0, makeIfNecessary: true) }
        let name = try #require(Self.found(WorkspaceLine.self, in: list).first?.title, "no workspace's row is drawn")
        let hit = view.window?.contentView?.superview?.hitTest(name.convert(NSPoint(x: name.bounds.midX, y: name.bounds.midY), to: nil))
        #expect(hit === list, "a press on a row's name lands on \(hit.map { String(describing: type(of: $0)) } ?? "nothing"), not the list")
    }

    /// A create under way is the row it will be, as the approved frame draws it: its name over its
    /// instance, Creating, "about 3 s" and a spinner shown at its end, a 2 pt line along its
    /// foot; no field. New Workspace says why it waits; the created row then takes its place.
    @Test func aCreateUnderWayIsTheRowItWillBe() async throws {
        let exchanges = [try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("workspace-create"), try Exchange("workspaces-made")]
        let transport = Held(RecordedServer(exchanges), holding: "workspaces", after: 1)
        let (view, _) = try Self.view(transport)
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") }, "\(view.text)")
        view.project.on(.newWorkspace)
        view.project.field.field.stringValue = "new"
        view.project.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        view.project.on(.create)
        #expect(await RunnerTabTests.until { transport.routes.filter { $0.contains("workspaces") && !$0.hasSuffix("/sessions") }.count == 2 }, "the create was never asked")
        #expect(view.text.contains("new · creating"), "\(view.text)")
        view.layoutSubtreeIfNeeded()
        let row = try #require(view.project.list.rowView(atRow: 1, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let line = try #require(Self.found(WorkspaceLine.self, in: row).first)
        #expect(line.title.stringValue == "new" && line.place.stringValue == "harbor-new" && (line.stated as? NSTextField)?.stringValue == "Creating")
        #expect(Self.found(SailTextField.self, in: row).isEmpty, "the field is still drawn while the create is under way")
        let spinner = try #require(Self.found(Spinner.self, in: row).first)
        let note = try #require(Self.found(NSTextField.self, in: row).first { $0.stringValue == "about 3 s" })
        #expect(!spinner.isHiddenOrHasHiddenAncestor && !note.isHiddenOrHasHiddenAncestor, "the row's end is hidden")
        let stated = try #require(line.stated), state = row.convert(stated.bounds, from: stated), end = row.convert(note.bounds, from: note)
        #expect(end.minX > state.maxX && row.convert(spinner.bounds, from: spinner).minX > end.maxX, "about 3 s and the spinner are not after Creating")
        let foot = try #require(row.subviews.first { String(describing: type(of: $0)) == "ProgressLine" }, "no line along the row's foot")
        #expect(near(foot.frame.height, 2) && near(foot.frame.maxY, row.bounds.height) && near(foot.frame.width, row.bounds.width), "the line is at \(foot.frame)")
        #expect(!view.project.newWorkspace.isEnabled && view.project.newWorkspace.why == "The runner creates one workspace at a time")
        transport.release()
        #expect(await RunnerTabTests.until { !view.text.contains("creating") }, "\(view.text)")
        #expect(view.project.newWorkspace.isEnabled && view.project.newWorkspace.why == nil)
        #expect(await RunnerTabTests.until { view.window?.firstResponder === view.project.list }, "after the create the list does not hold the keys, so ⏎ opens nothing")
    }

    /// Check Again on a project with no template asks for the projects again, where its template's
    /// state is said, not only for its workspaces.
    @Test func checkAgainAsksForTheProjects() async throws {
        let server = RecordedServer([try Exchange("projects"), try Exchange("workspaces-three")])
        let (view, _) = try Self.view(server)
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") })
        let before = await server.requests.filter { $0.route == "GET /v1/projects" }.count
        view.project.on(.checkAgain)
        await view.refresh()
        let after = await server.requests.filter { $0.route == "GET /v1/projects" }.count
        #expect(after >= before + 2, "Check Again asked the projects \(after - before) times, counting the refresh's own")
    }

    /// The longest handle the server allows (63) in the owner column: cut short inside its column,
    /// on one line, in full on hover.
    @Test func longHandlesStayInTheirColumn() throws {
        let handle = String(repeating: "k", count: 63)
        let page = try #require(Self.page([WorkspaceRow(name: "quay", instance: "harbor-quay", state: .known(.running), owner: handle)]))
        let drive = 1024.0 - Rail.width - 4 - LeftPanel.width.standard
        for width in [ProjectView.wide, drive] {
            let (project, window) = try Self.project(width: width)
            defer { window.orderOut(nil) }
            project.render(page)
            project.layoutSubtreeIfNeeded()
            let line = try #require(Self.lines(project.list).first)
            let whose = try #require(line.whose)
            let label = try #require(Self.found(NSTextField.self, in: whose).first)
            let end = whose.convert(label.alignmentRect(forFrame: label.frame), from: label.superview).maxX
            #expect(end <= whose.bounds.maxX + 0.5 && label.frame.height < 2 * 16, "\(width) pt: the handle ends at \(end) in a \(whose.bounds.width) pt column")
            #expect(line.ownerTip?.text == handle && line.ownerTip?.shows == true, "\(width) pt: the cut handle is not said in full on hover")
        }
    }

    /// New Workspace off in a project with no template says why, through the library's tooltip.
    @Test func newWorkspaceSaysWhyItIsOff() throws {
        let page = try #require(Self.page([], template: .missing))
        let (project, window) = try Self.project(width: 900)
        defer { window.orderOut(nil) }
        project.render(page)
        #expect(!project.newWorkspace.isEnabled && project.newWorkspace.why == "harbor has no template yet")
        #expect(project.newWorkspace.tooltip?.text == "harbor has no template yet" && project.newWorkspace.tooltip?.shows == true)
    }

    /// The card goes down to the narrowest the window allows (416 pt) whatever the section shows: no
    /// width it would like (its card's 440 pt, a centred empty state's) holds the window wider.
    @Test func theNarrowestCardIsReachedWhateverIsShown() async throws {
        let (view, window, _) = try await Self.listed()
        var none = WorkspacesModel(person: Self.uday, on: .mac)
        none.projectsListed(.success(ProjectList(projects: [], total: 0)))
        guard case let .shown(_, .noProjects(empty)) = none.screen else { Issue.record("no empty state: \(none.screen)"); return }
        let shown: [(String, () -> Void)] = [
            ("a list", {}), ("no project", { view.project.renderEmpty(empty) }), ("loading", { view.project.renderLoading() }),
            ("the card", { view.signedOut() }),
        ]
        for (what, show) in shown {
            show()
            window.setContentSize(NSSize(width: 1000, height: 640))
            view.layoutSubtreeIfNeeded()
            window.setContentSize(NSSize(width: Self.narrowestCard, height: 640))
            view.layoutSubtreeIfNeeded()
            #expect(abs(Double(view.frame.width) - Self.narrowestCard) < 0.5, "with \(what) shown the card stays \(view.frame.width) pt")
        }
        view.panel.resize(to: LeftPanel.width.most)
        view.project.renderLoading()
        window.setContentSize(NSSize(width: 740, height: 640))
        view.layoutSubtreeIfNeeded()
        #expect(near(view.frame.width, 740), "the loading bars held the card at \(view.frame.width) pt beside the widest panel")
    }

    /// The light look's colours that the dark look does not share: any of them left on a view after
    /// the change is a view that kept the light look.
    static let lightOnly: [NSColor] = {
        let dark = Dictionary(uniqueKeysWithValues: Mirror(reflecting: Look.dark).children.compactMap { child in child.label.map { ($0, child.value) } })
        return Mirror(reflecting: Look.light).children.compactMap { child -> NSColor? in
            guard let label = child.label, let light = Self.tint(child.value), let other = dark[label].flatMap({ Self.tint($0) }), light != other else { return nil }
            return NSColor(light)
        }
    }()

    /// A colour token's tint: a tint, or an sRGB colour (the type a tint is made of) at full opacity.
    nonisolated static func tint(_ value: Any) -> Tint? {
        func cast<Wanted>(_ value: Any, like _: Wanted) -> Wanted? {
            value as? Wanted
        }
        return (value as? Tint) ?? cast(value, like: Tint(0).rgb).map { Tint($0) }
    }

    /// A hidden section paints nothing however many looks are switched under it (`PaintWhenShown`);
    /// shown, it paints once, in the look now, everywhere.
    @Test func aLookSwitchedWhileHiddenIsTakenOnShowing() async throws {
        let (view, _, _) = try await Self.listed()
        let paints = view.lookPaints
        view.isHidden = true
        for look in [Look.dark, .light, .dark] {
            view.look = look
        }
        #expect(view.lookPaints == paints && view.project.look == .light, "a hidden section painted \(view.lookPaints - paints) times for looks nobody saw")
        view.isHidden = false
        #expect(view.lookPaints == paints + 1, "shown, the section painted \(view.lookPaints - paints) times, not once")
        #expect(view.project.look == .dark && view.panel.look == .dark && Self.keptLight(under: view).isEmpty)
    }

    /// Everything `view` shows that still carries the light look: under it, and in its window's
    /// attached sheet and child windows (a tooltip up), each of which floats over it.
    static func keptLightAnywhere(_ view: NSView) -> [String] {
        let floating = ([view.window?.attachedSheet].compactMap { $0 } + (view.window?.childWindows ?? [])).compactMap(\.contentView)
        return keptLight(under: view) + floating.flatMap { keptLight(under: $0).map { "a floating window: \($0)" } }
    }

    /// Every view shown under `root` that still carries the light look: a stored look that is not
    /// the dark one (anywhere in its class chain), words in a light-only colour, or a light ground.
    static func keptLight(under root: NSView) -> [String] {
        var kept: [String] = []
        func walk(_ view: NSView) {
            guard !view.isHidden else { return }
            var mirror: Mirror? = Mirror(reflecting: view)
            while let current = mirror {
                for child in current.children where (child.value as? Look).map({ $0 != .dark }) == true {
                    kept.append("\(type(of: view)).\(child.label ?? "look")")
                }
                mirror = current.superclassMirror
            }
            if let label = view as? NSTextField {
                let words = label.attributedStringValue
                var colours = [label.textColor].compactMap { $0 }
                words.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: words.length)) { value, _, _ in
                    if let colour = value as? NSColor { colours.append(colour) }
                }
                if !words.string.isEmpty, colours.contains(where: { colour in Self.lightOnly.contains(colour) }) {
                    kept.append("the words \"\(words.string.prefix(24))\"")
                }
            }
            if let ground = view.layer?.backgroundColor, Self.lightOnly.contains(where: { $0.cgColor == ground }) {
                kept.append("\(type(of: view))'s ground")
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        walk(root)
        return kept
    }

    /// The pages a project's view can draw, each from the model: listed, a row chosen, the create row
    /// open, refused, under way, a stale list under its banner, no workspaces, no template, loading,
    /// no project, and narrow.
    static func scenes(_ project: ProjectView) -> [(String, () -> Void)] {
        let rows = [
            WorkspaceRow(name: "dock", instance: "harbor-dock", state: .known(.running), owner: "uday"),
            WorkspaceRow(name: "pier", instance: "harbor-pier", state: .known(.stopped), owner: "uday"),
            WorkspaceRow(name: "quay", instance: "harbor-quay", state: .known(.running), owner: "ana"),
        ]
        func model(_ steps: (inout WorkspacesModel) -> Void = { _ in }) -> WorkspacesModel.Page? {
            var model = WorkspacesModel(person: Self.uday, on: .mac)
            let harbor = ProjectSummary(name: "harbor", containerStatus: .known(.running), template: .known(.ready))
            let request = model.projectsListed(.success(ProjectList(projects: [harbor], total: 1))) ?? 0
            model.listed(.success(WorkspaceList(project: "harbor", workspaces: rows)), request: request, at: Date())
            steps(&model)
            guard case let .shown(_, .project(page)) = model.screen else { return nil }
            return page
        }
        let pages: [(String, WorkspacesModel.Page?)] = [
            ("listed", model { $0.chooseRow("dock") }),
            ("the create row", model { $0.beginCreate() }),
            ("refused", model { model in
                model.beginCreate()
                model.type("dock")
                _ = model.sendCreate()
                _ = model.created(.failure(.unreachable("lost")), project: "harbor")
            }),
            ("under way", model { model in
                model.beginCreate()
                model.type("new")
                _ = model.sendCreate()
            }),
            ("stale", model { model in
                let again = model.listAgain()
                model.listed(.failure(.unreachable("lost")), request: again, at: Date())
            }),
            ("no workspaces", Self.page([])),
            ("no template", Self.page([], template: .missing)),
        ]
        var none = WorkspacesModel(person: Self.uday, on: .mac)
        none.projectsListed(.success(ProjectList(projects: [], total: 0)))
        var scenes: [(String, () -> Void)] = pages.map { name, page in (name, { if let page { project.render(page) } }) }
        scenes.append(("loading", { project.renderLoading() }))
        if case let .shown(_, .noProjects(empty)) = none.screen { scenes.append(("no project", { project.renderEmpty(empty) })) }
        return scenes
    }

    /// A change of look reaches every view the project's view can show, found by walking the view
    /// tree in each of its pages, wide and narrow: drawn in the light look, then changed to the dark.
    @Test func aChangeOfLookReachesEveryViewTheProjectShows() throws {
        for width in [900.0, Self.narrowestCard] {
            let (project, window) = try Self.project(width: width)
            defer { window.orderOut(nil) }
            for (name, show) in Self.scenes(project) {
                project.look = .light
                show()
                project.layoutSubtreeIfNeeded()
                project.look = .dark
                project.layoutSubtreeIfNeeded()
                project.list.layoutSubtreeIfNeeded()
                for row in 0 ..< project.list.numberOfRows {
                    project.list.rowView(atRow: row, makeIfNecessary: true)?.layoutSubtreeIfNeeded()
                }
                let kept = Self.keptLight(under: project)
                #expect(kept.isEmpty, "\(width) pt, \(name): kept the light look: \(kept)")
            }
        }
    }

    /// The section's own states keep no light either: the panel and a list, loading, and the card
    /// signed out and out of reach.
    @Test func aChangeOfLookReachesTheWholeSection() async throws {
        let (listed, _, _) = try await Self.listed()
        let (loading, _) = try Self.view(Held(RecordedServer([try Exchange("projects")]), holding: "projects"))
        loading.shown()
        let (unreached, _) = try Self.view(RecordedServer([]))
        unreached.shown()
        #expect(await RunnerTabTests.until { unreached.text.contains("reach") }, "\(unreached.text)")
        let (signedOut, _) = try Self.view(RecordedServer([]))
        signedOut.signedOut()
        let (asking, askingWindow) = try Self.view(RecordedServer([try Exchange("projects"), try Exchange("workspaces-three"), try Exchange("workspace-sessions")]))
        asking.shown()
        #expect(await RunnerTabTests.until { asking.text.contains("dock") }, "\(asking.text)")
        asking.project.on(.delete("dock"))
        #expect(await RunnerTabTests.until { askingWindow.attachedSheet != nil }, "Delete asked nothing")
        for (name, view) in [("listed", listed), ("loading", loading), ("out of reach", unreached), ("signed out", signedOut), ("a sheet asking", asking)] {
            view.look = .dark
            view.layoutSubtreeIfNeeded()
            let kept = Self.keptLightAnywhere(view)
            #expect(kept.isEmpty, "\(name): kept the light look: \(kept)")
        }
    }

    /// A failed refresh draws the control plane's names in the secondary ink, as the stale frame
    /// does, and leaves this Mac's workspaces, its tiles and its chosen row's bar as they are.
    @Test func aStalePanelSaysItsNamesInTheSecondaryInk() throws {
        var model = WorkspacesModel(person: Self.uday, on: .mac)
        model.projectsListed(.success(ProjectList(projects: [ProjectSummary(name: "harbor", containerStatus: .known(.running), template: .known(.ready))], total: 1)))
        let asked = model.askingProjects()
        model.projectsListed(.failure(.unreachable("lost")), request: asked)
        guard case let .shown(stale, _) = model.screen else { Issue.record("\(model.screen)"); return }
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: LeftPanel.width.standard, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        panel.local = ("Uday’s MacBook Pro", try LocalWorkspacesViewTests.locals().all)
        panel.render(stale)
        panel.layoutSubtreeIfNeeded()
        let ink = { (index: Int) throws -> NSColor? in
            let row = try #require(panel.list.rowView(atRow: index, makeIfNecessary: true))
            row.layoutSubtreeIfNeeded()
            let cell = try #require(Self.found(SidebarRowCell.self, in: row).first)
            let name = try #require(Self.found(NSTextField.self, in: cell).first)
            return name.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        }
        #expect(try ink(3) == NSColor(Look.light.textSecondary), "harbor, the control plane's, is not in the secondary ink")
        #expect(try ink(1) == NSColor(Look.light.text), "Home, listed on this Mac, is drawn stale")
        #expect(panel.list.alphaValue == 1, "the panel is dimmed whole, its tiles and bar too")
    }

    /// The panel's edge drags it between 200 and 360 pt.
    @Test func thePanelIsResizedWithinItsBounds() throws {
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        panel.resize(to: 500)
        #expect(panel.widthConstraint.constant == 360)
        panel.resize(to: 120)
        #expect(panel.widthConstraint.constant == 200)
        panel.resize(to: 260)
        #expect(panel.widthConstraint.constant == 260)
    }

    // MARK: This Mac's workspaces

    static let sail = LocalWorkspace(path: "/Users/ud/workspace/sail", name: "sail", shownPath: "~/workspace/sail", isHome: false, presence: .found)
    static let shells = [
        LocalSession(pane: PaneID(1), title: "sail", ended: nil),
        LocalSession(pane: PaneID(2), title: "sail 2", ended: "Ended 11:02 · exit 3"),
    ]

    /// A list's entries as a line each: a head's title, count and icon; an item's id and actions.
    static func said(_ entries: [SailList.Entry]) -> [String] {
        entries.map { entry in
            switch entry {
            case let .head(title, count, icon, _, _): "head \(title) \(count.map { "\($0)" } ?? "-") \(icon?.rawValue ?? "-")"
            case let .item(item): "item \(item.id) \(item.actions.map { "\($0.title)\($0.onRow ? "" : " in ⋯")\($0.key.isEmpty ? "" : " ⌘\($0.key)")" })"
            }
        }
    }

    /// The item at `index` of `entries`, nil for a head or none.
    static func item(_ entries: [SailList.Entry], _ index: Int) -> SailList.Item? {
        guard entries.indices.contains(index), case let .item(item) = entries[index] else { return nil }
        return item
    }

    /// A workspace's page alone, `width` wide, drawing `sessions` of `workspace`, its list holding
    /// the keys in a key window.
    static func local(width: Double, _ sessions: [LocalSession], workspace: LocalWorkspace = Self.sail) throws -> (LocalWorkspaceView, NSWindow) {
        let (local, window) = try LocalWorkspacesViewTests.page(width: width)
        local.render(LocalWorkspaceView.Shown(workspace: workspace, terminals: .listed(sessions)))
        window.makeFirstResponder(local.list)
        local.layoutSubtreeIfNeeded()
        return (local, window)
    }

    /// Choosing Home shows its page with its terminals and asks the control plane nothing: the next
    /// listing asks the projects and the project chosen there, and no request names This Mac, this
    /// Mac's name or its host, or a folder of it; Home stays shown. Its lede says Your home folder in
    /// words, its tooltip and Copy Path the folder whole.
    @Test func homesPageAsksTheControlPlaneNothing() async throws {
        let server = RecordedServer([try Exchange("projects"), try Exchange("workspaces-three")])
        let transport = Held(server, holding: "nothing is held")
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try Self.view(transport, locals: locals)
        defer { window.orderOut(nil) }
        view.macName = { "Uday’s MacBook Pro" }
        view.shown()
        try #require(await RunnerTabTests.until { view.text.contains("dock") }, "nothing listed: \(view.text)")
        var shown = 0
        view.onLocalShown = { shown += 1 }
        view.terminals = { _ in .listed([LocalSession(pane: PaneID(1), title: "Home", ended: nil), LocalSession(pane: PaneID(2), title: "Home 2", ended: "Ended 11:02 · exit 3")]) }
        let before = transport.routes.count
        view.panel.onChoose(locals.home)
        let lines = ["Workspaces", "Home", "Your home folder", "Shell · Running", "Shell 2 · Ended 11:02 · exit 3"]
        #expect(view.text == lines.joined(separator: "\n") && view.project.isHidden && !view.local.isHidden && shown > 0, "\(view.text)")
        let lede = view.local.skeleton.lede, font = lede.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(lede.stringValue == "Your home folder" && lede.tip == locals.home && font == NSFont.interface(.label), "Home's lede says \(lede.stringValue) in \(String(describing: font)), its tooltip \(lede.tip ?? "none")")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)"))
        view.copied = pasteboard
        try LocalWorkspacesViewTests.pick("Copy Path", in: view.local.more.menu)
        #expect(pasteboard.string(forType: .string) == locals.home, "Home's Copy Path copied \(pasteboard.string(forType: .string) ?? "nothing")")
        await view.refresh()
        let asked = { transport.routes.dropFirst(before).filter { !$0.hasSuffix("/sessions") } }
        #expect(await RunnerTabTests.until { asked().last == "GET /v1/projects/harbor/workspaces" }, "harbor was not listed again: \(asked())")
        #expect(asked() == ["GET /v1/projects", "GET /v1/projects/harbor/workspaces"], "choosing Home asked \(asked())")
        let requests = await server.requests, names = [WorkbenchView.hostName, "Uday’s MacBook Pro", locals.home].filter { !$0.isEmpty }
        let named = requests.filter { request in
            [request.path, String(decoding: request.body ?? Data(), as: UTF8.self)].contains { sent in
                (["This Mac", "This%20Mac", "This+Mac"] + names).contains { sent.contains($0) }
            }
        }
        #expect(named.isEmpty, "requests named this Mac: \(named.map(\.path))")
        #expect(view.text.hasPrefix("Workspaces\nHome\n") && view.panel.list.chosen == locals.home, "\(view.text)")
    }

    /// A workspace's rows are its terminals as the workbench tells them, a row each: Open, and in
    /// its ⋯ only End Session (⌘W); a terminal gone leaves the list at once; with none open, the
    /// empty state says "No shells open" with New Shell, its one action, which asks for a shell there.
    @Test func aWorkspacesRowsAreItsTerminalsNow() async throws {
        let locals = try LocalWorkspacesViewTests.locals(["sail"])
        try await LocalWorkspacesViewTests.add(["sail"], to: locals)
        let (view, window) = try await LocalWorkspacesViewTests.view(locals)
        defer { window.orderOut(nil) }
        let sail = locals.home + "/sail"
        #expect(["sail", "sail 3", "api", "sail mini", "sailing"].map { LocalWords.row($0, in: "sail") } == ["Shell", "Shell 3", "api", "sail mini", "sailing"])
        var listed = Self.shells
        view.terminals = { _ in .listed(listed) }
        view.panel.onChoose(sail)
        let row = { (id: String) in "item \(id) [\"Open\", \"End Session in ⋯ ⌘w\"]" }
        #expect(Self.said(view.local.list.entries) == ["head Shells 2 -", row("1"), row("2")])
        var acts: [LocalWorkspaceView.Act] = []
        view.onLocal = { acts.append($0) }
        let second = try #require(Self.item(view.local.list.entries, 2), "no second row")
        second.actions.forEach { $0.run() }
        #expect(acts == [.open(PaneID(2)), .end(PaneID(2))])
        listed = [Self.shells[0]]
        view.localsChanged()
        #expect(Self.said(view.local.list.entries) == ["head Shells 1 -", row("1")] && Self.found(EmptyState.self, in: view.local).isEmpty)
        listed = []
        view.localsChanged()
        view.layoutSubtreeIfNeeded()
        let empty = try #require(Self.found(EmptyState.self, in: view.local).first, "no empty state")
        let words = Self.found(NSTextField.self, in: empty).map(\.stringValue)
        #expect(words == ["No shells open", ""] && empty.actions.map(\.title) == ["New Shell"], "\(words)")
        #expect(view.local.list.window == nil && view.text.hasSuffix("\nNo shells open"), "\(view.text)")
        try NewSessionPanelTests.press(empty.actions.first)
        #expect(await RunnerTabTests.until { acts.last == .newShell(sail) }, "New Shell asked \(acts)")
    }

    /// In its rows' place the page says only what it knows: nothing while the terminals are being
    /// listed, that they could not be listed in a banner as a project's page says it, and "No shells
    /// open" only once they are listed and none is.
    @Test func aWorkspaceSaysOnlyWhatItKnowsOfItsTerminals() async throws {
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try await LocalWorkspacesViewTests.view(locals)
        defer { window.orderOut(nil) }
        var terminals = LocalWorkspaceView.Terminals.listing
        view.terminals = { _ in terminals }
        view.panel.onChoose(locals.home)
        let banners = { Self.found(Banner.self, in: view.local) }, empties = { Self.found(EmptyState.self, in: view.local) }
        #expect(banners().isEmpty && empties().isEmpty && view.local.list.window == nil, "\(view.text)")
        #expect(!view.text.contains(LocalWords.noShells) && !view.text.contains(LocalWorkspaceView.unlisted), "\(view.text)")
        terminals = .unlisted(.init(words: LocalWorkspaceView.unlisted))
        view.localsChanged()
        #expect(banners().count == 1 && empties().isEmpty && view.text.hasSuffix("\nCouldn’t list this Mac’s shells"), "\(view.text)")
        terminals = .listed([])
        view.localsChanged()
        #expect(banners().isEmpty && empties().count == 1 && view.text.hasSuffix("\n" + LocalWords.noShells), "\(view.text)")
    }

    /// A workspace's page follows the window from its least width back to a wide one: the window
    /// keeps the size it is given, and the page, wide again, stands inside the section.
    @Test func aWorkspacesPageFollowsTheWindowBackFromItsLeast() async throws {
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try await LocalWorkspacesViewTests.view(locals)
        defer { window.orderOut(nil) }
        view.terminals = { _ in .listed(Self.shells) }
        view.panel.onChoose(locals.home)
        let wide = window.frame
        window.setFrame(NSRect(x: wide.minX, y: wide.maxY - 600, width: 420, height: 600), display: true)
        window.layoutIfNeeded()
        #expect(view.local.narrow, "the page is not narrow at \(view.local.frame.width) pt")
        window.setFrame(wide, display: true)
        window.layoutIfNeeded()
        #expect(near(window.frame, wide), "the window is \(window.frame), given \(wide)")
        #expect(!view.local.narrow && view.local.frame.minX >= -0.5 && view.local.frame.maxX <= view.bounds.maxX + 0.5, "the page \(view.local.frame) in \(view.bounds)")
    }

    /// Every page of Workspaces is built from the one skeleton and takes the room it is given: each
    /// page (every view of the section but its panel, the panel's shadow and its card) is drawn in a
    /// ``PageColumn``, and at the drive's width, the owner's 1276 pt window and a wider one, a
    /// project's page and a workspace of this Mac's put their head and their content across the
    /// page, its padding each side, the workspace's head exactly where a project's is, its ⋯ ending
    /// where New Workspace ends. Account alone is a column at most 720 pt wide, centred.
    @Test func aWorkspacesPageTakesTheWidthAndAccountIsACentredColumn() async throws {
        for window in [1024.0, 1276, 1600] {
            let width = window - Rail.width - 4
            let server = RecordedServer([try Exchange("projects"), try Exchange("workspaces-three")])
            let locals = try LocalWorkspacesViewTests.locals()
            let (view, shown) = try Self.view(server, width: width, locals: locals)
            defer { shown.orderOut(nil) }
            view.shown()
            try #require(await RunnerTabTests.until { view.text.contains("dock") }, "nothing listed: \(view.text)")
            let pages = view.subviews.filter { ![view.panel, view.panelShadow, view.card].contains($0) }
            #expect(pages.count == 2 && pages.allSatisfy { page in page.subviews.contains { $0 is PageColumn } }, "\(window) pt: pages \(pages.map { type(of: $0) })")
            view.layoutSubtreeIfNeeded()
            let project = try Self.inColumn(view.project.skeleton, head: view.project.skeleton.title, content: view.project.list, window: window)
            view.terminals = { _ in .listed(Self.shells) }
            view.panel.onChoose(locals.home)
            view.layoutSubtreeIfNeeded()
            let local = try Self.inColumn(view.local.skeleton, head: view.local.skeleton.title, content: view.local.list, window: window)
            let sameColumn = near(local.content.minX, project.content.minX) && near(local.content.minY, project.content.minY) && near(local.content.width, project.content.width)
            #expect(near(local.head.origin, project.head.origin) && sameColumn, "\(window) pt: Home's head \(local.head) over \(local.content), a project's \(project.head) over \(project.content)")
            let at = { (part: NSView) in view.convert(part.alignmentRect(forFrame: part.frame), from: part.superview).maxX }
            #expect(near(at(view.local.more), at(view.project.newWorkspace)), "\(window) pt: ⋯ ends at \(at(view.local.more)), New Workspace at \(at(view.project.newWorkspace))")
            let (account, accountWindow) = try await AccountPaneTests.signedIn(try Desk(AccountPaneTests.goldens), width: width)
            defer { accountWindow.orderOut(nil) }
            let room = Double(account.scroll.contentSize.width), wide = min(720, room - 2 * PageColumn.padding.sides), x = (room - wide) / 2
            #expect(near(account.disc.frame.minX, x) && near(account.planeFrame.frame.minX, x) && near(account.planeFrame.frame.width, wide), "\(window) pt: Account's column \(account.planeFrame.frame), wanted at \(x) wide \(wide)")
        }
    }

    /// Where `head` and `content` stand in their page's skeleton, each across the page, its padding
    /// each side.
    static func inColumn(_ page: PageColumn, head: NSView, content: NSView, window: Double) throws -> (head: NSRect, content: NSRect) {
        let column = (x: PageColumn.padding.sides, width: Double(page.bounds.width) - 2 * PageColumn.padding.sides)
        let frame = try #require(content.enclosingScrollView?.superview ?? content.superview)
        let drawn = (head: page.convert(head.alignmentRect(forFrame: head.frame), from: head.superview), content: page.convert(frame.frame, from: frame.superview))
        #expect(near(drawn.head.minX, column.x) && near(drawn.head.minY, PageColumn.padding.top), "\(window) pt: \(type(of: page.superview))'s head at \(drawn.head.origin), the column at \(column.x)")
        #expect(near(drawn.content.minX, column.x) && near(drawn.content.width, column.width), "\(window) pt: \(type(of: page.superview))'s content \(drawn.content), the column \(column)")
        return drawn
    }

    /// `list`'s row `id` chosen: its line, its row, and the boxes of the actions it shows, in the row.
    static func chosen(_ id: String, in list: SailList) throws -> (line: WorkspaceLine, row: NSView, actions: [NSRect]) {
        list.choose(id)
        list.layoutSubtreeIfNeeded()
        let index = try #require(list.entries.indices.first { Self.item(list.entries, $0)?.id == id }, "no row \(id)")
        let view = try #require(list.rowView(atRow: index, makeIfNecessary: true))
        view.layoutSubtreeIfNeeded()
        let line = try #require(Self.found(WorkspaceLine.self, in: view).first, "row \(id) holds no line")
        let row = try #require(line.superview)
        let shown = Self.found(SailButton.self, in: row).filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(!shown.isEmpty, "row \(id) chosen shows no actions")
        return (line, row, shown.map { row.convert($0.alignmentRect(forFrame: $0.frame), from: $0.superview) })
    }

    /// The box of `view` in `row`.
    static func box(_ view: NSView, in row: NSView) -> NSRect {
        row.convert(view.alignmentRect(forFrame: view.frame), from: view.superview)
    }

    /// A workspace's rows at the drive's width (a 1024 pt window) and at the narrowest card, the
    /// widest ending the app says ("Ended 12:59 PM · exit 255", its own words for the time) arriving
    /// among running ones: every row's words are drawn whole, the states stand at one x, where they
    /// stood before the ending (the column is set for it up front), and the chosen row's words stand
    /// the design system's 8 pt clear of its actions.
    @Test func aWorkspacesRowsAreWholeAndClearOfTheirActions() throws {
        let noon = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0)).addingTimeInterval((12 * 60 + 59) * 60)
        let sessions = Self.shells + [LocalSession(pane: PaneID(3), title: "sail 3", ended: WorkbenchView.said(.ended("exited(255)"), at: noon))]
        let drive = 1024.0 - Rail.width - 4 - LeftPanel.width.standard
        for (width, narrow) in [(drive, false), (Self.narrowestCard, true)] {
            let (local, window) = try Self.local(width: width, Self.shells)
            defer { window.orderOut(nil) }
            let before = try Self.shells.map { try Self.chosen("\($0.pane.value)", in: local.list) }.map { Self.box($0.line.title, in: $0.row) }
            local.render(LocalWorkspaceView.Shown(workspace: Self.sail, terminals: .listed(sessions)))
            local.layoutSubtreeIfNeeded()
            #expect(local.narrow == narrow, "\(width) pt is drawn \(local.narrow ? "narrow" : "wide")")
            let after = try Self.shells.map { try Self.chosen("\($0.pane.value)", in: local.list) }.map { Self.box($0.line.title, in: $0.row) }
            #expect(after == before, "\(width) pt: the running rows' names moved from \(before) to \(after) as a shell ended")
            #expect(local.text.last == "Shell 3 · " + LocalWords.state(ended: sessions.last?.ended), "\(local.text)")
            var states: [NSRect] = []
            for session in sessions {
                let (line, row, actions) = try Self.chosen("\(session.pane.value)", in: local.list)
                let stated = try #require(line.arrangedSubviews.dropFirst().first, "\(session.title) states nothing")
                for label in [line.title] + Self.found(NSTextField.self, in: stated) {
                    #expect(label.intrinsicContentSize.width <= label.frame.width + 0.5, "\(width) pt: \"\(label.stringValue)\" needs \(label.intrinsicContentSize.width) pt and is drawn in \(label.frame.width)")
                }
                let state = Self.box(stated, in: row), words = Self.found(NSTextField.self, in: stated).map { Self.box($0, in: row).maxX }.max() ?? state.maxX
                let actionsStart = actions.map(\.minX).min() ?? 0
                #expect(actionsStart - words >= Look.Space.s - 0.5, "\(width) pt: \(session.title)'s words end at \(words), its actions start at \(actionsStart)")
                states.append(state)
            }
            let edges = states.map { narrow ? $0.maxX : $0.minX }
            #expect(edges.allSatisfy { near($0, edges[0]) }, "\(width) pt: the states' \(narrow ? "ends" : "starts") are \(edges)")
        }
    }

    /// An ending in the host's own words, longer than the column set up front, is cut at its end
    /// inside the column, its square and words starting where every other row's do, and is said in
    /// full on hover; a whole state has no tooltip.
    @Test func aLongEndingIsCutInTheStatesColumn() throws {
        let long = WorkbenchView.said(.hostRestarted, at: Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0)).addingTimeInterval((12 * 60 + 7) * 60))
        let sessions = Self.shells + [LocalSession(pane: PaneID(3), title: "sail 3", ended: long)]
        let (local, window) = try Self.local(width: 1024.0 - Rail.width - 4 - LeftPanel.width.standard, sessions)
        defer { window.orderOut(nil) }
        let column = LocalWorkspaceView.stateColumn(look: local.look)
        var starts: [Double] = []
        for session in sessions {
            let (line, row, _) = try Self.chosen("\(session.pane.value)", in: local.list)
            let stated = try #require(line.arrangedSubviews.dropFirst().first, "\(session.title) states nothing")
            let label = try #require(Self.found(NSTextField.self, in: stated).first)
            let tip = try #require(line.saidTip)
            let state = Self.box(stated, in: row)
            starts.append(state.minX)
            #expect(state.width <= column + 0.5, "\(session.title)'s state is \(state.width) pt in a \(column) pt column")
            let cut = session.ended == long
            #expect(tip.text == LocalWords.state(ended: session.ended) && tip.shows == cut && (label.frame.width < label.intrinsicContentSize.width) == cut, "\(session.title): cut \(label.frame.width) of \(label.intrinsicContentSize.width), tooltip shows \(tip.shows)")
        }
        #expect(starts.allSatisfy { abs($0 - starts[0]) < 0.5 }, "the states start at \(starts)")
    }

    /// A narrow workspace row's state stands the design system's 8 pt clear of its widest actions,
    /// Start and Open, + and ⋯, as the narrow frame's row sets its columns 8 pt apart.
    @Test func aNarrowRowsStateStandsClearOfItsActions() throws {
        let page = try #require(Self.page([WorkspaceRow(name: "pier", instance: "harbor-pier", state: .known(.stopped), owner: "uday")]))
        let (project, window) = try Self.project(width: Self.narrowestCard, key: true)
        defer { window.orderOut(nil) }
        project.render(page)
        window.makeFirstResponder(project.list)
        project.layoutSubtreeIfNeeded()
        let (line, row, actions) = try Self.chosen("pier", in: project.list)
        let state = Self.box(try #require(line.stated), in: row), actionsStart = actions.map(\.minX).min() ?? 0
        #expect(project.narrow && actions.count == 3, "\(actions.count) actions shown")
        #expect(actionsStart - state.maxX >= Look.Space.s - 0.5, "the state ends at \(state.maxX), the actions start at \(actionsStart)")
    }

    /// Right to left, a row of a workspace's is its left-to-right self mirrored: the row places its
    /// line and actions by arithmetic and the line orders its columns by its direction, so the
    /// actions stand at the row's left, then the state, and the title at the right, each as wide as
    /// left to right.
    @Test func aWorkspacesRowIsMirroredRightToLeft() throws {
        let drive = 1024.0 - Rail.width - 4 - LeftPanel.width.standard
        func tree(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(tree)
        }
        var placed: [[NSRect]] = []
        var width = 0.0
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let (local, window) = try Self.local(width: drive, Self.shells)
            defer { window.orderOut(nil) }
            let (line, row, _) = try Self.chosen("2", in: local.list)
            for view in tree(row) {
                view.userInterfaceLayoutDirection = direction
                view.needsLayout = true
            }
            row.layoutSubtreeIfNeeded()
            let words = try #require(line.title.superview), state = try #require(line.arrangedSubviews.dropFirst().first)
            let actions = Self.found(SailButton.self, in: row).filter { !$0.isHiddenOrHasHiddenAncestor }
            placed.append([line, words, state].map { Self.box($0, in: row) } + actions.map { Self.box($0, in: row) })
            width = Double(row.bounds.width)
        }
        let (ltr, rtl) = (placed[0], placed[1])
        #expect(ltr.count == 5 && rtl.count == ltr.count, "\(ltr.count) parts left to right, \(rtl.count) right to left")
        for (left, right) in zip(ltr, rtl) {
            #expect(near(right.minX, width - left.maxX) && near(right.width, left.width), "\(left) left to right stands at \(right) right to left in a \(width) pt row")
        }
    }

    /// A project's foot never says its head's count again: nothing while the list is listed, only
    /// how long ago it was listed while it is stale; a workspace of this Mac's foot says nothing either.
    @Test func theFootSaysOnlyHowLongAgoAStaleListWasListed() throws {
        let (project, window) = try Self.project(width: 900)
        defer { window.orderOut(nil) }
        let scenes = Dictionary(uniqueKeysWithValues: Self.scenes(project))
        let listed = try #require(scenes["listed"]), stale = try #require(scenes["stale"])
        listed()
        #expect(project.skeleton.count.stringValue.isEmpty, "a listed page's foot says \(project.skeleton.count.stringValue)")
        #expect(project.listScroll?.superview?.alphaValue == 1)
        stale()
        #expect(project.listScroll?.superview?.alphaValue == CGFloat(Look.dim), "a stale list is drawn at \(project.listScroll?.superview?.alphaValue ?? -1)")
        #expect(project.skeleton.count.stringValue.hasPrefix("listed "), "a stale page's foot says \(project.skeleton.count.stringValue)")
        let (local, shown) = try Self.local(width: 900, Self.shells)
        defer { shown.orderOut(nil) }
        #expect(local.skeleton.count.stringValue.isEmpty, "a workspace's foot says \(local.skeleton.count.stringValue)")
    }

    /// The keys under a workspace's rows show only while a row is chosen in the list holding the
    /// keys, told again as the keys leave it and come back, and kept with the chosen row across a
    /// change of look; New Shell holds ⌘T and asks for a shell, its one act (⌘T itself reaching it
    /// is the drive's `m-command-t`).
    @Test func aWorkspacesKeysShowOnlyWhileARowIsChosen() async throws {
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try await LocalWorkspacesViewTests.view(locals)
        defer { window.orderOut(nil) }
        view.terminals = { _ in .listed(Self.shells) }
        view.panel.onChoose(locals.home)
        let foot = view.local.skeleton
        let said = { Self.found(NSTextField.self, in: foot.foot).filter { $0 !== foot.count }.map(\.stringValue) }, shown = { said().count }
        #expect(window.makeFirstResponder(view.local.list) && shown() == 0, "keys shown with no row chosen")
        view.local.list.choose("1")
        #expect(shown() == 3, "\(shown()) keys shown with a row chosen")
        #expect(said() == ["Open", "New", "End Session"])
        #expect(window.makeFirstResponder(nil))
        #expect(await RunnerTabTests.until { shown() == 0 }, "\(shown()) keys shown with the keys out of the list")
        #expect(window.makeFirstResponder(view.local.list))
        #expect(await RunnerTabTests.until { shown() == 3 }, "the keys did not come back with the list holding them")
        let chosen = view.local.list.chosen
        view.look = .dark
        #expect(chosen != nil && view.local.list.chosen == chosen && window.firstResponder === view.local.list && shown() == 3, "a change of look took the chosen row or its keys: \(view.local.list.chosen ?? "none"), \(String(describing: window.firstResponder))")
        var acts: [LocalWorkspaceView.Act] = []
        view.onLocal = { acts.append($0) }
        let button = view.local.newShell
        #expect(button.keyEquivalent == "t" && button.keyEquivalentModifierMask == .command && !button.isHidden)
        try NewSessionPanelTests.press(button)
        #expect(await RunnerTabTests.until { acts == [.newShell(locals.home)] }, "New Shell asked \(acts)")
    }

    /// A workspace's page acts in Terminals: Open shows its row's tab with that terminal focused,
    /// End Session ends its own row's terminal, not the one focused, asking by its name, and the
    /// page's rows are the workbench's panes, a pane ended leaving them at once.
    @Test func aWorkspacesPageActsInTerminals() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "sail-this-mac-\(UUID().uuidString.prefix(8)).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let shell = try ShellApp(fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in SoftwarePasskey(file: file) }, defaults: ReattachTests.defaults(), home: try LocalWorkspacesViewTests.folder())
        let bench = shell.thisMac, home = bench.locals.home
        let place = Place.thisMac(folder: home)
        let first = bench.model.newTab(session: "mac-this-a", place: place)
        let second = bench.model.newTab(session: "mac-this-b", place: place)
        bench.apply()
        let sessions = { bench.model.localSessions(in: home, ended: [:]) }
        #expect(sessions().map(\.pane) == [first, second] && sessions().map(\.title) == ["Home", "Home 2"])
        shell.workspaces.local.on(.open(first))
        #expect(shell.rail.selected == .sessions && bench.model.focusedPane?.id == first)
        shell.select(.workspaces)
        for id in [first, second] {
            let pane = try #require(bench.model.panes[id])
            _ = try #require(bench.makeView(pane, start: .attach, points: 15))
        }
        shell.workspaces.local.render(LocalWorkspaceView.Shown(workspace: bench.locals.homeWorkspace, terminals: .listed(sessions())))
        let tab = try #require(bench.model.tab(holding: second)), row = try #require(Self.item(shell.workspaces.local.list.entries, 2))
        #expect(bench.model.title(of: tab.id) == "Home 2" && row.name == "Shell 2", "the tab \(bench.model.title(of: tab.id)), its row \(row.name)")
        #expect(bench.model.focusedPane?.id == first && bench.endQuestion(second) == "Close \(row.name)?", "\(bench.endQuestion(second))")
        shell.workspaces.local.on(.end(second))
        #expect(bench.model.panes[second] == nil && bench.model.panes[first] != nil, "End Session on Home 2 ended another terminal")
        #expect(sessions().map(\.pane) == [first])
    }

    /// Choosing Home in Workspaces before Terminals was ever shown restores the terminals, so its
    /// page lists those a person had before quitting.
    @Test func choosingHomeFirstRestoresTheTerminals() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "sail-this-mac-\(UUID().uuidString.prefix(8)).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let shell = try ShellApp(fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in SoftwarePasskey(file: file) }, defaults: ReattachTests.defaults(), home: try LocalWorkspacesViewTests.folder())
        shell.workspaces.person = Self.uday
        shell.workspaces.client = SailClient(transport: RecordedServer([]), token: "tok")
        shell.workspaces.shown()
        #expect(!shell.thisMac.started, "the terminals were restored before Home was chosen")
        shell.workspaces.panel.onChoose(shell.thisMac.locals.home)
        #expect(shell.thisMac.started && shell.rail.selected != .sessions, "choosing Home restored nothing")
        #expect(shell.thisMac.terminals(in: shell.thisMac.locals.home) == .listing && !shell.workspaces.text.contains(LocalWords.noShells), "\(shell.workspaces.text)")
    }

    /// Home needs nothing from the control plane. Chosen last, it opens offline at once, and the
    /// listing that then fails says so in the control plane's group, with Try Again, which asks
    /// again; the card stays away.
    @Test func homeChosenLastOpensOffline() async throws {
        let server = RecordedServer([])
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try Self.view(server, chosenLast: locals.home, locals: locals)
        defer { window.orderOut(nil) }
        view.macName = { "Uday’s MacBook Pro" }
        view.shown()
        #expect(!view.local.isHidden && view.project.isHidden && view.card.isHidden && view.text.hasPrefix("Workspaces\nHome\n"), "\(view.text)")
        try #require(await RunnerTabTests.until { !view.panel.tryAgain.isHiddenOrHasHiddenAncestor }, "the failed listing never said so: \(view.panel.emptyLine.stringValue)")
        #expect(view.panel.emptyLine.stringValue == "Can’t reach the control plane." && !view.panel.isHidden && !view.local.isHidden && view.card.isHidden)
        #expect(Self.said(view.panel.list.entries) == ["head Uday’s MacBook Pro - laptop", "item \(locals.home) [\"Show in Finder in ⋯\", \"Copy Path in ⋯\"]", "head 127.0.0.1 - cloud"])
        let action = try #require(view.panel.tryAgain.action)
        #expect(NSApp.sendAction(action, to: view.panel.tryAgain.target, from: view.panel.tryAgain))
        #expect(view.panel.tryAgain.isHidden && !view.local.isHidden, "Try Again did not ask again")
        try #require(await RunnerTabTests.until { !view.panel.tryAgain.isHidden }, "the second listing never answered")
        #expect(await server.requests.map(\.route) == ["GET /v1/projects", "GET /v1/projects"])
    }

    /// Chosen while the projects load, Home's page shows at once, the control plane's head counting
    /// nothing; their listing then failing leaves it shown, the failure said in their group.
    @Test func homeChosenWhileLoadingStaysWhenTheListingFails() async throws {
        let transport = Held(RecordedServer([]), holding: "GET /v1/projects")
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try Self.view(transport, locals: locals)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(Self.said(view.panel.list.entries).dropFirst(2) == ["head 127.0.0.1 - cloud"] && !view.project.isHidden)
        view.panel.onChoose(locals.home)
        #expect(!view.local.isHidden && view.project.isHidden && view.panel.list.chosen == locals.home, "\(view.text)")
        transport.release()
        try #require(await RunnerTabTests.until { !view.panel.tryAgain.isHiddenOrHasHiddenAncestor }, "the failed listing never said so")
        #expect(!view.local.isHidden && view.card.isHidden && view.panel.emptyLine.stringValue == "Can’t reach the control plane.")
    }

    /// A slow control plane holds Home's page behind nothing: chosen last it shows before the
    /// projects answer, and stays shown once they do, the projects then listed under the head.
    @Test func aSlowListingHoldsHomesPageBehindNothing() async throws {
        let transport = Held(RecordedServer([try Exchange("projects"), try Exchange("workspaces-three")]), holding: "GET /v1/projects")
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try Self.view(transport, chosenLast: locals.home, locals: locals)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(!view.local.isHidden && view.project.isHidden && view.panel.tryAgain.isHidden, "\(view.text)")
        transport.release()
        try #require(await RunnerTabTests.until { Self.said(view.panel.list.entries).contains("item harbor []") }, "\(Self.said(view.panel.list.entries))")
        #expect(!view.local.isHidden && view.panel.list.chosen == locals.home)
    }

    /// Signed in with nothing listed and no workspace of this Mac chosen, the card saying why stands
    /// in the content beside the panel, which still lists this Mac's; the card's Try Again is the
    /// only one until Home's page takes the card's place, the group's then offered.
    @Test func theUnreachableCardStandsBesideThisMacsWorkspaces() async throws {
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try Self.view(RecordedServer([]), locals: locals)
        defer { window.orderOut(nil) }
        view.macName = { "Uday’s MacBook Pro" }
        view.shown()
        try #require(await RunnerTabTests.until { !view.card.isHidden }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        #expect(!view.panel.isHidden && Self.said(view.panel.list.entries).first == "head Uday’s MacBook Pro - laptop")
        #expect(near(view.card.frame.midX, view.project.frame.midX) && view.project.frame.minX >= view.panel.frame.maxX - 0.5, "the card \(view.card.frame), beside \(view.panel.frame)")
        #expect(view.panel.tryAgain.isHidden && !view.panel.emptyLine.isHidden, "two Try Again buttons beside the card")
        view.panel.onChoose(locals.home)
        #expect(!view.local.isHidden && view.card.isHidden, "Home is not reached from the card's section")
        #expect(!view.panel.tryAgain.isHidden, "Home's page shown, no Try Again is offered")
    }

    /// The group's can't-reach line leaves the control plane's name to the head above it, and at
    /// the panel's least width it is drawn whole, a long host name notwithstanding.
    @Test func theCantReachLineIsWholeAtThePanelsLeastWidth() async throws {
        let locals = try LocalWorkspacesViewTests.locals()
        let (view, window) = try Self.view(RecordedServer([]), chosenLast: locals.home, locals: locals)
        defer { window.orderOut(nil) }
        view.person = WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "sail.standardapplied.com")
        view.shown()
        try #require(await RunnerTabTests.until { !view.panel.tryAgain.isHiddenOrHasHiddenAncestor }, "the failed listing never said so")
        view.panel.setFrameSize(NSSize(width: LeftPanel.width.least, height: view.panel.frame.height))
        view.panel.layoutSubtreeIfNeeded()
        let line = view.panel.emptyLine
        let fitted = line.intrinsicContentSize
        #expect(line.stringValue == "Can’t reach the control plane.", "\(line.stringValue)")
        #expect(fitted.width <= line.frame.width + 0.5 && fitted.height <= line.frame.height + 0.5, "the line needs \(fitted) and is drawn in \(line.frame.size)")
        #expect(line.frame.maxX <= view.panel.bounds.width - 14 + 0.5 && view.panel.tryAgain.frame.minY >= line.frame.maxY, "\(line.frame), Try Again at \(view.panel.tryAgain.frame)")
    }
}

/// Measured geometry agrees within half a point: never compared exactly, as layout and conversions
/// round.
func near(_ a: CGFloat, _ b: CGFloat) -> Bool {
    abs(a - b) < 0.5
}

func near(_ a: NSPoint, _ b: NSPoint) -> Bool {
    near(a.x, b.x) && near(a.y, b.y)
}

func near(_ a: NSRect, _ b: NSRect) -> Bool {
    near(a.origin, b.origin) && near(a.width, b.width) && near(a.height, b.height)
}

/// A window that says it is key, as the person's front window is (a test process's own windows
/// cannot be made key), until a sheet over it or another window (`key` false) takes key status, as
/// AppKit hands it to a sheet; each change told as AppKit tells it.
final class KeyWindow: NSWindow {
    private var sheetsOver: Set<ObjectIdentifier> = []
    /// A sheet began over it, once AppKit has it and the window has been told.
    var onSheet: () -> Void = {}
    /// A responder asked to take the keys, once asked: a test does there what AppKit may do then.
    var onFirstResponder: (NSResponder?) -> Void = { _ in }

    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let made = super.makeFirstResponder(responder)
        onFirstResponder(responder)
        return made
    }

    var key = true {
        didSet { told(wasKey: oldValue && sheetsOver.isEmpty) }
    }

    override var isKeyWindow: Bool {
        key && sheetsOver.isEmpty
    }

    override func beginSheet(_ sheet: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        let was = isKeyWindow
        sheetsOver.insert(ObjectIdentifier(sheet))
        super.beginSheet(sheet, completionHandler: handler)
        told(wasKey: was)
        onSheet()
    }

    override func endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse) {
        let was = isKeyWindow
        sheetsOver.remove(ObjectIdentifier(sheet))
        super.endSheet(sheet, returnCode: returnCode)
        told(wasKey: was)
    }

    override func endSheet(_ sheet: NSWindow) {
        let was = isKeyWindow
        sheetsOver.remove(ObjectIdentifier(sheet))
        super.endSheet(sheet)
        told(wasKey: was)
    }

    private func told(wasKey: Bool) {
        guard isKeyWindow != wasKey else { return }
        NotificationCenter.default.post(name: isKeyWindow ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self)
    }
}
