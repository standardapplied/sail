import AppKit
import Foundation
@testable import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminalWire
import SailVT
import Testing

/// Making, renaming, moving and deleting in the tree (M19-M25, M45, M59): each action one request,
/// its row there only once the workspace lists it, never replacing a name, its refusal said where it
/// was asked; the delete asked once in `error`; Reveal pastes a quoted path and runs nothing.
@MainActor @Suite(.serialized) struct FilesChangeTests {
    static let root = FilesPanelTests.root
    static var windows: [NSWindow] = []

    /// The panel played by hand in a key window of its own, so the name field can hold the keys and
    /// draws as it does then; every frame it sends kept in `sent`.
    @MainActor final class Played {
        let panel: FilesPanel
        var sent: [Frame] = []

        init(_ entries: [FileEntry], look: Look = .light, width: Double = FilesPanel.width.standard) throws {
            panel = try FilesPanelTests.played(entries, look: look)
            let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = panel
            FilesChangeTests.windows.append(window)
            panel.layoutSubtreeIfNeeded()
            window.makeFirstResponder(panel.list)
            panel.onSent = { [weak self] in self?.sent += $0 }
        }

        /// The changes sent, by id.
        var changes: [(id: Int32, frame: Frame)] {
            sent.compactMap { frame in
                switch frame {
                case let .filesCreate(id, _, _), let .filesMove(id, _, _), let .filesRemove(id, _): (id, frame)
                default: nil
                }
            }
        }

        /// Types `name` in the open field and presses ⏎.
        func type(_ name: String) throws {
            let field = try #require(panel.nameRow)
            field.field.field.stringValue = name
            field.onCommit()
        }

        /// A click in the open name box, text typed and a command key pressed where the keys are
        /// (``FilesChangeTests/click(_:)``, ``FilesChangeTests/keys(_:in:)``).
        func clickBox() throws {
            try FilesChangeTests.click(try #require(panel.nameRow).field.field)
        }

        func keys(_ text: String) throws {
            try FilesChangeTests.keys(text, in: panel)
        }

        func press(_ command: Selector) throws {
            try FilesChangeTests.press(command, in: panel)
        }

        /// The name boxes in the tree.
        var boxes: [NameRow] {
            func inside(_ view: NSView) -> [NameRow] {
                (view as? NameRow).map { [$0] } ?? view.subviews.flatMap(inside)
            }
            return inside(panel.list)
        }

        /// The workspace lists `folder` anew as `entries`, as the watch has it do.
        func listed(_ folder: String, _ entries: [FileEntry]) throws {
            panel.heard(.frame(.filesChanged(paths: [FileName(folder)])))
            let id = try #require(sent.reversed().lazy.compactMap { if case let .filesList(id, path) = $0, path == FileName(folder) { id } else { nil } }.first)
            panel.heard(.frame(.filesListing(FileListing(id: id, version: "v\(id)", entries: entries, more: false, truncated: false))))
        }
    }

    /// A press on a field at its words' end, as the window gives it: the view under the point takes
    /// the keys when it is the field, and the caret goes where the press was.
    static func click(_ field: NSTextField) throws {
        let window = try #require(field.window, "the field is in no window")
        window.contentView?.layoutSubtreeIfNeeded()
        let hit = try #require(window.contentView?.superview?.hitTest(field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)), "the press lands on nothing")
        try #require(hit === field || hit.isDescendant(of: field), "the press lands on \(type(of: hit)), not the field")
        if KeyHolder.of(window.firstResponder) !== field { window.makeFirstResponder(field) }
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }

    /// What holds the keys while a name is typed in `panel`: its window's editor of the name box.
    static func editor(of panel: FilesPanel) throws -> NSTextView {
        let holder = panel.window?.firstResponder
        let editor = try #require(holder as? NSTextView, "no field holds the keys: \(holder.map { String(describing: type(of: $0)) } ?? "nothing") does")
        try #require(panel.nameRow?.holdsKeys == true, "the keys are in another field than the name box")
        return editor
    }

    /// `text` typed where the keys are.
    static func keys(_ text: String, in panel: FilesPanel) throws {
        let editor = try editor(of: panel)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    /// A key that is a command (⏎, ⌫) pressed where the keys are.
    static func press(_ command: Selector, in panel: FilesPanel) throws {
        try editor(of: panel).doCommand(by: command)
    }

    /// The user menu opened from a button in `view`'s corner, as the shell's is from the rail's (a
    /// view as large as its window leaves a picker no room, and it lists nothing): the keys are
    /// its own while it is open.
    static func menu(from view: NSView, look: Look) throws -> UserMenu {
        let menu = UserMenu(look: look, mono: try LabelFont(directory: LookTests.fonts))
        menu.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        let button = NSView(frame: NSRect(x: 8, y: 8, width: 28, height: 28))
        view.addSubview(button)
        menu.open(from: button, saying: UserMenuTests.uday, theme: .auto, withKeys: false)
        try #require(menu.isOpen && KeyHolder.isFirst(menu.picker.keys), "the user menu did not open over \(view.bounds) and take the keys")
        return menu
    }

    /// Each of `looks` chosen in the user menu over `played`'s panel, its rows made as drawing the
    /// window makes them (a list in a window not on screen makes none by itself), and the menu
    /// closed after another view took the keys from it, as a workbench drawn again gives them to
    /// its chat or terminal: the menu then hands none back, and the name box is left without them.
    static func choose(_ looks: [Look], over played: Played) throws {
        let menu = try menu(from: played.panel, look: played.panel.look), list = played.panel.list
        for look in looks {
            played.panel.look = look
            menu.look = look
            played.panel.layoutSubtreeIfNeeded()
            (0 ..< list.numberOfRows).forEach { _ = list.view(atColumn: 0, row: $0, makeIfNecessary: true) }
        }
        played.panel.window?.makeFirstResponder(list)
        menu.close()
    }

    static func file(_ name: String) -> FileEntry {
        FilesPanelTests.file(name)
    }

    static func folder(_ name: String) -> FileEntry {
        FilesPanelTests.folder(name)
    }

    /// M19, F11: New File's name made by one create; nothing is added before the workspace answers,
    /// a second ⏎ meanwhile sends nothing, and the row is chosen once the watch lists it, whichever
    /// comes first, the answer or the listing.
    @Test(arguments: [false, true])
    func aNewFileIsMadeAndChosenByTheWatch(_ listedFirst: Bool) throws {
        let played = try Played([Self.folder("src"), Self.file("README.md")])
        let panel = played.panel
        panel.newFile(nil)
        #expect(panel.list.numberOfRows == 3 && panel.nameRow?.holdsKeys == true, "the name field did not open with the keys")
        #expect(panel.nameRow?.field.field.accessibilityLabel() == "New file name", "VoiceOver names the field holding the keys nothing")
        try played.type("notes.md")
        let made = try #require(played.changes.first)
        #expect(played.changes.count == 1 && made.frame == .filesCreate(id: made.id, path: FileName(Self.root + "/notes.md"), folder: false))
        try played.type("notes.md")
        #expect(played.changes.count == 1, "a second ⏎ while the first was unanswered sent again")
        let ids = panel.list.entries.compactMap { if case let .item(item) = $0 { item.id } else { nil } }
        #expect(panel.tree.rows.map(\.name) == ["src", "README.md"] && ids.count == 3 && !ids.contains(Self.root + "/notes.md"), "a row was added before the workspace answered: \(ids)")
        let listing = [Self.folder("src"), Self.file("notes.md"), Self.file("README.md")]
        if listedFirst { try played.listed(Self.root, listing) }
        panel.heard(.frame(.filesDone(id: made.id)))
        #expect(panel.naming == nil && panel.list.firstResponderIsList, "the field stayed, or the keys did not come back to the tree")
        if !listedFirst {
            #expect(panel.list.chosen != Self.root + "/notes.md", "chosen before the watch listed it")
            try played.listed(Self.root, listing)
        }
        #expect(panel.list.chosen == Self.root + "/notes.md", "the new file is not chosen: \(panel.list.chosen ?? "nothing")")
    }

    /// New Folder from a file's row makes in that file's folder, the field at its top; Esc leaves
    /// nothing made and gives the keys back.
    @Test func newFolderGoesInTheRowsFolderAndEscMakesNothing() throws {
        let played = try Played([Self.folder("src")])
        let panel = played.panel
        panel.toggle(FileName(Self.root + "/src"))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "s1", entries: [Self.file("tide.ts")], more: false, truncated: false))))
        panel.list.choose(Self.root + "/src/tide.ts")
        panel.newFolder(nil)
        #expect(panel.naming?.folder == FileName(Self.root + "/src") && panel.list.entries.count == 3, "the field is not in src")
        #expect(panel.nameRow?.field.field.accessibilityLabel() == "New folder name")
        try played.type("lib")
        let made = try #require(played.changes.first?.id)
        #expect(played.changes.map(\.frame) == [.filesCreate(id: made, path: FileName(Self.root + "/src/lib"), folder: true)])
        let second = try Played([Self.file("README.md")])
        second.panel.newFile(nil)
        second.panel.nameRow?.field.field.stringValue = "draft.md"
        second.panel.nameRow?.onCancel()
        #expect(second.changes.isEmpty && second.panel.naming == nil && second.panel.list.numberOfRows == 1 && second.panel.list.firstResponderIsList, "Esc made something or kept the field")
    }

    /// M20, F11: a taken name is said under the field, which stays open with the name chosen; a
    /// rename onto a taken name sends one move and never a remove, and the old name stays.
    @Test func aTakenNameIsSaidUnderTheFieldAndNothingIsReplaced() throws {
        let played = try Played([Self.file("notes.md"), Self.file("README.md")])
        let panel = played.panel
        panel.list.choose(Self.root + "/README.md")
        panel.renameFile(nil)
        #expect(panel.nameRow?.text == "README.md" && panel.nameRow?.field.field.accessibilityLabel() == "New name")
        try played.type("notes.md")
        let move = try #require(played.changes.first)
        #expect(played.changes.map(\.frame) == [.filesMove(id: move.id, from: FileName(Self.root + "/README.md"), to: FileName(Self.root + "/notes.md"))])
        panel.heard(.frame(.filesRefused(id: move.id, kind: .known(.exists), message: "notes.md is already there.")))
        let field = try #require(panel.nameRow)
        #expect(field.refusal == "notes.md is already there." && field.holdsKeys, "the refusal is not under the field holding the keys: \(field.refusal ?? "none")")
        #expect(field.field.field.currentEditor()?.selectedRange == NSRange(location: 0, length: 8), "the refused name is not chosen")
        #expect(panel.tree.rows.map(\.name) == ["notes.md", "README.md"] && !played.sent.contains { if case .filesRemove = $0 { true } else { false } })
        panel.layoutSubtreeIfNeeded()
        let at = try #require(panel.list.entries.firstIndex { if case let .item(item) = $0 { item.id == panel.naming?.id } else { false } })
        let height = Double(field.intrinsicContentSize.height)
        #expect(Double(panel.list.rect(ofRow: at).height) >= height && height > RowStyle.tree.height, "the sentence under the field is cut")
        field.field.field.stringValue = "notes2.md"
        field.onEdit()
        #expect(panel.nameRow?.refusal == nil, "typing again left the refusal")
    }

    /// A name Sail does not make is refused in place before any frame; a rename to its own name
    /// closes the field and sends nothing.
    @Test func aNameNotOneEntrysIsRefusedInPlace() throws {
        let played = try Played([Self.file("README.md")])
        let panel = played.panel
        panel.newFile(nil)
        try played.type("../escape")
        #expect(played.changes.isEmpty && panel.nameRow?.refusal == FileActions.notAName)
        panel.nameRow?.onCancel()
        panel.list.choose(Self.root + "/README.md")
        panel.renameFile(nil)
        try played.type("README.md")
        #expect(played.changes.isEmpty && panel.naming == nil, "a rename to its own name was sent or left open")
    }

    /// New File, New Folder and Rename open the name field in a window on screen at the panel's
    /// least, kept, odd and most widths, and with the panel's edge dragged while the field is open
    /// (its rows not yet measured again): once the window is laid out, the list reading the row's
    /// height, as it does inside every layout pass, the panel measuring the row at another width, a
    /// frame the field already has set again, and the row and the field laid out again each move
    /// nothing and ask for no pass. A row that sized its field when measured, 1 pt wider than its
    /// layout did (37.5 after the drag), moved it and asked for another pass.
    @Test(arguments: [200.0, 236, 333.5, 640])
    func measuringTheNameFieldsRowAsksForNoLayout(_ width: Double) throws {
        let played = try Played([Self.folder("src"), Self.file("README.md")], width: width)
        let panel = played.panel
        let window = try #require(panel.window)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        panel.list.choose(Self.root + "/README.md")
        let opens: [(String, () -> Void)] = [("New file", { panel.newFile(nil) }), ("New folder", { panel.newFolder(nil) }), ("Rename", { panel.renameFile(nil) })]
        for (name, open) in opens {
            for dragged in [width, width == 640 ? 600 : width + 37.5] {
                open()
                window.setContentSize(NSSize(width: dragged, height: 600))
                window.displayIfNeeded()
                window.layoutIfNeeded()
                let field = try #require(panel.nameRow, "\(name) opened no field")
                #expect(Self.dirty(in: window.contentView).isEmpty, "\(name) at \(dragged): laid out, \(Self.dirty(in: window.contentView)) still ask for a pass")
                let placed = field.field.frame
                _ = field.intrinsicContentSize
                #expect(field.field.frame == placed && Self.dirty(in: window.contentView).isEmpty,
                        "\(name) at \(dragged): measuring its row moved the field from \(placed) to \(field.field.frame) and asks a pass of \(Self.dirty(in: window.contentView))")
                _ = field.height(in: dragged / 2)
                #expect(field.field.frame == placed && Self.dirty(in: window.contentView).isEmpty, "\(name) at \(dragged): measuring its row at another width moved the field or asks a pass")
                field.field.setFrameSize(placed.size)
                #expect(Self.dirty(in: window.contentView).isEmpty, "\(name) at \(dragged): the size the field already had asks a pass of \(Self.dirty(in: window.contentView))")
                let text = field.field.field.frame
                field.layout()
                field.field.layout()
                #expect(field.field.frame == placed && field.field.field.frame == text && Self.dirty(in: window.contentView).isEmpty,
                        "\(name) at \(dragged): laid out again, the row or its field moved, or asks a pass of \(Self.dirty(in: window.contentView))")
                field.onCancel()
                window.setContentSize(NSSize(width: width, height: 600))
                window.displayIfNeeded()
            }
        }
    }

    /// The views under `view` that ask to be laid out again.
    static func dirty(in view: NSView?) -> [String] {
        guard let view else { return [] }
        return (view.needsLayout ? ["\(type(of: view))"] : []) + view.subviews.flatMap { dirty(in: $0) }
    }

    /// M21, M22: rows dragged into a folder move by one move each, a row already there stays; a
    /// folder dropped into itself or its child is refused before any frame, in the line.
    @Test func aDragMovesByOneMoveAndNeverIntoItself() throws {
        let played = try Played([Self.folder("src"), Self.file("a.ts"), Self.file("b.ts")])
        let panel = played.panel
        let src = Self.root + "/src"
        panel.toggle(FileName(src))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "s1", entries: [Self.folder("lib")], more: false, truncated: false))))
        #expect(panel.landing(Self.root + "/a.ts") == "" && panel.landing(src + "/lib") == src + "/lib" && panel.landing(nil) == "")
        panel.drop([Self.root + "/a.ts", Self.root + "/b.ts"], into: src)
        let first = try #require(played.changes.first?.id), last = try #require(played.changes.last?.id)
        #expect(played.changes.map(\.frame) == [
            .filesMove(id: first, from: FileName(Self.root + "/a.ts"), to: FileName(src + "/a.ts")),
            .filesMove(id: last, from: FileName(Self.root + "/b.ts"), to: FileName(src + "/b.ts")),
        ])
        panel.drop([src + "/lib"], into: src)
        #expect(played.changes.count == 2, "a row dropped where it is was moved")
        panel.drop([src], into: src + "/lib")
        #expect(played.changes.count == 2 && panel.shownLine?.words == "A folder cannot be moved into itself.", "line: \(panel.shownLine?.words ?? "none")")
        panel.heard(.frame(.filesDone(id: first)))
        #expect(panel.choosing == FileName(src + "/a.ts"))
    }

    /// Download from a row acts on every chosen row when it is one of them and is named for how
    /// many, in the row's menu and the File menu alike; a choice holding a folder is dimmed; a
    /// row not among the chosen acts alone.
    @Test func downloadActsOnEveryChosenFileAndSaysHowMany() throws {
        let played = try Played([Self.folder("src"), Self.file("a.ts"), Self.file("b.ts"), Self.file("c.ts")])
        let panel = played.panel, a = FileName(Self.root + "/a.ts"), b = FileName(Self.root + "/b.ts"), c = FileName(Self.root + "/c.ts")
        var asked: [[FileName]] = []
        panel.onDownload = { asked.append($0) }
        panel.list.selectRowIndexes(IndexSet([1, 2, 3]), byExtendingSelection: false)
        let menu = RowMenu(panel.rowActions(b), look: .light)
        menu.menuWillOpen(menu)
        let entry = try #require(menu.items.first { $0.title == "Download 3 items" }, "the menu says \(menu.items.map(\.title))")
        #expect(entry.keyEquivalent == "s" && entry.keyEquivalentModifierMask == [.shift, .command])
        let item = NSMenuItem(title: "Download", action: #selector(FilesPanel.downloadFiles(_:)), keyEquivalent: "S")
        try #require(panel.window?.makeFirstResponder(panel.list) == true)
        #expect(panel.validateMenuItem(item) && item.title == "Download 3 Items")
        panel.rowActions(b).first { $0.title == "Download" }?.run()
        #expect(asked == [[a, b, c]])
        panel.list.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        #expect(!panel.validateMenuItem(item) && item.title == "Download 2 Items" && panel.rowActions(a).first { $0.title == "Download" }?.enabled() == false, "a folder among the chosen is downloaded")
        let alone = try #require(panel.rowActions(c).first { $0.title == "Download" })
        #expect(alone.enabled() && alone.named?() == "Download")
        alone.run()
        #expect(asked == [[a, b, c], [c]])
    }

    /// M23, M24: Delete asks once, its button in `error` and Cancel the default, naming a folder
    /// with what it holds or counting several; Cancel sends nothing; a folder partly removed is said.
    @Test func deleteAsksOnceInErrorAndCancelKeepsAll() async throws {
        let played = try Played([Self.folder("src"), Self.file("a.ts"), Self.file("b.ts")])
        let panel = played.panel
        panel.list.choose(Self.root + "/src")
        panel.deleteFiles(nil)
        let sheet = try #require(panel.question)
        #expect(sheet.title.stringValue == "Delete src and everything in it?" && sheet.body.stringValue == "This cannot be undone.")
        #expect(sheet.confirm.kind == .destructive && sheet.confirm.title == "Delete" && sheet.cancel.isDefault && !sheet.confirm.isDefault, "Return would delete")
        #expect(played.changes.isEmpty, "deleted before the answer")
        sheet.cancel.performClick(nil)
        #expect(await Support.until(5) { panel.question == nil } && played.changes.isEmpty, "Cancel deleted")
        panel.list.selectRowIndexes(IndexSet([1, 2]), byExtendingSelection: false)
        panel.deleteFiles(nil)
        let several = try #require(panel.question)
        #expect(several.title.stringValue == "Delete 2 items?")
        several.confirm.performClick(nil)
        try #require(await Support.until(5) { played.changes.count == 2 })
        let first = played.changes[0].id, second = played.changes[1].id
        #expect(played.changes.map(\.frame) == [.filesRemove(id: first, path: FileName(Self.root + "/a.ts")), .filesRemove(id: second, path: FileName(Self.root + "/b.ts"))])
        panel.heard(.frame(.filesRefused(id: first, kind: .known(.partlyRemoved), message: "Some of a.ts could not be deleted.")))
        #expect(panel.shownLine?.words == "Some of a.ts could not be deleted.")
    }

    /// M25: deleting what holds an open file's unsaved text says so; Cancel keeps all of it.
    @Test func deletingAnUnsavedFileSaysSo() throws {
        let played = try Played([Self.folder("src")])
        let panel = played.panel
        panel.unsaved = FileName(Self.root + "/src/tide.ts")
        panel.list.choose(Self.root + "/src")
        panel.deleteFiles(nil)
        let sheet = try #require(panel.question)
        #expect(sheet.body.stringValue == "This cannot be undone. tide.ts has unsaved changes; they stay in its pane.")
        sheet.cancel.performClick(nil)
        #expect(played.changes.isEmpty && panel.unsaved == FileName(Self.root + "/src/tide.ts"))
    }

    /// M45: Reveal pastes exactly the quoted paths acted on and no newline, and with no terminal in
    /// the tab it is off, in the row's menu and the File menu alike.
    @Test func revealPastesTheQuotedPathAndNothingElse() throws {
        let played = try Played([Self.file("my notes.md"), Self.file("tide.ts")])
        let panel = played.panel
        var pasted: [String] = []
        panel.list.choose(Self.root + "/my notes.md")
        let reveal = NSMenuItem(title: "Reveal in terminal", action: #selector(FilesPanel.revealInTerminal(_:)), keyEquivalent: "")
        let action = try #require(panel.rowActions(FileName(Self.root + "/my notes.md")).first { $0.title == "Reveal in terminal" })
        let offered = { panel.list.rowView(atRow: 0, makeIfNecessary: true)?.accessibilityCustomActions()?.map(\.name) ?? [] }
        #expect(!panel.validateMenuItem(reveal) && !action.enabled(), "Reveal is on with no terminal in the tab")
        #expect(offered() == ["New file", "New folder", "Rename", "Download", "Delete"], "VoiceOver offers Reveal with no terminal in the tab: \(offered())")
        panel.pasteInTerminal = { { pasted.append($0) } }
        #expect(panel.validateMenuItem(reveal) && action.enabled() && offered().contains("Reveal in terminal"))
        panel.revealInTerminal(nil)
        #expect(pasted == ["'/home/dev/workspace/my notes.md'"], "pasted \(pasted)")
        panel.list.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        action.run()
        #expect(pasted.last == "'/home/dev/workspace/my notes.md' /home/dev/workspace/tide.ts" && !pasted.joined().contains("\n"), "pasted \(pasted)")
        #expect(played.sent.isEmpty, "Reveal sent something to the workspace")
    }

    /// A folder dragged with a row inside it moves once, the row going with it.
    @Test func aFolderDraggedWithItsChildMovesOnce() throws {
        let played = try Played([Self.folder("lib"), Self.folder("src")])
        let panel = played.panel
        let src = Self.root + "/src"
        panel.toggle(FileName(src))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "s1", entries: [Self.file("a.ts")], more: false, truncated: false))))
        panel.drop([src, src + "/a.ts"], into: Self.root + "/lib")
        let move = try #require(played.changes.first?.id)
        #expect(played.changes.map(\.frame) == [.filesMove(id: move, from: FileName(src), to: FileName(Self.root + "/lib/src"))], "\(played.changes.map(\.frame))")
    }

    /// Delete and Reveal of a folder and a row inside it, both chosen, act on the folder once.
    @Test func aFolderChosenWithItsChildIsDeletedAndRevealedOnce() async throws {
        let played = try Played([Self.folder("src")])
        let panel = played.panel
        let src = Self.root + "/src"
        panel.toggle(FileName(src))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "s1", entries: [Self.file("a.ts")], more: false, truncated: false))))
        panel.list.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        var pasted: [String] = []
        panel.pasteInTerminal = { { pasted.append($0) } }
        panel.revealInTerminal(nil)
        #expect(pasted == [src], "pasted \(pasted)")
        panel.deleteFiles(nil)
        let sheet = try #require(panel.question)
        #expect(sheet.title.stringValue == "Delete src and everything in it?")
        sheet.confirm.performClick(nil)
        try #require(await Support.until(5) { !played.changes.isEmpty })
        #expect(played.changes.map(\.frame) == [.filesRemove(id: played.changes[0].id, path: FileName(src))], "\(played.changes.map(\.frame))")
    }

    /// A move answered while its folder is shut never takes the person's later choice.
    @Test func aDropIntoAShutFolderDoesNotTakeTheChoiceLater() throws {
        let played = try Played([Self.folder("src"), Self.file("a.ts"), Self.file("README.md")])
        let panel = played.panel
        let src = Self.root + "/src"
        panel.drop([Self.root + "/a.ts"], into: src)
        let move = try #require(played.changes.first?.id)
        panel.heard(.frame(.filesDone(id: move)))
        try played.listed(Self.root, [Self.folder("src"), Self.file("README.md")])
        panel.list.choose(Self.root + "/README.md")
        panel.toggle(FileName(src))
        let id = try #require(played.sent.reversed().lazy.compactMap { if case let .filesList(id, path) = $0, path == FileName(src) { id } else { nil } }.first)
        panel.heard(.frame(.filesListing(FileListing(id: id, version: "s1", entries: [Self.file("a.ts")], more: false, truncated: false))))
        #expect(panel.list.chosen == Self.root + "/README.md", "the move took the choice: \(panel.list.chosen ?? "nothing")")
    }

    /// An action's refusal is said ahead of the tree's own standing line, behind only what the
    /// connection says while it is down.
    @Test func aRefusalIsSaidWhileAFolderKeepsChanging() throws {
        let played = try Played([Self.folder("src"), Self.file("a.ts")])
        let panel = played.panel
        let src = FileName(Self.root + "/src")
        panel.toggle(src)
        for _ in 0 ..< 3 {
            let id = try #require(played.sent.reversed().lazy.compactMap { if case let .filesList(id, path) = $0, path == src { id } else { nil } }.first)
            panel.heard(.frame(.filesRefused(id: id, kind: .known(.changed), message: "src changed while it was read; read it again.")))
            panel.heard(.frame(.filesTick))
        }
        #expect(panel.shownLine?.words == "src keeps changing.")
        panel.drop([src.key], into: src.key)
        #expect(played.changes.isEmpty)
        #expect(panel.shownLine?.words == FileActions.intoItself, "line: \(panel.shownLine?.words ?? "none")")
        panel.heard(.phase(.stopped("dock is stopped.")))
        #expect(panel.shownLine?.words == "dock is stopped." && panel.shownLine?.action == .start, "the refusal hid the stopped workspace's Start")
    }

    /// An answer is matched to the field by its request: a rename closed with Esc and typed again
    /// is not refused by the first one's answer.
    @Test func anAnswerFindsItsOwnField() throws {
        let played = try Played([Self.file("notes.md"), Self.file("README.md")])
        let panel = played.panel
        panel.list.choose(Self.root + "/README.md")
        panel.renameFile(nil)
        try played.type("notes.md")
        panel.nameRow?.onCancel()
        panel.renameFile(nil)
        try played.type("notes.md")
        let first = try #require(played.changes.first?.id), second = try #require(played.changes.last?.id)
        #expect(first != second)
        panel.heard(.frame(.filesRefused(id: first, kind: .known(.exists), message: "notes.md is already there.")))
        #expect(panel.nameRow?.refusal == nil && panel.naming?.asked != nil, "the first rename's answer refused the second's field")
        panel.heard(.frame(.filesDone(id: second)))
        #expect(panel.naming == nil, "the second rename's answer did not close its field")
    }

    /// A delete question still asking when the panel closes is withdrawn, deleting nothing.
    @Test func theDeleteQuestionGoesWithThePanel() async throws {
        let played = try Played([Self.file("README.md")])
        let panel = played.panel
        panel.list.choose(Self.root + "/README.md")
        panel.deleteFiles(nil)
        _ = try #require(panel.question)
        panel.close()
        #expect(panel.question == nil && played.changes.isEmpty, "the question outlived its panel, or deleted")
        #expect(await Support.until(5) { panel.window?.attachedSheet == nil }, "the sheet stayed on the window")
    }

    /// The delete question and the name field take a new look while open, as the rows do.
    @Test func theDeleteQuestionAndTheNameFieldTakeANewLook() throws {
        let played = try Played([Self.file("README.md")])
        let panel = played.panel
        panel.list.choose(Self.root + "/README.md")
        panel.deleteFiles(nil)
        let sheet = try #require(panel.question)
        panel.look = .dark
        #expect(sheet.look == .dark, "the delete question kept the look it opened in")
        sheet.cancel.performClick(nil)
        let second = try Played([Self.file("README.md")])
        second.panel.newFile(nil)
        let field = try #require(second.panel.nameRow)
        second.panel.look = .dark
        #expect(field.field.look == .dark && second.panel.nameRow === field, "the name field kept the look it opened in")
    }

    /// The File menu's tree items act only while the tree holds the keys, so ⌘⌫, F2 and the rest
    /// reach a name field, the file pane or a terminal; New works with no row chosen.
    @Test func theFileMenusItemsActOnlyWhileTheTreeHoldsTheKeys() throws {
        let played = try Played([])
        let panel = played.panel
        let item = { (action: Selector) in NSMenuItem(title: "", action: action, keyEquivalent: "") }
        #expect(panel.validateMenuItem(item(#selector(FilesPanel.newFile(_:)))) && !panel.validateMenuItem(item(#selector(FilesPanel.deleteFiles(_:)))))
        panel.newFile(nil)
        #expect(!panel.validateMenuItem(item(#selector(FilesPanel.newFile(_:)))), "a menu item acts while the name field holds the keys")
        panel.nameRow?.onCancel()
        panel.window?.makeFirstResponder(nil)
        #expect(!panel.validateMenuItem(item(#selector(FilesPanel.newFolder(_:)))), "a menu item acts while the tree does not hold the keys")
    }

    /// A change of look or direction draws every row again, and an open name field keeps the keys
    /// through it with its caret where it was: the next key goes on from there, replacing nothing
    /// typed.
    @Test func aChangeOfLookDrawsTheRowsAgainAndTheFieldKeepsTheKeys() throws {
        let played = try Played([Self.file("README.md")])
        let panel = played.panel
        let fills = panel.list.fills
        panel.look = .dark
        #expect(panel.list.fills > fills, "a change of look left the rows drawn in the old look")
        panel.newFile(nil)
        try played.keys("pi.md")
        panel.nameRow?.chosen = NSRange(location: 2, length: 0)
        let filled = panel.list.fills
        panel.userInterfaceLayoutDirection = .rightToLeft
        #expect(panel.list.fills > filled && panel.naming != nil && panel.nameRow?.holdsKeys == true, "the field lost the keys to a change of direction")
        panel.look = .light
        #expect(panel.naming != nil && panel.nameRow?.holdsKeys == true, "the field lost the keys to a change of look")
        try played.keys("er")
        #expect(panel.nameRow?.text == "pier.md", "a change of look moved the caret or chose the name: the next keys made \(panel.nameRow?.text ?? "nothing")")
    }

    /// What was chosen of a name that has since got shorter is cut to what is left of it, never
    /// past its end.
    @Test func aChosenPartPastTheNamesEndIsCutToIt() throws {
        let played = try Played([])
        let panel = played.panel
        panel.newFile(nil)
        try played.keys("pier.md")
        panel.nameRow?.chosen = NSRange(location: 5, length: 40)
        #expect(panel.nameRow?.chosen == NSRange(location: 5, length: 2), "a part running past the name's end is \(String(describing: panel.nameRow?.chosen))")
        panel.nameRow?.chosen = NSRange(location: 40, length: 3)
        #expect(panel.nameRow?.chosen == NSRange(location: 7, length: 0), "a part starting past the name's end is \(String(describing: panel.nameRow?.chosen))")
    }

    /// A name box open in the tree, as each of its three ways leaves it before the look changes.
    enum NameBox: CaseIterable {
        case newFolder, rename, refused
    }

    /// The owner's defect of 2 December: a name half typed, the look changed from the user menu
    /// (which holds the keys meanwhile), and back at the box a click puts the caret in it, typing
    /// goes on where it stopped and ⏎ makes the name; so with a rename, and with a refusal under
    /// the box, which stays said.
    @Test(arguments: NameBox.allCases)
    func aNameBeingTypedSurvivesAChangeOfLookFromTheUserMenu(_ box: NameBox) throws {
        let played = try Played([Self.file("README.md")])
        let panel = played.panel
        panel.list.choose(Self.root + "/README.md")
        switch box {
        case .newFolder:
            panel.newFolder(nil)
            try played.keys("pi")
        case .rename:
            panel.renameFile(nil)
            try played.keys("pi")
        case .refused:
            panel.newFolder(nil)
            try played.keys("pi/")
            try played.press(#selector(NSResponder.insertNewline(_:)))
            #expect(panel.nameRow?.refusal == FileActions.notAName && played.changes.isEmpty)
        }
        let typed = try #require(panel.nameRow?.text), field = try #require(panel.nameRow)
        try Self.choose([.dark], over: played)
        #expect(!field.holdsKeys, "the menu handed the keys back to the box")
        #expect(played.boxes.count == 1 && panel.nameRow === field && field.text == typed && field.field.look == .dark, "the look took the box or its name: \(played.boxes.count) boxes holding \(panel.nameRow?.text ?? "none")")
        #expect(field.refusal == (box == .refused ? FileActions.notAName : nil), "the look changed what is said under the box")
        try played.clickBox()
        #expect(field.holdsKeys, "a click in the box did not put the caret there")
        if box == .refused { try played.press(#selector(NSResponder.deleteBackward(_:))) }
        try played.keys("er")
        try played.press(#selector(NSResponder.insertNewline(_:)))
        let made = try #require(played.changes.first?.id, "⏎ sent nothing for \(field.text)")
        let pier = FileName(Self.root + "/pier")
        #expect(played.changes.map(\.frame) == [box == .rename ? .filesMove(id: made, from: FileName(Self.root + "/README.md"), to: FileName(Self.root + "/pi.mder")) : .filesCreate(id: made, path: pier, folder: true)])
    }

    /// The look changed twice while a name is typed leaves one box holding what was typed, and a
    /// click and ⏎ still make it.
    @Test func theLookChangedTwiceLeavesOneNameBoxAndItsName() throws {
        let played = try Played([Self.file("README.md")])
        let panel = played.panel
        panel.newFolder(nil)
        try played.keys("pier")
        let field = try #require(panel.nameRow)
        try Self.choose([.dark, .light], over: played)
        #expect(played.boxes.count == 1 && played.boxes.first === field && field.text == "pier", "two changes of look left \(played.boxes.count) boxes holding \(field.text)")
        try played.clickBox()
        try played.press(#selector(NSResponder.insertNewline(_:)))
        let made = try #require(played.changes.first?.id)
        #expect(played.changes.map(\.frame) == [.filesCreate(id: made, path: FileName(Self.root + "/pier"), folder: true)])
    }

    /// A click elsewhere in the window that does not end the naming (a row of the tree takes the
    /// keys) and a click back in the box: the caret is there again, the name kept.
    @Test func aClickBackInTheNameBoxTakesTheKeys() throws {
        let played = try Played([Self.file("README.md")])
        let panel = played.panel
        panel.newFolder(nil)
        try played.keys("pi")
        panel.window?.makeFirstResponder(panel.list)
        #expect(panel.naming != nil && panel.nameRow?.holdsKeys == false && panel.nameRow?.text == "pi")
        try played.clickBox()
        try played.keys("er")
        try played.press(#selector(NSResponder.insertNewline(_:)))
        let made = try #require(played.changes.first?.id)
        #expect(played.changes.map(\.frame) == [.filesCreate(id: made, path: FileName(Self.root + "/pier"), folder: true)])
    }

    /// The window loses the keys to another and has them again: the box still holds them, and ⏎
    /// makes the name.
    @Test func theNameBoxKeepsTheKeysWhileItsWindowLosesThem() throws {
        let played = try Played([Self.file("README.md")])
        let panel = played.panel, window = try #require(panel.window)
        panel.newFolder(nil)
        try played.keys("pier")
        window.resignKey()
        window.becomeKey()
        try played.press(#selector(NSResponder.insertNewline(_:)))
        let made = try #require(played.changes.first?.id)
        #expect(played.changes.map(\.frame) == [.filesCreate(id: made, path: FileName(Self.root + "/pier"), folder: true)])
    }

    /// M59, F10 against the door: renaming the open file with unsaved text takes the pane with it,
    /// read at the new name, its text kept and still unsaved, its dot on the new row.
    @Test func aRenamedOpenFileKeepsItsUnsavedText() async throws {
        let (door, _, _, panel, pane) = try await FilePaneTests.opened(Array("one\n".utf8))
        #expect(await Support.until(10) { pane.editor.isEditable })
        pane.editor.insertText("mine", replacementRange: NSRange(location: 4, length: 0))
        #expect(pane.unsaved)
        panel.list.choose(FilePaneTests.path)
        panel.renameFile(nil)
        panel.nameRow?.field.field.stringValue = "tides.ts"
        panel.nameRow?.onCommit()
        let moved = FileName(Self.root + "/tides.ts")
        #expect(await Support.until(10) { pane.path == moved && panel.list.chosen == moved.key }, "the pane or the choice did not follow: \(pane.path)")
        #expect(await Support.until(10) { door.filesReceived.contains { if case let .filesRead(_, path, _, _) = $0 { path == moved } else { false } } }, "never read at the new name")
        #expect(pane.unsaved && pane.editor.string == "one\nmine" && panel.unsaved == moved && pane.noteWords == nil, "the rename dropped the text, marked it saved, or said it changed")
        door.setFolder(Self.root, [Self.file("tides.ts"), Self.folder("locked")])
        door.refuseFolder(Self.root + "/locked", .notPermitted, saying: "The workspace's user may not open locked.")
        #expect(await Support.until(10) { panel.tree.rows.count == 2 })
        panel.toggle(FileName(Self.root + "/locked"))
        #expect(await Support.until(10) { panel.tree.refusals[FileName(Self.root + "/locked")] != nil }, "with a file open, a folder's refusal never reached the tree")
    }

    /// M59 through a folder: renaming the folder holding the open file takes the pane with it.
    @Test func aRenamedFolderTakesItsOpenFileWithIt() async throws {
        let (_, _, _, panel, pane) = try await FilePaneTests.opened(Array("one\n".utf8), in: "src")
        #expect(await Support.until(10) { pane.editor.isEditable })
        panel.list.choose(Self.root + "/src")
        panel.renameFile(nil)
        panel.nameRow?.field.field.stringValue = "lib"
        panel.nameRow?.onCommit()
        #expect(await Support.until(10) { pane.path == FileName(Self.root + "/lib/tide.ts") }, "the pane did not follow its folder: \(pane.path)")
    }

    /// The name field of New File, New Folder and Rename is drawn whole (owner, 1 Dec: "creating a
    /// folder or file input box looks cutoff at the bottom"): its box lies inside its row on all four
    /// sides, and its edge is drawn on each, 0.25 pt inside the box: the accent of a field with the
    /// keys, the same on every side; outside the box nothing is drawn (no halo): the ground half a
    /// point out on every side, in the row's own margin, and 1.5 pt under it. Inside the box its
    /// editor draws no ground of its own (a list gives a row's editor the system's text background:
    /// a lighter rectangle in the dark look): the fill, as it shows on the panel, past the text, with the keys, after a key
    /// typed, and after the window lost and regained key. At 1x and 2x, both looks, both directions,
    /// in the first row, the last and one between, at the panel's least width.
    @Test(arguments: [("light", Look.light), ("dark", Look.dark)], [1.0, 2.0])
    func theNameFieldIsDrawnWholeInItsRow(_ named: (String, Look), _ scale: Double) throws {
        let (name, look) = named
        let opens: [(String, @MainActor (FilesPanel) -> Void)] = [
            ("New File in the first row", { $0.newFile(nil) }),
            ("New Folder under src", { $0.beginNew(folder: true, at: FileName(Self.root + "/src")) }),
            ("Rename of the last row", { $0.beginRename(FileName(Self.root + "/zeta.md")) }),
        ]
        for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
            for (kind, open) in opens {
                let label = "\(name) \(scale)x \(direction == .rightToLeft ? "rtl" : "ltr") \(kind)"
                let played = try Played([Self.folder("src"), Self.file("alpha.md"), Self.file("zeta.md")], look: look, width: FilesPanel.width.least)
                let panel = played.panel
                panel.userInterfaceLayoutDirection = direction
                open(panel)
                panel.layoutSubtreeIfNeeded()
                let row = try #require(panel.nameRow, "\(label): no field"), field = row.field
                #expect(Double(panel.bounds.width) == FilesPanel.width.least && row.holdsKeys, "\(label): the field does not hold the keys at the least width")
                let index = try #require(panel.list.entries.firstIndex { if case let .item(item) = $0 { item.id == panel.naming?.id } else { false } })
                let box = field.convert(field.box, to: panel)
                let rowRect = panel.list.convert(panel.list.rect(ofRow: index), to: panel), own = row.convert(row.bounds, to: panel)
                #expect(own.contains(box) && rowRect.contains(box), "\(label): the box \(box) leaves its row \(own) in the list's \(rowRect)")
                let drawn = try Self.drawn(panel, scale: scale), ground = try Self.colour(drawn, Double(panel.bounds.midX), Double(panel.bounds.maxY) - 4, scale)
                let inside = [("top", box.midX, box.minY + 0.25), ("bottom", box.midX, box.maxY - 0.25), ("leading", box.minX + 0.25, box.midY), ("trailing", box.maxX - 0.25, box.midY)]
                let edges = try inside.map { try Self.colour(drawn, Double($0.1), Double($0.2), scale) }
                let focus = [look.focusHalo.rgb.red, look.focusHalo.rgb.green, look.focusHalo.rgb.blue].map { Double($0) / 255 }
                for (side, edge) in zip(inside.map(\.0), edges) {
                    #expect(Self.apart(edge, focus) < 0.035 && Self.apart(edge, edges[0]) < 0.035, "\(label): the edge's \(side) is \(edge), the top \(edges[0]): not the focus \(focus) whole on every side")
                }
                let outside = [("over", box.midX, box.minY - 0.5), ("under", box.midX, box.maxY + 0.5), ("leading", box.minX - 0.5, box.midY), ("trailing", box.maxX + 0.5, box.midY), ("1.5 pt under", box.midX, box.maxY + 1.5)]
                for (side, x, y) in outside {
                    let found = try Self.colour(drawn, Double(x), Double(y), scale)
                    #expect(Self.apart(found, ground) < 0.035, "\(label): \(side) the box is \(found), not the ground \(ground): drawn outside the box")
                }
                let text = field.convert(field.field.frame, to: panel), fill = field.paint.fill, window = try #require(panel.window as? KeyWindow)
                let filled = zip(ground, [fill.rgb.red, fill.rgb.green, fill.rgb.blue].map { Double($0) / 255 }).map { $0 + ($1 - $0) * fill.alpha }
                let past = (x: Double(text.maxX) - 2, y: Double(text.midY))
                let changes: [(String, @MainActor () -> Void)] = [
                    ("with the keys", {}),
                    ("after a key typed", { (field.field.currentEditor() as? NSTextView)?.insertText("x", replacementRange: NSRange(location: 0, length: 0)) }),
                    ("after the window lost key", { window.key = false }),
                    ("after the window regained key", { window.key = true }),
                ]
                for (when, change) in changes {
                    change()
                    let found = try Self.colour(try Self.drawn(panel, scale: scale), past.x, past.y, scale)
                    #expect(Self.apart(found, filled) < 0.035, "\(label) \(when): inside the editor is \(found), not the fill \(filled) on the panel: the editor draws a ground of its own")
                }
            }
        }
    }

    /// `view` drawn at `scale`.
    static func drawn(_ view: NSView, scale: Double) throws -> NSBitmapImageRep {
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(Double(view.bounds.width) * scale), pixelsHigh: Int(Double(view.bounds.height) * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        image.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }

    /// The sRGB channels drawn at `x`, `y` points from the top left.
    static func colour(_ image: NSBitmapImageRep, _ x: Double, _ y: Double, _ scale: Double) throws -> [Double] {
        let colour = try #require(image.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].map(Double.init)
    }

    static func apart(_ one: [Double], _ other: [Double]) -> Double {
        zip(one, other).map { abs($0 - $1) }.reduce(0, +)
    }
}

extension SailList {
    var firstResponderIsList: Bool {
        window?.firstResponder === self
    }
}
