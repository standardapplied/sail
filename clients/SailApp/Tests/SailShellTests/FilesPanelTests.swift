import AppKit
import Foundation
@testable import SailAPI
import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import SailTerminalWire
import SailWorkbench
import Synchronization
import Testing

/// A files connection that says nothing and counts how often it was asked to try now.
final class AskedSource: FilesSource {
    let events: AsyncStream<FilesSession.Event>
    private let sink: AsyncStream<FilesSession.Event>.Continuation
    private let asked = Mutex(0)

    init() {
        (events, sink) = AsyncStream.makeStream(of: FilesSession.Event.self)
    }

    var reconnects: Int {
        asked.withLock { $0 }
    }

    func start() {}

    func send(_: [Frame]) {}

    func reconnectNow() {
        asked.withLock { $0 += 1 }
    }

    func close() {
        sink.finish()
    }
}

/// A workspace's files panel: in the workspace's tab at its trailing edge (⌃⌘S, one View item that
/// says what it will do in front), a plain tree the workspace's files fill and follow over the
/// runner's door, the one quiet line only when the tree is not the workspace's live truth, and
/// nothing redrawn by a tick that changes nothing.
@MainActor @Suite struct FilesPanelTests {
    static let root = FileTree().root.shown

    static func file(_ name: String) -> FileEntry {
        FileEntry(name: FileName(name), kind: .known(.file), target: .known(.none), size: 1, mtimeNanos: 0, mode: 0o644)
    }

    static func folder(_ name: String) -> FileEntry {
        FileEntry(name: FileName(name), kind: .known(.folder), target: .known(.none), size: 0, mtimeNanos: 0, mode: 0o755)
    }

    static func key(_ code: UInt16) throws -> NSEvent {
        let scalar: UInt16 = switch code {
        case 123: UInt16(NSLeftArrowFunctionKey)
        case 124: UInt16(NSRightArrowFunctionKey)
        case 125: UInt16(NSDownArrowFunctionKey)
        default: 0x20
        }
        let characters = String(Character(try #require(UnicodeScalar(scalar))))
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: code == 49 ? [] : [.function, .numericPad], timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    /// A shell whose This Mac section holds one tab in workspace dock of harbor, its tickets the
    /// door's, signed in as uday: its terminal never asked for, its files panel's ready to be.
    /// Not shown through the rail, whose first showing restores this Mac's tabs in place of these.
    static func shell(_ door: FakeRunnerDoor, look: Look = .light, width: Double = 1180) throws -> (ShellApp, WorkbenchView) {
        let shell = try WorkbenchLookTests.shell(look)
        let bench = shell.thisMac
        let tickets = DoorTickets(door)
        bench.signedIn = { ("uday", tickets) }
        bench.isHidden = false
        let id = bench.model.newTab(session: "uday-dock-1", place: .workspace(project: "harbor", name: "dock"))
        bench.makeView(try #require(bench.model.panes[id]), start: .attach, points: 15)
        bench.setFrameSize(NSSize(width: width, height: 600))
        bench.apply()
        return (shell, bench)
    }

    static func panel(_ bench: WorkbenchView) -> FilesPanel? {
        bench.model.selectedTab.flatMap { bench.tabViews[$0.id]?.stage.panel }
    }

    static func command(_ shell: ShellApp) -> (title: String, enabled: Bool, reason: String?) {
        let item = NSMenuItem(title: "", action: #selector(ShellApp.toggleSidebar(_:)), keyEquivalent: "s")
        let enabled = shell.validateMenuItem(item)
        return (item.title, enabled, item.toolTip)
    }

    /// The one View item says what ⌃⌘S will do in front, and is off, with the true reason, where
    /// it does nothing.
    @Test func theViewItemSaysWhatItWillDoInEachPlace() throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench) = try Self.shell(door)
        shell.select(.sessions)
        #expect(Self.command(shell) == ("Show Files", true, nil))
        shell.toggleSidebar(nil)
        #expect(Self.command(shell) == ("Hide Files", true, nil), "the item does not say it will hide the files")
        shell.toggleSidebar(nil)
        #expect(Self.command(shell) == ("Show Files", true, nil))
        _ = bench.model.newTab(session: "mac-1", place: .thisMac(folder: "/"))
        bench.apply()
        #expect(Self.command(shell) == ("Show Files", true, nil), "a tab of this Mac's does not offer its workspace's files")
        shell.select(.workspaces)
        #expect(Self.command(shell) == ("Show Sidebar", false, "The sidebar lists projects once you sign in."), "signed out, the welcome has no sidebar")
        shell.flow.show(AccountPaneTests.someone)
        shell.select(.workspaces)
        let sidebar = Self.command(shell)
        #expect(sidebar.title == (shell.workspaces.panel.isHidden ? "Show Sidebar" : "Hide Sidebar") && sidebar.enabled == shell.workspaces.sidebarCommand.enabled)
        shell.select(.account)
        #expect(Self.command(shell) == ("Show Sidebar", false, "The account has no sidebar."))
        let item = try #require(shell.menu().items.compactMap(\.submenu).flatMap(\.items).first { $0.action == #selector(ShellApp.toggleSidebar(_:)) })
        let mask = item.keyEquivalentModifierMask
        #expect(Shortcut.said(item.keyEquivalent, control: mask.contains(.control), option: mask.contains(.option), shift: mask.contains(.shift), command: mask.contains(.command)) == WorkbenchBar.filesKey,
                "the View item's key \(item.keyEquivalent) \(mask) is not the one Files' tooltip names, \(WorkbenchBar.filesKey)")
    }

    /// The panel stands 236 pt at the tab's trailing edge under the bar, which heads it, and the
    /// terminals take the rest from the leading edge; under the terminals' least room beside it,
    /// at the least window, it floats over them with its shadow.
    @Test(arguments: [488.0, 560, 720, 1180, 1600])
    func thePanelStandsAtTheTrailingEdgeUnderTheBarAtEveryWidth(_ width: Double) throws {
        #expect(Double(ShellApp.leastFrame.width) == 488, "the least window moved: the widths here start at it")
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let door = try FakeRunnerDoor(person: "uday")
            let (shell, bench) = try Self.shell(door, width: width)
            bench.userInterfaceLayoutDirection = direction
            bench.toggleFiles(nil)
            let panel = try #require(Self.panel(bench), "no panel at \(width)")
            let tab = try #require(panel.superview)
            let box = tab.convert(panel.frame, to: bench), below = 600 - WorkbenchBar.height
            let rtl = direction == .rightToLeft
            #expect(near(Double(box.width), FilesPanel.width.standard) && near(Double(box.height), below) && near(Double(box.minY), WorkbenchBar.height), "\(width) \(direction): \(box)")
            #expect(near(Double(rtl ? box.minX : box.maxX), rtl ? 0 : width), "\(width) \(direction): not at the trailing edge: \(box)")
            let bar = bench.bar
            #expect(bar.panel == FilesPanel.width.standard, "\(width) \(direction): the bar does not head the panel")
            for look in [Look.light, .dark] {
                bench.look = look
                #expect(bench.bar === bar && bar.look == look, "\(width) \(direction): a change of look made the bar again, or left it in the old look")
                bench.bar.layoutSubtreeIfNeeded()
                let heading = [bench.bar.root, bench.bar.files, bench.bar.more].map { bench.bar.convert($0.alignmentRect(forFrame: $0.frame), to: bench) }
                #expect(heading.allSatisfy { $0.minX >= box.minX - 0.5 && $0.maxX <= box.maxX + 0.5 }, "\(width) \(direction) \(look == .dark ? "dark" : "light"): the panel's header \(heading) is not over the panel \(box)")
            }
            let turned: NSUserInterfaceLayoutDirection = rtl ? .leftToRight : .rightToLeft
            #expect(panel.userInterfaceLayoutDirection == direction, "\(width) \(direction): the panel lays out \(panel.userInterfaceLayoutDirection)")
            bench.userInterfaceLayoutDirection = turned
            #expect(panel.userInterfaceLayoutDirection == turned && bar.userInterfaceLayoutDirection == turned && bar.more.userInterfaceLayoutDirection == turned,
                    "\(width): turned \(turned), the panel lays out \(panel.userInterfaceLayoutDirection), the bar \(bar.userInterfaceLayoutDirection)")
            bench.userInterfaceLayoutDirection = direction
            let floating = width < FilesPanel.width.least + WorkbenchView.filesBeside
            #expect(panel.floating == floating && panel.shadowView.isHidden == !floating, "\(width): floating \(panel.floating)")
            if let pane = bench.focused {
                let terminal = pane.superview?.convert(pane.frame, to: bench) ?? .zero
                let room = floating ? width : width - FilesPanel.width.standard
                #expect(near(Double(terminal.width), room) && near(Double(terminal.height), below) && near(Double(terminal.minY), WorkbenchBar.height), "\(width) \(direction): the terminals have \(terminal), not \(room) wide under the bar")
                if !floating {
                    #expect(near(Double(rtl ? terminal.maxX : terminal.minX), rtl ? width : 0) && !terminal.intersects(box.insetBy(dx: 1, dy: 1)), "\(width): the terminals under the panel")
                }
            }
            bench.toggleFiles(nil)
            _ = shell
            #expect(panel.isHidden && tab.bounds.origin == .zero && bench.bar.panel == nil, "\(width): put away, the panel left the terminals' room moved or the bar heading it")
        }
    }

    /// The tree stands at the terminals' trailing side, so the keys reach it after the terminals:
    /// Select Next Split from the last terminal and a move toward the trailing side go to the tree;
    /// Select Next Split there and a move toward the leading side come back to the terminal.
    @Test func theKeysReachTheTreeAfterTheTerminals() throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench) = try Self.shell(door)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = bench
        defer { window.orderOut(nil) }
        bench.toggleFiles(nil)
        let panel = try #require(Self.panel(bench)), terminal = try #require(bench.focused).terminal
        let toTree = { (bench.window?.firstResponder as? NSView)?.isDescendant(of: panel) == true }
        window.makeFirstResponder(terminal)
        bench.selectNextSplit(nil)
        #expect(toTree(), "Select Next Split from the last terminal did not reach the tree")
        bench.selectNextSplit(nil)
        #expect(window.firstResponder === terminal, "Select Next Split from the tree did not come back to the terminal")
        func toward(_ direction: Direction) {
            let item = NSMenuItem()
            item.tag = Direction.allCases.firstIndex(of: direction) ?? -1
            bench.selectSplit(item)
        }
        toward(.right)
        #expect(toTree(), "a move toward the trailing side did not reach the tree")
        toward(.left)
        #expect(window.firstResponder === terminal, "a move toward the leading side did not come back to the terminal")
        _ = shell
    }

    /// A click on the bar's Files shows or hides the files and leaves the keys where they were;
    /// View ▸ Show Files and its key give the tree the keys, and putting the files away by either
    /// gives them back to the terminal.
    @Test func theFilesButtonLeavesTheKeysWhereTheyWere() throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench) = try Self.shell(door)
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = bench
        defer { window.orderOut(nil) }
        let terminal = try #require(bench.focused).terminal, files = bench.bar.files
        window.makeFirstResponder(terminal)
        let inTree = { (window.firstResponder as? NSView).map { view in Self.panel(bench).map { view.isDescendant(of: $0) } ?? false } ?? false }
        func press() throws {
            #expect(NSApp.sendAction(try #require(files.action), to: files.target, from: files), "Files' press reached nothing")
        }
        #expect(files.namesKey && files.tooltip?.chip.showsHint == true, "Files' tooltip does not name View ▸ Show Files' ⌃⌘S")
        try press()
        #expect(bench.filesPanelShown && window.firstResponder === terminal, "the click on Files took the keys from the terminal: \(String(describing: window.firstResponder))")
        try press()
        #expect(!bench.filesPanelShown && window.firstResponder === terminal, "the click on Files that hid them moved the keys")
        let item = NSMenuItem(title: "Show Files", action: #selector(ShellApp.toggleSidebar(_:)), keyEquivalent: "s")
        _ = shell
        bench.toggleFiles(item)
        #expect(bench.filesPanelShown && inTree(), "View ▸ Show Files did not give the tree the keys")
        try press()
        #expect(!bench.filesPanelShown && window.firstResponder === terminal, "Files hid the tree holding the keys, and the keys did not come back to the terminal")
        bench.toggleFiles(item)
        window.sendEvent(try NewSessionPanelTests.escape())
        #expect(bench.filesPanelShown && inTree(), "Escape in the tree beside the terminals put it away or moved its keys")
        bench.toggleFiles(item)
        #expect(!bench.filesPanelShown && window.firstResponder === terminal, "View ▸ Hide Files did not give the keys back to the terminal")
    }

    /// The bar is View ▸ ⌃⌘S over every tab: Files says the item's title or, off, its reason, and is
    /// held pressed while the files show; a press shows or hides them; ⋯ is the tab's menu. Its
    /// line says the focused pane: a workspace's terminal its workspace and project, one of this
    /// Mac's the Mac's name and its folder, Files off but there, and the terminal under the bar at
    /// the same height in both, so it never moves between tabs.
    @Test func theBarIsTheViewItemOverEveryTab() throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench) = try Self.shell(door)
        shell.select(.sessions)
        let bar = bench.bar, files = bar.files
        func agrees(_ name: String) {
            let item = Self.command(shell)
            #expect(!bar.isHidden && files.isEnabled == item.enabled && (files.why ?? files.title) == (item.reason ?? item.title) && files.held == bench.filesPanelShown,
                    "\(name): Files, enabled \(files.isEnabled), says \(files.why ?? files.title), held \(files.held); the item \(item)")
        }
        func press() throws {
            #expect(NSApp.sendAction(try #require(files.action), to: files.target, from: files), "Files' press reached nothing")
        }
        agrees("at rest")
        #expect(bar.place.stringValue == "dock · harbor" && files.title == "Show Files" && bar.panel == nil, "the line says \(bar.place.stringValue)")
        let parts = bench.barShown.parts
        #expect(parts.count == 3 && parts.dropFirst().allSatisfy { $0.width == 28 && $0.height == 28 } && parts.allSatisfy { bar.bounds.contains($0) }
            && zip(parts, parts.dropFirst()).allSatisfy { !$0.intersects($1) }, "the drive reads the line, Files and ⋯ at \(parts), not apart 28 pt boxes in \(bar.bounds)")
        try #require(parts.count == 3, "the drive reads \(parts.count) parts")
        #expect(near(Double(parts[2].minX - parts[1].maxX), 12) && near(Double(bar.bounds.maxX - parts[2].maxX), 12), "closed, Files is \(parts[2].minX - parts[1].maxX) pt before ⋯, not the bar's 12")
        let workspace = try #require(bench.focused).frame
        try press()
        #expect(bench.filesPanelShown && Self.panel(bench)?.isHidden == false && bar.panel == FilesPanel.width.standard, "pressed, the files do not show under their header")
        let open = bench.barShown.parts
        try #require(open.count == 4, "open, the drive reads \(open.count) parts: the line, Up One Level, Files and ⋯")
        #expect(near(Double(open[3].minX - open[2].maxX), 8) && near(Double(open[2].minX - open[1].maxX), 8) && near(Double(bar.bounds.maxX - open[3].maxX), 12),
                "open, Up is \(open[2].minX - open[1].maxX) pt before Files and Files \(open[3].minX - open[2].maxX) pt before ⋯, not the panel header's 8")
        let tree = try #require(Self.panel(bench)).tree
        #expect(!bar.root.isHidden && bar.root.stringValue == tree.rootName, "the panel's header names \(bar.root.stringValue), its tree \(tree.rootName)")
        agrees("shown")
        try press()
        #expect(!bench.filesPanelShown && Self.panel(bench)?.isHidden == true && bar.panel == nil, "pressed again, the files still show")
        agrees("put away")
        #expect(bar.more.target === bench && bar.more.action == #selector(WorkbenchView.openTabMenu))
        let macPane = bench.model.newTab(session: "mac-1", place: .thisMac(folder: bench.locals.home))
        try #require(bench.makeView(try #require(bench.model.panes[macPane]), start: .attach, points: 15) != nil, "no terminal for this Mac's tab")
        bench.apply()
        agrees("this Mac's tab")
        #expect(files.isEnabled && bar.place.stringValue == "Home · \(bench.locals.home)", "this Mac's tab says \(bar.place.stringValue)")
        let mac = try #require(bench.focused).frame
        #expect(near(Double(mac.height), Double(workspace.height)) && near(Double(mac.height), Double(bench.bounds.height) - WorkbenchBar.height), "the terminal is \(mac.height) pt here and \(workspace.height) pt in the workspace's tab")
        let first = try #require(bench.model.selectedTab?.focused)
        let split = bench.model.split(.sideBySide, session: "mac-2", place: .thisMac(folder: "/tmp"), in: bench.room, minimum: CGSize(width: 100, height: 100), scale: 2)
        let second = try #require(split)
        bench.makeView(try #require(bench.model.panes[second]), start: .attach, points: 15)
        bench.apply()
        #expect(bar.place.stringValue == "Home · \(bench.locals.home)" && bench.subviews.filter { $0 is WorkbenchBar }.count == 1, "split in a folder no workspace holds, the bar names Home: \(bar.place.stringValue)")
        bench.change { $0.focus(first) }
        #expect(bar.place.stringValue == "Home · \(bench.locals.home)", "the first pane focused, the bar says \(bar.place.stringValue)")
        let agent = bench.model.newTab(session: "uday-dock-2", place: .workspace(project: "harbor", name: "dock"), agent: AgentStart(harness: "claude-code", display: "Claude Code", mode: "default"))
        bench.makeView(try #require(bench.model.panes[agent]), start: .attach, points: 15)
        bench.apply()
        #expect(bar.place.stringValue == "Claude Code · dock · harbor", "an agent's terminal: the bar says \(bar.place.stringValue), not its agent first as a chat's does")
    }

    /// Files' icon shows the panel on the side it opens: right to left, the mirror image of left to
    /// right.
    @Test func filesShowsThePanelsSide() throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (_, bench) = try Self.shell(door)
        let files = bench.bar.files
        func drawn(_ direction: NSUserInterfaceLayoutDirection) throws -> NSBitmapImageRep {
            files.userInterfaceLayoutDirection = direction
            let bitmap = try #require(files.bitmapImageRepForCachingDisplay(in: files.bounds))
            files.cacheDisplay(in: files.bounds, to: bitmap)
            return bitmap
        }
        let ltr = try drawn(.leftToRight), rtl = try drawn(.rightToLeft)
        func alpha(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) -> Double {
            Double(bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0)
        }
        let width = ltr.pixelsWide, height = ltr.pixelsHigh
        let unlike = (0 ..< width).flatMap { x in (0 ..< height).map { y in abs(alpha(ltr, x, y) - alpha(rtl, x, y)) } }.max() ?? 0
        let unmirrored = (0 ..< width).flatMap { x in (0 ..< height).map { y in abs(alpha(ltr, x, y) - alpha(rtl, width - 1 - x, y)) } }.max() ?? 1
        #expect(unlike > 0.5 && unmirrored < 0.25, "right to left, Files' icon is not the mirror of left to right's: \(unlike) apart as drawn, \(unmirrored) mirrored")
    }

    /// A new entry's row with unsaved text, drawn: after the name the outline in `info`, 1 pt wide and
    /// bare within, then the filled ink mark, each 8 pt on whole points a gap apart, centred on the
    /// name's x-height; "New" said over the outline alone; right to left, mirrored; too narrow, the
    /// name is cut and both marks stay whole in the row.
    static func marksAreDrawn(_ row: FileTree.Row, look: Look, scale: Double) throws {
        func cell(_ width: Double, _ direction: NSUserInterfaceLayoutDirection, new: Bool = true) -> TreeRowCell {
            let cell = TreeRowCell(row, new: new, unsaved: true, height: RowStyle.tree.height, direction: direction, look: look)
            cell.frame = NSRect(x: 0, y: 0, width: width, height: RowStyle.tree.height)
            return cell
        }
        func near(_ found: NSColor?, _ ink: Tint) -> Bool {
            guard let found = found?.usingColorSpace(.sRGB), let right = NSColor(ink).usingColorSpace(.sRGB), found.alphaComponent > 0.9 else { return false }
            return abs(found.redComponent - right.redComponent) + abs(found.greenComponent - right.greenComponent) + abs(found.blueComponent - right.blueComponent) < 0.06
        }
        let wide = cell(240, .leftToRight), new = try #require(wide.newMark), unsaved = try #require(wide.unsavedMark)
        let nameEnd = Double(wide.name.size().width) + Double(row.depth) * RowStyle.indent + TreeRowCell.slot + TreeRowCell.gap
        #expect(new.size == NSSize(width: 8, height: 8) && unsaved.size == new.size && new.minX == (nameEnd + 4).rounded(.up) && unsaved.minX == new.maxX + 4 && unsaved.minY == new.minY)
        let font = NSFont.interface(.label), baseline = TextLine.baseline(top: (RowStyle.tree.height - 13) / 2, points: 13, lineHeight: 13)
        #expect(new.minY == new.minY.rounded() && abs(Double(new.midY) - (baseline - Double(font.xHeight) / 2)) <= 0.5, "the mark is not on the name's x-height: \(new), baseline \(baseline)")
        let bitmap = try ChatPaneTests.drawn(wide, scale: scale)
        func at(_ x: Double, _ y: Double) -> NSColor? { bitmap.colorAt(x: Int(x * scale), y: Int(y * scale)) }
        let info = Tint(look.info), middle = Double(new.midY)
        #expect(near(at(new.minX + 0.25, middle), info) && near(at(new.minX + 0.75, middle), info) && near(at(new.maxX - 0.25, middle), info) && near(at(new.midX, new.minY + 0.25), info), "\(scale)x: no outline in info")
        #expect((at(new.minX + 1.25, middle)?.alphaComponent ?? 1) < 0.1 && (at(new.midX, middle)?.alphaComponent ?? 1) < 0.1 && (at(new.maxX + 0.25, middle)?.alphaComponent ?? 1) < 0.1, "\(scale)x: the outline is wider than 1 pt, or filled")
        #expect(!near(at(new.minX + 0.25, new.minY + 0.25), info) && near(at(unsaved.midX, middle), look.text) && !near(at(unsaved.minX + 0.25, unsaved.minY + 0.25), look.text), "\(scale)x: a square corner, or no filled ink mark")
        let said = wide.said(at: NSPoint(x: new.midX, y: new.midY))
        #expect(said?.words == "New" && said?.box == new && wide.tooltip != nil && wide.said(at: NSPoint(x: unsaved.midX, y: unsaved.midY)) == nil && wide.said(at: NSPoint(x: new.minX - 6, y: new.midY)) == nil)
        #expect(cell(240, .leftToRight, new: false).tooltip == nil && cell(240, .leftToRight, new: false).newMark == nil)
        let mirrored = cell(240, .rightToLeft)
        #expect(mirrored.newMark?.minX == 240 - new.maxX && mirrored.unsavedMark?.minX == 240 - unsaved.maxX, "right to left: \(String(describing: mirrored.newMark))")
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let narrow = cell(44, direction), marks = [try #require(narrow.newMark), try #require(narrow.unsavedMark)]
            #expect(marks.allSatisfy { $0.minX >= 0 && $0.maxX <= 44 && $0.width == 8 } && nameEnd > 44, "narrow \(direction.rawValue): \(marks)")
        }
    }

    /// The tree is the workspace's: listed over the door, folders first, and when an entry appears in
    /// a shown folder it is listed again and the new entry is marked new.
    @Test func theTreeIsTheWorkspacesAndFollowsIt() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        door.setFolder(Self.root, [Self.file("README.md"), Self.folder("src")])
        let (shell, bench) = try Self.shell(door)
        bench.toggleFiles(nil)
        let panel = try #require(Self.panel(bench))
        #expect(await RunnerTabTests.until(10) { panel.list.numberOfRows == 2 }, "rows: \(panel.list.numberOfRows), line: \(panel.shownLine?.words ?? "none")")
        #expect(panel.tree.rows.map(\.name) == ["src", "README.md"])
        let src = Self.root + "/src"
        panel.list.choose(src)
        panel.toggle(FileName(src))
        #expect(await RunnerTabTests.until(10) { panel.list.numberOfRows == 3 }, "src's refusal never came: \(panel.tree.rows.map(\.name))")
        #expect(panel.list.chosen == src, "opening the chosen folder lost the choice: \(panel.list.chosen ?? "nothing")")
        panel.look = .dark
        #expect(panel.list.chosen == src, "a change of look lost the choice")
        panel.toggle(FileName(src))
        #expect(panel.list.chosen == src && panel.list.numberOfRows == 2, "shutting the chosen folder lost the choice")
        door.setFolder(Self.root, [Self.file("README.md"), Self.folder("src"), Self.file("tide.ts")])
        #expect(await RunnerTabTests.until(10) { panel.list.numberOfRows == 3 }, "the new entry never came")
        let cell = try #require(panel.list.view(atColumn: 0, row: 2, makeIfNecessary: true).flatMap(Self.treeCell))
        #expect(cell.row.name == "tide.ts" && cell.new, "the new entry is not marked new")
        for look in [Look.light, .dark] {
            for scale in [1.0, 2.0] {
                try Self.marksAreDrawn(cell.row, look: look, scale: scale)
            }
        }
        #expect(panel.shownLine == nil, "a live tree says \(panel.shownLine?.words ?? "")")
        bench.toggleFiles(nil)
        _ = shell
    }

    /// The tree keeps the keys it holds: a change in the tab's terminals (a title, an attach), which
    /// draws the workbench again, gives them back to the terminal only when the panel goes.
    @Test func theTreeKeepsItsKeysWhenTheTerminalsChange() throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench) = try Self.shell(door)
        bench.toggleFiles(nil)
        let panel = try #require(Self.panel(bench))
        #expect(shell.window.firstResponder === panel.list, "⌃⌘S did not give the tree the keys")
        bench.apply()
        #expect(shell.window.firstResponder === panel.list, "drawing the workbench again took the keys from the tree")
        bench.toggleFiles(nil)
        #expect(shell.window.firstResponder === bench.focused?.terminal, "put away, the panel left the keys nowhere")
    }

    /// The connection and its watch end whenever the files are not on screen (the panel put away,
    /// another section shown, the window closed or in the Dock, the tab closed) and come back when
    /// they are. The window's showing is said with each step, so a notice of the real window's,
    /// told late, says what the step made so.
    @Test func theConnectionLastsOnlyWhileTheFilesAreOnScreen() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        door.setFolder(Self.root, [Self.file("README.md")])
        let (shell, bench) = try Self.shell(door)
        var shows = true
        shell.onScreen = { _ in shows }
        shell.shown = { _ in shows }
        func connected(_ count: Int, _ when: String) async {
            #expect(await RunnerTabTests.until(10) { door.filesConnections == count }, "\(when): \(door.filesConnections) files connections, not \(count)")
        }
        bench.toggleFiles(nil)
        await connected(1, "shown")
        bench.toggleFiles(nil)
        await connected(0, "the panel put away")
        bench.toggleFiles(nil)
        await connected(1, "shown again")
        bench.isHidden = true
        bench.connectFiles()
        await connected(0, "another section shown")
        bench.isHidden = false
        bench.connectFiles()
        await connected(1, "this Mac's section back")
        shows = false
        _ = shell.windowShouldClose(shell.window)
        await connected(0, "the window closed")
        shows = true
        _ = shell.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        await connected(1, "the window open again")
        shows = false
        shell.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification))
        await connected(0, "the window in the Dock")
        shows = true
        shell.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification))
        await connected(1, "the window back from the Dock")
        shows = false
        shell.applicationDidHide(Notification(name: NSApplication.didHideNotification))
        await connected(0, "the app hidden")
        shows = true
        shell.applicationDidUnhide(Notification(name: NSApplication.didUnhideNotification))
        await connected(1, "the app shown again")
        let tab = try #require(bench.model.selectedTab)
        _ = bench.model.closeTab(tab.id)
        bench.apply()
        await connected(0, "the tab closed")
    }

    /// VoiceOver hears a tree: the list an outline, each row an outline row at its depth, a folder
    /// open or shut.
    @Test func voiceOverHearsATree() throws {
        let panel = try Self.played([Self.folder("src"), Self.file("README.md")])
        panel.toggle(FileName(Self.root + "/src"))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "s1", entries: [Self.file("main.ts")], more: false, truncated: false))))
        panel.layoutSubtreeIfNeeded()
        #expect(panel.list.accessibilityRole() == .outline)
        let rows = try (0 ..< 3).map { try #require(panel.list.rowView(atRow: $0, makeIfNecessary: true)) }
        #expect(rows.map { $0.accessibilitySubrole() } == [.outlineRow, .outlineRow, .outlineRow])
        #expect(rows.map { $0.accessibilityDisclosureLevel() } == [0, 1, 0], "\(rows.map { $0.accessibilityDisclosureLevel() })")
        #expect(rows[0].isAccessibilityExpanded() && !rows[2].isAccessibilityExpanded() && rows[0].accessibilityLabel() == "src, folder, expanded")
        panel.toggle(FileName(Self.root + "/src"))
        panel.layoutSubtreeIfNeeded()
        let shut = try #require(panel.list.rowView(atRow: 0, makeIfNecessary: true))
        #expect(!shut.isAccessibilityExpanded() && shut.accessibilityLabel() == "src, folder, collapsed",
                "after an open and a shut, the row view holds a stale item: \(shut.accessibilityLabel() ?? "nothing")")
    }

    /// The line's action is the library's button in every state that has one: no system button, no
    /// tint, at most the one accent fill (Start), no grey; framed and taking a click in the turn it
    /// shows; nothing out of reach in the panel at its width.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func theLinesButtonIsTheLibrarysAndCalm(_ name: String, _ look: Look) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: FilesPanel.width.standard, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        for (state, phase) in [("unreachable", FilesSession.Phase.unreachable("refused")), ("stopped", .stopped("Workspace dock of harbor was stopped by ana.")),
                               ("limited", .limited("You have 16 files connections open; close one to open another."))] {
            let panel = try Self.played([Self.folder("src"), Self.file("a-very-long-name-that-must-be-cut-in-the-panel-at-its-width.txt")], look: look)
            window.contentView = panel
            window.orderFront(nil)
            panel.heard(.phase(phase))
            panel.layoutSubtreeIfNeeded()
            let system = WorkspacesViewTests.found(NSButton.self, in: panel).filter { !($0 is SailButton) && !($0 is LinkButton) && !$0.isHiddenOrHasHiddenAncestor }
            #expect(system.isEmpty && !panel.line.button.isHidden, "\(name) \(state): \(system.map(\.title))")
            let count = CalmTests.Count(marks(in: panel))
            #expect(count.tint == 0 && count.fill <= 1 && count.neutral == 0, "\(name) \(state): \(count)")
            #expect((state == "stopped") == (count.fill == 1), "\(name) \(state): Start is the one accent fill, nothing else is: \(count)")
            #expect(WorkspacesReachTests.missesAClick(panel.line.button) == nil, "\(name) \(state): \(WorkspacesReachTests.missesAClick(panel.line.button) ?? "")")
            let out = WorkspacesReachTests.outOfReach(in: panel)
            #expect(out.isEmpty, "\(name) \(state): \(out)")
        }
    }

    /// Two names that are not UTF-8 and read alike are two rows: one chosen and opened, the other
    /// kept apart, each by its bytes.
    @Test func lookAlikeNamesAreTwoRows() throws {
        func folder(_ bytes: [UInt8]) -> FileEntry {
            FileEntry(name: FileName(bytes), kind: .known(.folder), target: .known(.none), size: 0, mtimeNanos: 0, mode: 0o755)
        }
        let panel = try Self.played([folder([0x61, 0xFF]), folder([0x61, 0xFE])])
        let paths = panel.tree.rows.map(\.path)
        try #require(panel.list.numberOfRows == 2 && paths.count == 2, "the look-alikes are not two rows: \(paths)")
        panel.list.choose(paths[1].key)
        #expect(panel.chosenPath == paths[1] && panel.chosenPath != paths[0], "the choice went to the look-alike")
        panel.list.keyDown(with: try Self.key(124))
        #expect(panel.tree.expanded.contains(paths[1]) && !panel.tree.expanded.contains(paths[0]), "→ opened the look-alike")
    }

    static func treeCell(_ view: NSView) -> TreeRowCell? {
        (view as? TreeRowCell) ?? view.subviews.lazy.compactMap(treeCell).first
    }

    /// The panel on its own, its connection played by hand: the tree admitted at time 0 and the root
    /// listed as `entries`.
    static func played(_ entries: [FileEntry], look: Look = .light, now: @escaping @MainActor () -> Double = { 0 }) throws -> FilesPanel {
        let mono = try LabelFont(directory: LookTests.fonts)
        let panel = FilesPanel(project: "harbor", workspace: "dock", tickets: nil, look: look, mono: mono, titleFont: try TitleFont(directory: LookTests.fonts), clock: now)
        panel.frame = NSRect(x: 0, y: 0, width: FilesPanel.width.standard, height: 600)
        panel.heard(.phase(.connected))
        panel.heard(.admitted)
        panel.heard(.frame(.filesListing(FileListing(id: 1, version: "v1", entries: entries, more: false, truncated: false))))
        panel.layoutSubtreeIfNeeded()
        return panel
    }

    static func stats(_ frames: [Frame]) -> [Int32] {
        frames.compactMap { if case let .filesStat(id, _) = $0 { id } else { nil } }
    }

    /// M1, R3-1: a ⌘-click's lookup lives only while the connection is being asked for or is up: a
    /// phase that ends or parks the connection, heard before the click or after it, ends the lookup
    /// in the panel line's own words for the files connection, never the session's internal reason
    /// and never blank, with "Click again once it is back." while it reconnects; it asks nothing
    /// before admission, and nothing when the connection is had again (the person clicks again).
    /// The phases are the values `FilesSession` makes.
    @Test(arguments: [
        ("stopped", FilesSession.Phase.stopped("Workspace dock of harbor was stopped by ana."), "Workspace dock of harbor was stopped by ana."),
        ("stopped unrecorded", .stopped(""), "dock is stopped."),
        ("refused", .refused(["Workspace 'dock' belongs to 'uday', not you.", "Ask uday to enter it."]), "Workspace 'dock' belongs to 'uday', not you. Ask uday to enter it."),
        ("unreachable", .unreachable(TerminalError.timedOut("the admission").description), "Can't reach dock's files."),
        ("gone", .gone("Workspace dock of harbor no longer exists."), "Workspace dock of harbor no longer exists."),
        ("limited", .limited("You have 16 files connections open; close one to open another."), "You have 16 files connections open; close one to open another."),
        ("reconnecting", .reconnecting(TerminalError.closed.description), "Reconnecting to dock's files. Click again once it is back."),
    ] as [(String, FilesSession.Phase, String)])
    func aLookupEndsWithTheConnectionInItsOwnWords(_ name: String, _ phase: FilesSession.Phase, _ words: String) throws {
        for parkedFirst in [false, true] {
            let panel = FilesPanel(project: "harbor", workspace: "dock", tickets: nil, look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
            var sent: [Frame] = [], said: [TerminalPath.Lookup.Next] = []
            panel.onSent = { sent += $0 }
            if parkedFirst { panel.heard(.phase(phase)) }
            panel.lookUp("src/a.ts", cwd: nil) { said.append($0) }
            #expect(sent.isEmpty, "\(name): asked before the connection was admitted")
            if !parkedFirst {
                #expect(panel.lookingUp)
                panel.heard(.phase(phase))
            }
            #expect(said == [.said(words)] && !panel.lookingUp, "\(name), parked first \(parkedFirst): \(said)")
            panel.heard(.phase(.connected))
            panel.heard(.admitted)
            #expect(Self.stats(sent).isEmpty && said.count == 1, "\(name), parked first \(parkedFirst): the ended lookup was asked when the connection came back")
        }
    }

    /// The Mac woke, or its network came back: a files connection that is trying again, or stopped
    /// trying, is asked to try now; one in any other state is left as it is.
    @Test func onlyAFilesConnectionThatIsDownTriesWhenTheMacCanReachAgain() throws {
        let panel = FilesPanel(project: "harbor", workspace: "dock", tickets: nil, look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        let source = AskedSource()
        panel.source = { source }
        panel.open()
        let phases: [(FilesSession.Phase, Int)] = [
            (.connecting, 0), (.connected, 0), (.reconnecting(TerminalError.closed.description), 1), (.unreachable("the runner does not answer"), 2),
            (.stopped(""), 2), (.gone("Workspace dock of harbor no longer exists."), 2), (.refused(["Not yours."]), 2), (.limited("Too many."), 2),
        ]
        for (phase, asked) in phases {
            panel.heard(.phase(phase))
            panel.reconnect()
            #expect(source.reconnects == asked, "\(phase): asked \(source.reconnects) times in all")
        }
        panel.close()
    }

    /// M1: a lookup whose connection drops mid-way is said in the drop's words and never asked
    /// again: the connection had again asks nothing, and a late answer to its old ask opens
    /// nothing; a close ends a lookup unsaid, and the next click waits for the next admission.
    @Test func aLookupDroppedMidWayIsSaidAndNeverAskedAgain() throws {
        let panel = try Self.played([Self.folder("src")])
        var sent: [Frame] = [], said: [TerminalPath.Lookup.Next] = []
        panel.onSent = { sent += $0 }
        panel.lookUp("src/a.ts", cwd: nil) { said.append($0) }
        let asked = try #require(Self.stats(sent).first, "the lookup asked nothing")
        panel.heard(.phase(.reconnecting(TerminalError.closed.description)))
        #expect(said == [.said("Reconnecting to dock's files. Click again once it is back.")] && !panel.lookingUp)
        sent = []
        panel.heard(.phase(.connected))
        panel.heard(.admitted)
        panel.heard(.frame(.filesEntry(id: asked, entry: Self.file("a.ts"), version: "v1")))
        #expect(Self.stats(sent).isEmpty && said.count == 1, "the dropped lookup was asked again, or its late answer opened a file: \(said)")
        panel.lookUp("src/b.ts", cwd: nil) { said.append($0) }
        #expect(panel.lookingUp)
        panel.close()
        #expect(!panel.lookingUp && said.count == 1, "a close left the lookup, or said something")
        sent = []
        panel.lookUp("src/c.ts", cwd: nil) { said.append($0) }
        #expect(sent.isEmpty && panel.lookingUp, "a click after a close was asked before the connection had again was admitted")
    }

    /// → opens a folder and ← shuts it, Space too; ↓ moves among rows as any list's.
    @Test func theArrowsOpenAndShutAFolder() throws {
        let panel = try Self.played([Self.folder("src"), Self.file("README.md")])
        panel.list.choose(Self.root + "/src")
        panel.list.keyDown(with: try Self.key(124))
        #expect(panel.tree.expanded.contains(FileName(Self.root + "/src")), "→ did not open the folder")
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "s1", entries: [Self.file("main.ts")], more: false, truncated: false))))
        #expect(panel.list.numberOfRows == 3)
        panel.list.keyDown(with: try Self.key(124))
        #expect(panel.list.chosen == Self.root + "/src/main.ts", "→ on an open folder did not go into it")
        panel.list.keyDown(with: try Self.key(123))
        #expect(panel.list.chosen == Self.root + "/src", "← did not go to the folder holding the row")
        panel.list.keyDown(with: try Self.key(123))
        #expect(!panel.tree.expanded.contains(FileName(Self.root + "/src")) && panel.list.numberOfRows == 2, "← did not shut the folder")
        panel.list.keyDown(with: try Self.key(49))
        #expect(panel.tree.expanded.contains(FileName(Self.root + "/src")), "Space did not open the folder")
    }

    /// The choice is the panel's, by path, through the real list: rows made again by an expand or a
    /// listing keep it; an entry gone moves it to its nearest folder still shown, and with none, to
    /// the row now in its place.
    @Test func theChoiceIsHeldByPathThroughEveryRebuild() throws {
        let panel = try Self.played([Self.folder("src"), Self.file("a.txt"), Self.file("b.txt")])
        let src = Self.root + "/src", main = src + "/main.ts"
        panel.list.choose(src)
        panel.toggle(FileName(src))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "s1", entries: [Self.file("main.ts"), Self.file("tide.ts")], more: false, truncated: false))))
        #expect(panel.list.chosen == src && panel.chosenPath == FileName(src), "the expand's rows lost the choice")
        panel.list.choose(main)
        #expect(panel.chosenPath == FileName(main), "the person's choice was not taken")
        panel.heard(.frame(.filesChanged(paths: [FileName(src)])))
        panel.heard(.frame(.filesListing(FileListing(id: 3, version: "s2", entries: [Self.file("tide.ts")], more: false, truncated: false))))
        #expect(panel.list.chosen == src, "main.ts gone, the choice did not move to its folder: \(panel.list.chosen ?? "nothing")")
        panel.list.choose(Self.root + "/a.txt")
        panel.heard(.frame(.filesChanged(paths: [FileName(Self.root)])))
        panel.heard(.frame(.filesListing(FileListing(id: 4, version: "v2", entries: [Self.folder("src"), Self.file("b.txt")], more: false, truncated: false))))
        #expect(panel.list.chosen == Self.root + "/b.txt", "a.txt gone with no folder shown, the choice did not move to the row in its place: \(panel.list.chosen ?? "nothing")")
    }

    /// A file arriving above the tree's rows in view leaves the row at its top where it was.
    @Test func aFileArrivingAboveLeavesTheTreesTopRowInPlace() throws {
        let names = (10 ..< 50).map { "berth-\($0).json" }
        let panel = try Self.played(names.map(Self.file))
        let window = NSWindow(contentRect: panel.frame, styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        window.orderFront(nil)
        let top = try WorkspacesScrollTests.topMoved(panel.list, down: 300) {
            panel.heard(.frame(.filesChanged(paths: [FileName(Self.root)])))
            panel.heard(.frame(.filesListing(FileListing(id: 2, version: "v2", entries: (["berth-0.json"] + names).map(Self.file), more: false, truncated: false))))
        }
        #expect(panel.list.entries.count == names.count + 1, "berth-0.json was not listed: \(panel.list.entries.count) rows")
        #expect(abs(top.by) < 0.5, "\(top.id), at the tree's top, moved \(top.by) pt as berth-0.json arrived above it")
    }

    /// What the list holds each time the main run loop goes to sleep, past the drawing of the turn
    /// that ends there.
    @MainActor final class AtSleep {
        var rows: [Int] = []
        var remade: [Int] = []
    }

    /// A burst the watch brings, 1,000 new entries in one listing, is made ``FilesPanel/madePerTurn``
    /// rows a turn of the main run loop, never all in the turn that heard it and never as a fill;
    /// once its turns are done the rows are the tree's, each marked new. Its marks ending are made
    /// over as few a turn, and leave no row marked.
    @Test func aBurstIsMadeAFewRowsATurnAndEndsWhole() async throws {
        var now = 0.0
        let base = (0 ..< 4).map { Self.file("berth-\($0).json") }, burst = (0 ..< 1000).map { Self.file(String(format: "burst-%04d.log", $0)) }
        let panel = try Self.played(base) { now }
        let window = NSWindow(contentRect: panel.frame, styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        window.orderFront(nil)
        let list = panel.list, fills = list.fills, turns = AtSleep()
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
            MainActor.assumeIsolated {
                turns.rows.append(list.numberOfRows)
                turns.remade.append(list.appliedRows)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let each = FilesPanel.madePerTurn
        func most(_ counts: [Int], from start: Int) -> Int {
            zip([start] + counts, counts).map { $1 - $0 }.max() ?? 0
        }
        panel.heard(.frame(.filesChanged(paths: [FileName(Self.root)])))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "v2", entries: base + burst, more: false, truncated: false))))
        #expect(list.numberOfRows == base.count + each, "the turn that heard the burst made \(list.numberOfRows - base.count) of its rows, not \(each)")
        #expect(await RunnerTabTests.until(20) { list.numberOfRows == base.count + burst.count }, "the burst never ended whole: \(list.numberOfRows) rows")
        #expect(most(turns.rows, from: base.count) <= each, "a turn made \(most(turns.rows, from: base.count)) of the burst's rows, over \(each)")
        #expect(list.fills == fills, "the burst filled the list afresh \(list.fills - fills) times")
        #expect(list.entries.compactMap(SailList.id) == panel.tree.rows.map(\.path.key), "the rows are not the tree's")
        func marked() -> Int {
            list.entries.count(where: { entry in if case let .item(item) = entry { item.voice.hasSuffix(", new") } else { false } })
        }
        #expect(marked() == burst.count, "\(marked()) rows marked new, not the burst's \(burst.count)")
        let applied = list.appliedRows
        turns.remade = []
        now = FileTree.newFor + 1
        panel.refresh()
        #expect((1 ... each).contains(list.appliedRows - applied), "the turn that saw the marks end made \(list.appliedRows - applied) rows over, not 1 to \(each)")
        #expect(await RunnerTabTests.until(20) { panel.waiting.isEmpty }, "\(panel.waiting.count) rows still wait to lose their marks")
        #expect(most(turns.remade, from: applied) <= each, "a turn made \(most(turns.remade, from: applied)) rows over, over \(each)")
        #expect(list.numberOfRows == base.count + burst.count && marked() == 0, "\(marked()) of \(list.numberOfRows) rows still marked new once the marks ended")
    }

    /// A folder scrolled into, its rows filling the view, removed whole (`rm -rf build/`): the gap
    /// closes where the person was, the row after the folder at the top of the view and the row above
    /// the folder right above it; no row after it is hidden above the view, and the tree never jumps.
    @Test func aFolderRemovedWholeFromUnderTheViewClosesTheGap() throws {
        let files = (0 ..< 40).map { Self.file("a-\($0).txt") }, above = Self.root + "/k"
        let panel = try Self.played([Self.folder("k"), Self.folder("m")] + files)
        let window = NSWindow(contentRect: panel.frame, styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = panel
        window.orderFront(nil)
        panel.toggle(FileName(Self.root + "/m"))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "m1", entries: (0 ..< 60).map { Self.file("b-\($0).txt") }, more: false, truncated: false))))
        let list = panel.list, scroll = try #require(list.enclosingScrollView), row = try #require(list.entries.firstIndex { SailList.id($0) == above })
        scroll.contentView.scroll(to: NSPoint(x: 0, y: Double(list.rect(ofRow: row + 4).minY)))
        scroll.reflectScrolledClipView(scroll.contentView)
        window.contentView?.layoutSubtreeIfNeeded()
        let shown = Range(list.rows(in: list.visibleRect)) ?? 0 ..< 0
        #expect(!shown.isEmpty && shown.allSatisfy { SailList.id(list.entries[$0])?.hasPrefix(Self.root + "/m/") == true }, "the view does not show only m's rows: \(shown.map { SailList.id(list.entries[$0]) ?? "-" })")
        panel.heard(.frame(.filesChanged(paths: [FileName(Self.root)])))
        panel.heard(.frame(.filesListing(FileListing(id: 3, version: "v2", entries: [Self.folder("k")] + files, more: false, truncated: false))))
        window.contentView?.layoutSubtreeIfNeeded()
        let now = try #require(list.entries.firstIndex { SailList.id($0) == above }), top = list.visibleRect.minY
        #expect(list.numberOfRows == 41 && SailList.id(list.entries[now + 1]) == Self.root + "/a-0.txt", "m's rows were not removed: \(list.numberOfRows) rows")
        #expect(abs(Double(list.rect(ofRow: now + 1).minY - top)) < 0.5 && abs(Double(list.rect(ofRow: now).maxY - top)) < 0.5, "a-0 at \(list.rect(ofRow: now + 1).minY - top) pt from the view's top, k ending at \(list.rect(ofRow: now).maxY - top) pt")
    }

    /// Calm: a tick, or a beat with nothing changed, makes no row and draws no line.
    @Test func aTickThatChangesNothingTouchesNoView() throws {
        let panel = try Self.played((0 ..< 40).map { Self.file("berth-\($0).json") })
        let sets = panel.rowSets, line = panel.shownLine
        #expect(sets == 1)
        for _ in 0 ..< 10 {
            panel.heard(.frame(.filesTick))
            panel.refresh()
        }
        #expect(panel.rowSets == sets && panel.shownLine == line, "the rows were set \(panel.rowSets - sets) times for ticks")
    }

    /// Each state is one quiet line at the top, in the design's words, gone when it no longer applies.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)])
    func eachStateIsOneQuietLine(_ name: String, _ look: Look) throws {
        var now = 0.0
        let panel = try Self.played([Self.file("a.txt")], look: look) { now }
        #expect(panel.line.isHidden, "\(name): a live tree has a line")
        now = 2.5
        panel.refresh()
        #expect(panel.shownLine?.words.hasPrefix("Not live since ") == true && panel.scroll.alphaValue == Look.dim, "\(name): \(panel.shownLine?.words ?? "no line")")
        panel.heard(.frame(.filesTick))
        #expect(panel.line.isHidden && panel.scroll.alphaValue == 1, "\(name): the tick did not make it live again")
        panel.heard(.phase(.unreachable("refused")))
        #expect(panel.shownLine?.words == "Can't reach dock's files." && panel.line.button.title == "Try Again" && !panel.line.button.isHidden)
        panel.heard(.phase(.stopped("Workspace dock of harbor was stopped by ana.")))
        #expect(panel.shownLine?.words == "Workspace dock of harbor was stopped by ana." && panel.line.button.title == "Start", "\(name): not the stop's own record with Start")
        panel.layoutSubtreeIfNeeded()
        #expect(panel.line.frame.minY >= FilesLineView.top && panel.scroll.frame.minY >= panel.line.frame.maxY, "\(name): the tree is under the line")
        let empty = try Self.played([], look: look)
        #expect(empty.shownLine?.words == "~/workspace is empty.", "\(name): an empty tree in no window names ⌥⌘N")
    }

    /// An empty workspace's line names ⌥⌘N only while the tree holds the keys (``KeyHolder``), the
    /// one place New File reaches: not while another view holds them, nor in a window that is not
    /// key; said again each time they come and go.
    @Test func theEmptyLineNamesNewFileOnlyWhileTheTreeHoldsTheKeys() throws {
        let panel = try Self.played([])
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: FilesPanel.width.standard + 200, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let other = NSTextField(frame: NSRect(x: FilesPanel.width.standard + 20, y: 20, width: 160, height: 22))
        window.contentView?.addSubview(panel)
        window.contentView?.addSubview(other)
        let named = "~/workspace is empty. ⌥⌘N makes a file.", plain = "~/workspace is empty."
        let newFile = NSMenuItem(title: "New File", action: #selector(FilesPanel.newFile(_:)), keyEquivalent: "n")
        #expect(panel.shownLine?.words == plain, "⌥⌘N is named before the tree holds the keys")
        try #require(window.makeFirstResponder(panel.list))
        #expect(panel.shownLine?.words == named && panel.validateMenuItem(newFile), "with the tree holding the keys the line says \(panel.shownLine?.words ?? "nothing")")
        try #require(window.makeFirstResponder(other))
        #expect(panel.shownLine?.words == plain && !panel.validateMenuItem(newFile), "with a field holding the keys the line says \(panel.shownLine?.words ?? "nothing")")
        try #require(window.makeFirstResponder(panel.list))
        window.key = false
        #expect(panel.shownLine?.words == plain, "in a window that is not key the line says \(panel.shownLine?.words ?? "nothing")")
        window.key = true
        #expect(panel.shownLine?.words == named, "the window key again, the line says \(panel.shownLine?.words ?? "nothing")")
    }

    /// The rows as the third pass draws them: 24 pt, 12 pt further in each level, the disclosure on
    /// folders only, semibold while chosen, with the bar and no fill.
    /// A press on a row's name chooses it; only a press in the disclosure's own 12 pt slot opens or
    /// shuts its folder.
    @Test func onlyTheDisclosuresSlotOpensAFolder() throws {
        let panel = try Self.played([Self.folder("src")])
        let cell = try #require(panel.list.view(atColumn: 0, row: 0, makeIfNecessary: true).flatMap(Self.treeCell))
        cell.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        #expect(cell.opens(at: NSPoint(x: 6, y: 12)) && cell.opens(at: NSPoint(x: 6, y: 1)), "the slot does not open the folder")
        #expect(!cell.opens(at: NSPoint(x: Double(TreeRowCell.slot) + 1, y: 12)) && !cell.opens(at: NSPoint(x: 40, y: 12)), "a press past the slot opens the folder")
    }

    /// M6: a refusal under its folder is as tall as its words wrapped, and its words fill it: none
    /// is cut, in either direction; the panel made wider by anything (its edge, the window, the left
    /// panel), the words are measured again in its width and the row is one line's.
    @Test func aRefusalInPlaceIsAsTallAsItsWords() async throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let panel = try Self.played([Self.folder("build"), Self.file("a.txt")])
            panel.userInterfaceLayoutDirection = direction
            panel.toggle(FileName(Self.root + "/build"))
            panel.heard(.frame(.filesRefused(id: 2, kind: .known(.notPermitted), message: "The workspace's user may not open build.")))
            panel.layoutSubtreeIfNeeded()
            let note = try #require(panel.list.view(atColumn: 0, row: 1, makeIfNecessary: true).flatMap(Self.treeCell))
            let row = Double(panel.list.rect(ofRow: 1).height)
            #expect(note.row.kind == .note && row > RowStyle.tree.height, "\(direction): the refusal's row is \(row) pt, one line's")
            #expect(near(Double(note.intrinsicContentSize.height), row), "\(direction): the words are \(note.intrinsicContentSize.height) pt in a \(row) pt row")
            #expect(note.userInterfaceLayoutDirection == direction, "\(direction): the row is not laid out as its panel")
            panel.setFrameSize(NSSize(width: FilesPanel.width.most, height: 600))
            #expect(await RunnerTabTests.until { panel.layoutSubtreeIfNeeded(); return near(Double(panel.list.rect(ofRow: 1).height), RowStyle.tree.height) },
                    "\(direction): at its most the refusal's row is \(panel.list.rect(ofRow: 1).height) pt")
        }
    }

    @Test func theRowsAreTheMockups() throws {
        let panel = try Self.played([Self.folder("src"), Self.file("README.md")])
        panel.toggle(FileName(Self.root + "/src"))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "s1", entries: [Self.file("main.ts")], more: false, truncated: false))))
        panel.layoutSubtreeIfNeeded()
        #expect((0 ..< panel.list.numberOfRows).allSatisfy { near(Double(panel.list.rect(ofRow: $0).height), 24) })
        let cells = try (0 ..< 3).map { try #require(panel.list.view(atColumn: 0, row: $0, makeIfNecessary: true).flatMap(Self.treeCell)) }
        #expect(cells.map(\.row.name) == ["src", "main.ts", "README.md"])
        #expect(near(Double(cells[1].disclosure.minX) - Double(cells[0].disclosure.minX), RowStyle.indent), "a level is not 12 pt further in")
        panel.list.choose(Self.root + "/README.md")
        let chosen = try #require(panel.list.row(Self.root + "/README.md"))
        #expect(chosen.paint.chosen, "the chosen row is not on its tile")
        #expect(cells[2].strong && !cells[0].strong && !cells[1].strong, "only the chosen name is semibold")
    }

    /// A mouse press at `point` in `view`, dragged `by` points across and let go, as many clicks as
    /// `clicks` says: the view handed each event as AppKit hands it (real clicks through the app are
    /// the drive's).
    static func drag(at point: NSPoint, in view: NSView, by: Double, clicks: Int = 1) throws {
        let at = view.convert(point, to: nil), number = view.window?.windowNumber ?? 0
        func event(_ type: NSEvent.EventType, _ x: Double) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: Double(at.x) + x, y: Double(at.y)), modifierFlags: [], timestamp: 0, windowNumber: number, context: nil,
                eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1
            ))
        }
        view.mouseDown(with: try event(.leftMouseDown, 0))
        view.mouseDragged(with: try event(.leftMouseDragged, by))
        view.mouseUp(with: try event(.leftMouseUp, by))
    }

    /// The owner, 1 Dec: "The folder explorer should be resizable (just like we have in Mast)". The
    /// panel's inner edge, the strip the window finds under the pointer there, drags it wider and narrower
    /// between 200 and 640 pt, never taking the terminals' least, the bar's header following; an
    /// open file beside it never covers the strip; floating over the terminals of a tab too narrow
    /// for both, it is never wider than its own 236; a double-click there gives back its 236; the
    /// width is kept, and the next start's panel takes it. Both directions.
    @Test func thePanelsInnerEdgeDragsItsWidthAndTheNextStartKeepsIt() throws {
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            let rtl = direction == .rightToLeft, outward = rtl ? 1.0 : -1.0
            let door = try FakeRunnerDoor(person: "uday")
            let (shell, bench) = try Self.shell(door, width: 1180)
            let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = bench
            defer { window.orderOut(nil) }
            bench.userInterfaceLayoutDirection = direction
            bench.toggleFiles(nil)
            let panel = try #require(Self.panel(bench)), edge = panel.edge, middle = NSPoint(x: edge.bounds.midX, y: edge.bounds.midY)
            func pointed() throws -> NSView? {
                let frame = try #require(window.contentView?.superview)
                return frame.hitTest(frame.convert(edge.convert(middle, to: nil), from: nil))
            }
            func width(after by: Double, clicks: Int = 1) throws -> Double {
                #expect(try pointed() === edge, "\(direction): the pointer on the panel's edge is not over the edge's strip")
                try Self.drag(at: middle, in: edge, by: by, clicks: clicks)
                bench.layoutSubtreeIfNeeded()
                return Double(panel.frame.width)
            }
            let start = Double(rtl ? panel.frame.maxX : panel.frame.minX)
            #expect(near(Double(edge.frame.midX), start) && !edge.isHidden, "\(direction): the strip \(edge.frame) is not over the panel's inner edge at \(start)")
            let view = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id] })
            view.stage.showFile(FileName(Self.root + "/README.md"), Self.file("README.md"))
            bench.layoutSubtreeIfNeeded()
            let file = try #require(view.stage.pane)
            #expect(!file.isHidden && near(Double(rtl ? file.frame.minX : file.frame.maxX), Double(edge.frame.midX)), "\(direction): the open file \(file.frame) does not end at the panel's edge \(edge.frame)")
            let over = try pointed()
            #expect(over === edge, "\(direction): with a file open the pointer on the panel's edge is over \(over.map { String(describing: type(of: $0)) } ?? "nothing")")
            file.onClose(false)
            #expect(near(try width(after: 60 * outward), 296), "\(direction): dragged 60 pt out, the panel is \(panel.frame.width) wide")
            let terminal = try #require(bench.focused).superview?.convert(try #require(bench.focused).frame, to: bench) ?? .zero
            #expect(near(Double(terminal.width), 1180 - 296) && bench.bar.panel == 296 && bench.defaults.double(forKey: WorkbenchView.filesWidthKey) == 296,
                    "\(direction): the terminals \(terminal.width), the header \(bench.bar.panel ?? 0), kept \(bench.defaults.double(forKey: WorkbenchView.filesWidthKey))")
            #expect(near(try width(after: 2000 * outward), FilesPanel.width.most), "\(direction): dragged far out, the panel is \(panel.frame.width), not its most")
            #expect(near(try width(after: -2000 * outward), FilesPanel.width.least), "\(direction): dragged far in, the panel is \(panel.frame.width), not its least")
            #expect(near(try width(after: 0, clicks: 2), FilesPanel.width.standard), "\(direction): a double-click left it \(panel.frame.width) wide")
            _ = try width(after: 2000 * outward)
            bench.setFrameSize(NSSize(width: 700, height: 600))
            #expect(near(panel.frame.width, 700 - WorkbenchView.filesBeside) && !panel.floating, "\(direction): in a narrow tab the panel took the terminals' least: \(panel.frame.width)")
            #expect(near(try width(after: 200 * outward), 700 - WorkbenchView.filesBeside) && bench.filesWidth == 700 - WorkbenchView.filesBeside,
                    "\(direction): dragged out in a narrow tab, the panel took the terminals' least or kept more than it shows: \(bench.filesWidth)")
            bench.setFrameSize(NSSize(width: 500, height: 600))
            #expect(panel.floating && near(panel.frame.width, FilesPanel.width.standard) && bench.bar.panel == FilesPanel.width.standard,
                    "\(direction): floating, the panel is \(panel.frame.width) wide, the header \(bench.bar.panel ?? 0)")
            #expect(near(try width(after: 200 * outward), FilesPanel.width.standard) && bench.filesWidth == FilesPanel.width.standard,
                    "\(direction): dragged out floating, the panel is \(panel.frame.width), kept \(bench.filesWidth)")
            _ = shell
        }
        let first = try WorkbenchLookTests.shell(.light)
        first.thisMac.filesWidth = 300
        let next = try WorkbenchLookTests.shell(.light, defaults: first.defaults)
        #expect(next.thisMac.filesWidth == 300, "the next start's panel is \(next.thisMac.filesWidth) pt wide, not as wide as the last")
    }

    /// The owner, 1 Dec: "Mast also has a way to say 'Open as root' and the ability to go back up one
    /// level". A folder's menu offers Open as Root first, a file's does not; picked, the folder's
    /// listing is asked and the tree stays until it comes, then shows that folder alone from its
    /// top, an open name field closed (one in that very folder too) and the keys back in the tree.
    /// Up One Level goes back, the folder walked up from chosen. A refused root is said in the line
    /// and the tree stays where it was; not connected, nothing is asked and that is said.
    @Test func openAsRootAndUpOneLevelMoveTheRootAndARefusedOneMovesNothing() throws {
        let played = try FilesChangeTests.Played([Self.folder("src"), Self.folder("locked"), Self.file("README.md")])
        let panel = played.panel, src = Self.root + "/src", locked = Self.root + "/locked"
        var roots: [FileName] = []
        panel.onRoot = { roots.append($0) }
        func menu(_ path: String) throws -> [String] {
            try #require(try Self.rowMenu(path, in: panel)).items.filter { !$0.isSeparatorItem }.map(\.title)
        }
        let folderOffers = try menu(src), fileOffers = try menu(Self.root + "/README.md")
        #expect(folderOffers.first == "Open as Root" && !fileOffers.contains("Open as Root"), "src offers \(folderOffers), README.md \(fileOffers)")
        panel.beginNew(folder: false, at: FileName(src))
        #expect(panel.nameRow?.holdsKeys == true && panel.naming?.folder == FileName(src))
        played.sent = []
        try LocalWorkspacesViewTests.pick("Open as Root", in: try Self.rowMenu(src, in: panel))
        let asked = try #require(played.sent.compactMap { if case let .filesList(id, path) = $0, path == FileName(src) { id } else { nil } }.first, "Open as Root asked nothing: \(played.sent)")
        #expect(panel.tree.root == FileName(Self.root) && panel.list.numberOfRows == 4, "the tree moved before the folder was listed")
        panel.heard(.frame(.filesListing(FileListing(id: asked, version: "s1", entries: [Self.file("tide.ts"), Self.folder("lib")], more: false, truncated: false))))
        #expect(panel.tree.root == FileName(src) && roots == [FileName(src)] && panel.tree.rows.map(\.name) == ["lib", "tide.ts"], "the tree is not src's: \(panel.tree.rows.map(\.name))")
        #expect(panel.naming == nil && panel.list.firstResponderIsList && panel.list.numberOfRows == 2, "the name field outlived the root, or the keys did not come back")
        played.sent = []
        panel.reroot(try #require(panel.tree.up))
        let up = try #require(played.sent.compactMap { if case let .filesList(id, path) = $0, path == FileName(Self.root) { id } else { nil } }.first)
        panel.heard(.frame(.filesListing(FileListing(id: up, version: "v2", entries: [Self.folder("src"), Self.folder("locked"), Self.file("README.md")], more: false, truncated: false))))
        #expect(panel.tree.root == FileName(Self.root) && panel.list.chosen == src, "up one level, the folder walked up from is not chosen: \(panel.list.chosen ?? "nothing")")
        let rows = panel.tree.rows
        played.sent = []
        try LocalWorkspacesViewTests.pick("Open as Root", in: try Self.rowMenu(locked, in: panel))
        let refused = try #require(played.sent.compactMap { if case let .filesList(id, _) = $0 { id } else { nil } }.first)
        panel.heard(.frame(.filesRefused(id: refused, kind: .known(.notPermitted), message: "The workspace's user may not open locked.")))
        #expect(panel.tree.root == FileName(Self.root) && panel.tree.rows == rows && panel.list.numberOfRows == 3, "a refused root moved the tree")
        #expect(panel.shownLine?.words == "The workspace's user may not open locked.", "the refusal is not said: \(panel.shownLine?.words ?? "nothing")")
        panel.heard(.phase(.reconnecting("dropped")))
        played.sent = []
        panel.reroot(FileName(src))
        #expect(played.sent.isEmpty && panel.tree.rooting == nil && panel.refused == "Not connected to dock; nothing was changed.", "away, a root was asked: \(played.sent)")
        #expect(panel.shownLine?.words.hasSuffix("Reconnecting.") == true && panel.upOff == "Reconnecting to dock's files.",
                "away, the line says \(panel.shownLine?.words ?? "nothing"), Up is off for \(panel.upOff ?? "nothing")")
    }

    /// Up One Level in the panel's head walks the tree up to the workspace's home, above which the
    /// runner's host refuses, and is off there saying so, as it is while the connection is down,
    /// saying that; the head says the root's path; the root stays the workspace's while the app
    /// runs: the panel put away and shown again, and another tab's in the same workspace, start
    /// from it.
    @Test func upOneLevelWalksUpToTheWorkspacesHomeAndTheRootStaysTheWorkspaces() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        door.setFolder(Self.root, [Self.file("README.md")])
        door.setFolder("/home/dev", [Self.folder("workspace"), Self.file(".profile")])
        let (shell, bench) = try Self.shell(door)
        bench.toggleFiles(nil)
        let panel = try #require(Self.panel(bench)), up = bench.bar.up
        #expect(await RunnerTabTests.until(10) { panel.list.numberOfRows == 1 }, "the root never came: \(panel.shownLine?.words ?? "")")
        #expect(bench.bar.folder == "~/workspace" && up.isEnabled && up.why == nil && !up.isHidden, "the head says \(bench.bar.folder), Up \(up.isEnabled ? "on" : "off")")
        #expect(NSApp.sendAction(try #require(up.action), to: up.target, from: up), "Up's press reached nothing")
        #expect(await RunnerTabTests.until(10) { panel.tree.root == "/home/dev" }, "Up never rooted the tree at the home: \(panel.shownLine?.words ?? "")")
        #expect(bench.bar.folder == "/home/dev" && !up.isEnabled && panel.list.chosen == Self.root, "at the home the head says \(bench.bar.folder), Up is \(up.isEnabled ? "on" : "off")")
        #expect(up.why == "At the top of dock.", "at the home Up is off for \(up.why ?? "nothing")")
        bench.toggleFiles(nil)
        bench.toggleFiles(nil)
        #expect(await RunnerTabTests.until(10) { panel.list.numberOfRows == 2 } && panel.tree.root == "/home/dev", "shown again, the panel is at \(panel.tree.root)")
        let id = bench.model.newTab(session: "uday-dock-2", place: .workspace(project: "harbor", name: "dock"))
        bench.makeView(try #require(bench.model.panes[id]), start: .attach, points: 15)
        bench.apply()
        let other = try #require(Self.panel(bench))
        #expect(other !== panel && other.tree.root == "/home/dev" && bench.bar.folder == "/home/dev", "another tab's panel in the workspace starts at \(other.tree.root)")
        #expect(await RunnerTabTests.until(10) { other.list.numberOfRows == 2 })
        other.heard(.phase(.reconnecting("dropped")))
        #expect(!up.isEnabled && up.why == "Reconnecting to dock's files.", "away, Up is \(up.isEnabled ? "on" : "off") for \(up.why ?? "nothing")")
        _ = shell
    }

    /// A tree of this Mac's never goes above its workspace's folder: at the folder Up One Level is
    /// off saying so; Open as Root works inside it and Up climbs back to the folder and no further;
    /// a root asked above it, or at a link in it that leads out, is refused by the source in the
    /// line, the tree staying; a root kept above it opens at the folder.
    @Test func aTreeOfThisMacsStaysInsideItsFolder() async throws {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "sail-up-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        let home = scratch.appending(path: "home"), folder = home.appending(path: "ws"), sub = folder.appending(path: "src")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("# ws".utf8).write(to: folder.appending(path: "README.md"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "out"), withDestinationURL: home)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let local = LocalWorkspace(path: folder.path, name: "ws", shownPath: "~/ws", isHome: false, presence: .found)
        let mono = try LabelFont(directory: LookTests.fonts), titles = try TitleFont(directory: LookTests.fonts)
        let panel = FilesPanel(local: local, home: home.path, look: .light, mono: mono, titleFont: titles)
        panel.frame = NSRect(x: 0, y: 0, width: FilesPanel.width.standard, height: 600)
        panel.open()
        defer { panel.close() }
        #expect(await RunnerTabTests.until(10) { Set(panel.tree.rows.map(\.name)) == ["out", "README.md", "src"] } && panel.tree.rootName == "~/ws", "the folder never came: \(panel.shownLine?.words ?? "")")
        #expect(panel.tree.up == nil && panel.upOff == "At the top of ws.", "at its folder Up is \(panel.upOff ?? "on")")
        for above in [home.path, scratch.path, "/", folder.appending(path: "out").path] {
            panel.reroot(FileName(above))
            #expect(await RunnerTabTests.until(10) { panel.tree.rooting == nil } && panel.tree.root == FileName(folder.path), "rooted at \(above), the tree is at \(panel.tree.root)")
            #expect(panel.shownLine?.words.hasSuffix("is outside ws, so Sail does not go there.") == true, "\(above) was refused saying \(panel.shownLine?.words ?? "nothing")")
        }
        panel.reroot(FileName(sub.path))
        #expect(await RunnerTabTests.until(10) { panel.tree.root == FileName(sub.path) } && panel.tree.up == FileName(folder.path) && panel.upOff == nil, "Open as Root inside the folder: \(panel.tree.root)")
        panel.reroot(try #require(panel.tree.up))
        #expect(await RunnerTabTests.until(10) { panel.tree.root == FileName(folder.path) } && panel.upOff == "At the top of ws.", "Up from src: \(panel.tree.root)")
        let kept = FilesPanel(local: local, root: FileName(home.path), home: home.path, look: .light, mono: mono, titleFont: titles)
        #expect(kept.tree.root == FileName(folder.path) && kept.tree.up == nil, "a root kept above the folder opened at \(kept.tree.root)")
    }

    /// Row `path`'s menu, as a right-click on it opens it.
    static func rowMenu(_ path: String, in panel: FilesPanel) throws -> NSMenu? {
        let index = try #require(panel.list.entries.firstIndex { if case let .item(item) = $0 { item.id == path } else { false } }, "no row \(path)")
        let row = try #require(panel.list.rowView(atRow: index, makeIfNecessary: true))
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        return row.menu(for: click)
    }
}
