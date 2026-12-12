import AppKit
@testable import SailAPI
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// A right-click in the files tree where no row stands, below the last one too, offers what the
/// root's own row would: New File and New Folder made at the root, Reveal in Terminal, and Show in
/// Finder for a workspace on this Mac.
@MainActor @Suite struct FilesEmptyMenuTests {
    init() {
        ExitWatch.install()
    }

    /// The menu a right-click at `point` in `panel`'s list opens.
    static func menu(at point: NSPoint, in panel: FilesPanel) throws -> NSMenu? {
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: panel.list.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        return panel.list.menu(for: click)
    }

    @Test func aRightClickBelowTheLastRowMakesAtTheRoot() throws {
        let panel = try FilesPanelTests.played([FilesPanelTests.folder("src"), FilesPanelTests.file("README.md")])
        let last = panel.list.rect(ofRow: panel.list.numberOfRows - 1)
        let below = NSPoint(x: Double(last.midX), y: Double(last.maxY) + 40)
        try #require(panel.list.bounds.contains(below) && panel.list.row(at: below) == -1, "the list ends at its last row: \(panel.list.bounds)")
        let menu = try #require(try Self.menu(at: below, in: panel), "a right-click below the rows offered nothing")
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles == ["New File", "New Folder", "Reveal in Terminal"] && !titles.contains(FilesPanel.showInFinder), "a workspace on the runner: \(titles)")
        for (index, kind) in [(0, Naming.Kind.file), (1, .folder)] {
            menu.performActionForItem(at: index)
            #expect(panel.naming?.kind == kind && panel.naming?.folder == panel.tree.root, "\(menu.items[index].title) makes in \(String(describing: panel.naming))")
            panel.endNaming()
        }
    }

    @Test func aRightClickWhereNoRowStandsInAFolderOfThisMacsOffersShowInFinder() throws {
        let local = LocalWorkspace(path: "/tmp/ws", name: "ws", shownPath: "~/ws", isHome: false, presence: .found)
        let panel = FilesPanel(
            local: local, home: "/tmp", look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts)
        )
        panel.frame = NSRect(x: 0, y: 0, width: FilesPanel.width.standard, height: 600)
        panel.layoutSubtreeIfNeeded()
        var shown: [String] = []
        panel.onShowInFinder = { shown = $0 }
        let menu = try #require(try Self.menu(at: NSPoint(x: 20, y: 100), in: panel), "a right-click in the empty tree offered nothing")
        let titles = menu.items.filter { !$0.isSeparatorItem }.map { $0.title }
        #expect(titles == ["New File", "New Folder", "Reveal in Terminal", "Show in Finder"], "\(titles)")
        menu.performActionForItem(at: menu.items.count - 1)
        #expect(shown == [panel.tree.root.shown], "Show in Finder showed \(shown)")
    }

    /// A right-click on a row is the row's: the list offers nothing of its own there, and the row
    /// its own menu.
    @Test func aRightClickOnARowIsTheRows() throws {
        let panel = try FilesPanelTests.played([FilesPanelTests.folder("src"), FilesPanelTests.file("README.md")])
        let last = panel.list.numberOfRows - 1, frame = panel.list.rect(ofRow: last)
        #expect(try Self.menu(at: NSPoint(x: Double(frame.midX), y: Double(frame.midY)), in: panel) == nil, "the list took a row's right-click")
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let row = try #require(panel.list.rowView(atRow: last, makeIfNecessary: true)?.menu(for: click))
        #expect(row.items.map(\.title).contains("Rename"), "\(row.items.map(\.title))")
    }

    /// New File from the empty space while a row is being renamed gives the rename up, as the row
    /// menus' New File does, and names the new file at the root.
    @Test func newFileFromTheEmptySpaceWhileRenamingNamesItAtTheRoot() throws {
        let panel = try FilesPanelTests.played([FilesPanelTests.folder("src"), FilesPanelTests.file("README.md")])
        let readme = try #require(panel.tree.rows.first { $0.name == "README.md" }?.path)
        panel.beginRename(readme)
        try #require(panel.naming?.renaming == readme)
        let last = panel.list.rect(ofRow: panel.list.numberOfRows - 1)
        let menu = try #require(try Self.menu(at: NSPoint(x: Double(last.midX), y: Double(last.maxY) + 40), in: panel))
        menu.performActionForItem(at: 0)
        #expect(panel.naming?.kind == .file && panel.naming?.folder == panel.tree.root, "\(String(describing: panel.naming))")
    }
}
