import AppKit
@testable import SailAPI
@testable import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import SailTerminalWire
import SailTestPasskey
import SailWorkbench
import Synchronization
import Testing

/// This Mac's workspaces as a person meets them: the panel's group headed by the Mac's name, Home
/// first, a folder added with the chooser, a workspace's page with its shells, New Shell, its tabs
/// called by it, Remove, a folder gone or closed to Sail, and Files reading a folder. Each runs on a
/// home folder of its own, removed as the test process exits; only the chooser's answer, the
/// pointer, the terminal host, the files' source and the looks at the disk are a test's.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct LocalWorkspacesViewTests {
    init() {
        ExitWatch.install()
    }

    /// The folder holding every home folder the tests of this process make, removed as it exits.
    nonisolated static let homes: URL = {
        let homes = FileManager.default.temporaryDirectory.appending(path: "sail-homes-\(getpid())")
        atexit { try? FileManager.default.removeItem(at: LocalWorkspacesViewTests.homes) }
        return homes
    }()

    /// A home folder of a test's own holding `folders`, made now.
    static func folder(_ folders: [String] = []) throws -> String {
        let home = homes.appending(path: "sail-home-\(UUID().uuidString.prefix(8))")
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
            guard case let .item(item) = entry, WorkspacesModel.isLocal(item.id) else { return nil }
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

    /// The app on `home` kept in `defaults`, its terminals at `door`, signed out, nothing restored.
    static func app(_ door: FakeRunnerDoor, home: String, defaults: UserDefaults = ReattachTests.defaults()) throws -> ShellApp {
        let file = FileManager.default.temporaryDirectory.appending(path: "sail-local-\(UUID().uuidString.prefix(8)).json")
        return try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in SoftwarePasskey(file: file) }, vault: MemoryVaultOf(), defaults: defaults, home: home,
            host: ThisMacEndingTests.host(at: door)
        )
    }

    /// `shell` signed in to a control plane that lists nothing, Workspaces shown: in view as a
    /// person's sign-in shows it, the welcome not over it.
    static func signIn(_ shell: ShellApp) {
        shell.flow.show(AccountPaneTests.someone)
        shell.workspaces.person = WorkspacesViewTests.uday
        shell.workspaces.client = SailClient(transport: RecordedServer([]), token: "tok")
        shell.workspaces.macName = { "Uday’s MacBook Pro" }
        shell.workspaces.shown()
    }

    /// The app on a home of a test's own holding `folders`, all added, its terminals at `door`,
    /// restored, signed in to a control plane that lists nothing.
    static func shell(_ door: FakeRunnerDoor, folders: [String] = []) async throws -> ShellApp {
        let shell = try Self.app(door, home: try Self.folder(folders))
        try await Self.add(folders, to: shell.thisMac.locals)
        Self.signIn(shell)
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
    /// telling their parents; no row has a disclosure or a template's words, and each offers New Shell.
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
    /// the panel draws its rows again: a folder added (its row alone made), then a new look (every
    /// row recoloured where it stands, none filled afresh), as the drive's frames go.
    @Test func aRowChosenInTheListKeepsItsWeightAsThePanelDrawsItsRowsAgain() async throws {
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
        #expect(view.panel.list.fills == fills && view.panel.list.chosen == sail && view.panel.list.blankRows.isEmpty, "the panel filled \(view.panel.list.fills - fills) times")
        #expect(try PanelTreeTests.cell(sail, in: view.panel).cell.look == .dark, "the chosen row kept the other look")
        #expect(try weight(sail) > weight(locals.home + "/notes"), "the chosen row is drawn at the rest weight once the panel drew its rows again")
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
        #expect(view.text.contains("dock") && !(view.panel.list.chosen.map(WorkspacesModel.isLocal) ?? false) && locals.all.count == 1, "\(view.text)")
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
    /// the panel's square and Running or how it ended); New Shell at the top right only
    /// while shells are listed (the empty state's is the one primary); ⋯ holds Show in Finder, Copy
    /// Path and Remove from Sail, as the row's right-click menu does, and Home's no Remove.
    @Test func aWorkspacesPageListsItsShellsWithNewShellAndItsMenu() async throws {
        let locals = try Self.locals(["sail"])
        try await Self.add(["sail"], to: locals)
        let sail = locals.home + "/sail"
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        let shells = [LocalSession(pane: PaneID(1), title: "sail", ended: nil), LocalSession(pane: PaneID(2), title: "sail 2", ended: "Ended 11:02 · exit 3")]
        var listed: [LocalSession] = []
        view.terminals = { $0 == sail ? .listed(listed) : .listed([]) }
        view.panel.onChoose(sail)
        #expect(view.local.newShell.isHidden && WorkspacesViewTests.found(EmptyState.self, in: view.local).first?.actions.map(\.title) == ["New Shell"])
        listed = shells
        view.localsChanged()
        #expect(view.text == ["Workspaces", "sail", "~/sail", "Shell · Running", "Shell 2 · Ended 11:02 · exit 3"].joined(separator: "\n"), "\(view.text)")
        let lede = view.local.skeleton.lede.attributedStringValue
        #expect(!view.local.newShell.isHidden && (lede.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true, "the folder is not in mono")
        let lines = WorkspacesViewTests.lines(view.local.list)
        #expect(lines.map(\.title.stringValue) == ["Shell", "Shell 2"] && lines.allSatisfy { $0.stated.map { WorkspacesViewTests.found(StateMark.self, in: $0).count } == 1 && $0.place.isHidden }, "\(lines.map(\.title.stringValue))")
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
        #expect(Self.titles(bench) == ["sail", "sail 2", "Home"] && bench.barWords(of: home).place == "Home · \(bench.locals.home)")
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
        let homes = bench.terminals(in: bench.locals.home).rows.map(\.title)
        #expect(Self.titles(bench) == ["sail", "sail 2", "Home"] && homes == ["Home"], "while they end, sail's shells are Home's: tabs \(Self.titles(bench)), Home's rows \(homes)")
        try #require(await RunnerTabTests.until(10) { Self.titles(bench) == ["Home"] && door.sessions.count == 1 && bench.locals.workspace(sail) == nil }, "the tabs are \(Self.titles(bench)), \(door.sessions)")
        #expect(FileManager.default.fileExists(atPath: sail) && view.local.workspaceName == "Home" && view.panel.list.chosen == bench.locals.home)
        view.panel.onChoose(notes)
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        #expect(view.removing?.body.stringValue == "The folder stays." && view.removing?.title.stringValue == "Remove notes?")
        try NewSessionPanelTests.press(try #require(view.removing).confirm)
        view.panel.onChoose(bench.locals.home)
        #expect(LocalWorkspaceView.menu(bench.locals.homeWorkspace, busy: false) { _ in }.map(\.title) == ["Show in Finder", "Copy Path"])
        view.local.on(.remove(bench.locals.home))
        #expect(view.removing == nil && bench.locals.all.map(\.name) == ["Home"] && door.sessions.count == 1)
    }

    /// The app launched again on the home and defaults of one with `folders` added that opened a
    /// shell in each of `shells` (under its home, "" the home) and quit: Workspaces shown, signed
    /// in, its terminals not yet restored, those shells running, attached to once restored.
    static func relaunched(_ door: FakeRunnerDoor, folders: [String], shells: [String]) async throws -> ShellApp {
        let first = try await Self.shell(door, folders: folders)
        let home = first.thisMac.locals.home
        for folder in shells {
            first.thisMac.openShell(in: folder.isEmpty ? home : home + "/" + folder)
        }
        try #require(await RunnerTabTests.until(10) { door.sessions.count == shells.count && first.thisMac.model.tabs.count == shells.count }, "\(door.sessions)")
        first.thisMac.detachAll()
        first.window.orderOut(nil)
        let shell = try Self.app(door, home: home, defaults: first.thisMac.defaults)
        shell.window.orderFront(nil)
        Self.signIn(shell)
        shell.select(.workspaces)
        try #require(!shell.thisMac.started && shell.thisMac.locals.all.count == folders.count + 1, "the app opened with its terminals restored")
        return shell
    }

    /// `shell`'s terminals restored, its tabs attached to their sessions.
    static func restored(_ shell: ShellApp) async throws {
        let bench = shell.thisMac
        bench.restoreOnce()
        try #require(await RunnerTabTests.until(10) { bench.restored && !bench.panes.isEmpty && bench.panes.values.allSatisfy(\.attachedOnce) }, "the restored tabs never attached")
    }

    /// Remove from a row's right-click menu at the app's opening (Workspaces shown, this Mac's
    /// terminals not yet restored, two shells running in that workspace) has the terminals restored
    /// first and asks only once they are listed, counting both; confirmed, both end, their tabs
    /// close, and neither comes back when Terminals are shown.
    @Test func removeBeforeTheRestoreAsksOnceTheShellsAreListedAndEndsThem() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail"], shells: ["sail", "sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail"
        let row = try PanelTreeTests.cell(sail, in: view.panel).row
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        try Self.pick("Remove from Sail", in: row.menu(for: click))
        try #require(await RunnerTabTests.until(10) { view.removing != nil }, "Remove asked nothing")
        #expect(bench.restored && view.removing?.body.stringValue == "Its 2 shells end. The folder stays.", "asked \(view.removing?.body.stringValue ?? "nothing") with the terminals \(bench.restored ? "" : "un")restored")
        try NewSessionPanelTests.press(try #require(view.removing).confirm)
        try #require(await RunnerTabTests.until(10) { door.sessions.isEmpty && bench.model.tabs.isEmpty && bench.locals.workspace(sail) == nil }, "\(door.sessions), \(Self.titles(bench))")
        #expect(FileManager.default.fileExists(atPath: sail))
        shell.select(.sessions)
        #expect(await RunnerTabTests.until(10) { Self.titles(bench) == ["Home"] && door.sessions.count == 1 }, "the shells came back: \(Self.titles(bench)), \(door.sessions)")
    }

    /// What the person does while the first restore lists this Mac's shells, after asking to remove
    /// sail: Terminals shown, another workspace's page chosen, notes asked to be removed instead, the
    /// window closed, signed out (and in again), or sail removed by another hand.
    enum MovedOn: CaseIterable {
        case sectionLeft, anotherPage, awayAndBack, anotherRemove, windowClosed, signedOutAndIn, removedElsewhere
    }

    /// Remove asked at the app's opening, before this Mac's shells are listed, asks nothing once
    /// they are if the person moved on meanwhile (Terminals shown, another page chosen, even if
    /// they came back); asked again for another workspace, only the latest asks.
    @Test(arguments: MovedOn.allCases)
    func aRemoveWaitingOnTheListingAsksNothingOnceThePersonMovedOn(_ moved: MovedOn) async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail", "notes"], shells: ["sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, home = bench.locals.home
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let remove = { (name: String) throws in try Self.pick("Remove from Sail", in: try PanelTreeTests.cell(home + "/" + name, in: view.panel).row.menu(for: click)) }
        view.panel.onChoose(home + "/sail")
        try remove("sail")
        try #require(!bench.restored, "the shells were listed before the person moved on")
        switch moved {
        case .sectionLeft: shell.select(.sessions)
        case .anotherPage: view.panel.onChoose(home + "/notes")
        case .awayAndBack:
            view.panel.onChoose(home + "/notes")
            view.panel.onChoose(home + "/sail")
        case .anotherRemove: try remove("notes")
        case .windowClosed: _ = shell.windowShouldClose(shell.window)
        case .signedOutAndIn:
            shell.flow.show(nil)
            Self.signIn(shell)
        case .removedElsewhere: _ = bench.locals.remove(home + "/sail")
        }
        try #require(await RunnerTabTests.until(10) { bench.restored }, "the restore never ended")
        if moved == .anotherRemove {
            try #require(await RunnerTabTests.until(10) { shell.window.attachedSheet != nil }, "the latest Remove asked nothing")
            let shown = Driverless.words(shell.window.attachedSheet?.contentView)
            #expect(view.removing?.title.stringValue == "Remove notes?" && shown.contains("Remove notes?") && !shown.contains("Remove sail?"), "asked \(shown)")
            try NewSessionPanelTests.press(try #require(view.removing).cancel)
        } else {
            #expect(view.removing == nil && shell.window.attachedSheet == nil, "Remove asked once the person had moved on (\(moved))")
        }
        #expect((bench.locals.workspace(home + "/sail") == nil) == (moved == .removedElsewhere))
    }

    /// Remove confirmed before the first restore lists this Mac's terminals ends the shells once it
    /// has, asked for now, and only then lists the workspace no more.
    @Test func aRemoveBeforeTheRestoreEndsTheShellsOnceTheyAreListed() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail"], shells: ["sail", "sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, sail = bench.locals.home + "/sail"
        bench.remove(sail) { _ in }
        #expect(bench.started, "the restore was not asked for")
        #expect(await RunnerTabTests.until(10) { door.sessions.isEmpty && bench.model.tabs.isEmpty && bench.locals.workspace(sail) == nil }, "\(door.sessions), \(Self.titles(bench))")
    }

    /// The row's + pressed as the app opens, before this Mac's shells are restored, opens its shell
    /// once they are, numbered after them.
    @Test func aPlusBeforeTheRestoreOpensAShellNumberedAfterTheRestoredOnes() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail"], shells: ["sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, sail = bench.locals.home + "/sail"
        try NewSessionPanelTests.press(try PanelTreeTests.cell(sail, in: shell.workspaces.panel).cell.plus)
        try #require(await RunnerTabTests.until(10) { bench.restored && Self.titles(bench) == ["sail", "sail 2"] && door.sessions.count == 2 }, "the tabs are \(Self.titles(bench)), \(door.sessions)")
        #expect(bench.model.selectedTab.map { bench.model.title(of: $0.id) } == "sail 2")
    }

    /// What the page says of a Remove from Sail of `workspace` that asked nothing, this Mac's
    /// shells at `path` unlisted: why they are, and that it was not removed.
    static func notRemoved(_ workspace: String, _ bench: WorkbenchView, _ path: String) throws -> String {
        LocalWorkspaceView.notRemoved(workspace, why: try #require(bench.terminals(in: path).why).words)
    }

    /// Remove from Sail while this Mac's shells cannot be listed asks nothing, keeps nothing for
    /// later and says why on the page, the reason with it, whose Try Again lists them; listed,
    /// nothing asks by itself.
    @Test func removeWhileTheShellsCannotBeListedSaysWhyAndAsksNothingLater() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail"], shells: ["sail", "sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail"
        door.refuseListing(with: HostRefusal(message: "The host is restarting.", remedy: []))
        view.panel.onChoose(sail)
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: sail).why != nil }, "\(bench.terminals(in: sail))")
        let said = try Self.notRemoved("sail", bench, sail), why = try #require(bench.terminals(in: sail).why).words
        #expect(said.hasPrefix(why) && said.hasSuffix("So sail was not removed."), "\(said)")
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        let row = try PanelTreeTests.cell(sail, in: view.panel).row
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        try Self.pick("Remove from Sail", in: row.menu(for: click))
        #expect(view.removing == nil && view.text.contains(said), "said \(view.text)")
        door.refuseListing(with: nil)
        try NewSessionPanelTests.press(Driverless.button(LocalWorkspaceView.tryAgain, in: view.local))
        try #require(await RunnerTabTests.until(10) { bench.thisMacListed && bench.terminals(in: sail).rows.count == 2 }, "\(bench.terminals(in: sail))")
        #expect(view.removing == nil && shell.window.attachedSheet == nil && bench.locals.workspace(sail) != nil, "Remove asked by itself once listed")
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        #expect(view.removing?.body.stringValue == "Its 2 shells end. The folder stays." && !view.text.contains(said))
        try NewSessionPanelTests.press(try #require(view.removing).cancel)
    }

    /// Remove pressed while this Mac's shells are being listed, a listing that then fails: it asks
    /// nothing, and the page says "sail was not removed" in its one banner, with Try Again, in
    /// flight while the shells are listed again; listed, nothing asks by itself.
    @Test func aRemoveWaitingOnAListingThatFailsSaysSoAndTryAgainAsksNothing() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail"], shells: ["sail", "sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail"
        door.refuseListing(with: HostRefusal(message: "The host is restarting.", remedy: []))
        view.panel.onChoose(sail)
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        try #require(bench.terminals(in: sail) == .listing, "Remove was pressed with the shells \(bench.terminals(in: sail))")
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: sail).why != nil }, "\(bench.terminals(in: sail))")
        let banners = WorkspacesViewTests.found(Banner.self, in: view.local), said = try Self.notRemoved("sail", bench, sail)
        #expect(view.removing == nil && shell.window.attachedSheet == nil, "Remove asked with the shells unlisted")
        #expect(banners.count == 1 && banners.first?.action?.title == LocalWorkspaceView.tryAgain && view.text.contains(said), "\(banners.count) banners: \(view.text)")
        door.refuseListing(with: nil)
        try NewSessionPanelTests.press(try #require(banners.first?.action))
        let listing = WorkspacesViewTests.found(Banner.self, in: view.local)
        #expect(listing.count == 1 && listing.first?.action?.busyWord == LocalWorkspaceView.listing, "\(listing.count) banners while listed again, Try Again \(listing.first?.action?.busyWord ?? "at rest")")
        try #require(await RunnerTabTests.until(10) { bench.thisMacListed && bench.terminals(in: sail).rows.count == 2 }, "\(bench.terminals(in: sail))")
        #expect(view.removing == nil && shell.window.attachedSheet == nil && bench.locals.workspace(sail) != nil, "Remove asked by itself once listed")
        #expect(WorkspacesViewTests.found(Banner.self, in: view.local).isEmpty, "\(view.text)")
    }

    /// Where the person went after pressing Remove on sail's page while this Mac's shells were
    /// being listed, before that listing failed, and how the shells are listed again: Sessions, then
    /// Try Again back on sail's page (the review's case) or ⌘T on Sessions; or notes' page and its
    /// Try Again.
    enum Unseen: CaseIterable {
        case tryAgainOnThePage, commandTOnSessions, anotherPage
    }

    /// A Remove waiting on a listing that fails where the person does not see it: nothing is said
    /// there or later, nothing waits on the listing any more, and the shells listed again by either
    /// route (Try Again, or a shell asked for) ask nothing, the terminals once shown opening one tab.
    @Test(arguments: Unseen.allCases)
    func aRemoveWhoseListingFailsUnseenAsksNothingAfterTryAgain(_ unseen: Unseen) async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail", "notes"], shells: [])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail"
        door.refuseListing(with: HostRefusal(message: "The host is restarting.", remedy: []))
        view.panel.onChoose(sail)
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        try #require(bench.terminals(in: sail) == .listing, "Remove was pressed with the shells \(bench.terminals(in: sail))")
        if unseen == .anotherPage { view.panel.onChoose(bench.locals.home + "/notes") } else { shell.select(.sessions) }
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: sail).why != nil }, "\(bench.terminals(in: sail))")
        door.refuseListing(with: nil)
        if unseen == .commandTOnSessions {
            #expect(Driverless.button(LocalWorkspaceView.tryAgain, in: bench) == nil && bench.bannerSays == nil, "Sessions said \(bench.bannerSays ?? "nothing")")
            bench.newTab(nil)
        } else {
            shell.select(.workspaces)
            let banners = WorkspacesViewTests.found(Banner.self, in: view.local)
            #expect(banners.count == 1 && !view.text.contains("was not removed."), "said where the person was not: \(view.text)")
            try NewSessionPanelTests.press(try #require(banners.first?.action))
        }
        try #require(await RunnerTabTests.until(10) { bench.thisMacListed }, "the shells were never listed again")
        shell.select(.workspaces)
        #expect(!view.text.contains("was not removed."), "said where the person was not: \(view.text)")
        #expect(view.removing == nil && shell.window.attachedSheet == nil && bench.locals.workspace(sail) != nil, "Remove asked by itself once listed")
        #expect(bench.model.tabs.count == (unseen == .anotherPage ? 0 : 1), "the terminals opened \(bench.model.tabs.count) tabs")
    }

    /// Remove from Sail picked on the sail row's menu while notes' page is shown and this Mac's
    /// shells cannot be listed: the page shows one banner, saying sail was not removed, with Try
    /// Again; pressed, the shells are listed and nothing asks.
    @Test func aRemoveOfAnotherRowWhileUnlistedShowsOneBanner() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail", "notes"], shells: ["sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, home = bench.locals.home
        door.refuseListing(with: HostRefusal(message: "The host is restarting.", remedy: []))
        view.panel.onChoose(home + "/notes")
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: home + "/notes").why != nil }, "\(bench.terminals(in: home + "/notes"))")
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        try Self.pick("Remove from Sail", in: try PanelTreeTests.cell(home + "/sail", in: view.panel).row.menu(for: click))
        let banners = WorkspacesViewTests.found(Banner.self, in: view.local), said = try Self.notRemoved("sail", bench, home + "/sail")
        #expect(view.local.workspaceName == "notes" && view.text.contains(said), "\(view.text)")
        #expect(banners.count == 1 && banners.first?.action?.title == LocalWorkspaceView.tryAgain, "\(banners.count) banners: \(view.text)")
        door.refuseListing(with: nil)
        try NewSessionPanelTests.press(try #require(banners.first?.action))
        try #require(await RunnerTabTests.until(10) { bench.thisMacListed }, "the shells were never listed again")
        #expect(view.removing == nil && shell.window.attachedSheet == nil && bench.locals.workspace(home + "/sail") != nil, "Remove asked by itself once listed")
    }

    /// Where the person is as a removal ends: on a workspace's page (and then signing out), in
    /// Terminals, on Account, signed out, or on Account and then signing out.
    enum EndsOn: CaseIterable {
        case page, pageThenSignedOut, terminals, account, signedOut, accountThenSignedOut
    }

    /// While a removed workspace's shells end, its row's + and its page's New Shell are in flight
    /// under Removing, and neither its row's menu nor its page's ⋯ offers Remove from Sail; shells
    /// the host does not confirm ended close as the workspace leaves and become no shells of Home's,
    /// one sentence naming both saying they may still run where the person is: on the page shown,
    /// or in Terminals; on Account, a warning on the page next shown, kept until the next act and
    /// then gone for good; signed out then, before it is shown or after, it is never shown to whoever
    /// signs in next.
    @Test(arguments: EndsOn.allCases)
    func aWorkspaceSaysRemovingWhileItsShellsEndAndTheUnconfirmedLeaveWithIt(_ endsOn: EndsOn) async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer {
            door.releaseKills()
            door.stop()
        }
        let shell = try await Self.shell(door, folders: ["sail"])
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail", words = "Session 'sail' is not yours."
        bench.openShell(in: sail)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { door.sessions.count == 2 && bench.panes.count == 2 && bench.panes.values.allSatisfy(\.attachedOnce) }, "\(door.sessions)")
        shell.select(.workspaces)
        view.panel.onChoose(sail)
        door.refuseKills(saying: words)
        door.holdKills()
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        try NewSessionPanelTests.press(try #require(view.removing).confirm)
        let row = try PanelTreeTests.cell(sail, in: view.panel).cell
        #expect(bench.removing == [sail] && row.plus?.busyWord == LocalWorkspaceView.removing && row.note?.stringValue == LocalWorkspaceView.removing, "the row says \(row.note?.stringValue ?? "nothing"), its + \(row.plus?.busyWord ?? "at rest")")
        try Self.expectSpinnerBesideRemoving(row)
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let rowOffers = try #require(try PanelTreeTests.cell(sail, in: view.panel).row.menu(for: click)).items.map(\.title)
        #expect(!rowOffers.contains(LocalWords.removeFromSail), "the removing row's menu offers \(rowOffers)")
        try FileManager.default.createDirectory(atPath: bench.locals.home + "/notes", withIntermediateDirectories: false)
        try await Self.add(["notes"], to: bench.locals)
        try #require(await RunnerTabTests.until(10) { view.panel.list.entries.contains { if case let .item(item) = $0 { item.id == bench.locals.home + "/notes" } else { false } } }, "notes was never listed")
        let renewed = try PanelTreeTests.cell(sail, in: view.panel).cell
        #expect(renewed === row, "listing another workspace rebuilt the removing row")
        try Self.expectSpinnerBesideRemoving(renewed)
        view.panel.onChoose(sail)
        #expect(view.local.newShell.busyWord == LocalWorkspaceView.removing && !view.local.newShell.isHidden, "the page says \(view.local.newShell.busyWord ?? "nothing")")
        let pageOffers = view.local.more.menu?.items.map(\.title) ?? []
        #expect(pageOffers.contains(LocalWords.copyPath) && !pageOffers.contains(LocalWords.removeFromSail), "the removing page's ⋯ offers \(pageOffers)")
        switch endsOn {
        case .page, .pageThenSignedOut: break
        case .terminals: shell.select(.sessions)
        case .account, .accountThenSignedOut: shell.select(.account)
        case .signedOut: shell.flow.show(nil)
        }
        door.releaseKills()
        try #require(await RunnerTabTests.until(10) { bench.locals.workspace(sail) == nil }, "sail never left: \(Self.titles(bench))")
        #expect(bench.model.tabs.isEmpty && bench.panes.isEmpty && bench.terminals(in: bench.locals.home).rows.isEmpty, "the unconfirmed shells stayed: \(Self.titles(bench))")
        #expect(door.sessions.count == 2 && bench.removing.isEmpty)
        let said = EndOutcome.mayStillRun(["sail", "sail 2"], [words], onThisMac: true)
        let shown = { WorkspacesViewTests.found(Banner.self, in: view.local).filter { !$0.isHiddenOrHasHiddenAncestor && $0.tone == .warning && $0.accessibilityLabel() == said } }
        switch endsOn {
        case .page: #expect(shown().count == 1 && bench.bannerSays != said, "the page shown says \(view.text), Terminals \(bench.bannerSays ?? "nothing")")
        case .pageThenSignedOut:
            try #require(shown().count == 1, "the page shown says \(view.text)")
            shell.flow.show(nil)
            Self.signIn(shell)
            shell.select(.workspaces)
            #expect(view.local.workspaceName == "Home" && shown().isEmpty, "the page shown to the next person, \(view.local.workspaceName), says \(view.text)")
        case .terminals:
            #expect(bench.bannerSays == said, "Terminals say \(bench.bannerSays ?? "nothing")")
            shell.select(.workspaces)
            #expect(shown().isEmpty, "the page says \(view.text)")
        case .signedOut, .accountThenSignedOut:
            #expect(bench.bannerSays != said, "Terminals, hidden, say \(bench.bannerSays ?? "nothing")")
            if endsOn == .accountThenSignedOut { shell.flow.show(nil) }
            Self.signIn(shell)
            shell.select(.workspaces)
            view.panel.onChoose(bench.locals.home)
            #expect(shown().isEmpty, "the page shown to the next person says \(view.text)")
        case .account:
            #expect(bench.bannerSays != said, "Terminals, hidden, say \(bench.bannerSays ?? "nothing")")
            shell.select(.workspaces)
            #expect(shown().count == 1, "the page next shown says \(view.text)")
            shell.select(.account)
            shell.select(.workspaces)
            #expect(shown().count == 1, "the page shown again says \(view.text)")
            view.copied = NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)"))
            try Self.pick(LocalWords.copyPath, in: view.local.more.menu)
            view.panel.onChoose(bench.locals.home + "/notes")
            view.panel.onChoose(bench.locals.home)
            #expect(shown().isEmpty, "the page says it after an act: \(view.text)")
        }
        #expect(view.local.workspaceName == "Home")
    }

    /// That shells may still run is never said over a project's page, where it would be a
    /// refusal: it waits, a warning, for the next page of this Mac's workspace shown.
    @Test func mayStillRunWaitsForAPageOfThisMac() async throws {
        let locals = try Self.locals(["sail"])
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        let said = EndOutcome.mayStillRun(["sail"], [], onThisMac: true)
        view.tell(.mayStillRun(said))
        #expect(view.text.contains("dock") && !view.text.contains(said), "the project's page says \(view.text)")
        view.panel.onChoose(locals.home)
        let banners = WorkspacesViewTests.found(Banner.self, in: view.local)
        #expect(banners.count == 1 && banners.first?.tone == .warning && view.text.contains(said), "Home's page says \(view.text)")
    }

    /// A workspace whose folder went, being removed, its shells' ends held: its page says Removing
    /// and offers neither Choose Folder nor Remove, and its Remove told again asks nothing, so no
    /// second question comes and no folder chosen moves it while it leaves.
    @Test func aGoneWorkspaceBeingRemovedOffersNothingAndAsksNothingAgain() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer {
            door.releaseKills()
            door.stop()
        }
        let shell = try await Self.shell(door, folders: ["sail"])
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail"
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { bench.panes.count == 1 && bench.panes.values.allSatisfy(\.attachedOnce) }, "\(door.sessions)")
        shell.select(.workspaces)
        view.panel.onChoose(sail)
        try FileManager.default.removeItem(atPath: sail)
        await bench.locals.refresh()
        view.localsChanged()
        let gone = { WorkspacesViewTests.found(EmptyState.self, in: view.local).first }
        try #require(gone()?.actions.map(\.title) == [LocalWords.chooseFolder, LocalWords.remove], "the gone page offers \(gone()?.actions.map(\.title) ?? []): \(view.text)")
        door.holdKills()
        try NewSessionPanelTests.press(try #require(gone()?.actions.last))
        try NewSessionPanelTests.press(try #require(view.removing).confirm)
        try #require(bench.removing == [sail], "sail is not being removed")
        view.panel.onChoose(sail)
        let page = try #require(gone(), "no gone state: \(view.text)")
        #expect(page.actions.isEmpty && page.body.stringValue == LocalWorkspaceView.removing, "the removing gone page offers \(page.actions.map(\.title)), says \(page.body.stringValue)")
        view.local.on(.remove(sail))
        #expect(view.removing == nil && shell.window.attachedSheet == nil, "Remove sail? asked again while it is removed")
        door.releaseKills()
        try #require(await RunnerTabTests.until(10) { bench.locals.workspace(sail) == nil }, "sail never left")
    }

    /// Shells of a workspace removed whose ends the host does not confirm are named as their page's
    /// rows name them, a split by its own workspace in a tab called by another, and none twice.
    @Test func theShellsThatMayStillRunAreNamedAsTheirRowsAndNoneTwice() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail", "notes"])
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail", words = "Session 'sail' is not yours."
        let attached = { (count: Int) in await RunnerTabTests.until(10) { bench.panes.count == count && bench.panes.values.allSatisfy(\.attachedOnce) } }
        bench.openShell(in: bench.locals.home + "/notes")
        try #require(await attached(1), "\(door.sessions)")
        let notes = try #require(bench.model.focusedPane?.id)
        door.print(try #require(bench.model.panes[notes]?.session), "\u{1B}]7;file://\(WorkbenchView.hostName)\(sail)\u{07}")
        try #require(await RunnerTabTests.until(10) { bench.model.panes[notes]?.reportedFolder.hasSuffix(sail) == true }, "the shell's folder was not heard")
        bench.splitRight(nil)
        try #require(await attached(2), "\(door.sessions)")
        bench.focus(notes)
        bench.openShell(in: sail)
        try #require(await attached(3), "\(door.sessions)")
        bench.splitRight(nil)
        try #require(await attached(4), "\(door.sessions)")
        bench.openShell(in: sail)
        try #require(await attached(5), "\(door.sessions)")
        let rows = bench.terminals(in: sail).rows.map(\.title)
        try #require(rows == ["sail", "sail", "sail", "sail 2"] && Self.titles(bench) == ["notes", "sail", "sail 2"], "rows \(rows), tabs \(Self.titles(bench))")
        shell.select(.workspaces)
        view.panel.onChoose(sail)
        door.refuseKills(saying: words)
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        try NewSessionPanelTests.press(try #require(view.removing).confirm)
        try #require(await RunnerTabTests.until(10) { bench.locals.workspace(sail) == nil }, "sail never left: \(Self.titles(bench))")
        let said = EndOutcome.mayStillRun(["sail", "sail 2"], [words], onThisMac: true)
        let banners = WorkspacesViewTests.found(Banner.self, in: view.local).map { $0.accessibilityLabel() ?? "" }
        #expect(banners == [said], "the page says \(banners)")
    }

    /// Two shells that may still run whose rows read alike, a split of another tab and a tab of the
    /// workspace removed, are named once, in the plural.
    @Test func twoShellsNamedAlikeAreSaidInThePlural() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail", "notes"])
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail", words = "Session 'sail' is not yours."
        let attached = { (count: Int) in await RunnerTabTests.until(10) { bench.panes.count == count && bench.panes.values.allSatisfy(\.attachedOnce) } }
        bench.openShell(in: bench.locals.home + "/notes")
        try #require(await attached(1), "\(door.sessions)")
        let notes = try #require(bench.model.focusedPane?.id)
        door.print(try #require(bench.model.panes[notes]?.session), "\u{1B}]7;file://\(WorkbenchView.hostName)\(sail)\u{07}")
        try #require(await RunnerTabTests.until(10) { bench.model.panes[notes]?.reportedFolder.hasSuffix(sail) == true }, "the shell's folder was not heard")
        bench.splitRight(nil)
        try #require(await attached(2), "\(door.sessions)")
        bench.focus(notes)
        bench.openShell(in: sail)
        try #require(await attached(3), "\(door.sessions)")
        let rows = bench.terminals(in: sail).rows.map(\.title)
        try #require(rows.count >= 2 && Set(rows) == ["sail"], "rows \(rows)")
        shell.select(.workspaces)
        view.panel.onChoose(sail)
        door.refuseKills(saying: words)
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        try NewSessionPanelTests.press(try #require(view.removing).confirm)
        try #require(await RunnerTabTests.until(10) { bench.locals.workspace(sail) == nil }, "sail never left: \(Self.titles(bench))")
        let banners = WorkspacesViewTests.found(Banner.self, in: view.local).map { $0.accessibilityLabel() ?? "" }
        #expect(banners == [EndOutcome.mayStillRun(rows, [words], onThisMac: true)] && banners.first?.hasPrefix("sail may still be running") == true
            && banners.first?.contains("If they are, they keep running") == true, "the page says \(banners)")
    }

    /// Why a Remove asked nothing, this Mac's shells unlisted, goes from the page once they are
    /// listed again by another route than its Try Again: Sessions offers no Try Again of its own,
    /// and ⌘T there asks for a shell, which lists them first.
    @Test func whyARemoveAskedNothingGoesOnceAShellAskedOnSessionsListsThem() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail"], shells: ["sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail"
        door.refuseListing(with: HostRefusal(message: "The host is restarting.", remedy: []))
        view.panel.onChoose(sail)
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: sail).why != nil }, "\(bench.terminals(in: sail))")
        let said = try Self.notRemoved("sail", bench, sail)
        try Self.pick("Remove from Sail", in: view.local.more.menu)
        try #require(view.text.contains(said), "\(view.text)")
        door.refuseListing(with: nil)
        shell.select(.sessions)
        #expect(Driverless.button(LocalWorkspaceView.tryAgain, in: bench) == nil, "Sessions offers Try Again for this Mac's shells")
        bench.newTab(nil)
        try #require(await RunnerTabTests.until(10) { bench.thisMacListed }, "the shells were never listed again")
        shell.select(.workspaces)
        try #require(await RunnerTabTests.until(10) { bench.terminals(in: sail).rows.count == 1 }, "\(bench.terminals(in: sail))")
        #expect(!view.text.contains(said) && WorkspacesViewTests.found(Banner.self, in: view.local).isEmpty, "the listed page says \(view.text)")
    }

    /// A removing row shows both in the window: its + turned to the accent's spinner at the row's
    /// end, and Removing just before it, a row's gap between them.
    static func expectSpinnerBesideRemoving(_ row: SidebarRowCell) throws {
        row.layoutSubtreeIfNeeded()
        let plus = try #require(row.plus), note = try #require(row.note)
        #expect(plus.superview === row && !plus.isHiddenOrHasHiddenAncestor && plus.busyWord == LocalWorkspaceView.removing, "the row's + is \(plus.superview == nil ? "not in the row" : plus.isHidden ? "hidden" : "at rest")")
        #expect(note.superview === row && !note.isHiddenOrHasHiddenAncestor && note.frame.width > 0, "the row's Removing is not shown")
        let spinner = plus.alignmentRect(forFrame: plus.frame), word = note.alignmentRect(forFrame: note.frame)
        #expect(word.maxX + RowStyle.gap == spinner.minX && spinner.maxX == row.bounds.maxX, "Removing at \(word), the spinner at \(spinner) in \(row.bounds)")
    }

    /// Workspaces hidden under Terminals draws nothing for a hundred title changes of this Mac's
    /// shell, a look switched, a workspace removed and a shell opened, and draws once on being shown,
    /// as they are now.
    @Test func theHiddenSectionDrawsThisMacsChangesOnceShown() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail", "notes"])
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, view = shell.workspaces, sail = bench.locals.home + "/sail", notes = bench.locals.home + "/notes"
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { door.sessions.count == 1 && bench.panes.values.allSatisfy(\.attachedOnce) }, "\(door.sessions)")
        shell.select(.workspaces)
        view.panel.onChoose(sail)
        shell.select(.sessions)
        let drawn = view.localPaints, looked = view.lookPaints, session = try #require(door.sessions.first)
        for count in 1 ... 100 {
            door.print(session, "\u{1b}]0;title \(count)\u{07}")
        }
        try #require(await RunnerTabTests.until(10) { bench.model.panes.values.first?.programTitle == "title 100" }, "the titles never came")
        shell.apply(.dark)
        _ = bench.locals.remove(notes)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { door.sessions.count == 2 && bench.panes.values.allSatisfy(\.attachedOnce) }, "\(door.sessions)")
        #expect(view.localPaints == drawn && view.lookPaints == looked, "hidden, the section drew \(view.localPaints - drawn) times for changes, \(view.lookPaints - looked) for the look")
        shell.select(.workspaces)
        #expect(view.localPaints - drawn + view.lookPaints - looked == 1, "shown, the section drew \(view.localPaints - drawn) times for changes, \(view.lookPaints - looked) for the look")
        let listed = view.panel.list.entries.compactMap { if case let .item(item) = $0 { item.id } else { nil } }
        #expect(view.local.text.contains("Shell 2 · Running") && listed.contains(sail) && !listed.contains(notes), "the page says \(view.local.text), the panel lists \(listed)")
    }

    /// The selected tab's files panel shows workspace `name`'s tree at `path`, its header saying
    /// the path, the tree and the bar's words agreeing, within 10 s.
    static func filesAgree(_ bench: WorkbenchView, _ name: String, _ path: String) async -> Bool {
        let shown = LocalWorkspaces.shown(path, home: bench.locals.home)
        return await RunnerTabTests.until(10) {
            guard let tab = bench.model.selectedTab, let panel = FilesPanelTests.panel(bench), !panel.isHidden else { return false }
            return panel.tree.root == FileName(path) && panel.tree.rootName == shown && bench.bar.root.stringValue == shown && bench.barWords(of: tab).place.hasPrefix(name + " · ")
        }
    }

    /// What the selected tab's files panel and bar say, for a failure.
    static func filesSaid(_ bench: WorkbenchView) -> String {
        let panel = FilesPanelTests.panel(bench), place = bench.model.selectedTab.map { bench.barWords(of: $0).place } ?? "no tab"
        return "panel \(panel.map { "\($0.tree.rootName) at \($0.tree.root.shown)\($0.isHidden ? ", hidden" : "")" } ?? "none"), header \(bench.bar.root.stringValue), bar \(place)"
    }

    /// A tab's files panel follows the workspace the tab is in, the bar saying the same: a folder
    /// added that holds the tab, two folders of one name told apart, focus moved across a split
    /// whose shells are in two workspaces, and a folder chosen in a gone one's place.
    @Test func aTabsFilesFollowItsWorkspaceAndTheBarAgrees() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["notes", "work/app", "sail", "play/app", "elsewhere"], shells: [""])
        defer { shell.window.orderOut(nil) }
        try await Self.restored(shell)
        let bench = shell.thisMac, locals = bench.locals, home = locals.home
        let left = try #require(bench.model.focusedPane?.id)
        let sail = home + "/sail", app = home + "/work/app", notes = home + "/notes", elsewhere = home + "/elsewhere"
        locals.remove(sail)
        locals.remove(home + "/play/app")
        locals.remove(elsewhere)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { bench.model.selectedTab.flatMap { bench.model.panes[$0.focused]?.place } == .thisMac(folder: sail) })
        bench.toggleFiles(nil)
        try #require(await Self.filesAgree(bench, "Home", home), Comment(rawValue: Self.filesSaid(bench)))
        try await Self.add(["sail"], to: locals)
        #expect(await Self.filesAgree(bench, "sail", sail), "a folder added that holds the tab: \(Self.filesSaid(bench))")

        bench.openShell(in: app)
        try #require(await RunnerTabTests.until(10) { bench.model.selectedTab.flatMap { bench.model.panes[$0.focused]?.place } == .thisMac(folder: app) })
        bench.toggleFiles(nil)
        try #require(await Self.filesAgree(bench, "app", app), Comment(rawValue: Self.filesSaid(bench)))
        try await Self.add(["play/app"], to: locals)
        #expect(await Self.filesAgree(bench, "work/app", app), "two of one name told apart: \(Self.filesSaid(bench))")

        bench.focus(left)
        try #require(await Self.filesAgree(bench, "Home", home), Comment(rawValue: Self.filesSaid(bench)))
        let session = try #require(bench.model.panes[left]?.session)
        door.print(session, "\u{1B}]7;file://\(WorkbenchView.hostName)\(sail)\u{07}")
        try #require(await RunnerTabTests.until(10) { bench.model.panes[left]?.reportedFolder.hasSuffix(sail) == true }, "the shell's folder was not heard")
        bench.splitRight(nil)
        #expect(await Self.filesAgree(bench, "sail", sail), "focus on the split in sail: \(Self.filesSaid(bench))")
        bench.selectPreviousSplit(nil)
        #expect(await Self.filesAgree(bench, "Home", home), "focus back on the shell in Home: \(Self.filesSaid(bench))")

        bench.openShell(in: notes)
        try #require(await RunnerTabTests.until(10) { bench.model.selectedTab.flatMap { bench.model.panes[$0.focused]?.place } == .thisMac(folder: notes) })
        bench.toggleFiles(nil)
        try #require(await Self.filesAgree(bench, "notes", notes), Comment(rawValue: Self.filesSaid(bench)))
        try FileManager.default.removeItem(atPath: notes)
        await locals.refresh()
        shell.workspaces.chooseFolder = { _, _, answer in answer(elsewhere) }
        shell.select(.workspaces)
        shell.workspaces.panel.onChoose(notes)
        try NewSessionPanelTests.press(try #require(WorkspacesViewTests.found(EmptyState.self, in: shell.workspaces.local).first?.actions.first, "no gone state"))
        try #require(await RunnerTabTests.until(10) { locals.workspace(elsewhere) != nil }, "the folder chosen was not listed")
        shell.select(.sessions)
        #expect(await Self.filesAgree(bench, "Home", home), "a folder chosen in the gone one's place: \(Self.filesSaid(bench))")
    }

    /// ⌘T from a shell that went to a workspace's folder through a link, or by its name typed in
    /// another case, opens in that folder by its real path, so the new tab is that workspace's.
    @Test func aShellThatWentThroughALinkOpensItsNextInTheWorkspaceHoldingIt() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.relaunched(door, folders: ["sail"], shells: [""])
        defer { shell.window.orderOut(nil) }
        try await Self.restored(shell)
        let bench = shell.thisMac, home = bench.locals.home, sail = home + "/sail"
        try FileManager.default.createSymbolicLink(atPath: home + "/link", withDestinationPath: sail)
        let first = try #require(bench.model.focusedPane?.id)
        let session = try #require(bench.model.panes[first]?.session)
        for (went, title) in [(home + "/link", "sail"), (home + "/SAIL", "sail 2")] {
            bench.focus(first)
            door.print(session, "\u{1B}]7;file://\(WorkbenchView.hostName)\(went)\u{07}")
            try #require(await RunnerTabTests.until(10) { bench.model.panes[first]?.reportedFolder.hasSuffix(went) == true }, "the shell's folder was not heard: \(bench.model.panes[first]?.reportedFolder ?? "no pane"), \(session) in \(door.sessions), status \(bench.panes[first]?.status.says ?? "")")
            bench.newTab(nil)
            let opened = await RunnerTabTests.until(10) { bench.model.selectedTab.map { bench.model.title(of: $0.id) } == title }
            #expect(opened && bench.model.focusedPane?.place == .thisMac(folder: sail), "after cd \(went): \(Self.titles(bench)), \(String(describing: bench.model.focusedPane?.place))")
        }
    }

    /// A file of this Mac's is typed in and saved as a runner's: a key typed marks it unsaved, and
    /// ⌘S writes it over the base it was read at, on the disk, and leaves it saved.
    @Test func aFileOfThisMacsIsTypedInAndSavedOverItsBase() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail"])
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, sail = bench.locals.home + "/sail", file = sail + "/notes.md"
        try Data("# notes\n".utf8).write(to: URL(filePath: file))
        shell.select(.sessions)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench).last == "sail" }, "\(Self.titles(bench))")
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        try #require(await RunnerTabTests.until(10) { panel.tree.folders[panel.tree.root]?.entries.contains { $0.name == "notes.md" } == true }, "the folder was not listed")
        var sent: [Frame] = []
        panel.onSent = { sent += $0 }
        #expect(panel.openFile(FileName(file)))
        let pane = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane })
        pane.go(toLine: 1)
        try #require(await RunnerTabTests.until(10) { pane.editor.string == "# notes\n" && pane.lineNumbers.at == 1 }, "the file was not read whole: \(pane.editor.string)")
        shell.window.makeFirstResponder(pane.editor)
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber, context: nil, characters: "x", charactersIgnoringModifiers: "x",
            isARepeat: false, keyCode: 7
        ))
        pane.editor.keyDown(with: key)
        #expect(pane.editor.isEditable && pane.editor.string == "x# notes\n" && pane.unsaved && panel.unsaved == FileName(file), "typed: \(pane.editor.string)")
        #expect(pane.editor.tryToPerform(#selector(FilePane.saveDocument(_:)), with: nil))
        let saved = await RunnerTabTests.until(10) { !pane.unsaved && (try? String(contentsOfFile: file, encoding: .utf8)) == "x# notes\n" }
        #expect(saved && sent.contains { if case .filesWrite(_, FileName(file), _, _, 9) = $0 { true } else { false } }, "⌘S said \(pane.statusWords) \(pane.noteWords ?? "")")
        #expect(panel.unsaved == nil && ((try? FileManager.default.contentsOfDirectory(atPath: sail)) ?? []).allSatisfy { !$0.hasPrefix(".sail-save-") })
    }

    /// ⌘S on a file of this Mac's still being read saves nothing and says so, as a runner's does.
    @Test func commandSOnAFileOfThisMacsStillBeingReadSavesNothing() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail"])
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, sail = bench.locals.home + "/sail", file = sail + "/big.log"
        try Data(String(repeating: "a line of the log\n", count: 200_000).utf8).write(to: URL(filePath: file))
        shell.select(.sessions)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench).last == "sail" }, "\(Self.titles(bench))")
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        try #require(await RunnerTabTests.until(10) { panel.tree.folders[panel.tree.root]?.entries.contains { $0.name == "big.log" } == true }, "the folder was not listed")
        #expect(panel.openFile(FileName(file)))
        let pane = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.pane })
        try #require(pane.editor.string.utf8.count < 3_600_000, "read whole at once")
        #expect(pane.editor.tryToPerform(#selector(FilePane.saveDocument(_:)), with: nil))
        #expect(pane.noteWords == "big.log is still loading. Nothing was saved.", "⌘S said \(pane.statusWords) \(pane.noteWords ?? "")")
    }

    /// Files for a local tab start at its workspace's folder, where the head's Up One Level is off
    /// saying so, and a press of it climbs nothing.
    @Test func filesForALocalTabCannotGoAboveItsFolder() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, sail = bench.locals.home + "/sail"
        shell.select(.sessions)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench).last == "sail" }, "\(Self.titles(bench))")
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench)), up = bench.bar.up
        #expect(await RunnerTabTests.until(10) { panel.tree.rootKnown && up.why == "At the top of sail." }, "at its folder Up is off for \(up.why ?? "nothing")")
        #expect(!up.isEnabled && !up.isHidden && bench.bar.folder == "~/sail", "at its folder Up is \(up.isEnabled ? "on" : "off"), the head says \(bench.bar.folder)")
        #expect(NSApp.sendAction(try #require(up.action), to: up.target, from: up), "Up's press reached nothing")
        #expect(panel.tree.rooting == nil && panel.tree.root == FileName(sail), "a press of Up asked for \(panel.tree.rooting?.description ?? "nothing")")
    }

    /// Files for a local tab whose folder this Mac's privacy keeps Sail out of says so on its line,
    /// with Open Settings.
    @Test func filesForALocalTabSayWhenSailMayNotReadWithOpenSettings() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail"])
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, sail = bench.locals.home + "/sail"
        shell.select(.sessions)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench).last == "sail" }, "\(Self.titles(bench))")
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        panel.close()
        panel.source = { PrivacyRefused() }
        panel.open()
        let said = await RunnerTabTests.until(10) { panel.shownLine?.words == "Sail may not read Documents." && !panel.line.button.isHidden }
        #expect(said && panel.line.button.title == "Open Settings" && panel.tree.onThisMac, "the line says \(panel.shownLine?.words ?? "nothing"), its button \(panel.line.button.title)")
        var opened: [URL] = []
        panel.openSettings = { opened.append($0) }
        try NewSessionPanelTests.press(panel.line.button)
        #expect(opened == [FilesPanel.privacySettings], "Open Settings opened \(opened)")
    }

    /// Choose Folder answered with a folder refused says why on the page and moves nothing; while the
    /// folder chosen is looked at it flies Choosing, and pressed again, or its act told again, it
    /// asks nothing; that folder alone is listed.
    @Test func chooseFolderRefusedSaysWhyAndAskedTwiceMovesOnce() async throws {
        let looks = HeldLooks()
        let locals = try Self.locals(["notes", "elsewhere", "other"]) { looks.run($0, $1) }
        try await Self.add(["notes"], to: locals)
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        let notes = locals.home + "/notes", elsewhere = locals.home + "/elsewhere"
        view.panel.onChoose(notes)
        try FileManager.default.removeItem(atPath: notes)
        await locals.refresh()
        view.localsChanged()
        var answers = ["/", elsewhere, locals.home + "/other"], asked = 0
        view.chooseFolder = { _, _, answer in
            asked += 1
            answer(answers.removeFirst())
        }
        let chooseFolder = { try #require(WorkspacesViewTests.found(EmptyState.self, in: view.local).first?.actions.first, "no gone state: \(view.text)") }
        try NewSessionPanelTests.press(try chooseFolder())
        try #require(await RunnerTabTests.until { view.text.contains("is a whole disk. Add a folder on it.") }, "the refusal was not said: \(view.text)")
        #expect(locals.workspace(notes) != nil && WorkspacesViewTests.found(Banner.self, in: view.local).first?.tone == .error, "\(locals.all.map(\.path))")
        looks.hold(elsewhere)
        try NewSessionPanelTests.press(try chooseFolder())
        let flying = try chooseFolder()
        #expect(flying.busyWord == LocalWorkspaceView.choosing, "Choose Folder says \(flying.busyWord ?? "nothing") while its folder is looked at")
        _ = flying.sendAction(flying.action, to: flying.target)
        view.local.on(.chooseFolder(notes))
        #expect(asked == 2, "Choose Folder asked again while the folder chosen was looked at")
        looks.release(elsewhere)
        try #require(await RunnerTabTests.until { view.panel.list.chosen == elsewhere }, "the folder chosen was not listed: \(locals.all.map(\.path))")
        #expect(locals.all.map(\.name) == ["Home", "elsewhere"], "\(locals.all.map(\.name))")
    }

    /// While the folder chosen for a gone workspace is looked at, its page offers Choose Folder alone,
    /// in flight, neither its ⋯ nor its row's menu offers Remove from Sail, and neither a Remove told
    /// then nor one waiting on the shells' listing from before asks, so no removal races the move;
    /// once moved, the workspace is listed at the folder chosen.
    @Test func aGoneWorkspaceWhoseFolderIsChosenOffersNoRemoveMeanwhile() async throws {
        let looks = HeldLooks()
        let locals = try Self.locals(["notes", "elsewhere"]) { looks.run($0, $1) }
        try await Self.add(["notes"], to: locals)
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        let notes = locals.home + "/notes", elsewhere = locals.home + "/elsewhere"
        view.panel.onChoose(notes)
        try FileManager.default.removeItem(atPath: notes)
        await locals.refresh()
        view.localsChanged()
        view.chooseFolder = { _, _, answer in answer(elsewhere) }
        let gone = { try #require(WorkspacesViewTests.found(EmptyState.self, in: view.local).first, "no gone state: \(view.text)") }
        let atRest = try gone().actions
        try #require(atRest.map(\.title) == [LocalWords.chooseFolder, LocalWords.remove], "the gone page offers \(atRest.map(\.title))")
        var listed: (@MainActor () -> Void)?
        view.whenListed = { then in
            listed = then
            return true
        }
        try NewSessionPanelTests.press(try #require(atRest.last))
        looks.hold(elsewhere)
        try NewSessionPanelTests.press(try #require(atRest.first))
        let page = try gone()
        #expect(page.actions.map(\.title) == [LocalWords.chooseFolder] && page.actions.first?.busyWord == LocalWorkspaceView.choosing,
                "while its folder is looked at the gone page offers \(page.actions.map(\.title)), Choose Folder says \(page.actions.first?.busyWord ?? "nothing")")
        let pageOffers = view.local.more.menu?.items.map(\.title) ?? []
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let rowOffers = try #require(try PanelTreeTests.cell(notes, in: view.panel).row.menu(for: click)).items.map(\.title)
        #expect(pageOffers.contains(LocalWords.copyPath) && !pageOffers.contains(LocalWords.removeFromSail) && rowOffers.contains(LocalWords.copyPath) && !rowOffers.contains(LocalWords.removeFromSail),
                "while its folder is looked at the ⋯ offers \(pageOffers), the row's menu \(rowOffers)")
        try #require(listed != nil, "the Remove pressed before did not wait on the listing")
        listed?()
        #expect(view.removing == nil && window.attachedSheet == nil, "the Remove waiting on the listing asked while its folder chosen is looked at")
        view.local.on(.remove(notes))
        #expect(view.removing == nil && window.attachedSheet == nil, "Remove notes? asked while its folder chosen is looked at")
        looks.release(elsewhere)
        try #require(await RunnerTabTests.until { view.panel.list.chosen == elsewhere }, "the folder chosen was not listed: \(locals.all.map(\.path))")
        #expect(locals.all.map(\.name) == ["Home", "elsewhere"], "\(locals.all.map(\.name))")
    }

    /// Signed out, File ▸ Add Workspace is off and asks nothing: this Mac's workspaces show only in
    /// Workspaces, which the welcome stands in for; signed in, it is on.
    @Test func addWorkspaceIsOffWhileSignedOut() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try Self.app(door, home: try Self.folder(["sail"]))
        defer { shell.window.orderOut(nil) }
        var asked = 0
        shell.workspaces.chooseFolder = { _, _, _ in asked += 1 }
        let item = NSMenuItem(title: LocalWords.addWorkspace, action: #selector(ShellApp.addWorkspace(_:)), keyEquivalent: "")
        #expect(!shell.validateMenuItem(item), "Add Workspace is on while signed out")
        shell.addWorkspace(nil)
        try NewSessionPanelTests.press(shell.workspaces.panel.addWorkspace)
        #expect(asked == 0 && shell.thisMac.locals.all.count == 1, "Add Workspace asked signed out")
        Self.signIn(shell)
        #expect(shell.validateMenuItem(item), "Add Workspace is off while signed in")
    }

    /// A folder gone says Not found on its row, which loses its + and is drawn quiet (its name and
    /// glyph in the tertiary ink, as its note); its page says Folder not found with Choose Folder and
    /// Remove, no New Shell, and neither its ⋯ nor its row's menu offers Show in Finder; its open
    /// shell keeps running in its tab. The folder back, so is the row; Choose Folder lists the
    /// folder chosen in its place.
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
        let ink = { (path: String) throws -> (name: NSColor?, note: NSColor?, quiet: Bool) in
            let cell = try PanelTreeTests.cell(path, in: view.panel).cell
            let colour = { (field: NSTextField?) in field?.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor }
            return (colour(cell.label), colour(cell.note), cell.tile?.ink == view.look.textTertiary)
        }
        let quiet = try ink(notes)
        #expect(quiet.quiet && quiet.name != nil && quiet.name == quiet.note, "the gone row is drawn in \(String(describing: quiet.name)), its note in \(String(describing: quiet.note))")
        #expect(try !ink(locals.home + "/papers").quiet)
        let finderless = ["Copy Path", "Remove from Sail"]
        #expect(view.local.more.menu?.items.filter { !$0.isSeparatorItem }.map(\.title) == finderless, "\(view.local.more.menu?.items.map(\.title) ?? [])")
        #expect(try #require(view.panel.list.entries.compactMap { if case let .item(item) = $0, item.id == notes { item } else { nil } }.first).actions.map(\.title) == finderless)
        let goneState = try #require(WorkspacesViewTests.found(EmptyState.self, in: view.local).first, "no gone state: \(view.text)")
        #expect(goneState.actions.map(\.title) == ["Choose Folder", "Remove"] && view.local.newShell.isHidden && view.local.newShellIcon.isHidden)
        #expect(view.text == ["Workspaces", "notes", "~/notes", "Folder not found"].joined(separator: "\n"), "\(view.text)")
        #expect(door.sessions.count == 1 && Self.titles(bench) == ["notes"], "the gone folder's shell ended: \(door.sessions), \(Self.titles(bench))")
        try FileManager.default.createDirectory(atPath: notes, withIntermediateDirectories: false)
        await locals.refresh()
        let back = try Self.group(view.panel)
        #expect(back.dropFirst().first { $0.hasPrefix("notes") } == "notes folder - +" && view.text.hasSuffix("\nShell · Running"), "\(back), \(view.text)")
        #expect(try !ink(notes).quiet && view.local.more.menu?.items.first?.title == "Show in Finder")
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

    /// Buttons that appear in place under a resting pointer answer it: New Shell at the top right as
    /// the first shell is listed, and Choose Folder where the empty state's New Shell was as the
    /// folder goes.
    @Test func thePagesButtonsThatAppearUnderAStillPointerLight() throws {
        let (local, window) = try Self.page(width: 900)
        defer { window.orderOut(nil) }
        let found = LocalWorkspace(path: "/Users/ud/sail", name: "sail", shownPath: "~/sail", isHome: false, presence: .found)
        let gone = LocalWorkspace(path: "/Users/ud/sail", name: "sail", shownPath: "~/sail", isHome: false, presence: .notFound)
        let shells = LocalWorkspaceView.Terminals.listed([LocalSession(pane: PaneID(1), title: "sail", ended: nil)])
        let centre = { (button: NSView) in button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil) }
        local.render(LocalWorkspaceView.Shown(workspace: found, terminals: shells))
        local.layoutSubtreeIfNeeded()
        var at = centre(local.newShell)
        local.render(LocalWorkspaceView.Shown(workspace: found, terminals: .listed([])))
        local.layoutSubtreeIfNeeded()
        local.pointer = { at }
        local.render(LocalWorkspaceView.Shown(workspace: found, terminals: shells))
        local.layoutSubtreeIfNeeded()
        #expect(!local.newShell.isHidden && local.newShell.hovered, "New Shell come under the pointer stayed dark")
        local.render(LocalWorkspaceView.Shown(workspace: found, terminals: .listed([])))
        local.layoutSubtreeIfNeeded()
        at = centre(try #require(WorkspacesViewTests.found(EmptyState.self, in: local).first?.actions.first))
        local.render(LocalWorkspaceView.Shown(workspace: gone, terminals: .listed([])))
        local.layoutSubtreeIfNeeded()
        let choose = try #require(WorkspacesViewTests.found(EmptyState.self, in: local).first?.actions.first)
        try #require(choose.title == "Choose Folder" && choose.convert(choose.bounds, to: nil).contains(at), "Choose Folder is not where New Shell was")
        #expect(choose.hovered, "Choose Folder come under the pointer stayed dark")
    }

    /// `control`'s middle in its window, the pointer put over it, and a mouse-down there landing on
    /// it: what AppKit's tracking holds until the mouse-up.
    static func pressed(_ control: NSView, in window: NSWindow) throws -> NSPoint {
        Hover.put(over: control, true)
        let at = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        try #require(Hover.hit(in: window, at: at)?.isDescendant(of: control) == true, "a mouse-down on \(control) lands elsewhere")
        return at
    }

    /// `control`, pressed at `at`, is still the view under the pointer, in the window and lit, so
    /// its mouse-up ends the press as its click.
    static func stillPressed(_ control: NSView, at: NSPoint, in window: NSWindow) -> Bool {
        control.window === window && Hover.hit(in: window, at: at)?.isDescendant(of: control) == true && Hover.of(control)?.inside == true
    }

    /// A press on a shell row's Open or ⋯ outlives another shell ending, and one starting: the page
    /// makes again only the rows that changed, so the control the mouse-down landed on is still
    /// under the pointer, lit, when its mouse-up comes, and acts for its row. A unit test sends no
    /// mouse event through the window; AppKit's tracking holds the view the mouse-down landed on,
    /// and so does this test (as `RowPressTests`).
    @Test func aPressOnAShellRowOutlivesAnotherShellEndingOrStarting() throws {
        let (local, window) = try Self.page(width: 900)
        defer { window.orderOut(nil) }
        var acts: [LocalWorkspaceView.Act] = []
        local.on = { acts.append($0) }
        let sail = LocalWorkspace(path: "/Users/ud/sail", name: "sail", shownPath: "~/sail", isHome: false, presence: .found)
        let first = LocalSession(pane: PaneID(1), title: "sail", ended: nil), second = LocalSession(pane: PaneID(2), title: "sail 2", ended: nil)
        let id = LocalWorkspaceView.rowID(second.pane)
        let ended = WorkbenchView.said(.ended("exited(3)"), at: Date(timeIntervalSinceReferenceDate: 0))
        let changes = [[LocalSession(pane: PaneID(1), title: "sail", ended: ended), second], [first, second, LocalSession(pane: PaneID(3), title: "sail 3", ended: nil)]]
        for isMore in [false, true] {
            local.render(LocalWorkspaceView.Shown(workspace: sail, terminals: .listed([first, second])))
            local.layoutSubtreeIfNeeded()
            local.list.point(at: id)
            local.layoutSubtreeIfNeeded()
            let row = try #require(local.list.row(id)?.view, "no row for Shell 2")
            row.layoutSubtreeIfNeeded()
            let buttons = WorkspacesViewTests.found(SailButton.self, in: row).filter { !$0.isHiddenOrHasHiddenAncestor }
            let control = try #require(buttons.first { isMore ? $0.menu != nil : $0.title == "Open" }, "Shell 2 shows \(buttons.map(\.title))")
            let at = try Self.pressed(control, in: window)
            local.pointer = { at }
            let fills = local.list.fills
            for change in changes {
                local.render(LocalWorkspaceView.Shown(workspace: sail, terminals: .listed(change)))
                local.layoutSubtreeIfNeeded()
                #expect(local.text.count == change.count + 2 && local.list.fills == fills, "\(local.text), filled \(local.list.fills - fills) times")
                #expect(Self.stillPressed(control, at: at, in: window), "\(local.text.last ?? "") took Shell 2's \(control.title) from under the press")
            }
            if isMore {
                try Self.pick(LocalWorkspaceView.endSession, in: control.menu)
            } else {
                _ = control.sendAction(control.action, to: control.target)
            }
        }
        #expect(acts == [.open(PaneID(2)), .end(PaneID(2))], "the presses did \(acts)")
    }

    /// A press on a panel row's + outlives this Mac's list changing (a folder added, another
    /// removed): only the local rows that changed are made, the panel is not filled afresh, and
    /// every other row, the projects' too, keeps its row view.
    @Test func aPressOnAPanelRowsPlusOutlivesThisMacsListChanging() async throws {
        let locals = try Self.locals(["sail", "notes", "zeta"])
        try await Self.add(["sail", "notes"], to: locals)
        let (view, window) = try await Self.view(locals)
        defer { window.orderOut(nil) }
        var acts: [LocalWorkspaceView.Act] = []
        view.onLocal = { acts.append($0) }
        let list = view.panel.list, notes = locals.home + "/notes"
        list.point(at: notes)
        view.panel.layoutSubtreeIfNeeded()
        let plus = try #require(try PanelTreeTests.cell(notes, in: view.panel).cell.plus, "notes has no +")
        let at = try Self.pressed(plus, in: window)
        let rows = { () -> [String: NSTableRowView] in
            Dictionary(list.entries.indices.compactMap { index in list.item(at: index).flatMap { item in list.rowView(atRow: index, makeIfNecessary: false).map { (item.id, $0) } } }, uniquingKeysWith: { first, _ in first })
        }
        let before = rows(), fills = list.fills
        try await Self.add(["zeta"], to: locals)
        view.localsChanged()
        #expect(locals.remove(locals.home + "/sail"))
        view.localsChanged()
        view.panel.layoutSubtreeIfNeeded()
        let after = rows()
        #expect(list.fills == fills && after[locals.home + "/zeta"] != nil && after[locals.home + "/sail"] == nil, "filled \(list.fills - fills) times; rows \(after.keys.sorted())")
        let remade = before.filter { id, view in after[id].map { $0 !== view } ?? false }.keys.sorted()
        #expect(remade.isEmpty, "rows made again: \(remade)")
        #expect(Self.stillPressed(plus, at: at, in: window), "this Mac's list changing took notes' + from under the press")
        _ = plus.sendAction(plus.action, to: plus.target)
        try #require(await RunnerTabTests.until { !acts.isEmpty }, "the + asked nothing")
        #expect(acts == [.newShell(notes)], "the + asked \(acts)")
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
    /// workspace, its whole name a tooltip only while cut; a row offers what a runner's offers,
    /// from the same items, and takes a drop.
    @Test func filesForALocalTabReadItsFolderAndOfferEveryVerb() async throws {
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
        #expect(!bench.bar.root.isHidden && bench.bar.root.stringValue == "~/sail" && panel.tree.onThisMac, "the bar names \(bench.bar.root.stringValue)")
        #expect(panel.rowActions(FileName(sail + "/notes.md")).map(\.title) == ["New File", "New Folder", "Rename", "Reveal in Terminal", "Show in Finder", "Delete"] && panel.list.moves != nil)
        bench.bar.layoutSubtreeIfNeeded()
        #expect(bench.bar.root.tip == "~/sail" && bench.bar.root.tooltip?.shows != true, "a whole path's tooltip shows")
        let long = "a-folder-whose-name-runs-far-past-the-files-panels-header"
        try FileManager.default.createDirectory(atPath: bench.locals.home + "/" + long, withIntermediateDirectories: false)
        try await Self.add([long], to: bench.locals)
        bench.openShell(in: bench.locals.home + "/" + long)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench).last == long }, "\(Self.titles(bench))")
        bench.toggleFiles(nil)
        try #require(await RunnerTabTests.until(10) { !bench.bar.root.isHidden && bench.bar.root.stringValue == "~/" + long }, "the bar names \(bench.bar.root.stringValue)")
        bench.bar.layoutSubtreeIfNeeded()
        #expect(bench.bar.root.frame.width < bench.bar.root.intrinsicContentSize.width && bench.bar.root.tip == "~/" + long && bench.bar.root.tooltip?.shows == true, "a cut path has no tooltip")
        #expect(bench.bar.place.tip == "\(long) · ~/\(long)" && bench.bar.place.tooltip?.shows == (bench.bar.place.frame.width < bench.bar.place.intrinsicContentSize.width))
    }

    /// A local workspace's tree makes, renames, moves and deletes on the disk by the File menu's
    /// items, the name field and a drop, each enabled as on a runner, the rows coming and going by
    /// the watch.
    @Test func aLocalFileIsMadeRenamedMovedAndDeletedFromTheTree() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let shell = try await Self.shell(door, folders: ["sail"])
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        let bench = shell.thisMac, sail = bench.locals.home + "/sail"
        try FileManager.default.createDirectory(atPath: sail + "/docs", withIntermediateDirectories: false)
        shell.select(.sessions)
        bench.openShell(in: sail)
        try #require(await RunnerTabTests.until(10) { Self.titles(bench).last == "sail" }, "\(Self.titles(bench))")
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        try #require(await RunnerTabTests.until(10) { panel.tree.rows.map(\.name) == ["docs"] }, "the folder was not listed: \(panel.tree.rows.map(\.name))")
        shell.window.makeFirstResponder(panel.list)
        let item = { (action: Selector) in NSMenuItem(title: "", action: action, keyEquivalent: "") }
        #expect(panel.validateMenuItem(item(#selector(FilesPanel.newFile(_:)))) && panel.validateMenuItem(item(#selector(FilesPanel.newFolder(_:)))), "New is off for a local tree")
        panel.newFile(nil)
        let field = try #require(panel.nameRow, "New File opened no name field")
        field.field.field.stringValue = "notes.md"
        field.onCommit()
        try #require(await RunnerTabTests.until(10) { panel.list.chosen == sail + "/notes.md" }, "the made file was not listed and chosen: \(panel.tree.rows.map(\.name))")
        #expect(FileManager.default.fileExists(atPath: sail + "/notes.md"))
        #expect(panel.validateMenuItem(item(#selector(FilesPanel.renameFile(_:)))) && panel.validateMenuItem(item(#selector(FilesPanel.deleteFiles(_:)))), "Rename or Delete is off for a local tree")
        panel.renameFile(nil)
        let renaming = try #require(panel.nameRow, "Rename opened no name field")
        renaming.field.field.stringValue = "todo.md"
        renaming.onCommit()
        try #require(await RunnerTabTests.until(10) { panel.tree.rows.map(\.name) == ["docs", "todo.md"] }, "the rename was not listed: \(panel.tree.rows.map(\.name))")
        panel.drop([sail + "/todo.md"], into: try #require(panel.landing(sail + "/docs")))
        try #require(await RunnerTabTests.until(10) { FileManager.default.fileExists(atPath: sail + "/docs/todo.md") && panel.tree.rows.map(\.name) == ["docs"] }, "the drop did not move it: \(panel.tree.rows.map(\.name))")
        panel.list.choose(sail + "/docs")
        panel.deleteFiles(nil)
        let question = try #require(panel.question, "Delete asked nothing")
        #expect(question.title.stringValue == "Delete docs and everything in it?" && question.body.stringValue == "This cannot be undone.")
        question.confirm.performClick(nil)
        let deleted = await RunnerTabTests.until(10) { !FileManager.default.fileExists(atPath: sail + "/docs") && panel.tree.rows.isEmpty }
        #expect(deleted && [nil, "~/sail is empty.", "~/sail is empty. ⌥⌘N makes a file."].contains(panel.shownLine?.words), "the delete left \(panel.tree.rows.map(\.name)), said \(panel.shownLine?.words ?? "nothing")")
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
    /// already open in it at once, and the panel, hidden under Terminals, once Workspaces is shown;
    /// the app coming to the front looks at the folders again in a task of its own, a gone one said so.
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
        let hidden = try Self.group(shell.workspaces.panel)
        try #require(Self.titles(bench) == ["sail"] && !hidden.contains("sail folder - +"), "the hidden panel drew the folder added: \(hidden)")
        shell.select(.workspaces)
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

/// Files whose every listing this Mac's privacy refuses, as a folder in Documents is before the
/// person lets Sail in.
final class PrivacyRefused: FilesSource {
    let events: AsyncStream<FilesSession.Event>
    private let sink: AsyncStream<FilesSession.Event>.Continuation

    init() {
        (events, sink) = AsyncStream.makeStream(of: FilesSession.Event.self, bufferingPolicy: .unbounded)
    }

    func start() {
        sink.yield(.phase(.connected))
        sink.yield(.admitted)
    }

    func send(_ frames: [Frame]) {
        for case let .filesList(id, _) in frames {
            sink.yield(.frame(.filesRefused(id: id, kind: .known(.notPermitted), message: LocalWords.mayNotRead("Documents"))))
        }
    }

    func reconnectNow() {}

    func close() {
        sink.finish()
    }
}
