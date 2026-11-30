import AppKit
@testable import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminalWire
import SailTestPasskey
import SailWorkbench
import Synchronization
import Testing

/// This Mac's workspaces as a person meets them: the panel's group headed by the Mac's name, Home
/// first, a folder added with the chooser, a workspace's page with its shells, New Shell, its tabs
/// called by it, Remove, a folder gone or closed to Sail, and Files reading a folder. Each runs on a
/// home folder of its own; only the chooser's answer, the pointer, the terminal host and the looks
/// at the disk are a test's.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct LocalWorkspacesViewTests {
    init() {
        ExitWatch.install()
    }

    /// A home folder of a test's own holding `folders`, made now.
    static func folder(_ folders: [String] = []) throws -> String {
        let home = FileManager.default.temporaryDirectory.appending(path: "sail-home-\(UUID().uuidString.prefix(8))")
        for folder in folders + ["."] {
            try FileManager.default.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
        return home.path
    }

    /// This Mac's workspaces on a home of a test's own holding `folders`, kept in defaults of its
    /// own, each look run by `run` when given.
    static func locals(_ folders: [String] = [], run: (@Sendable (String, @escaping @Sendable () -> Void) -> Void)? = nil) throws -> LocalWorkspaces {
        let home = try Self.folder(folders), defaults = ReattachTests.defaults()
        return run.map { LocalWorkspaces(home: home, defaults: defaults, run: $0) } ?? LocalWorkspaces(home: home, defaults: defaults)
    }

    /// Each of `names`, folders in `locals`' home, added.
    static func add(_ names: [String], to locals: LocalWorkspaces) async throws {
        for name in names {
            _ = try await locals.add(locals.home + "/" + name)
        }
    }

    /// The panel's group as a line each: the head's words as drawn, then each row's name, its glyph,
    /// its note and whether it has its +.
    static func group(_ panel: LeftPanel) throws -> [String] {
        let rows = try panel.list.entries.compactMap { entry -> String? in
            guard case let .item(item) = entry, item.id.hasPrefix("/") else { return nil }
            let cell = try PanelTreeTests.cell(item.id, in: panel).cell
            return [cell.label.stringValue, cell.tile?.icon?.rawValue ?? "-", cell.note?.stringValue ?? "-", cell.plus == nil ? "no +" : "+"].joined(separator: " ")
        }
        return [try Self.head(panel).fitted.string] + rows
    }

    static func head(_ panel: LeftPanel) throws -> HeadCell {
        panel.list.layoutSubtreeIfNeeded()
        let row = try #require(panel.list.rowView(atRow: 0, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        return try #require(WorkspacesViewTests.found(HeadCell.self, in: row).first, "the panel's first row is no head")
    }

    /// A Workspaces section signed in on `locals`, its projects listed, this Mac named `name`.
    static func view(_ locals: LocalWorkspaces, name: String = "Uday’s MacBook Pro", width: Double = 1000) async throws -> (WorkspacesView, KeyWindow) {
        let server = RecordedServer([try Exchange("projects"), try Exchange("workspaces-three")])
        let (view, window) = try WorkspacesViewTests.view(server, width: width, locals: locals)
        view.macName = { name }
        view.terminals = { _ in .listed([]) }
        view.panel.list.pointer = { nil }
        view.shown()
        try #require(await RunnerTabTests.until { view.text.contains("dock") }, "nothing listed: \(view.text)")
        return (view, window)
    }

    /// The app on a home of its own holding `folders`, all added, its terminals at `door`, restored,
    /// signed in to a control plane that lists nothing.
    static func shell(_ door: FakeRunnerDoor, folders: [String] = []) async throws -> ShellApp {
        let file = FileManager.default.temporaryDirectory.appending(path: "sail-local-\(UUID().uuidString.prefix(8)).json")
        let shell = try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in SoftwarePasskey(file: file) }, vault: MemoryVaultOf(), defaults: ReattachTests.defaults(),
            home: try Self.folder(folders), host: ThisMacEndingTests.host(at: door)
        )
        try await Self.add(folders, to: shell.thisMac.locals)
        shell.workspaces.person = WorkspacesViewTests.uday
        shell.workspaces.client = SailClient(transport: RecordedServer([]), token: "tok")
        shell.workspaces.macName = { "Uday’s MacBook Pro" }
        shell.workspaces.shown()
        shell.thisMac.restoreOnce()
        try #require(await RunnerTabTests.until(10) { shell.thisMac.restored }, "the restore never ended")
        return shell
    }

    /// The titles of `bench`'s tabs, in order.
    static func titles(_ bench: WorkbenchView) -> [String] {
        bench.model.tabs.map { bench.model.title(of: $0.id) }
    }

    /// The item titled `title` of `menu` run, as a person picks it.
    static func pick(_ title: String, in menu: NSMenu?) throws {
        let menu = try #require(menu, "no menu")
        let index = try #require(menu.items.firstIndex { $0.title == title }, "the menu offers \(menu.items.map(\.title)), not \(title)")
        menu.performActionForItem(at: index)
    }

    /// The group is headed by the Mac's name with Add Workspace at its end; a long name is cut at
    /// its end, at the panel's standard width and its least, clear of the +; with no name found it
    /// says This Mac (the computer's name, else the host's without ".local", else This Mac).
    @Test func theGroupIsHeadedByTheMacsNameCutAtItsEnd() async throws {
        #expect(LocalWords.macName(computer: "Uday’s MacBook Pro", host: "ud.local") == "Uday’s MacBook Pro")
        #expect(LocalWords.macName(computer: " ", host: "ud.local") == "ud" && LocalWords.macName(computer: nil, host: nil) == "This Mac")
        let (view, window) = try await Self.view(try Self.locals())
        defer { window.orderOut(nil) }
        let group = try Self.group(view.panel)
        #expect(group == ["UDAY’S MACBOOK PRO", "Home house - +"], "\(group)")
        #expect(WorkspacesViewTests.said(view.panel.list.entries).first == "head Uday’s MacBook Pro - laptop")
        let add = view.panel.addWorkspace
        #expect(add.superview is HeadCell && add.accessibilityLabel() == "Add Workspace" && add.tooltip != nil, "the head's + is \(String(describing: add.accessibilityLabel()))")
        let long = "Uday’s MacBook Pro Max with the Longest Name"
        view.macName = { long }
        view.localsChanged()
        for width in [LeftPanel.width.standard, LeftPanel.width.least] {
            view.panel.setFrameSize(NSSize(width: width, height: view.panel.frame.height))
            view.panel.layoutSubtreeIfNeeded()
            let head = try Self.head(view.panel), drawn = head.fitted.string
            #expect(drawn.hasSuffix("…") && long.uppercased().hasPrefix(String(drawn.dropLast())) && drawn.count > 8, "\(width) pt: the head says \(drawn)")
            #expect(head.titleFrame.maxX <= view.panel.addWorkspace.frame.minX - HeadCell.countGap + 0.5, "\(width) pt: the name ends at \(head.titleFrame.maxX), the + starts at \(view.panel.addWorkspace.frame.minX)")
        }
        view.macName = { LocalWords.macName(computer: nil, host: "") }
        view.localsChanged()
        #expect(try Self.head(view.panel).fitted.string == "THIS MAC")
    }

    /// Home first with its house, then the folders added A to Z with their folder, two of one name
    /// telling their parents; no row has a disclosure or a pill, and each offers New Shell.
    @Test func homeIsFirstThenAToZAndTwoOfOneNameShowTheirParent() async throws {
        let locals = try Self.locals(["zeta", "alpha", "work/app", "play/app"])
        try await Self.add(["zeta", "work/app", "alpha", "play/app"], to: locals)
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        let group = try Self.group(view.panel)
        #expect(group.dropFirst() == ["Home house - +", "alpha folder - +", "play/app folder - +", "work/app folder - +", "zeta folder - +"], "\(group)")
        for path in locals.all.map(\.path) {
            let cell = try PanelTreeTests.cell(path, in: view.panel).cell
            #expect(cell.disclosure == nil && cell.tile?.bare == true, "\(path)")
        }
        let alpha = locals.home + "/alpha", weight = { (path: String) in
            try NSFontManager.shared.weight(of: #require(PanelTreeTests.cell(path, in: view.panel).cell.label.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont))
        }
        view.panel.onChoose(alpha)
        view.localsChanged()
        await locals.refresh()
        #expect(try weight(alpha) > weight(locals.home + "/zeta"), "the chosen row is not drawn at full weight")
    }

    /// A row chosen in the list, as a click chooses it, keeps its full weight on the row drawn while
    /// the panel fills its rows anew: a folder added, then a new look, as the drive's frames go.
    @Test func aRowChosenInTheListKeepsItsWeightAsThePanelFillsAnew() async throws {
        let locals = try Self.locals(["sail", "notes"])
        try await Self.add(["sail"], to: locals)
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        let sail = locals.home + "/sail"
        let weight = { (path: String) throws -> Int in
            let font = try PanelTreeTests.cell(path, in: view.panel).cell.label.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            return NSFontManager.shared.weight(of: try #require(font))
        }
        view.panel.list.choose(sail)
        try #require(await RunnerTabTests.until { view.text.hasPrefix("Workspaces\nsail\n") }, "choosing sail's row showed \(view.text)")
        let fills = view.panel.list.fills
        try await Self.add(["notes"], to: locals)
        view.localsChanged()
        view.look = .dark
        #expect(view.panel.list.fills > fills && view.panel.list.chosen == sail && view.panel.list.blankRows.isEmpty, "the panel filled \(view.panel.list.fills - fills) times")
        #expect(try weight(sail) > weight(locals.home + "/notes"), "the chosen row is drawn at the rest weight once the panel filled anew")
    }

    /// Add Workspace on the head asks the chooser, its button saying Add, and lists and chooses the
    /// folder chosen, its page opening with no shell; the same folder again, through a link, is
    /// chosen, not added; Cancel changes nothing. Its + is in flight while the folder is looked at.
    /// A folder refused is said where the person is: over the project's page shown, or over the
    /// workspace's page shown.
    @Test func addWorkspaceListsTheChosenFolderOrChoosesTheOneListingIt() async throws {
        let locals = try Self.locals(["sail", "notes"])
        try FileManager.default.createSymbolicLink(atPath: locals.home + "/link", withDestinationPath: locals.home + "/sail")
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        var asked: [String] = [], answers: [String?] = ["/", locals.home + "/sail", locals.home + "/link", nil, "/"]
        view.chooseFolder = { prompt, _, answer in
            asked.append(prompt)
            answer(answers.removeFirst())
        }
        let refused = "is a whole disk. Add a folder on it."
        try NewSessionPanelTests.press(view.panel.addWorkspace)
        try #require(await RunnerTabTests.until { view.text.contains(refused) }, "a refusal over a project's page was not said: \(view.text)")
        #expect(view.text.contains("dock") && view.panel.list.chosen?.hasPrefix("/") != true && locals.all.count == 1, "\(view.text)")
        try NewSessionPanelTests.press(view.panel.addWorkspace)
        #expect(view.panel.addWorkspace.busyWord == "Adding", "the + is not in flight while the folder is looked at")
        let sail = locals.home + "/sail"
        try #require(await RunnerTabTests.until { view.panel.list.chosen == sail }, "sail was not chosen: \(view.text)")
        #expect(view.panel.addWorkspace.busyWord == nil && asked == ["Add", "Add"])
        #expect(view.text == ["Workspaces", "sail", "~/sail", "No shells open"].joined(separator: "\n"), "\(view.text)")
        view.panel.onChoose(locals.home)
        try NewSessionPanelTests.press(view.panel.addWorkspace)
        try #require(await RunnerTabTests.until { view.panel.list.chosen == sail }, "the same folder through a link was not chosen")
        #expect(locals.all.map(\.name) == ["Home", "sail"], "the same folder was added twice: \(locals.all.map(\.name))")
        try NewSessionPanelTests.press(view.panel.addWorkspace)
        #expect(asked == ["Add", "Add", "Add", "Add"] && locals.all.count == 2 && view.panel.list.chosen == sail && view.panel.addWorkspace.busyWord == nil)
        try NewSessionPanelTests.press(view.panel.addWorkspace)
        try #require(await RunnerTabTests.until { view.text.contains(refused) }, "a refusal over the workspace's page was not said: \(view.text)")
        #expect(view.panel.list.chosen == sail && WorkspacesViewTests.found(Banner.self, in: view.local).first?.tone == .error, "\(view.text)")
    }

    /// Add Workspace asked again (File ▸ Add Workspace) while the folder chosen first is still looked
    /// at asks nothing; that folder is then added and chosen.
    @Test func addWorkspaceAsksNothingWhileTheFolderChosenIsLookedAt() async throws {
        let looks = HeldLooks()
        let locals = try Self.locals(["sail", "notes"]) { looks.run($0, $1) }
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        let sail = locals.home + "/sail"
        var asked = 0
        view.chooseFolder = { _, _, answer in
            asked += 1
            answer(asked == 1 ? sail : locals.home + "/notes")
        }
        looks.hold(sail)
        try NewSessionPanelTests.press(view.panel.addWorkspace)
        try #require(await RunnerTabTests.until { view.panel.addWorkspace.busyWord == "Adding" }, "the + is not in flight while sail is looked at")
        view.addWorkspace()
        #expect(asked == 1, "Add Workspace asked again while the folder chosen was still looked at")
        looks.release(sail)
        try #require(await RunnerTabTests.until { view.panel.list.chosen == sail }, "sail was not chosen: \(view.text)")
        #expect(locals.all.map(\.name) == ["Home", "sail"] && view.panel.addWorkspace.busyWord == nil, "\(locals.all.map(\.name))")
    }

    /// With no page of a project's or a workspace's shown (no project yet), a folder refused is said
    /// over Home's page, chosen to say it.
    @Test func aFolderRefusedWithNoPageToSayItOnIsSaidOverHome() async throws {
        let locals = try Self.locals()
        let (view, window) = try WorkspacesViewTests.view(RecordedServer([try Exchange("projects-none")]), locals: locals)
        defer { window.orderOut(nil) }
        view.chooseFolder = { _, _, answer in answer("/") }
        view.shown()
        try #require(await RunnerTabTests.until { view.text != "Workspaces" }, "nothing listed: \(view.text)")
        try NewSessionPanelTests.press(view.panel.addWorkspace)
        try #require(await RunnerTabTests.until { view.text.contains("is a whole disk. Add a folder on it.") }, "the refusal was not said: \(view.text)")
        #expect(view.panel.list.chosen == locals.home && view.local.workspaceName == "Home", "\(view.text)")
    }

    /// A workspace's page: its name, its folder in mono, its shells a row each (Shell, Shell 2,
    /// the panel's square and Running or how it ended, no pill); New Shell at the top right only
    /// while shells are listed (the empty state's is the one primary); ⋯ holds Show in Finder, Copy
    /// Path and Remove from Sail, as the row's right-click menu does, and Home's no Remove.
    @Test func aWorkspacesPageListsItsShellsWithNewShellAndItsMenu() async throws {
        let locals = try Self.locals(["sail"])
        try await Self.add(["sail"], to: locals)
        let sail = locals.home + "/sail"
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        let shells = [LocalSession(pane: PaneID(1), title: "sail", ended: nil), LocalSession(pane: PaneID(2), title: "sail 2", ended: "exited 3 · 11:02")]
        var listed: [LocalSession] = []
        view.terminals = { $0 == sail ? .listed(listed) : .listed([]) }
        view.panel.onChoose(sail)
        #expect(view.local.newShell.isHidden && WorkspacesViewTests.found(EmptyState.self, in: view.local).first?.actions.map(\.title) == ["New Shell"])
        listed = shells
        view.localsChanged()
        #expect(view.text == ["Workspaces", "sail", "~/sail", "Shell · Running", "Shell 2 · Exited 3 · 11:02"].joined(separator: "\n"), "\(view.text)")
        let lede = view.local.skeleton.lede.attributedStringValue
        #expect(!view.local.newShell.isHidden && (lede.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true, "the folder is not in mono")
        let lines = WorkspacesViewTests.lines(view.local.list)
        #expect(lines.map(\.title.stringValue) == ["Shell", "Shell 2"] && lines.allSatisfy { $0.pill == nil && $0.place.isHidden }, "\(lines.map(\.title.stringValue))")
        let menu = ["Show in Finder", "Copy Path", "Remove from Sail"]
        #expect(view.local.more.menu?.items.filter { !$0.isSeparatorItem }.map(\.title) == menu && view.local.more.target === MenuOpener.shared, "\(view.local.more.menu?.items.map(\.title) ?? [])")
        #expect(try #require(view.panel.list.entries.compactMap { if case let .item(item) = $0, item.id == sail { item } else { nil } }.first).actions.map(\.title) == menu)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)"))
        view.copied = pasteboard
        try Self.pick("Copy Path", in: view.local.more.menu)
        #expect(pasteboard.string(forType: .string) == sail)
        listed = [shells[1], LocalSession(pane: PaneID(3), title: "sail 3", ended: nil)]
        view.localsChanged()
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        let asked = try #require(view.removing, "Remove asked nothing")
        #expect(asked.body.stringValue == "Its shell ends. The folder stays.", "an ended shell was counted: \(asked.body.stringValue)")
        var chooser = 0
        view.chooseFolder = { _, _, _ in chooser += 1 }
        try NewSessionPanelTests.press(view.panel.addWorkspace)
        #expect(window.attachedSheet != nil && chooser == 0, "Add Workspace asked over the question open")
        try NewSessionPanelTests.press(asked.cancel)
        view.panel.onChoose(locals.home)
        #expect(view.local.more.menu?.items.map(\.title) == ["Show in Finder", "Copy Path"], "Home offers Remove")
    }

    /// The row's + opens a shell in its folder at once, no New Session asked, and Terminals show it;
    /// a local tab is called by its workspace ("sail", "sail 2"), its bar saying the workspace and
    /// its folder, and one opened in no workspace's folder is Home's.
    @Test func theRowsPlusOpensAShellAtOnceCalledByItsWorkspace() async throws {
        let locals = try Self.locals(["sail"])
        try await Self.add(["sail"], to: locals)
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        var asked: [LocalWorkspaceView.Act] = []
        view.onLocal = { asked.append($0) }
        let sail = locals.home + "/sail"
        try NewSessionPanelTests.press(try PanelTreeTests.cell(sail, in: view.panel).cell.plus)
        try #require(await RunnerTabTests.until { !asked.isEmpty }, "the + asked nothing")
        #expect(asked == [.newShell(sail)] && !view.newSession.isOpen && view.panel.list.chosen == sail, "the + asked \(asked)")
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, path = bench.locals.home + "/sail"
        for _ in 0 ..< 2 {
            shell.select(.workspaces)
            shell.workspaces.onLocal(.newShell(path))
            #expect(shell.rail.selected == .sessions, "Terminals were not shown")
        }
        try #require(await RunnerTabTests.until(10) { Self.titles(bench) == ["sail", "sail 2"] }, "the tabs are \(Self.titles(bench))")
        let tab = try #require(bench.model.selectedTab)
        #expect(bench.barWords(of: tab).place == "sail · ~/sail" && bench.model.panes[tab.focused]?.place == .thisMac(folder: path))
        bench.openShell(in: "/")
        let home = try #require(bench.model.selectedTab)
        #expect(Self.titles(bench) == ["sail", "sail 2", "Home"] && bench.barWords(of: home).place == "Home · ~")
        #expect(await RunnerTabTests.until(10) { door.sessions.count == 3 }, "\(door.sessions)")
    }

    /// Remove from Sail asks once on the window, counting the shells still running ("Remove sail?
    /// Its 2 shells end. The folder stays."), Cancel on the left changing nothing; confirmed, its
    /// shells end and their tabs close, the folder stays, and Home is shown. With none open it says
    /// only that the folder stays. Home offers no Remove, and asking for it asks nothing.
    @Test func removeAsksOnceThenEndsItsShellsAndLeavesTheFolder() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail", "notes"])
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail", notes = bench.locals.home + "/notes"
        bench.openShell(in: sail)
        bench.openShell(in: sail)
        bench.openShell(in: bench.locals.home)
        try #require(await RunnerTabTests.until(10) { door.sessions.count == 3 }, "\(door.sessions)")
        shell.select(.workspaces)
        view.panel.onChoose(sail)
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        let asked = try #require(view.removing, "Remove asked nothing")
        #expect(asked.title.stringValue == "Remove sail?" && asked.body.stringValue == "Its 2 shells end. The folder stays." && asked.confirm.title == "Remove")
        #expect(asked.cancel.frame.maxX <= asked.confirm.frame.minX, "Cancel \(asked.cancel.frame) is not left of Remove \(asked.confirm.frame)")
        try NewSessionPanelTests.press(asked.cancel)
        #expect(view.removing == nil && bench.locals.workspace(sail) != nil && Self.titles(bench) == ["sail", "sail 2", "Home"])
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        try NewSessionPanelTests.press(try #require(view.removing).confirm)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench) == ["Home"] && door.sessions.count == 1 }, "the tabs are \(Self.titles(bench)), \(door.sessions)")
        #expect(bench.locals.workspace(sail) == nil && FileManager.default.fileExists(atPath: sail) && view.local.workspaceName == "Home" && view.panel.list.chosen == bench.locals.home)
        view.panel.onChoose(notes)
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        #expect(view.removing?.body.stringValue == "The folder stays." && view.removing?.title.stringValue == "Remove notes?")
        try NewSessionPanelTests.press(try #require(view.removing).confirm)
        view.panel.onChoose(bench.locals.home)
        #expect(LocalWorkspaceView.menu(bench.locals.homeWorkspace) { _ in }.map(\.title) == ["Show in Finder", "Copy Path"])
        view.local.on(.remove(bench.locals.home))
        #expect(view.removing == nil && bench.locals.all.map(\.name) == ["Home"] && door.sessions.count == 1)
    }

    /// A folder gone says Not found on its row, which loses its +; its page says Folder not found
    /// with Choose Folder and Remove, no New Shell; its open shell keeps running in its tab. The
    /// folder back, so is the row; Choose Folder lists the folder chosen in its place.
    @Test func aGoneFolderSaysNotFoundAndComesBack() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["notes", "papers"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, locals = bench.locals, notes = locals.home + "/notes"
        bench.openShell(in: notes)
        try #require(await RunnerTabTests.until(10) { door.sessions.count == 1 }, "\(door.sessions)")
        shell.select(.workspaces)
        view.panel.onChoose(notes)
        try FileManager.default.removeItem(atPath: notes)
        await locals.refresh()
        let gone = try Self.group(view.panel)
        #expect(gone.dropFirst() == ["Home house - +", "notes folder Not found no +", "papers folder - +"], "\(gone)")
        let goneState = try #require(WorkspacesViewTests.found(EmptyState.self, in: view.local).first, "no gone state: \(view.text)")
        #expect(goneState.actions.map(\.title) == ["Choose Folder", "Remove"] && view.local.newShell.isHidden && view.local.newShellIcon.isHidden)
        #expect(view.text == ["Workspaces", "notes", "~/notes", "Folder not found"].joined(separator: "\n"), "\(view.text)")
        #expect(door.sessions.count == 1 && Self.titles(bench) == ["notes"], "the gone folder's shell ended: \(door.sessions), \(Self.titles(bench))")
        try FileManager.default.createDirectory(atPath: notes, withIntermediateDirectories: false)
        await locals.refresh()
        let back = try Self.group(view.panel)
        #expect(back.dropFirst().first { $0.hasPrefix("notes") } == "notes folder - +" && view.text.hasSuffix("\nShell · Running"), "\(back), \(view.text)")
        try FileManager.default.removeItem(atPath: notes)
        await locals.refresh()
        var asked: [String] = []
        let moved = locals.home + "/elsewhere"
        try FileManager.default.createDirectory(atPath: moved, withIntermediateDirectories: false)
        view.chooseFolder = { prompt, _, answer in
            asked.append(prompt)
            answer(moved)
        }
        try NewSessionPanelTests.press(try #require(WorkspacesViewTests.found(EmptyState.self, in: view.local).first?.actions.first))
        try #require(await RunnerTabTests.until { view.panel.list.chosen == moved }, "the folder chosen was not listed: \(locals.all.map(\.path))")
        #expect(asked == ["Choose Folder"] && locals.all.map(\.name) == ["Home", "elsewhere", "papers"] && view.local.workspaceName == "elsewhere")
    }

    /// A folder Sail may not read says so over its shells, "Sail may not read Documents.", with
    /// Open Settings only while this Mac's privacy keeps Sail out; its shells still open. A folder's
    /// own permissions, read from the disk, say the same with nothing to open.
    @Test func aFolderSailMayNotReadSaysSoWithOpenSettingsForPrivacyAlone() async throws {
        let (local, window) = try Self.page(width: 900)
        defer { window.orderOut(nil) }
        var acts: [LocalWorkspaceView.Act] = []
        local.on = { acts.append($0) }
        for privacy in [true, false] {
            let papers = LocalWorkspace(path: "/Users/ud/Documents/papers", name: "papers", shownPath: "~/Documents/papers", isHome: false, presence: .mayNotRead("Documents", privacy: privacy))
            local.render(LocalWorkspaceView.Shown(workspace: papers, terminals: .listed([])))
            let banner = try #require(WorkspacesViewTests.found(Banner.self, in: local).first, "no banner")
            #expect(local.text.contains("Sail may not read Documents.") && banner.tone == .warning && (banner.action?.title == "Open Settings") == privacy, "privacy \(privacy)")
            #expect(WorkspacesViewTests.found(EmptyState.self, in: local).first?.actions.map(\.title) == ["New Shell"])
            if privacy { try NewSessionPanelTests.press(banner.action) }
        }
        #expect(acts == [.openSettings])
        let locals = try Self.locals(["locked/notes"])
        try await Self.add(["locked/notes"], to: locals)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locals.home + "/locked")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locals.home + "/locked") }
        await locals.refresh()
        let notes = try #require(locals.workspace(locals.home + "/locked/notes"))
        local.render(LocalWorkspaceView.Shown(workspace: notes, terminals: .listed([])))
        #expect(local.text.contains("Sail may not read notes.") && WorkspacesViewTests.found(Banner.self, in: local).first?.action == nil, "\(local.text)")
    }

    /// A workspace's page alone, `width` wide, in a key window.
    static func page(width: Double, look: Look = .light) throws -> (LocalWorkspaceView, KeyWindow) {
        let local = LocalWorkspaceView(look: look, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = local
        window.orderFront(nil)
        return (local, window)
    }

    /// Files for a local tab reads its workspace's folder from the disk, the bar naming the
    /// workspace, its whole name a tooltip only while cut; it only reads: a row offers Reveal in
    /// Terminal alone, and nothing is dragged.
    @Test func filesForALocalTabReadItsFolderAndOnlyRead() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, sail = bench.locals.home + "/sail"
        try Data("# notes\n".utf8).write(to: URL(filePath: sail + "/notes.md"))
        shell.select(.sessions)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench).last == "sail" }, "\(Self.titles(bench))")
        #expect(bench.filesCommand.enabled, "\(bench.filesCommand)")
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench), "no files panel for a local tab")
        try #require(await RunnerTabTests.until(10) { panel.tree.folders[panel.tree.root]?.entries.contains { $0.name == "notes.md" } == true }, "the folder was not listed")
        #expect(!bench.bar.root.isHidden && bench.bar.root.stringValue == "sail" && panel.tree.onThisMac, "the bar names \(bench.bar.root.stringValue)")
        #expect(panel.rowActions(FileName(sail + "/notes.md")).map(\.title) == ["Reveal in Terminal"] && panel.list.moves == nil)
        #expect(bench.bar.rootTip.text == "sail" && !bench.bar.rootTip.shows, "a whole name's tooltip shows")
        let long = "a-folder-whose-name-runs-far-past-the-files-panels-header"
        try FileManager.default.createDirectory(atPath: bench.locals.home + "/" + long, withIntermediateDirectories: false)
        try await Self.add([long], to: bench.locals)
        bench.openShell(in: bench.locals.home + "/" + long)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench).last == long }, "\(Self.titles(bench))")
        bench.toggleFiles(nil)
        try #require(await RunnerTabTests.until(10) { !bench.bar.root.isHidden && bench.bar.root.stringValue == long }, "the bar names \(bench.bar.root.stringValue)")
        bench.bar.layoutSubtreeIfNeeded()
        #expect(bench.bar.root.frame.width < bench.bar.root.intrinsicContentSize.width && bench.bar.rootTip.text == long && bench.bar.rootTip.shows, "a cut name has no tooltip")
        #expect(bench.bar.placeTip.text == "\(long) · ~/\(long)" && bench.bar.placeTip.shows == (bench.bar.place.frame.width < bench.bar.place.intrinsicContentSize.width))
    }

    /// New Shell waits for its folder's look, however long macOS's question takes, its button and
    /// the row's + in flight meanwhile; the person gone to another workspace (and back), or the
    /// folder gone meanwhile, the answer starts nothing, and the next New Shell starts its own alone.
    @Test func newShellWaitsForTheLookAndStartsNothingOnceThePersonMovedOn() async throws {
        let looks = HeldLooks()
        let locals = try Self.locals(["notes", "sail"]) { looks.run($0, $1) }
        try await Self.add(["notes", "sail"], to: locals)
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        let notes = locals.home + "/notes", sail = locals.home + "/sail"
        var started: [LocalWorkspaceView.Act] = []
        view.onLocal = { started.append($0) }
        view.terminals = { _ in .listed([]) }
        looks.hold(notes)
        view.panel.onChoose(notes)
        let newShell = try #require(WorkspacesViewTests.found(EmptyState.self, in: view.local).first?.actions.first)
        try NewSessionPanelTests.press(newShell)
        let flying = try #require(WorkspacesViewTests.found(EmptyState.self, in: view.local).first?.actions.first)
        let plus = try PanelTreeTests.cell(notes, in: view.panel).cell.plus
        #expect(flying.busyWord == "Opening" && plus?.busyWord == "Opening" && started.isEmpty)
        view.panel.onChoose(sail)
        view.panel.onChoose(notes)
        looks.release(notes)
        _ = await locals.open(notes)
        view.panel.onChoose(sail)
        looks.hold(sail)
        try NewSessionPanelTests.press(try #require(WorkspacesViewTests.found(EmptyState.self, in: view.local).first?.actions.first))
        try FileManager.default.removeItem(atPath: sail)
        looks.release(sail)
        try #require(await RunnerTabTests.until { locals.workspace(sail)?.presence == .notFound && view.text.hasSuffix("\nFolder not found") }, "\(view.text)")
        #expect(started.isEmpty, "an answer the person left (gone to sail and back), or a folder gone, started a shell: \(started)")
        view.panel.onChoose(notes)
        try NewSessionPanelTests.press(try #require(WorkspacesViewTests.found(EmptyState.self, in: view.local).first?.actions.first))
        try #require(await RunnerTabTests.until { !started.isEmpty }, "New Shell on notes started nothing")
        #expect(started == [.newShell(notes)], "an answer the person left, or a folder gone, started a shell: \(started)")
        let rested = try PanelTreeTests.cell(notes, in: view.panel).cell.plus
        #expect(rested?.busyWord == nil)
    }

    /// The one list's change reaches both the panel and the tabs: a folder added names the tab
    /// already open in it; the app coming to the front looks at the folders again in a task of its
    /// own, a gone one said so.
    @Test func theListsChangeReachesThePanelAndTheTabsAndComingBackLooksAgain() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["notes"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, locals = bench.locals, sail = locals.home + "/sail"
        try FileManager.default.createDirectory(atPath: sail, withIntermediateDirectories: false)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench) == ["Home"] }, "\(Self.titles(bench))")
        try await Self.add(["sail"], to: locals)
        let group = try Self.group(shell.workspaces.panel)
        #expect(Self.titles(bench) == ["sail"] && group.contains("sail folder - +"), "\(Self.titles(bench)), \(group)")
        try FileManager.default.removeItem(atPath: locals.home + "/notes")
        shell.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        #expect(await RunnerTabTests.until { locals.workspace(locals.home + "/notes")?.presence == .notFound }, "coming to the front looked at nothing")
    }

    /// The page at the least window, in both looks and right to left: New Shell is its icon, a long
    /// name is cut, and the shells' rows mirror; an empty list is the empty state's New Shell alone.
    @Test(arguments: [false, true])
    func thePageAtTheLeastWindowRightToLeft(_ dark: Bool) throws {
        let (local, window) = try Self.page(width: WorkspacesViewTests.narrowestCard, look: dark ? .dark : .light)
        defer { window.orderOut(nil) }
        let long = LocalWorkspace(path: "/Users/ud/a-folder-with-a-name-far-longer-than-the-page", name: "a-folder-with-a-name-far-longer-than-the-page", shownPath: "~/a-folder-with-a-name-far-longer-than-the-page", isHome: false, presence: .found)
        local.render(LocalWorkspaceView.Shown(workspace: long, terminals: .listed([])))
        #expect(local.narrow && local.newShellIcon.isHidden && local.newShell.isHidden, "an empty list shows a second New Shell")
        local.render(LocalWorkspaceView.Shown(workspace: long, terminals: .listed([LocalSession(pane: PaneID(1), title: long.name, ended: nil)])))
        local.layoutSubtreeIfNeeded()
        #expect(!local.newShellIcon.isHidden && local.newShell.isHidden, "narrow, New Shell is not its icon")
        let title = local.skeleton.title
        #expect(title.frame.width < title.intrinsicContentSize.width && title.frame.maxX <= local.newShellIcon.convert(local.newShellIcon.bounds, to: title.superview).minX, "the long name runs under the buttons")
        var placed: [[NSRect]] = []
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            local.userInterfaceLayoutDirection = direction
            let (line, row, _) = try WorkspacesViewTests.chosen("1", in: local.list)
            for view in [row] + row.subviews.flatMap({ [$0] + $0.subviews }) {
                view.userInterfaceLayoutDirection = direction
                view.needsLayout = true
            }
            row.layoutSubtreeIfNeeded()
            placed.append([line.title].map { WorkspacesViewTests.box($0, in: row) })
        }
        let shown = try #require(local.list.rowView(atRow: 1, makeIfNecessary: false))
        let width = Double(shown.bounds.width)
        #expect(near(placed[1][0].minX, width - placed[0][0].maxX), "the title stands at \(placed[0][0]) left to right and \(placed[1][0]) right to left")
    }
}

/// Looks at the disk run at once, but those of the paths held, which wait until released.
final class HeldLooks: Sendable {
    private let state = Mutex<(held: Set<String>, waiting: [String: [@Sendable () -> Void]])>(([], [:]))

    func hold(_ path: String) {
        state.withLock { _ = $0.held.insert(path) }
    }

    func release(_ path: String) {
        let waiting = state.withLock { state -> [@Sendable () -> Void] in
            state.held.remove(path)
            return state.waiting.removeValue(forKey: path) ?? []
        }
        for look in waiting {
            look()
        }
    }

    func run(_ path: String, _ look: @escaping @Sendable () -> Void) {
        let now = state.withLock { state -> Bool in
            guard state.held.contains(path) else { return true }
            state.waiting[path, default: []].append(look)
            return false
        }
        if now { look() }
    }
}
