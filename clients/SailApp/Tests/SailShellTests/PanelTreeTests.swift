import AppKit
import SailAPI
@testable import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// The left panel's tree: an open project lists the person's own workspaces under it, each with
/// its state square and, chosen or under the pointer, its +; other people's in one quiet row; the
/// keys open and shut projects and open workspaces; the + opens New Session beside the panel's row;
/// a long name yields in its middle.
///
/// One test at a time: each waits on the one main actor every AppKit test shares for the recorded
/// answers, as `WorkspacesViewTests` do, whose suite was red side by side and green one at a time.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct PanelTreeTests {
    init() {
        ExitWatch.install()
    }

    static let longest = "the-longest-name-a-workspace-may-have-is-sixty-three-characters"

    static func projects(_ names: [String]) throws -> Exchange {
        let listed = names.map { ["name": $0, "container_status": "running", "template": "ready"] }
        let body = try JSONSerialization.data(withJSONObject: ["projects": listed, "schema_version": 1, "total": names.count] as [String: Any])
        return Exchange(method: "GET", path: "/v1/projects", status: 200, body: body)
    }

    static func rows(_ project: String, _ rows: [[String: String]]) throws -> Exchange {
        let body = try JSONSerialization.data(withJSONObject: ["project": project, "schema_version": 1, "workspaces": rows] as [String: Any])
        return Exchange(method: "GET", path: "/v1/projects/\(project)/workspaces", status: 200, body: body)
    }

    static let lighthouse = [["name": "beacon", "instance": "lighthouse-beacon", "state": "running", "owner": "uday"]]

    /// harbor (dock and pier uday's, quay ana's) and lighthouse listed for uday, harbor chosen last
    /// and so open, with `open` left open too; each open project shown with what it holds.
    static func shown(
        open: [String] = [], harbor: Exchange? = nil, also: [Exchange] = [], width: Double = 1000, height: Double = 640
    ) async throws -> (view: WorkspacesView, window: KeyWindow, server: RecordedServer, kept: Kept) {
        let server = RecordedServer([try Self.projects(["harbor", "lighthouse"]), try harbor ?? Exchange("workspaces-three"), try Self.rows("lighthouse", Self.lighthouse)] + also)
        let view = WorkspacesView(look: .light, title: try TitleFont(directory: LookTests.fonts), mono: try LabelFont(directory: LookTests.fonts), locals: try LocalWorkspacesViewTests.locals())
        let kept = Kept()
        view.lastChosen = { _ in "harbor" }
        view.lastExpanded = { _ in open }
        view.keepExpanded = { names, _ in kept.expanded.append(names) }
        view.onOpen = { project, name in kept.opened.append("\(project)/\(name)") }
        view.person = WorkspacesViewTests.uday
        view.client = SailClient(transport: server, token: "tok")
        view.panel.list.pointer = { nil }
        view.project.list.pointer = { nil }
        view.newSession.view.pointer = { nil }
        view.newSession.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        view.shown()
        try #require(await RunnerTabTests.until { !view.busy && Self.ids(view.panel).contains("harbor/dock") }, "harbor's workspaces not under it: \(Self.ids(view.panel))")
        view.layoutSubtreeIfNeeded()
        return (view, window, server, kept)
    }

    final class Kept {
        var expanded: [[String]] = []
        var opened: [String] = []
    }

    static func ids(_ panel: LeftPanel) -> [String] {
        panel.list.entries.compactMap { if case let .item(item) = $0 { item.id } else { nil } }
    }

    /// Row `id`'s cell and row view, laid out.
    static func cell(_ id: String, in panel: LeftPanel) throws -> (cell: SidebarRowCell, row: NSTableRowView) {
        let index = try #require(panel.list.entries.firstIndex { if case let .item(item) = $0 { item.id == id } else { false } }, "no row \(id)")
        let row = try #require(panel.list.rowView(atRow: index, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        return (try #require(WorkspacesViewTests.found(SidebarRowCell.self, in: row).first), row)
    }

    static func asked(_ server: RecordedServer, _ project: String) async -> Int {
        await server.requests.filter { $0.route == "GET /v1/projects/\(project)/workspaces" }.count
    }

    /// Until `project`'s workspaces were asked `count` times, within 5 s.
    static func until(_ server: RecordedServer, asks project: String, _ count: Int) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while await Self.asked(server, project) < count {
            guard ContinuousClock.now < deadline else { return false }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
        }
        return true
    }

    static func arrow(_ code: UInt16) throws -> NSEvent {
        let key = code == 123 ? NSLeftArrowFunctionKey : NSRightArrowFunctionKey
        return try NewSessionPanelTests.key(code, String(Character(try #require(UnicodeScalar(UInt16(key))))), [.function, .numericPad])
    }

    /// 1, 2: harbor, open, holds uday's dock and pier, 14 pt in, each with its page row's state as
    /// its square, then one quiet row of other people's; lighthouse, shut, holds nothing shown and
    /// was asked nothing.
    @Test func anOpenProjectListsTheirOwnWorkspacesUnderIt() async throws {
        let (view, window, server, _) = try await Self.shown()
        defer { window.orderOut(nil) }
        #expect(Self.ids(view.panel) == [view.locals.home, "harbor", "harbor/dock", "harbor/pier", "harbor\u{0}others", "lighthouse"])
        #expect(await Self.asked(server, "lighthouse") == 0, "a shut project was asked")
        let harbor = try Self.cell("harbor", in: view.panel), dock = try Self.cell("harbor/dock", in: view.panel), pier = try Self.cell("harbor/pier", in: view.panel)
        let others = try Self.cell("harbor\u{0}others", in: view.panel), lighthouse = try Self.cell("lighthouse", in: view.panel)
        #expect(harbor.cell.disclosure?.open == true && lighthouse.cell.disclosure?.open == false && others.cell.disclosure?.open == false && dock.cell.disclosure == nil)
        #expect(others.cell.label.stringValue == "Other people's · 1" && others.cell.plus == nil)
        let running = RunPaint(.running, look: .light), stopped = RunPaint(.stopped, look: .light)
        #expect(dock.cell.square?.paint?.ink == running.square && dock.cell.square?.paint?.hollow == true && pier.cell.square?.paint?.ink == stopped.square && pier.cell.square?.paint?.hollow == false)
        #expect(dock.cell.note?.isHidden == true && pier.cell.note?.stringValue == "Stopped" && pier.cell.note?.isHidden == false, "pier's state is not said at its end")
        #expect(near(dock.row.frame.height, Look.Size.rowSide) && near(harbor.row.frame.height, Look.Size.rowSide))
        let tile = try #require(harbor.cell.tile), square = try #require(dock.cell.square)
        let tileX = harbor.cell.convert(tile.frame, to: harbor.row).minX, squareX = dock.cell.convert(square.frame, to: dock.row).minX
        #expect(near(squareX - tileX, RowStyle.indent) && near(square.frame.width, 8), "the square stands at \(squareX), the tile at \(tileX)")
        #expect(view.panel.list.chosen == "harbor")
    }

    /// 3: choosing a workspace's row shows its project's page with its row chosen; choosing the
    /// project's row shows the page with none; a workspace of the project not shown shows that one.
    @Test func choosingAWorkspaceShowsItsProjectsPageWithItsRowChosen() async throws {
        let (view, window, _, _) = try await Self.shown(open: ["lighthouse"])
        defer { window.orderOut(nil) }
        view.panel.list.choose("harbor/pier")
        #expect(view.text.hasPrefix("Workspaces\nharbor\n") && view.project.list.chosen == "pier", "\(view.project.list.chosen ?? "none") chosen")
        view.panel.list.choose("harbor")
        #expect(view.project.list.chosen == nil && view.panel.list.chosen == "harbor")
        try #require(await RunnerTabTests.until { Self.ids(view.panel).contains("lighthouse/beacon") }, "lighthouse's workspaces not under it: \(Self.ids(view.panel))")
        view.panel.list.choose("lighthouse/beacon")
        #expect(view.text.hasPrefix("Workspaces\nlighthouse\n") && view.project.list.chosen == "beacon", "the page: \(view.text)")
        #expect(await RunnerTabTests.until { !view.busy } && view.panel.list.chosen == "lighthouse/beacon")
        view.project.list.choose(nil)
        #expect(view.panel.list.chosen == "lighthouse", "the page's choice left the panel's")
        view.panel.list.choose("harbor\u{0}others")
        #expect(view.text.hasPrefix("Workspaces\nharbor\n") && view.panel.list.chosen == "harbor", "Other people's showed \(view.text.split(separator: "\n").dropFirst().first ?? "nothing")")
    }

    /// 4, 5: opening a project asks its workspaces once, kept as the person's arrangement; a
    /// refresh asks each open project again.
    @Test func openingAProjectAsksOnceAndARefreshAsksAgain() async throws {
        let (view, window, server, kept) = try await Self.shown()
        defer { window.orderOut(nil) }
        let press = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let disclose = { () throws in try #require(try Self.cell("lighthouse", in: view.panel).cell.disclosure).mouseDown(with: press) }
        try disclose()
        #expect(await RunnerTabTests.until { Self.ids(view.panel).contains("lighthouse/beacon") }, "lighthouse opened shows nothing: \(Self.ids(view.panel))")
        #expect(kept.expanded.last == ["harbor", "lighthouse"])
        try disclose()
        #expect(!Self.ids(view.panel).contains("lighthouse/beacon"), "lighthouse shut still shows beacon")
        try disclose()
        #expect(Self.ids(view.panel).contains("lighthouse/beacon"), "lighthouse opened again shows nothing")
        #expect(await Self.asked(server, "lighthouse") == 1, "opened again, lighthouse was asked again")
        let harbor = await Self.asked(server, "harbor")
        await view.refresh()
        let lighthouseAsked = await Self.until(server, asks: "lighthouse", 2), harborAsked = await Self.until(server, asks: "harbor", harbor + 1)
        #expect(lighthouseAsked && harborAsked)
        let (lighthouseAgain, harborAgain) = (await Self.asked(server, "lighthouse"), await Self.asked(server, "harbor"))
        #expect(lighthouseAgain == 2 && harborAgain == harbor + 1, "a refresh asked lighthouse \(lighthouseAgain) times and harbor \(harborAgain - harbor)")
        #expect(kept.expanded == [["harbor", "lighthouse"], ["harbor"], ["harbor", "lighthouse"]])
    }

    /// 6: → goes into an open project and opens a shut one, ← back to it and shuts it, Return opens
    /// a workspace as its page's row's Open or Start and Open does, and does nothing on one its page
    /// cannot open, which offers no + either.
    @Test func theKeysMoveThroughTheTreeAndReturnOpens() async throws {
        let rows = try WorkspacesReachTests.list([
            ["name": "dock", "instance": "harbor-dock", "state": "running", "owner": "uday"], ["name": "pier", "instance": "harbor-pier", "state": "stopped", "owner": "uday"],
            ["name": "quay", "instance": "harbor-quay", "state": "running", "owner": "ana"], ["name": "wreck", "instance": "harbor-wreck", "state": "error", "owner": "uday"],
        ])
        let (view, window, _, kept) = try await Self.shown(harbor: rows)
        defer { window.orderOut(nil) }
        let list = view.panel.list
        window.makeFirstResponder(list)
        list.choose("harbor")
        #expect(list.onKey?(try Self.arrow(124)) == true && list.chosen == "harbor/dock", "→ on open harbor chose \(list.chosen ?? "none")")
        #expect(view.project.list.chosen == "dock")
        #expect(list.onKey?(try NewSessionPanelTests.returnKey()) == true && kept.opened == ["harbor/dock"])
        list.choose("harbor/wreck")
        #expect(list.onKey?(try NewSessionPanelTests.returnKey()) == true && kept.opened == ["harbor/dock"], "Return opened a workspace its page cannot open")
        #expect(try Self.cell("harbor/wreck", in: view.panel).cell.plus == nil, "a + on a workspace no session can start in")
        list.choose("harbor/pier")
        #expect(list.onKey?(try NewSessionPanelTests.returnKey()) == true && kept.opened == ["harbor/dock", "harbor/pier"])
        #expect(list.onKey?(try Self.arrow(123)) == true && list.chosen == "harbor" && view.project.list.chosen == nil, "← on pier chose \(list.chosen ?? "none")")
        #expect(list.onKey?(try Self.arrow(123)) == true && !Self.ids(view.panel).contains("harbor/dock") && list.chosen == "harbor", "← shut nothing")
        #expect(list.onKey?(try Self.arrow(123)) == false, "← on a shut project was taken")
        #expect(list.onKey?(try Self.arrow(124)) == true && Self.ids(view.panel).contains("harbor/dock") && list.chosen == "harbor", "→ on shut harbor did not open it")
    }

    /// The head's + (Create Project) and a workspace row's + stand on one centre line.
    @Test func theHeadsPlusAndARowsPlusShareACentreLine() async throws {
        let (view, window, _, _) = try await Self.shown()
        defer { window.orderOut(nil) }
        view.person = WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "127.0.0.1", creates: true)
        view.panel.list.choose("harbor/dock")
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let head = view.panel.createProject, dock = try Self.cell("harbor/dock", in: view.panel), row = try #require(dock.cell.plus)
        try Self.move(to: head.superview?.superview, in: view.panel.list)
        try #require(!head.isHiddenOrHasHiddenAncestor, "the head's + is hidden under the pointer")
        try Self.move(to: dock.row, in: view.panel.list)
        try #require(!row.isHiddenOrHasHiddenAncestor, "the row's + is hidden under the pointer")
        let centres = [head, row].map { Double(($0.superview?.convert($0.alignmentRect(forFrame: $0.frame), to: nil) ?? .zero).midX) }
        #expect(abs(centres[0] - centres[1]) < 0.5, "the head's + is centred at \(centres[0]), the row's at \(centres[1])")
    }

    /// The owner (2 Dec): a + shows only under the pointer, on a row or a head, never for being
    /// chosen; the + whose popover is open is drawn pressed and stays while the pointer moves on,
    /// and goes with it once the pointer is elsewhere. The pointer is moved by AppKit's own events.
    @Test func aPlusShowsOnlyUnderThePointer() async throws {
        let (view, window, _, _) = try await Self.shown(also: [try Exchange("workspace-agents-dock")], height: 800)
        defer { window.orderOut(nil) }
        view.person = WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "127.0.0.1", creates: true)
        let list = view.panel.list
        list.choose("harbor/dock")
        view.layoutSubtreeIfNeeded()
        let dock = try Self.cell("harbor/dock", in: view.panel), pier = try Self.cell("harbor/pier", in: view.panel)
        let head = view.panel.createProject, headRow = try #require(head.superview?.superview, "Create Project is in no head")
        let shown = { [dock.cell.plus, pier.cell.plus, head].map { $0?.isHiddenOrHasHiddenAncestor == false } }
        try Self.move(to: nil, in: list)
        #expect(shown() == [false, false, false], "with the pointer off the panel, the chosen dock's, pier's and the head's +s show \(shown())")
        try Self.move(to: pier.row, in: list)
        #expect(shown() == [false, true, false], "under the pointer, pier: \(shown())")
        try Self.move(to: headRow, in: list)
        #expect(shown() == [false, false, true], "under the pointer, the head: \(shown())")
        for id in ["harbor", "harbor\u{0}others"] {
            try Self.move(to: try Self.cell(id, in: view.panel).row, in: list)
            #expect(shown() == [false, false, false], "under the pointer, \(id), which has no +: \(shown())")
        }
        try Self.move(to: dock.row, in: list)
        try NewSessionPanelTests.press(dock.cell.plus)
        try #require(await RunnerTabTests.until { view.newSession.isOpen }, "the + opened nothing")
        try Self.move(to: pier.row, in: list)
        let held = try #require(view.panel.plus("harbor", "dock") as? SailButton, "the open popover's + went while the pointer moved on")
        #expect(held.drawnState.pressed && shown() == [true, true, false], "the open popover's + pressed \(held.drawnState.pressed); shown \(shown())")
        view.newSession.close()
        #expect(shown() == [false, true, false], "closed, the popover's + stayed off the pointer: \(shown())")
        try Self.move(to: dock.row, in: list)
        let released = try #require(view.panel.plus("harbor", "dock") as? SailButton)
        #expect(!released.drawnState.pressed, "the + stayed pressed after its popover closed")
    }

    /// The pointer moved by AppKit's events to the middle of `row` (nil: off the list): each row of
    /// `list` hears the move over it, or its exit.
    static func move(to row: NSView?, in list: SailList) throws {
        let window = try #require(list.window)
        var rows: [NSView] = []
        list.enumerateAvailableRowViews { view, _ in rows.append(view) }
        for each in rows {
            let hover = try #require(Hover.of(each), "a row with no hover")
            let at = each.convert(NSPoint(x: each.bounds.midX, y: each.bounds.midY), to: nil), number = window.windowNumber
            if each === row {
                hover.mouseMoved(with: try #require(NSEvent.mouseEvent(
                    with: .mouseMoved, location: at, modifierFlags: [], timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
                )))
            } else {
                hover.mouseExited(with: try #require(NSEvent.enterExitEvent(
                    with: .mouseExited, location: at, modifierFlags: [], timestamp: 0, windowNumber: number, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
                )))
            }
        }
    }

    /// A project whose template is missing, building or failed says so at its row's end in words
    /// alone, as the page's Proposed frame draws them: "No template" and "Building" in the tertiary
    /// ink, "Build failed" in crimson, in either look and after a change of look; a ready template's
    /// row says nothing there; no row draws a frame, fill or square. (No template is said to one
    /// who builds templates.)
    @Test func aTemplateNotReadyIsSaidInWords() throws {
        var model = WorkspacesModel(person: WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "127.0.0.1", builds: true), on: .mac)
        let templates: [(String, TemplateState)] = [("demo", .missing), ("harbor", .building), ("quarry", .failed), ("tide", .ready)]
        let projects = templates.map { ProjectSummary(name: $0.0, containerStatus: .known(.running), template: .known($0.1)) }
        _ = model.projectsListed(.success(ProjectList(projects: projects, total: projects.count)))
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        panel.render(model.panel)
        for look in [Look.light, .dark] {
            panel.look = look
            panel.layoutSubtreeIfNeeded()
            let rows = (0 ..< panel.list.numberOfRows).compactMap { panel.list.rowView(atRow: $0, makeIfNecessary: true) }
            let cells = rows.flatMap { WorkspacesViewTests.found(SidebarRowCell.self, in: $0) }.filter { cell in templates.contains { $0.0 == cell.label.stringValue } }
            let said = cells.map { cell in cell.note.flatMap { $0.isHidden ? nil : $0.stringValue } }
            #expect(cells.map(\.label.stringValue) == templates.map(\.0))
            #expect(said == ["No template", "Building", "Build failed", nil])
            for cell in cells {
                let ink = cell.note.flatMap { $0.isHidden ? nil : $0.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor }
                let wanted = cell.label.stringValue == "quarry" ? NSColor(Tint(look.error)) : NSColor(look.textTertiary)
                #expect(cell.label.stringValue == "tide" || ink == wanted, "\(look.palette): \(cell.label.stringValue)'s words are drawn in \(String(describing: ink))")
                let drawn = cell.subviews.filter { !($0 is NSTextField) && $0 !== cell.tile && $0 !== cell.disclosure }
                #expect(drawn.isEmpty && cell.note.map { !$0.isBordered && !$0.drawsBackground } != false, "\(look.palette): \(cell.label.stringValue) draws \(drawn)")
            }
        }
    }

    /// The Ruling and m2: the panel makes again only the rows whose drawing changed: a stop on one
    /// workspace remakes its row alone, the same panel or a shut project's answer none.
    @Test func aStopRemakesItsRowAlone() throws {
        let row = { (name: String, project: String, state: WorkspaceState, owner: String) in WorkspaceRow(name: name, instance: "\(project)-\(name)", state: .known(state), owner: owner) }
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var model = WorkspacesModel(person: WorkspacesViewTests.uday, on: .mac, chosen: "harbor")
        let ready = ["harbor", "lighthouse"].map { ProjectSummary(name: $0, containerStatus: .known(.running), template: .known(.ready)) }
        let listed = model.projectsListed(.success(ProjectList(projects: ready, total: 2)))
        let harbor = [row("dock", "harbor", .running, "uday"), row("pier", "harbor", .stopped, "uday"), row("quay", "harbor", .running, "ana")]
        model.listed(.success(WorkspaceList(project: "harbor", workspaces: harbor)), request: try #require(listed), at: at)
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        panel.render(model.panel)
        panel.layoutSubtreeIfNeeded()
        let fills = panel.list.fills, made = panel.list.appliedRows
        panel.render(model.panel)
        #expect(panel.list.fills == fills && panel.list.appliedRows == made, "the same panel drawn again remade rows")
        #expect(model.ask(.stop, "dock", terminals: 0) != nil)
        panel.render(model.panel)
        #expect(panel.list.fills == fills && panel.list.appliedRows == made + 1, "a stop on dock made \(panel.list.appliedRows - made) rows and \(panel.list.fills - fills) fills")
        let expanded = model.expand("lighthouse")
        let opened = try #require(expanded)
        model.collapse("lighthouse")
        model.listed(.success(WorkspaceList(project: "lighthouse", workspaces: [row("beacon", "lighthouse", .running, "uday")])), request: opened, at: at)
        panel.render(model.panel)
        #expect(panel.list.fills == fills && panel.list.appliedRows == made + 1, "a shut project's answer remade rows")
    }

    /// m2: a change of the chosen workspace's row leaves the panel where the person scrolled it, the
    /// row still chosen.
    @Test func aStopOnTheChosenRowKeepsTheScroll() throws {
        let row = { (name: String, state: WorkspaceState, owner: String) in WorkspaceRow(name: name, instance: "harbor-\(name)", state: .known(state), owner: owner) }
        var model = WorkspacesModel(person: WorkspacesViewTests.uday, on: .mac, chosen: "harbor")
        let ready = ["harbor", "lighthouse", "demo"].map { ProjectSummary(name: $0, containerStatus: .known(.running), template: .known(.ready)) }
        let listed = model.projectsListed(.success(ProjectList(projects: ready, total: 3)))
        let harbor = [row("dock", .running, "uday"), row("pier", .stopped, "uday"), row("quay", .running, "ana")]
        model.listed(.success(WorkspaceList(project: "harbor", workspaces: harbor)), request: try #require(listed), at: Date(timeIntervalSince1970: 1_800_000_000))
        model.chooseRow("dock")
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        panel.render(model.panel)
        panel.layoutSubtreeIfNeeded()
        let clip = panel.scroll.contentView, room = Double(panel.list.frame.height) - Double(clip.bounds.height)
        try #require(room > 60, "the rows fit the panel: nothing to scroll")
        clip.scroll(to: NSPoint(x: 0, y: room))
        panel.scroll.reflectScrolledClipView(clip)
        let scrolled = Double(clip.bounds.origin.y)
        #expect(model.ask(.stop, "dock", terminals: 0) != nil)
        panel.render(model.panel)
        #expect(panel.list.chosen == "harbor/dock" && Double(clip.bounds.origin.y) == scrolled, "the stop left \(panel.list.chosen ?? "none") chosen, scrolled from \(scrolled) to \(clip.bounds.origin.y)")
    }

    /// 4: a project no longer listed is no longer kept open.
    @Test func aProjectNoLongerListedIsNoLongerKeptOpen() async throws {
        let (_, window, _, kept) = try await Self.shown(open: ["gone", "lighthouse"])
        defer { window.orderOut(nil) }
        #expect(kept.expanded.first == ["harbor", "lighthouse"], "kept open: \(kept.expanded)")
    }

    /// 1: the + shows on the row under the pointer, not on the one chosen, on the person's own rows
    /// alone; it opens New Session for its workspace beside the panel's row, over the content, its
    /// top on the row's where the window has room under it (800 pt here); pressed again it closes;
    /// pressed on another row it chooses that row first.
    @Test func thePlusOpensNewSessionBesideThePanelsRow() async throws {
        let (view, window, _, _) = try await Self.shown(also: [try Exchange("workspace-agents-dock"), try Exchange("workspace-agents-pier")], height: 800)
        defer { window.orderOut(nil) }
        view.panel.list.choose("harbor/dock")
        let dock = try Self.cell("harbor/dock", in: view.panel), pier = try Self.cell("harbor/pier", in: view.panel)
        let plus = try #require(dock.cell.plus)
        #expect(plus.isHidden && pier.cell.plus?.isHidden == true, "a + shows on a row not under the pointer")
        try Self.move(to: dock.row, in: view.panel.list)
        #expect(!plus.isHidden && pier.cell.plus?.isHidden == true, "the + shows on a row not under the pointer, or not on the one under it")
        try NewSessionPanelTests.press(plus)
        try #require(await RunnerTabTests.until { view.newSession.isOpen }, "the + opened nothing")
        let row = try #require(view.panel.rowFrame("harbor", "dock").map { window.convertToScreen($0) }), box = view.newSession.popover.frame
        let page = NewSessionPanel.shows(view, in: window).insetBy(dx: NewSessionPanel.inset - 0.5, dy: NewSessionPanel.inset - 0.5)
        let beside = near(box.minX, row.maxX + NewSessionPanel.gap) && near(box.maxY, row.maxY) && page.contains(box)
        #expect((beside ? "beside" : "the box \(box), the row \(row), the page \(page)") == "beside")
        #expect(view.newSession.workspace == "dock" && view.project.list.primaryElsewhere)
        try NewSessionPanelTests.press(plus)
        #expect(!view.newSession.isOpen, "the + pressed again left it open")
        try NewSessionPanelTests.press(try #require(pier.cell.plus))
        try #require(await RunnerTabTests.until { view.newSession.isOpen }, "pier's + opened nothing")
        #expect(view.newSession.workspace == "pier" && view.project.list.chosen == "pier" && view.panel.list.chosen == "harbor/pier")
    }

    /// While what starts is asked, the panel row's + is in flight as the page row's is (the same
    /// button, spinner and word), shown though another row is chosen; once the panel opens both are
    /// at rest.
    @Test func thePanelsPlusSaysItIsAskingAsThePagesDoes() async throws {
        let (view, window, server, _) = try await Self.shown(also: [try Exchange("workspace-agents-dock")])
        defer { window.orderOut(nil) }
        let held = Held(server, holding: "agents")
        view.client = SailClient(transport: held, token: "tok")
        view.panel.list.choose("harbor/dock")
        try NewSessionPanelTests.press(try #require(try Self.cell("harbor/dock", in: view.panel).cell.plus))
        view.panel.list.choose("harbor/pier")
        func flying(_ plus: NSView?) -> String? {
            (plus as? SailButton).flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0.busyWord }
        }
        try #require(await RunnerTabTests.until { flying(view.panel.plus("harbor", "dock")) == NewSessionWords.asking }, "the panel's + never said it was asking")
        let plus = try #require(view.panel.plus("harbor", "dock") as? SailButton)
        plus.layoutSubtreeIfNeeded()
        #expect(plus.spinner.layer.isHidden == false, "the panel's + is in flight with no spinner")
        held.release()
        try #require(await RunnerTabTests.until { view.newSession.isOpen }, "the answer opened nothing")
        #expect(flying(view.panel.plus("harbor", "dock")) == nil && (view.project.plus("dock") as? SailButton)?.busyWord == nil, "a + stayed in flight")
    }

    /// 1: at the least window, with the panel slid over the content, a row's + keeps the panel there
    /// and its box stays in the window.
    @Test func atTheLeastWindowTheBoxStaysInTheWindow() async throws {
        let (view, window, _, _) = try await Self.shown(also: [try Exchange("workspace-agents-pier")], width: WorkspacesViewTests.narrowestCard)
        defer { window.orderOut(nil) }
        view.panel.list.choose("harbor/dock")
        view.toggleSidebar(nil)
        view.layoutSubtreeIfNeeded()
        try NewSessionPanelTests.press(try #require(try Self.cell("harbor/pier", in: view.panel).cell.plus))
        try #require(await RunnerTabTests.until { view.newSession.isOpen }, "the + opened nothing")
        #expect(!view.panel.isHidden && view.newSession.workspace == "pier", "the + put the panel away, or opened \(view.newSession.workspace)")
        let page = NewSessionPanel.shows(view, in: window).insetBy(dx: NewSessionPanel.inset - 0.5, dy: NewSessionPanel.inset - 0.5)
        let row = try #require(view.panel.rowFrame("harbor", "pier").map { window.convertToScreen($0) }), box = view.newSession.popover.frame
        #expect(page.contains(box) && box.maxY >= row.maxY - 0.5, "the box \(box) leaves \(page), or hangs under the row \(row)")
    }

    /// 7: at the panel's default width a long name yields in its middle, its tooltip whole; a name
    /// that fits is whole and says nothing twice.
    @Test func aLongNameYieldsInItsMiddle() async throws {
        let rows = try WorkspacesReachTests.list([
            ["name": "dock", "instance": "harbor-dock", "state": "running", "owner": "uday"], ["name": Self.longest, "instance": "harbor-\(Self.longest)", "state": "running", "owner": "uday"],
        ])
        let (view, window, _, _) = try await Self.shown(harbor: rows)
        defer { window.orderOut(nil) }
        #expect(near(view.panel.frame.width, LeftPanel.width.standard))
        let long = try Self.cell("harbor/\(Self.longest)", in: view.panel).cell, dock = try Self.cell("harbor/dock", in: view.panel).cell
        let style = long.label.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.lineBreakMode == .byTruncatingMiddle && long.label.frame.maxX <= long.bounds.maxX + 0.5, "the name runs to \(long.label.frame.maxX) in \(long.bounds.width)")
        #expect(long.label.tooltip?.text == Self.longest && long.label.tooltip?.shows == true, "the cut name is not said whole on hover")
        #expect(dock.label.tooltip?.shows == false, "dock, whole, says itself again on hover")
    }
}
