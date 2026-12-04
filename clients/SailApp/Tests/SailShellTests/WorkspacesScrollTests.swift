import AppKit
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// The list and the left panel scroll with the quiet scroller while their heads and feet stay put;
/// the panel's foot and loading head as the frames draw them; and the words that must fit, fit.
@MainActor @Suite(.timeLimit(.minutes(1))) struct WorkspacesScrollTests {
    init() {
        ExitWatch.install()
    }

    static func rows(_ count: Int) throws -> Exchange {
        try WorkspacesReachTests.list((1 ... count).map { ["name": String(format: "ws-%02d", $0), "instance": String(format: "harbor-ws-%02d", $0), "state": "running", "owner": "uday"] })
    }

    /// Thirty rows: the list scrolls in its frame with the quiet scroller, the page's foot stays in
    /// the card at the drive's size and at the narrowest card, and the last row scrolls into view;
    /// three rows: the frame is no taller than its rows.
    @Test(arguments: [true, false])
    func theListScrollsInItsFrameAndTheFootStays(_ narrowest: Bool) async throws {
        let width = narrowest ? WorkspacesViewTests.narrowestCard : 1024 - Rail.width - 4
        let (view, window) = try WorkspacesViewTests.view(RecordedServer([try Exchange("projects"), try Self.rows(30)]), width: width)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("ws-30") }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        let scroll = try #require(view.project.listScroll)
        #expect(scroll.verticalScroller is QuietScroller, "the list's scroller is \(String(describing: scroll.verticalScroller))")
        let document = Double(scroll.documentView?.frame.height ?? 0), shown = Double(scroll.contentSize.height)
        #expect(document > shown + 1, "thirty rows (\(document) pt) all fit in \(shown) pt: nothing scrolls")
        let foot = view.convert(view.project.skeleton.foot.bounds, from: view.project.skeleton.foot)
        #expect(foot.maxY <= view.bounds.maxY - PageColumn.padding.bottom + 0.5 && foot.height > 0, "the foot runs to \(foot.maxY) of \(view.bounds.height)")
        let list = view.project.list
        list.scrollRowToVisible(list.numberOfRows - 1)
        let last = list.rect(ofRow: list.numberOfRows - 1)
        #expect(scroll.contentView.documentVisibleRect.insetBy(dx: -0.5, dy: -0.5).contains(last), "the last row at \(last) cannot be scrolled into \(scroll.contentView.documentVisibleRect)")
        let (few, fewWindow, _) = try await WorkspacesViewTests.listed()
        defer { fewWindow.orderOut(nil) }
        few.layoutSubtreeIfNeeded()
        let frame = try #require(few.project.listScroll?.superview)
        let rows = Double(few.project.list.rect(ofRow: few.project.list.numberOfRows - 1).maxY)
        #expect(abs(Double(frame.frame.height) - rows - 2) < 0.5, "three rows' frame is \(frame.frame.height) pt for \(rows) pt of rows")
    }

    /// A change of look redraws both lists where the person left them: the list part way down its
    /// thirty rows, and the panel part way down its twenty projects, neither jumping to its top or
    /// to the chosen row.
    @Test func aChangeOfLookKeepsBothScrolls() async throws {
        let names = (["harbor"] + (2 ... 24).map { "project-\($0)" }).map { #"{"name": "\#($0)", "container_status": "running", "template": "ready"}"# }
        let projects = Exchange(method: "GET", path: "/v1/projects", status: 200, body: Data(#"{"projects": [\#(names.joined(separator: ", "))], "total": 24, "schema_version": 1}"#.utf8))
        let (view, window) = try WorkspacesViewTests.view(RecordedServer([projects, try Self.rows(30)]), width: 1024 - Rail.width - 4)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("ws-30") }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        let list = try #require(view.project.listScroll), panel = view.panel.scroll
        for scroll in [list, panel] {
            let room = Double(scroll.documentView?.frame.height ?? 0) - Double(scroll.contentSize.height)
            #expect(room > 40, "nothing to scroll: \(room) pt")
            scroll.contentView.scroll(to: NSPoint(x: 0, y: (room / 2).rounded()))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        let before = [list, panel].map { Double($0.contentView.bounds.minY) }
        view.look = .dark
        view.layoutSubtreeIfNeeded()
        let after = [list, panel].map { Double($0.contentView.bounds.minY) }
        #expect(zip(before, after).allSatisfy { abs($0 - $1) < 0.5 }, "a change of look moved the scroll from \(before) to \(after) (the list's, the panel's)")
    }

    /// The same rows drawn again (the app made active, a change of look) keep the chosen row and the
    /// list's keys, the scroll view between them notwithstanding.
    @Test func aRedrawKeepsTheChosenRowAndTheKeys() async throws {
        let (view, window, _) = try await WorkspacesViewTests.listed()
        defer { window.orderOut(nil) }
        view.project.list.choose("pier")
        #expect(window.makeFirstResponder(view.project.list))
        await view.refresh()
        #expect(view.project.list.chosen == "pier" && window.firstResponder === view.project.list, "a refresh lost the chosen row or the keys")
        view.look = .dark
        #expect(view.project.list.chosen == "pier" && window.firstResponder === view.project.list, "a change of look lost the chosen row or the keys")
    }

    static func rows(_ count: Int, of project: String) throws -> Exchange {
        let rows = (1 ... count).map { ["name": String(format: "ws-%02d", $0), "instance": String(format: "\(project)-ws-%02d", $0), "state": "running", "owner": "uday"] }
        let body = try JSONSerialization.data(withJSONObject: ["project": project, "schema_version": 1, "workspaces": rows] as [String: Any])
        return Exchange(method: "GET", path: "/v1/projects/\(project)/workspaces", status: 200, body: body)
    }

    /// M1: another project's list starts at its top, not where the last project's was left; and so
    /// does the list of someone signed in after, though their project has the same name.
    @Test func anotherProjectOrPersonStartsAtTheTop() async throws {
        let projects = Exchange(method: "GET", path: "/v1/projects", status: 200, body: Data(#"{"projects": [{"name": "harbor", "container_status": "running", "template": "ready"}, {"name": "demo", "container_status": "running", "template": "ready"}], "total": 2, "schema_version": 1}"#.utf8))
        let (view, window) = try WorkspacesViewTests.view(RecordedServer([projects, try Self.rows(30, of: "harbor"), try Self.rows(30, of: "demo")]), width: 1024 - Rail.width - 4)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.hasPrefix("Workspaces\nharbor\n") && view.text.contains("ws-30") }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        let scroll = try #require(view.project.listScroll)
        func scrolledHalfWay() {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: ((Double(scroll.documentView?.frame.height ?? 0) - Double(scroll.contentSize.height)) / 2).rounded()))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        scrolledHalfWay()
        view.panel.list.choose("demo")
        #expect(await RunnerTabTests.until { view.text.hasPrefix("Workspaces\ndemo\n") && view.text.contains("ws-30") }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        #expect(abs(Double(scroll.contentView.bounds.minY)) < 0.5, "demo's list opened \(scroll.contentView.bounds.minY) pt down, where harbor's was left")
        view.panel.list.choose("harbor")
        #expect(await RunnerTabTests.until { view.text.hasPrefix("Workspaces\nharbor\n") && view.text.contains("ws-30") }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        scrolledHalfWay()
        view.person = WorkspacesViewTests.ana
        view.shown()
        #expect(await RunnerTabTests.until { view.text.hasPrefix("Workspaces\nharbor\n") && view.text.contains("ws-30") }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        #expect(abs(Double(scroll.contentView.bounds.minY)) < 0.5, "ana's harbor opened \(scroll.contentView.bounds.minY) pt down, where uday left a list")
    }

    /// Minor 1: the open create row is brought into view as it opens, not on every redraw: scrolled
    /// away from it, a refresh leaves the scroll where the person put it.
    @Test func anOpenCreateRowDoesNotPullTheListBack() async throws {
        let (view, window) = try WorkspacesViewTests.view(RecordedServer([try Exchange("projects"), try Self.rows(30)]), width: 1024 - Rail.width - 4)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("ws-30") }, "\(view.text)")
        let scroll = try #require(view.project.listScroll)
        view.project.on(.newWorkspace)
        view.layoutSubtreeIfNeeded()
        #expect(abs(Double(scroll.contentView.bounds.minY)) < 0.5, "the create row opened out of view")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        await view.refresh()
        view.layoutSubtreeIfNeeded()
        #expect(abs(Double(scroll.contentView.bounds.minY) - 300) < 0.5, "a refresh pulled the list to \(scroll.contentView.bounds.minY) pt, back to the create row")
    }

    /// The create row opened from part way down the list is shown with the Yours head at the list's
    /// top and its field holding the keys, though the table, placing its rows again after the insert
    /// from an estimate of their heights, moves the list a row's average height (36.6 pt): in the
    /// layout pass the insert runs while the list is still scrolled (made here inside the pass,
    /// ``EstimateMove``, for every OS), and as it is sent to its top (macOS 26 does it here). The
    /// move in a pass at the list's top, as the field is given the keys (macOS 15, CI on 64d6c4775),
    /// is made in `RowsTests.whatShowsStaysAcrossAnApply` at rest.
    @Test func theCreateRowOpensAtTheTopThoughTheTablesLayoutMovesTheList() async throws {
        let (view, window) = try WorkspacesViewTests.view(RecordedServer([try Exchange("projects"), try Self.rows(30)]), width: 1024 - Rail.width - 4)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("ws-30") }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        let scroll = try #require(view.project.listScroll), list = view.project.list
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        let moved = EstimateMove.around(list) { view.project.on(.newWorkspace) }
        view.layoutSubtreeIfNeeded()
        #expect(moved, "no layout pass came as the create row opened")
        #expect(view.project.fieldHasKeys, "the field never took the keys: \(String(describing: window.firstResponder))")
        #expect(abs(Double(list.visibleRect.minY) - Double(list.rect(ofRow: 0).minY)) < 0.5, "the create row opened with the list's top at \(list.visibleRect.minY) pt, the Yours head at \(list.rect(ofRow: 0).minY) pt")
    }

    /// `list` scrolled `down` pt, then `arrive`: the row that was at its top, and how far it moved from
    /// there; 0, it stayed. A list held at its old offset instead moves it by the rows that came.
    static func topMoved(_ list: SailList, down: Double, _ arrive: () throws -> Void) throws -> (id: String, by: Double) {
        let scroll = try #require(list.enclosingScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: down))
        scroll.reflectScrolledClipView(scroll.contentView)
        list.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(abs(Double(list.visibleRect.minY) - down) < 0.5, "the list did not scroll \(down) pt down: \(list.visibleRect.minY)")
        let row = list.row(at: NSPoint(x: 1, y: list.visibleRect.minY)), id = try #require(SailList.id(list.entries[row]))
        let into = Double(list.visibleRect.minY - list.rect(ofRow: row).minY)
        try arrive()
        list.window?.contentView?.layoutSubtreeIfNeeded()
        let now = try #require(list.entries.firstIndex { SailList.id($0) == id }, "\(id) went")
        return (id, Double(list.visibleRect.minY - list.rect(ofRow: now).minY) - into)
    }

    /// Another Mac's new workspace arrives above the rows in view: the row at the list's top stays
    /// where it was, the new one above, out of view.
    @Test func aWorkspaceArrivingAboveLeavesTheRowAtTheTopInPlace() throws {
        func page(_ names: [String]) throws -> WorkspacesModel.Page {
            try #require(WorkspacesViewTests.page(names.map { WorkspaceRow(name: $0, instance: "harbor-" + $0, state: .known(.running), owner: "uday") }))
        }
        let names = (1 ... 30).map { String(format: "ws-%02d", $0) }
        let (project, window) = try WorkspacesViewTests.project(width: 1024 - Rail.width - 4 - LeftPanel.width.standard)
        defer { window.orderOut(nil) }
        project.render(try page(names))
        let top = try Self.topMoved(project.list, down: 300) { project.render(try page(["ws-00"] + names)) }
        #expect(abs(top.by) < 0.5, "\(top.id), at the list's top, moved \(top.by) pt as ws-00 arrived above it")
    }

    /// After another Mac's workspace arrives above the rows in view, or after a refresh that brought
    /// none, the scrolled list keeps the scroll the table makes as it prepares the rows coming into
    /// view and measures those it placed by their estimate (``EstimateMove``): it holds the rows
    /// shown in place while the person scrolls by a distance.
    @Test(arguments: [true, false])
    func aScrolledListKeepsTheTablesScrollAfterARefresh(_ arrives: Bool) throws {
        func page(_ names: [String]) throws -> WorkspacesModel.Page {
            try #require(WorkspacesViewTests.page(names.map { WorkspaceRow(name: $0, instance: "harbor-" + $0, state: .known(.running), owner: "uday") }))
        }
        let names = (1 ... 30).map { String(format: "ws-%02d", $0) }
        let (project, window) = try WorkspacesViewTests.project(width: 1024 - Rail.width - 4 - LeftPanel.width.standard)
        defer { window.orderOut(nil) }
        project.render(try page(names))
        let scroll = try #require(project.list.enclosingScrollView)
        _ = try Self.topMoved(project.list, down: 300) { project.render(try page(arrives ? ["ws-00"] + names : names)) }
        let before = scroll.contentView.bounds.minY
        let moved = EstimateMove.around(project.list, by: 40, in: .prepareContent) {
            project.list.prepareContent(in: project.list.visibleRect.offsetBy(dx: 0, dy: 40))
        }
        #expect(moved, "the table prepared no rows")
        #expect(abs(scroll.contentView.bounds.minY - before - 40) < 0.5, "the table's 40 pt from \(before) pt left the list at \(scroll.contentView.bounds.minY) pt")
    }

    /// A refresh leaves the list where the person scrolled it, the chosen row out of view: the
    /// choice is kept where it stands, not scrolled back to.
    @Test func aRefreshLeavesTheChosenRowWhereItWasScrolledAway() async throws {
        let (view, window) = try WorkspacesViewTests.view(RecordedServer([try Exchange("projects"), try Self.rows(30)]), width: 1024 - Rail.width - 4)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("ws-30") }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        let scroll = try #require(view.project.listScroll)
        view.project.list.choose("ws-01")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        await view.refresh()
        view.layoutSubtreeIfNeeded()
        #expect(view.project.list.chosen == "ws-01", "the refresh lost the choice: \(view.project.list.chosen ?? "nothing")")
        #expect(abs(Double(scroll.contentView.bounds.minY) - 300) < 0.5, "a refresh scrolled the list to \(scroll.contentView.bounds.minY) pt, back to the chosen row")
    }

    /// `names` listed as the control plane's projects in `model`.
    static func listed(_ names: [String], into model: inout WorkspacesModel) {
        _ = model.projectsListed(.success(ProjectList(projects: names.map { ProjectSummary(name: $0, containerStatus: .known(.running), template: .known(.ready)) }, total: names.count)))
    }

    /// A side panel showing `count` projects, in a window on screen 400 pt tall, and its model.
    static func panel(_ count: Int) throws -> (LeftPanel, WorkspacesModel, NSWindow) {
        var model = WorkspacesModel(person: WorkspacesViewTests.uday, on: .mac)
        listed((1 ... count).map { String(format: "project-%02d", $0) }, into: &model)
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = panel
        window.orderFront(nil)
        panel.render(model.panel)
        return (panel, model, window)
    }

    /// Another project arrives above the side panel's rows in view: the row at its top stays where
    /// it was.
    @Test func aProjectArrivingAboveLeavesThePanelsTopRowInPlace() throws {
        let (panel, first, window) = try Self.panel(30)
        var model = first
        defer { window.orderOut(nil) }
        let top = try Self.topMoved(panel.list, down: 300) {
            Self.listed(["project-00"] + (1 ... 30).map { String(format: "project-%02d", $0) }, into: &model)
            panel.render(model.panel)
        }
        #expect(abs(top.by) < 0.5, "\(top.id), at the panel's top, moved \(top.by) pt as project-00 arrived above it")
    }

    /// `scroll` sent to the end of its rows as far as it reaches straight after they came, before the
    /// window lays it out, as a wheel does (drive step `w21-the-panel-scrolled-part-way`); then the
    /// window laid out: where it was aimed, where it is, and where the end of its rows now is.
    static func scrolledToItsEnd(_ scroll: NSScrollView) -> (aimed: Double, at: Double, end: Double) {
        func end() -> Double { Double(scroll.documentView?.frame.height ?? 0) - Double(scroll.contentSize.height) }
        let aimed = end()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: aimed))
        scroll.reflectScrolledClipView(scroll.contentView)
        scroll.window?.contentView?.layoutSubtreeIfNeeded()
        return (aimed, Double(scroll.contentView.bounds.minY), end())
    }

    /// Projects come to a side panel that showed three, so its rows now run past it: a scroll to
    /// their end as soon as they came reaches it, the panel's height already the room it has, not
    /// its three rows'.
    @Test func thePanelReachesItsNewEndAsSoonAsProjectsCame() throws {
        let (panel, first, window) = try Self.panel(3)
        var model = first
        defer { window.orderOut(nil) }
        panel.layoutSubtreeIfNeeded()
        Self.listed((1 ... 20).map { String(format: "project-%02d", $0) }, into: &model)
        panel.render(model.panel)
        let end = Self.scrolledToItsEnd(panel.scroll)
        #expect(end.aimed > 0 && abs(end.at - end.aimed) < 0.5 && abs(end.at - end.end) < 0.5, "a scroll to the panel's end, \(end.aimed) pt as twenty projects came, ended at \(end.at) pt of \(end.end) pt")
    }

    /// Workspaces come to a list that showed three, so its rows now run past its frame: a scroll to
    /// their end as soon as they came reaches it, the frame already the room it has, not its three
    /// rows'; with a banner said over the page in the same answer too, which takes some of the room.
    @Test(arguments: [false, true])
    func theListReachesItsNewEndAsSoonAsWorkspacesCame(_ banner: Bool) throws {
        func page(_ count: Int, refused: String? = nil) throws -> WorkspacesModel.Page {
            try #require(WorkspacesViewTests.page((1 ... count).map { WorkspaceRow(name: String(format: "ws-%02d", $0), instance: String(format: "harbor-ws-%02d", $0), state: .known(.running), owner: "uday") }, refused: refused))
        }
        let (project, window) = try WorkspacesViewTests.project(width: 1024 - Rail.width - 4 - LeftPanel.width.standard)
        defer { window.orderOut(nil) }
        project.render(try page(3))
        project.layoutSubtreeIfNeeded()
        project.render(try page(30, refused: banner ? "That folder is not a workspace." : nil))
        let end = Self.scrolledToItsEnd(try #require(project.listScroll))
        #expect(end.aimed > 0 && abs(end.at - end.aimed) < 0.5 && abs(end.at - end.end) < 0.5, "a scroll to the list's end, \(end.aimed) pt as thirty workspaces came, ended at \(end.at) pt of \(end.end) pt")
    }

    /// R2-1: a half-typed name survives the create row being scrolled out of the window and back
    /// (the list makes only the rows on screen): the field holds the whole name and the keys.
    @Test func aHalfTypedNameSurvivesScrollingAwayAndBack() async throws {
        let (view, window) = try WorkspacesViewTests.view(RecordedServer([try Exchange("projects"), try Self.rows(30)]), width: 1024 - Rail.width - 4)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("ws-30") }, "\(view.text)")
        view.project.on(.newWorkspace)
        let half = try #require(window.firstResponder as? NSTextView, "the field never took the keys")
        half.insertText("half-", replacementRange: NSRange(location: NSNotFound, length: 0))
        let scroll = try #require(view.project.listScroll)
        for offset in [Double(scroll.documentView?.frame.height ?? 0) - Double(scroll.contentSize.height), 0] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        let rest = try #require(window.firstResponder as? NSTextView, "scrolled away and back, the field lost the keys to \(String(describing: window.firstResponder))")
        rest.insertText("name", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.project.fieldHasKeys && view.project.field.field.stringValue == "half-name", "the field holds \(view.project.field.field.stringValue)")
    }

    /// Minor 7: a list that fits does not bounce; one that runs past its frame does.
    @Test func onlyAScrollingListBounces() async throws {
        let (few, fewWindow, _) = try await WorkspacesViewTests.listed()
        defer { fewWindow.orderOut(nil) }
        few.layoutSubtreeIfNeeded()
        #expect(few.project.listScroll?.verticalScrollElasticity == NSScrollView.Elasticity.none, "three rows that fit bounce in their frame")
        let (many, manyWindow) = try WorkspacesViewTests.view(RecordedServer([try Exchange("projects"), try Self.rows(30)]), width: 1024 - Rail.width - 4)
        defer { manyWindow.orderOut(nil) }
        many.shown()
        #expect(await RunnerTabTests.until { many.text.contains("ws-30") }, "\(many.text)")
        many.layoutSubtreeIfNeeded()
        #expect(many.project.listScroll?.verticalScrollElasticity == NSScrollView.Elasticity.automatic, "thirty rows do not bounce")
    }

    /// Minor 4: a redraw (a list's answer, a change of look; never per frame) builds only the rows on
    /// screen: about a screenful of rows whatever the list's length, and the words of no row it did
    /// not make, so a return to building every row fails by count. The times for three hundred rows
    /// and for thirty are said, not bounded: a shared runner measured the same path from 20 to 61 ms.
    @Test func aLongListRedrawsOnlyWhatIsOnScreen() throws {
        func best(_ count: Int) throws -> (time: Duration, made: Int, words: Int) {
            let rows = (1 ... count).map { WorkspaceRow(name: String(format: "ws-%03d", $0), instance: String(format: "harbor-ws-%03d", $0), state: .known(.running), owner: $0.isMultiple(of: 2) ? "ana" : "uday") }
            let page = try #require(WorkspacesViewTests.page(rows))
            let (project, window) = try WorkspacesViewTests.project(width: 1024 - Rail.width - 4 - LeftPanel.width.standard)
            defer { window.orderOut(nil) }
            project.render(page)
            project.layoutSubtreeIfNeeded()
            var times: [Duration] = []
            let made = project.list.rowsMade, words = WorkspaceLine.made
            for _ in 0 ..< 3 {
                let start = ContinuousClock.now
                project.render(page)
                project.layoutSubtreeIfNeeded()
                times.append(ContinuousClock.now - start)
            }
            return (times.min() ?? .zero, (project.list.rowsMade - made) / 3, (WorkspaceLine.made - words) / 3)
        }
        let many = try best(300), few = try best(30)
        print("workspaces: a redraw makes \(many.made) rows in \(many.time) for three hundred, \(few.made) in \(few.time) for thirty")
        #expect(many.made <= few.made + 2 && many.made < 30, "a redraw of three hundred rows makes \(many.made) of them, thirty make \(few.made): not only those on screen")
        #expect(many.words == many.made && few.words == few.made, "a redraw made the words of \(many.words) rows for \(many.made) rows made of three hundred, \(few.words) for \(few.made) of thirty")
    }

    /// The narrow rows' actions column is the widest actions a row shows (a person's own stopped
    /// row: Start and Open, + and ⋯) and the design system's 8 pt before them, measured and said; the reach sweep, with the list holding the
    /// keys, checks a chosen row's actions fit it.
    @Test func theNarrowActionsColumnIsTheWidestActions() throws {
        let page = try #require(WorkspacesViewTests.page([WorkspaceRow(name: "pier", instance: "harbor-pier", state: .known(.stopped), owner: "uday")]))
        let (project, window) = try WorkspacesViewTests.project(width: WorkspacesViewTests.narrowestCard)
        defer { window.orderOut(nil) }
        project.render(page)
        #expect(window.makeFirstResponder(project.list))
        project.list.choose("pier")
        project.layoutSubtreeIfNeeded()
        let row = try #require(project.list.rowView(atRow: 1, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let buttons = WorkspacesViewTests.found(SailButton.self, in: row).filter { !$0.isHiddenOrHasHiddenAncestor }
        let boxes = buttons.map { row.convert($0.alignmentRect(forFrame: $0.frame), from: $0.superview) }
        let shown = (boxes.map(\.maxX).max() ?? 0) - (boxes.map(\.minX).min() ?? 0)
        print("workspaces: the narrow actions column is \(project.narrowActionsColumn) pt; a chosen stopped row's actions take \(shown) pt")
        #expect(buttons.map(\.title) == ["Start and Open", "New Session", "More"] && abs(Double(shown) + Look.Space.s - project.narrowActionsColumn) < 0.5, "the column is \(project.narrowActionsColumn) pt, the widest actions take \(shown) pt")
    }

    /// Twenty projects scroll between the panel's header and its bottom edge: the panel has no foot,
    /// the user menu saying who is signed in and where.
    @Test func twentyProjectsScrollToThePanelsBottom() throws {
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: LeftPanel.width.standard, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        var model = WorkspacesModel(person: WorkspacesViewTests.ana, on: .mac)
        let projects = (1 ... 20).map { ProjectSummary(name: "project-\($0)", containerStatus: .known(.running), template: .known(.ready)) }
        _ = model.projectsListed(.success(ProjectList(projects: projects, total: 20)))
        _ = model.choose("project-20")
        guard case let .shown(shown, _) = model.screen else { Issue.record("no panel: \(model.screen)"); return }
        panel.render(shown)
        panel.layoutSubtreeIfNeeded()
        let document = Double(panel.scroll.documentView?.frame.height ?? 0), room = Double(panel.scroll.frame.height)
        #expect(document > room + 1 && panel.scroll.verticalScroller is QuietScroller, "twenty projects (\(document) pt) in \(room) pt")
        #expect(near(panel.scroll.frame.maxY, panel.bounds.maxY), "the projects run to \(panel.scroll.frame.maxY) of \(panel.bounds.maxY)")
        let chosen = panel.list.rect(ofRow: panel.list.selectedRow)
        #expect(panel.scroll.contentView.documentVisibleRect.insetBy(dx: -0.5, dy: -0.5).contains(chosen), "the chosen project is not scrolled into view")
    }

    /// A project listed since the panel was last laid out is where a click finds it by the time
    /// anything is drawn: the panel sizes its scroll view to its rows, at the latest in the window's
    /// next layout pass, which runs before anything is drawn (main's drive on af09e04fd, step
    /// `w-l-lighthouse-chosen`, clicked before it once); a person, who clicks what is drawn, always
    /// finds it there.
    @Test func aProjectListedSinceTheLastLayoutIsWhereAClickFindsItOnceDrawn() throws {
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: LeftPanel.width.standard, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        window.orderFront(nil)
        var model = WorkspacesModel(person: WorkspacesViewTests.ana, on: .mac)
        func shown(_ names: [String]) throws -> WorkspacesModel.Panel {
            let projects = names.map { ProjectSummary(name: $0, containerStatus: .known(.running), template: .known(.ready)) }
            _ = model.projectsListed(.success(ProjectList(projects: projects, total: projects.count)))
            guard case let .shown(shown, _) = model.screen else { throw Unshown() }
            return shown
        }
        panel.render(try shown(["harbor"]))
        window.layoutIfNeeded()
        panel.render(try shown(["harbor", "demo", "lighthouse", "marina", "atlas", "keel", "quarry", "beacon", "tidewater"]))
        let row = try #require(panel.list.entries.firstIndex { if case let .item(item) = $0 { item.id == "lighthouse" } else { false } })
        func hit() -> NSView? {
            let rect = panel.list.rect(ofRow: row)
            let point = panel.list.convert(NSPoint(x: rect.minX + 24, y: rect.minY + min(rect.height, 52) / 2), to: nil)
            return panel.superview?.hitTest(point)
        }
        window.layoutIfNeeded()
        let after = hit()
        #expect(after?.isDescendant(of: panel.list) == true, "after the window's layout pass, lighthouse's place hit \(after.map { "\(type(of: $0))" } ?? "nothing"), not its row")
    }

    struct Unshown: Error {}

    /// The loading panel lists this Mac's workspaces under its name, then keeps the control plane's head, with no count, over
    /// its skeleton rows; each head starts on its rows' chevrons, its icon first, as the design's panel draws it.
    @Test(arguments: [Look.light, .dark])
    func theLoadingPanelHasItsHead(_ look: Look) throws {
        let panel = LeftPanel(look: look, mono: try LabelFont(directory: LookTests.fonts))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: LeftPanel.width.standard, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        panel.local = ("Uday’s MacBook Pro", try LocalWorkspacesViewTests.locals().all)
        panel.render(WorkspacesModel(person: WorkspacesViewTests.uday, on: .mac).panel)
        panel.layoutSubtreeIfNeeded()
        #expect(!panel.scroll.isHidden && panel.list.numberOfRows == 3, "the loading panel shows \(panel.list.numberOfRows) rows")
        let heads = try [0, 2].map { try #require(panel.list.view(atColumn: 0, row: $0, makeIfNecessary: true) as? HeadCell) }
        #expect(heads.map { $0.accessibilityLabel() } == ["Uday’s MacBook Pro", "127.0.0.1"], "the heads say \(heads.map { $0.accessibilityLabel() })")
        #expect(heads.map(\.leading) == [RowStyle.sidebarHead, RowStyle.sidebarHead], "the heads start \(heads.map(\.leading)) pt in")
        #expect(panel.tryAgain.isHidden && panel.emptyLine.isHidden, "the loading panel says it failed")
    }

    /// A group's head starts where its rows' chevrons do, left to right and right to left: the panel
    /// has one leading line (``RowStyle/sidebarHead``), by the ink drawn, not by two numbers. A shut
    /// chevron's point is inked 1.5 pt further in than an open one's foot, which the head stands on.
    /// A row's constraints are activated again once it is directed: a leading anchor's side is
    /// settled when its constraint is activated, and the row was made left to right.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aHeadStartsWhereItsRowsChevronsDo(_ direction: NSUserInterfaceLayoutDirection) throws {
        let panel = LeftPanel(look: .light, mono: try LabelFont(directory: LookTests.fonts))
        panel.userInterfaceLayoutDirection = direction
        panel.list.userInterfaceLayoutDirection = direction
        panel.local = ("Uday’s MacBook Pro", try LocalWorkspacesViewTests.locals().all)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: LeftPanel.width.standard, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        var model = WorkspacesModel(person: WorkspacesViewTests.uday, on: .mac)
        let projects = ["harbor", "dock"].map { ProjectSummary(name: $0, containerStatus: .known(.running), template: .known(.ready)) }
        _ = model.projectsListed(.success(ProjectList(projects: projects, total: projects.count)))
        panel.render(model.panel)
        panel.layoutSubtreeIfNeeded()
        let row = try #require(panel.list.entries.firstIndex { if case let .item(item) = $0 { item.id == "harbor" } else { false } }, "no row harbor")
        let head = try #require(panel.list.view(atColumn: 0, row: row - 1, makeIfNecessary: true) as? HeadCell, "no head over harbor")
        let rowView = try #require(panel.list.rowView(atRow: row, makeIfNecessary: true))
        func direct(_ view: NSView) {
            view.userInterfaceLayoutDirection = direction
            let held = view.constraints
            NSLayoutConstraint.deactivate(held)
            NSLayoutConstraint.activate(held)
            view.needsLayout = true
            view.subviews.forEach(direct)
        }
        direct(head)
        direct(rowView)
        head.layoutSubtreeIfNeeded()
        rowView.layoutSubtreeIfNeeded()
        let chevron = try #require(WorkspacesViewTests.found(SidebarRowCell.self, in: rowView).first?.disclosure, "harbor has no chevron")
        func start(_ view: NSView) throws -> Double {
            let ink = try #require(WorkbenchLookTests.ink(view, darkerThan: 700), "\(type(of: view)) drew nothing")
            let across = view.convert(NSRect(x: ink.minX, y: 0, width: ink.width, height: 1), to: panel.list)
            return direction == .rightToLeft ? Double(panel.list.bounds.width) - Double(across.maxX) : Double(across.minX)
        }
        let heads = try start(head), chevrons = try start(chevron)
        #expect(abs(heads - chevrons) <= 1.5, "the head's ink starts \(heads) pt in, its rows' chevrons \(chevrons) pt in (the head at \(head.convert(head.bounds, to: panel.list)), the chevron at \(chevron.convert(chevron.bounds, to: panel.list)))")
    }

    static let longHost = "sail.standardapplied.com", fortyHost = "eu-west.runners.sail.standardapplied.com"

    /// The control plane's head at the default, the least and the most panel width, left to right
    /// and right to left, says no count of projects, so the host has the head's width: a host that
    /// fits is drawn whole; one that does not yields to the head's end, cut in its middle with one
    /// ellipsis to end 8 pt before it (keeping all of its ends that fit), its tooltip saying it
    /// whole; and it yields so to a control the head holds at its end.
    @Test(arguments: [Look.light, .dark], [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func aLongHostYieldsToTheHeadsEnd(_ look: Look, _ direction: NSUserInterfaceLayoutDirection) throws {
        let mono = try LabelFont(directory: LookTests.fonts), font = mono.font(.key) as NSFont
        try #require(Self.fortyHost.count == 40)
        let cases: [(host: String, width: Double, cut: Bool)] = [
            ("127.0.0.1:7979", LeftPanel.width.standard, false), ("127.0.0.1:7979", LeftPanel.width.least, false),
            (Self.longHost, LeftPanel.width.standard, true), (Self.longHost, LeftPanel.width.least, true), (Self.longHost, LeftPanel.width.most, false),
            (Self.fortyHost, LeftPanel.width.standard, true), (Self.fortyHost, LeftPanel.width.least, true), (Self.fortyHost, LeftPanel.width.most, true),
        ]
        let glyph = Double(Draw.text("M", font, look.textTertiary, tracking: TextStyle.eyebrow.tracking).size().width)
        let rightToLeft = direction == .rightToLeft, home = try LocalWorkspacesViewTests.locals().all
        for (host, width, cut) in cases {
            let panel = LeftPanel(look: look, mono: mono)
            panel.local = ("Uday’s MacBook Pro", home)
            panel.resize(to: width)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            defer { window.orderOut(nil) }
            window.contentView = panel
            var model = WorkspacesModel(person: WorkspacesModel.Person(handle: "uday", admin: true, confirmed: true, controlPlane: "https://\(host)"), on: .mac)
            let projects = ["harbor", "dock", "pier"].map { ProjectSummary(name: $0, containerStatus: .known(.running), template: .known(.ready)) }
            _ = model.projectsListed(.success(ProjectList(projects: projects, total: projects.count)))
            panel.render(model.panel)
            panel.layoutSubtreeIfNeeded()
            let head = try #require(panel.list.view(atColumn: 0, row: 2, makeIfNecessary: true) as? HeadCell)
            head.userInterfaceLayoutDirection = direction
            let said = "\(host) at \(width) pt"
            try #require(head.accessibilityLabel() == host && head.bounds.width > 0, "\(said): the head says \(head.accessibilityLabel() ?? "nothing") in \(head.bounds)")
            #expect(panel.list.entries.contains { if case .head(host, nil, _, _, _) = $0 { true } else { false } }, "\(said): the head counts its projects")
            let whole = host.uppercased(), fitted = head.fitted.string, title = head.titleFrame, trailing = try #require(head.trailing)
            let end = rightToLeft ? trailing : Double(head.bounds.width) - trailing
            let room = rightToLeft ? Double(title.minX) - end - HeadCell.countGap : end - HeadCell.countGap - Double(title.maxX)
            #expect(room > -0.5, "\(said): the host at \(title) runs within \(HeadCell.countGap) pt of the head's end at \(end)")
            #expect((fitted != whole) == cut, "\(said): drawn as \(fitted) in \(title.width) pt")
            if cut {
                let ends = fitted.components(separatedBy: "\u{2026}")
                #expect(ends.count == 2 && whole.hasPrefix(ends[0]) && whole.hasSuffix(ends[1]) && abs(ends[0].count - ends[1].count) <= 1, "\(said): cut as \(fitted)")
                #expect(room < glyph, "\(said): \(room) pt left unused beside \(fitted)")
            }
            #expect(head.tip == (cut ? host : nil) && (head.tooltip?.shows == true) == cut, "\(said): the tooltip says \(head.tip ?? "nothing")")
            let gap = rightToLeft ? (end, Double(title.minX)) : (Double(title.maxX), end)
            #expect(!Self.inks(head, from: gap.0, to: gap.1, rightToLeft: rightToLeft), "\(said): ink between the host's \(title) and the head's end at \(end)")
            let control = NSView(frame: NSRect(x: rightToLeft ? end + HeadCell.countGap : end - HeadCell.countGap - 20, y: 0, width: 20, height: Double(head.bounds.height)))
            head.addSubview(control)
            let beside = head.titleFrame
            let besideRoom = rightToLeft ? Double(beside.minX) - Double(control.frame.maxX) : Double(control.frame.minX) - Double(beside.maxX)
            #expect(besideRoom > HeadCell.countGap - 0.5, "\(said): the host at \(beside) runs within \(HeadCell.countGap) pt of the control at \(control.frame)")
        }
    }

    /// Whether `view` draws, anywhere between `start` and `end` points across it, what its margin
    /// (3 pt in from its leading edge) does not.
    static func inks(_ view: NSView, from start: Double, to end: Double, rightToLeft: Bool) -> Bool {
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return true }
        view.cacheDisplay(in: view.bounds, to: image)
        let scale = Double(image.pixelsWide) / Double(view.bounds.width)
        let margin = Int((rightToLeft ? Double(view.bounds.width) - 3 : 3) * scale)
        func channels(_ x: Int, _ y: Int) -> [Double] {
            image.colorAt(x: x, y: y).map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent].map(Double.init) } ?? []
        }
        return (0 ..< image.pixelsHigh).contains { y in
            let ground = channels(margin, y)
            return (Int((start + 0.5) * scale) ..< max(Int((end - 0.5) * scale), Int((start + 0.5) * scale))).contains { x in
                zip(channels(x, y), ground).contains { abs($0 - $1) > 0.02 }
            }
        }
    }

    /// r3-2: the longest taken name at the narrowest card: "Show …" is cut at its end yet reads as a
    /// link (the line runs under Cancel and Create, which sit level with the box above it), and "or
    /// choose another name." keeps its whole width on the one line.
    @Test func aLongTakenNameNeverSqueezesTheWordsAfterIt() async throws {
        let server = RecordedServer([try Exchange("projects"), try WorkspacesReachTests.longRows(), try Exchange("refusal-conflict-workspace-exists")])
        let (view, window) = try WorkspacesViewTests.view(server, width: WorkspacesViewTests.narrowestCard)
        defer { window.orderOut(nil) }
        view.shown()
        #expect(await RunnerTabTests.until { view.text.contains("dock") }, "\(view.text)")
        view.project.on(.newWorkspace)
        view.project.field.field.stringValue = WorkspacesReachTests.long
        view.project.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        view.project.on(.create)
        #expect(await RunnerTabTests.until { !view.busy && view.text.contains("exists already") }, "\(view.text)")
        view.layoutSubtreeIfNeeded()
        view.project.list.layoutSubtreeIfNeeded()
        let row = try #require(view.project.list.rowView(atRow: 1, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let line = try #require(WorkspacesViewTests.found(CreateRow.self, in: row).first?.showLine)
        let show = try #require(line.arrangedSubviews.first as? LinkButton)
        let rest = try #require(line.arrangedSubviews.last as? NSTextField)
        #expect(Double(rest.frame.width) >= Double(rest.intrinsicContentSize.width) - 0.5, "the words after the link have \(rest.frame.width) of \(rest.intrinsicContentSize.width) pt")
        #expect(Double(show.frame.width) < Double(show.intrinsicContentSize.width) && show.frame.width > 40, "the link is \(show.frame.width) pt of \(show.intrinsicContentSize.width)")
        #expect(Double(line.frame.height) < 2 * TextStyle.small.size, "the show line wraps to \(line.frame.height) pt")
    }

    /// r3-3: an owner whose account is not active fits the owner's 104 pt column, never cut.
    @Test func anInactiveOwnerFitsItsColumn() throws {
        let page = try #require(WorkspacesViewTests.page([WorkspaceRow(name: "gone", instance: "harbor-gone", state: .known(.stopped), owner: WorkspaceRow.removedOwner)], for: WorkspacesViewTests.ana))
        let (project, window) = try WorkspacesViewTests.project(width: 1024 - Rail.width - 4 - LeftPanel.width.standard)
        defer { window.orderOut(nil) }
        project.render(page)
        project.layoutSubtreeIfNeeded()
        let line = try #require(WorkspacesViewTests.lines(project.list).first)
        let whose = try #require(line.whose)
        let label = try #require(WorkspacesViewTests.found(NSTextField.self, in: whose).first)
        #expect(label.stringValue == "inactive" && Double(label.frame.width) >= Double(label.intrinsicContentSize.width) - 0.5, "\(label.stringValue) has \(label.frame.width) of \(label.intrinsicContentSize.width) pt")
    }
}
