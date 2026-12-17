import AppKit
import SailControls
import SailFiles
import SailTerminal
import SailTerminalWire

/// What the drive reads of the files panel shown: its views, its line and rows, and when
/// it last heard a listing and a change and drew a row, on the main thread's media clock.
package struct FilesShown {
    package let list: SailList
    package let scroll: NSScrollView
    /// Its head: the folder it shows and Up One Level.
    package let head: FilesHead
    package let button: NSButton
    package let words: String?
    package let rows: [FileTree.Row]
    /// The tree's root, as its path.
    package let root: String
    package let new: Set<String>
    package let listingHeard: (path: String, at: Double)?
    package let changeHeard: [String: Double]
    package let openedAt: Double?
    package let admittedAt: Double?
    package let lastDrawn: (at: Double, path: String, new: Bool)
    /// When each entry was first drawn marked new.
    package let newDrawn: [String: Double]
    /// Tree rows drawn and their names built, in all.
    package let draws: Int
    package let namesBuilt: Int
    /// The main thread's own CPU in tree rows' draws, in all and the most one took, in ns.
    package let drawCPU: (total: UInt64, most: UInt64)
}

/// What the drive reads of the file pane shown.
/// Every field costs nothing in the file's size, a test holding it so: the drive reads it while it
/// times a load, and a probe that slows what it measures hides the figures. What would cost the
/// file's size is read only when asked (``theirs``).
package struct FilePaneShown {
    package let view: NSView
    package let editor: NSTextView
    /// The text, bridged from the view's storage, not copied.
    package let text: String
    package let clean: Bool
    package let editable: Bool
    package let note: String?
    package let sentence: String?
    /// The quiet line over an image, and the image's view.
    package let facts: String?
    package let image: ImageView
    /// It slides in or out still.
    package let sliding: Bool
    /// The file's first read has settled (``FilePane/settled``), and whether the file is text, which is typed in once it has.
    package let settled: Bool
    package let holdsText: Bool
    let readLines: @MainActor () -> (at: Int?, caret: Int)
    let readTheirs: @MainActor () -> String?

    /// The line a ⌘-clicked path went to, on its band (nil for none), and the 1-based line the caret is on, counted when asked.
    @MainActor package var atLine: Int? {
        readLines().at
    }

    @MainActor package var caretLine: Int {
        readLines().caret
    }

    /// The workspace's bytes the pane holds for Compare, as text, decoded when asked.
    @MainActor package var theirs: String? {
        readTheirs()
    }
}

/// How the file open stands in its Files, as the drive reads it: its pane, its title's Close and Show Files (shown only while it
/// covers the tree), whether it stands beside the tree (both shown, side by side, the file at the tree's leading side), and the
/// divider at its leading edge while it does.
package struct FileStanding {
    package let pane: NSView
    package let close: NSButton
    package let showBehind: NSButton
    package let beside: Bool
    package let divider: NSView?
}

/// What the drive reads and does of the files a section shows, as a person would: the open thread's (``ThreadPane``), so one step of the drive's acts on either.
@MainActor
package protocol FilesShowing: AnyObject {
    /// The tree shown.
    var filesOnScreen: FilesShown? { get }
    /// The file pane open.
    var filePaneShown: FilePaneShown? { get }
    /// Its toasts, as each says its drop or download.
    var toastsSaid: [String] { get }
    /// Opens `path` from the tree into the file pane, as ⏎ on its row does.
    func openFile(at path: String) -> Bool
    /// ⌘S in the file pane.
    func saveFile() -> Bool
    /// The file pane's ×, as pressed: an unsaved pane asks first.
    func closeFile() -> Bool
    /// How the file open stands; nil with none open and shown.
    var fileStanding: FileStanding? { get }
    /// The tree's list and row `name`'s id in it, for a step that clicks the row as a person does.
    func filesRow(named name: String) -> (list: SailList, id: String)?
    /// Files of this Mac at `paths` dropped on row `name` ("" past the rows), as a drag from Finder drops them.
    func filesDrop(files paths: [String], on name: String) -> Bool
    /// Row `name`'s action `title`, run as its menu item runs it; false with no such row or action, or one that cannot be done now.
    func filesAct(_ title: String, on name: String) -> Bool
}

extension FilesPanel {
    /// Whether the tree rows count their drawing, and the lists their making, for the drive: off in
    /// the app.
    package static var filesMeasuring: Bool {
        get { TreeRowCell.measuring }
        set {
            TreeRowCell.measuring = newValue
            SailList.measuring = newValue
            PanePhases.measuring = newValue
        }
    }
}

extension FilesPanel {
    /// What the drive reads of it.
    var shown: FilesShown? {
        guard !isHidden else { return nil }
        return FilesShown(
            list: list, scroll: scroll, head: head, button: line.button, words: shownLine?.words, rows: tree.rows, root: tree.root.shown, new: Set(shownNew.map(\.key)),
            listingHeard: listingHeard, changeHeard: changeHeard, openedAt: openedAt, admittedAt: admittedAt, lastDrawn: TreeRowCell.lastDrawn, newDrawn: TreeRowCell.newDrawn,
            draws: TreeRowCell.draws, namesBuilt: TreeRowCell.namesBuilt, drawCPU: TreeRowCell.drawCPU
        )
    }

    /// The row whose path under the root is `name`, else the first row named so: a name moved out
    /// of a folder is found where it is now, not where its folder's listing still has it.
    func path(named name: String) -> FileName? {
        let rows = tree.rows.filter { $0.kind != .note }, exact = FileName(tree.root.shown + "/" + name)
        return rows.first { $0.path == exact }?.path ?? rows.first { $0.name == name }?.path
    }

    /// Row `name`'s action `title`, run as its menu item runs it; false with no such row or action, or one that cannot be done now.
    func act(_ title: String, on name: String) -> Bool {
        guard let path = path(named: name), let action = rowActions(path).first(where: { $0.title == title }), action.enabled() else { return false }
        action.run()
        return true
    }

    /// Its list and row `name`'s id in it.
    func row(named name: String) -> (list: SailList, id: String)? {
        path(named: name).map { (list, $0.key) }
    }

    /// Files of this Mac at `paths` dropped on row `name` ("" past the rows), as a drag from Finder drops them.
    func drop(files paths: [String], on name: String) -> Bool {
        guard let into = landing(name.isEmpty ? nil : path(named: name)?.key) else { return false }
        drop(files: paths, into: into)
        return true
    }
}
