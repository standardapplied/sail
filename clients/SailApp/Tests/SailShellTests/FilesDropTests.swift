import AppKit
import Foundation
@testable import SailAPI
@testable import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminalWire
import Synchronization
import Testing

/// Files of this Mac dropped on the tree or pasted with a row chosen: where they go, the one
/// question when a name is taken, a folder not listed yet, a panel not connected; then through a
/// played runner door, the strip floating over the files' foot while a drop runs, once it landed,
/// when it was refused, with the files hidden and across a change of look, and files that end. A drop stopped mid-way is of `DropPause.unsent` bytes, so its end is not written when it is stopped.
@MainActor @Suite(.serialized) struct FilesDropTests {
    static let root = FilesPanelTests.root
    static let quiet = Duration.seconds(Look.Timing.dropQuiet), said = Duration.seconds(Look.Timing.toastStays)

    /// What a panel asked of its tab's drops.
    @MainActor final class Asked {
        var requests: [DropRequest] = []

        init(_ panel: FilesPanel) {
            panel.onDrop = { [unowned self] in requests.append($0) }
        }
    }

    static func board(_ items: [any NSPasteboardWriting]) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("drop-\(UUID())"))
        board.clearContents()
        board.writeObjects(items)
        return board
    }

    /// A panel played by hand whose root holds docs, listed as `inside`, and a.ts.
    static func played(docs inside: [FileEntry]? = [FilesPanelTests.file("inner.md")], beside: [FileEntry] = []) throws -> FilesChangeTests.Played {
        let played = try FilesChangeTests.Played([FilesPanelTests.folder("docs"), FilesPanelTests.file("a.ts")] + beside)
        if let inside {
            played.panel.toggle(FileName(Self.root + "/docs"))
            played.panel.heard(.frame(.filesListing(FileListing(id: 2, version: "d1", entries: inside, more: false, truncated: false))))
        }
        return played
    }

    static func listsAsked(_ played: FilesChangeTests.Played) -> [FileName] {
        played.sent.compactMap { if case let .filesList(_, path) = $0 { path } else { nil } }
    }

    /// A ⌘-clicked file opened beside the tree is shown in it: its shut folder opened (its listing asked), and once listed, its
    /// row chosen.
    @Test func aFileShownInTheTreeOpensItsFolderAndIsChosen() throws {
        let played = try Self.played(docs: nil), panel = played.panel, docs = Self.root + "/docs", inner = docs + "/inner.md"
        panel.showInTree(FileName(inner))
        #expect(Self.listsAsked(played).contains(FileName(docs)), "the folder holding it was not opened: \(Self.listsAsked(played))")
        #expect(panel.list.chosen != inner)
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "d1", entries: [FilesPanelTests.file("inner.md")], more: false, truncated: false))))
        #expect(panel.list.chosen == inner, "the tree chose \(panel.list.chosen ?? "nothing")")
    }

    /// Over a folder's row a drop goes into that folder; anywhere else, a file's row included (in a folder opened under the root
    /// too), into the folder the tree shows (``FilesColumn/dropInto(over:blocked:)``).
    @Test func aDropGoesIntoTheFolderRowElseTheFolderShownAndTheTreeGuessesNothing() throws {
        let played = try Self.played(), panel = played.panel, asked = Asked(panel)
        let docs = Self.root + "/docs", sources = ["/Users/me/report.pdf", "/Users/me/shots"]
        for over in [docs, docs + "/inner.md", Self.root + "/a.ts", nil] {
            panel.drop(files: sources, into: try #require(panel.landing(over)))
        }
        #expect(asked.requests.map(\.folder) == [FileName(docs), FileName(Self.root), FileName(Self.root), FileName(Self.root)])
        #expect(asked.requests.map(\.place) == ["docs", "dock", "dock", "dock"])
        #expect(asked.requests.allSatisfy { $0.project == "harbor" && $0.workspace == "dock" && $0.sources == sources })
        #expect(panel.tree.rows.map(\.name) == ["docs", "inner.md", "a.ts"] && played.changes.isEmpty && panel.question == nil, "the tree guessed: \(panel.tree.rows.map(\.name))")
    }

    @Test func aNameAlreadyThereIsAskedOnceForAllAndStopSendsNothing() async throws {
        let played = try Self.played(beside: [FilesPanelTests.file("report.pdf"), FilesPanelTests.folder("shots")]), panel = played.panel, asked = Asked(panel)
        panel.drop(files: ["/Users/me/report.pdf", "/Users/me/new.txt"], into: "")
        let one = try #require(panel.question)
        #expect(one.title.stringValue == "report.pdf is already in dock." && one.body.stringValue == "Keep both adds it under a new name.")
        #expect(one.confirm.title == "Keep both" && one.confirm.kind == .primary && one.confirm.isDefault && one.cancel.title == "Stop", "the default is not Keep Both")
        #expect(asked.requests.isEmpty, "sent before the answer")
        panel.drop(files: ["/Users/me/other.txt"], into: "")
        #expect(panel.question === one && asked.requests.isEmpty, "a second drop went past the question")
        one.cancel.performClick(nil)
        #expect(await Support.until { panel.question == nil } && asked.requests.isEmpty, "Stop sent the drop")
        let sources = ["/Users/me/report.pdf", "/Users/me/shots", "/Users/me/new.txt"]
        panel.drop(files: sources, into: "")
        let several = try #require(panel.question)
        #expect(several.title.stringValue == "2 items are already in dock." && several.body.stringValue == "Keep both adds them under new names.")
        several.confirm.performClick(nil)
        #expect(await Support.until { asked.requests.count == 1 } && panel.question == nil)
        #expect(asked.requests.first?.sources == sources && asked.requests.first?.folder == FileName(Self.root))
    }

    @Test func pasteWithARowChosenDoesWhatADropOnItDoesAndTextDoesNothing() throws {
        let played = try Self.played(), panel = played.panel, asked = Asked(panel)
        let files = Self.board([NSURL(fileURLWithPath: "/Users/me/shot.png")]), text = Self.board(["tide tables" as NSString])
        let paste = NSMenuItem(title: "Paste", action: #selector(FilesPanel.paste(_:)), keyEquivalent: "v")
        panel.pasteboard = { files }
        #expect(!panel.validateMenuItem(paste), "Paste is on with no row chosen")
        panel.paste(nil)
        #expect(asked.requests.isEmpty)
        panel.list.choose(Self.root + "/a.ts")
        #expect(panel.validateMenuItem(paste))
        panel.paste(nil)
        panel.list.choose(Self.root + "/docs")
        panel.paste(nil)
        #expect(asked.requests.map(\.folder) == [FileName(Self.root), FileName(Self.root + "/docs")] && asked.requests.allSatisfy { $0.sources == ["/Users/me/shot.png"] })
        panel.pasteboard = { text }
        #expect(!panel.validateMenuItem(paste), "Paste is on for text")
        panel.paste(nil)
        #expect(asked.requests.count == 2, "text was dropped")
    }

    @Test func aFolderNotListedYetIsOpenedAndTheFilesWaitForItsListing() throws {
        let played = try Self.played(docs: nil), panel = played.panel, asked = Asked(panel)
        let docs = FileName(Self.root + "/docs")
        panel.drop(files: ["/Users/me/report.pdf"], into: docs.key)
        #expect(asked.requests.isEmpty && panel.awaited.map(\.folder) == [docs] && Self.listsAsked(played) == [docs], "\(Self.listsAsked(played))")
        panel.refused = "a.ts could not be moved."
        panel.heard(.frame(.filesChanged(paths: [FileName(Self.root)])))
        #expect(asked.requests.isEmpty && !panel.awaited.isEmpty, "the files went before their folder was listed")
        #expect(panel.refused == "a.ts could not be moved.", "files still waiting were asked in again, as if the person had acted")
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "d1", entries: [], more: false, truncated: false))))
        #expect(asked.requests.map(\.folder) == [docs] && panel.awaited.isEmpty)
        #expect(panel.tree.rows.first { $0.path == docs }?.expanded == true)
    }

    @Test func twoDropsIntoFoldersNotListedYetBothWaitAndBothGo() throws {
        let played = try FilesChangeTests.Played([FilesPanelTests.folder("docs"), FilesPanelTests.folder("src")]), panel = played.panel, asked = Asked(panel)
        let docs = FileName(Self.root + "/docs"), src = FileName(Self.root + "/src")
        panel.drop(files: ["/Users/me/report.pdf"], into: docs.key)
        panel.drop(files: ["/Users/me/main.swift"], into: src.key)
        #expect(panel.awaited.map(\.folder) == [docs, src] && asked.requests.isEmpty)
        panel.heard(.frame(.filesListing(FileListing(id: 3, version: "s1", entries: [], more: false, truncated: false))))
        #expect(asked.requests.map(\.folder) == [src] && panel.awaited.map(\.folder) == [docs])
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "d1", entries: [], more: false, truncated: false))))
        #expect(asked.requests.map(\.folder) == [src, docs] && asked.requests.map(\.sources) == [["/Users/me/main.swift"], ["/Users/me/report.pdf"]] && panel.awaited.isEmpty)
    }

    /// While a name is being typed or a question is up no row is a drag's target, as for a row
    /// moved; files already taken, waiting for their folder's listing, are refused in the line.
    @Test func whileANameIsTypedOrAQuestionIsUpADropIsRefusedAndNeverVanishes() async throws {
        let played = try Self.played(docs: nil, beside: [FilesPanelTests.file("report.pdf")]), panel = played.panel, asked = Asked(panel)
        let docs = FileName(Self.root + "/docs")
        panel.drop(files: ["/Users/me/notes.txt"], into: docs.key)
        panel.beginNew(folder: false, at: nil)
        #expect(panel.naming != nil && panel.landing(nil) == nil && panel.landing(docs.key) == nil, "a row is a drag's target while a name is typed")
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "d1", entries: [], more: false, truncated: false))))
        #expect(asked.requests.isEmpty && panel.awaited.isEmpty && panel.refused == "Finish the name, then drop again.", "said: \(panel.refused ?? "nothing")")
        #expect(panel.naming != nil, "the refusal closed the name field")
        panel.endNaming()
        panel.drop(files: ["/Users/me/report.pdf"], into: "")
        let question = try #require(panel.question)
        #expect(panel.refused == nil && panel.landing(nil) == nil && panel.landing(docs.key) == nil, "a row is a drag's target while a question is up")
        panel.drop(files: ["/Users/me/other.txt"], into: "")
        #expect(asked.requests.isEmpty && panel.question === question && panel.refused == "Answer the question, then drop again.", "said: \(panel.refused ?? "nothing")")
        question.confirm.performClick(nil)
        #expect(await Support.until { asked.requests.count == 1 } && asked.requests.first?.sources == ["/Users/me/report.pdf"])
        #expect(panel.landing(nil) == "")
    }

    @Test func aFolderThatCannotBeListedOrAPanelNotConnectedTakesNothing() throws {
        let played = try Self.played(docs: nil), panel = played.panel, asked = Asked(panel)
        let docs = FileName(Self.root + "/docs")
        panel.drop(files: ["/Users/me/report.pdf"], into: docs.key)
        panel.heard(.frame(.filesRefused(id: 2, kind: .known(.failed), message: "docs cannot be read.")))
        #expect(panel.awaited.isEmpty && asked.requests.isEmpty, "files wait for a folder that will not be listed")
        #expect(panel.refused == "docs cannot be read." && panel.shownLine?.words == "docs cannot be read.", "said: \(panel.refused ?? "nothing")")
        panel.drop(files: ["/Users/me/a.txt"], into: "")
        #expect(panel.refused == nil && asked.requests.count == 1)
        panel.drop(files: ["/Users/me/report.pdf"], into: docs.key)
        #expect(panel.awaited.isEmpty && asked.requests.count == 1 && panel.refused == "docs cannot be read.", "said: \(panel.refused ?? "nothing")")
        panel.drop(files: ["/Users/me/report.pdf"], into: Self.root + "/gone")
        #expect(asked.requests.count == 1 && panel.refused == FilesPanel.folderGone, "said: \(panel.refused ?? "nothing")")
        let again = try Self.played(docs: nil), other = again.panel, heard = Asked(other)
        other.drop(files: ["/Users/me/report.pdf"], into: docs.key)
        #expect(!other.awaited.isEmpty)
        other.heard(.phase(.connecting))
        #expect(other.awaited.isEmpty, "files wait across a lost connection")
        #expect(other.refused == "Not connected to \(other.workspace); nothing was changed.", "files that waited went with the connection unsaid: \(other.refused ?? "nothing")")
        other.drop(files: ["/Users/me/report.pdf"], into: "")
        #expect(heard.requests.isEmpty && other.refused != nil, "a panel not connected took files, or said nothing")
    }

    @Test func aDragRestingOverAShutFolderOpensItAndNothingElse() throws {
        let played = try Self.played(docs: nil), panel = played.panel
        let docs = FileName(Self.root + "/docs")
        panel.open(restedOver: Self.root + "/a.ts")
        #expect(Self.listsAsked(played).isEmpty)
        panel.open(restedOver: docs.key)
        #expect(Self.listsAsked(played) == [docs] && panel.tree.expanded.contains(docs))
        panel.heard(.frame(.filesListing(FileListing(id: 2, version: "d1", entries: [], more: false, truncated: false))))
        panel.open(restedOver: docs.key)
        #expect(panel.tree.expanded.contains(docs), "resting over an open folder shut it")
        #expect(panel.list.registeredDraggedTypes.contains(.fileURL))
    }

    /// Files let go over the tree where no row took them are refused in the line, in the words of
    /// what stood in the way: a name being typed, a question, a row nothing lands on.
    @Test func filesLetGoWhereNoRowTakesThemAreRefusedInTheLine() throws {
        let played = try Self.played(beside: [FilesPanelTests.file("report.pdf")]), panel = played.panel, asked = Asked(panel)
        let refused = try #require(panel.list.moves?.refused)
        refused()
        #expect(panel.refused == FilesPanel.notThere && panel.shownLine?.words == FilesPanel.notThere, "said: \(panel.refused ?? "nothing")")
        panel.beginNew(folder: false, at: nil)
        #expect(panel.refused == nil)
        refused()
        #expect(panel.naming != nil && panel.refused == FilesPanel.finishName && panel.shownLine?.words == FilesPanel.finishName, "said: \(panel.refused ?? "nothing")")
        panel.endNaming()
        panel.drop(files: ["/Users/me/report.pdf"], into: "")
        let question = try #require(panel.question)
        #expect(panel.refused == nil)
        refused()
        #expect(panel.question === question && panel.refused == FilesPanel.answerFirst && asked.requests.isEmpty, "said: \(panel.refused ?? "nothing")")
        question.withdraw()
    }

    // MARK: Through the door

    /// Files on `door` shown on a root holding docs, the waits of their drops held, the tree listed, so that nothing arrives under
    /// a toast shown next. The window is displayed once the tree came: its display cycle owes a row the table made in that same
    /// turn a layout pass that `layoutIfNeeded` does not pay, which would otherwise land in a later turn, inside whatever a test
    /// counts from here.
    static func bench(_ door: FakeRunnerDoor, _ waits: HeldWaits) async throws -> (FilesBench, FilesPanel) {
        door.setFolder(Self.root, [FilesPanelTests.folder("docs")])
        door.setFolder(Self.root + "/docs", [])
        let bench = try FilesPanelTests.bench(door)
        bench.dropWait = { await waits.sleep($0) }
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        try #require(await Support.until(10) { panel.list.numberOfRows == 1 }, "the tree never came: \(panel.shownLine?.words ?? "no line")")
        bench.window?.displayIfNeeded()
        return (bench, panel)
    }

    static func scratch(_ name: String, _ bytes: [UInt8]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-drop-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try Data(bytes).write(to: file)
        return file
    }

    @Test func aDropIsSaidAtTheFilesFootUntilItsRowsArriveThroughTheWatch() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (bench, panel) = try await Self.bench(door, waits)
        let room = bench.bounds, whole = panel.frame
        let file = try Self.scratch("big.bin", [UInt8](repeating: 7, count: 600 << 10))
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let paused = DropPause(door), docs = Self.root + "/docs"
        panel.drop(files: [file.path], into: docs)
        #expect(bench.toasts.items.isEmpty && panel.frame == whole, "the strip shows before a drop has run 300 ms")
        await waits.end(Self.quiet)
        try #require(await Support.until(10) { paused.reached && bench.said?.words.hasPrefix("Copying 1 of") == true }, "said: \(bench.said?.words ?? "nothing")")
        #expect(bench.said == Toast.Says(.working(0), words: "Copying 1 of 1 to docs", detail: "0 bytes of 600 KB", action: "Stop"))
        let corner = try Self.corner(bench)
        #expect(Self.inTheCorner(corner, of: room) && panel.frame == whole, "the toast stands at \(corner), the tree at \(panel.frame) of \(whole)")
        #expect(panel.frame.maxY <= bench.bounds.maxY && panel.tree.rows.map(\.name) == ["docs"], "a row was shown while its bytes stream: \(panel.tree.rows.map(\.name))")
        paused.go()
        try #require(await Support.until(10) { bench.said == Toast.Says(.done, words: "Copied 1 item", detail: "to docs") }, "said: \(bench.said?.words ?? "nothing")")
        let landed = FileName(docs + "/big.bin")
        try #require(await Support.until(10) { panel.tree.rows.contains { $0.path == landed } }, "the row never arrived: \(panel.tree.rows.map(\.name))")
        #expect(!panel.shownNew.contains(landed) && door.file(docs + "/big.bin")?.count == 600 << 10)
        await waits.end(Self.said)
        #expect(await Support.until { bench.toasts.items.isEmpty } && panel.frame == whole, "the toast stayed: \(bench.said?.words ?? "")")
    }

    /// The kinds of view laid out since `before`.
    static func laidOut(since before: [ObjectIdentifier: (kind: NSView.Type, passes: Int)]) -> Set<String> {
        Set(LayoutPasses.ran.filter { $0.value.passes > (before[$0.key]?.passes ?? 0) }.map { "\($0.value.kind)" })
    }

    /// The stack's own views: all that is laid out as a toast comes, changes and goes.
    static let toastsOwn: Set<String> = ["ToastStack", "Toast", "ShadowView", "ProgressLine", "SailButton"]

    /// Where the newest toast stands in `bench`.
    static func corner(_ bench: FilesBench) throws -> NSRect {
        bench.layoutSubtreeIfNeeded()
        return bench.convert(try #require(bench.toasts.toasts.last).frame, from: bench.toasts)
    }

    /// Whether `toast` stands in the bottom trailing corner of `room`, 16 pt in from both edges,
    /// as wide as a toast is.
    static func inTheCorner(_ toast: NSRect, of room: NSRect) -> Bool {
        abs(Double(room.maxX - toast.maxX) - 16) < 0.01 && abs(Double(room.maxY - toast.maxY) - 16) < 0.01 && abs(Double(toast.width) - 340) < 0.01
    }

    static func press(_ title: String, in bench: FilesBench) throws {
        let button = try #require(bench.toastButton(title), "no toast shows \(title): \(bench.toastsSaid)")
        _ = button.sendAction(button.action, to: button.target)
    }

    /// The kinds laid out by toasts alone: one shown, its progress moving, a second arriving,
    /// the first grown to two rows, each gone, with nothing else changing, in one turn of the
    /// main thread, the window laid out whole before, between and after, and the files' content
    /// standing where it stood at each. A drop that runs also changes what is under the toasts
    /// (a file lands and the tree lists it, a file opens and its tabs are laid out), at a moment
    /// the machine chooses, so its passes cannot say which change laid a view out; here only the
    /// toasts change.
    static func laidOutByToastsAlone(in bench: FilesBench) throws -> Set<String> {
        func settle() {
            bench.window?.layoutIfNeeded()
            bench.layoutSubtreeIfNeeded()
        }
        func working(_ share: Double) -> ToastStack.Item {
            ToastStack.Item(id: 1, says: Toast.Says(.working(share), words: "Downloading tide.bin from dock", detail: "20 MB of 21 MB", action: "Stop"))
        }
        let done = ToastStack.Item(id: 2, says: Toast.Says(.done, words: "Copied 1 item", detail: "to docs"))
        let long = ToastStack.Item(id: 1, says: Toast.Says(.failed, words: "tide.bin changed while it was downloading, so it was not downloaded.", action: "Try again"))
        try #require(bench.toasts.items.isEmpty, "a toast already says \(bench.said?.words ?? "")")
        settle()
        let stood = Self.contentStands(bench), passes = LayoutPasses.ran
        for shown in [[working(0.2)], [working(0.6)], [working(0.6), done], [long, done], [done], []] {
            let tall = bench.toasts.toasts.first?.frame.height
            bench.toasts.show(shown)
            settle()
            try #require(bench.toasts.toasts.count == shown.count, "the toasts were taken back by a layout of the bench")
            if shown.first == long { try #require(bench.toasts.toasts[0].frame.height > (tall ?? 0), "the sentence did not grow its toast") }
            #expect(Self.contentStands(bench) == stood, "showing \(shown.map(\.says.words)), the content stands at \(Self.contentStands(bench)), not \(stood)")
        }
        bench.toasts.settle()
        settle()
        try #require(bench.toasts.subviews.isEmpty, "a toast did not go")
        return laidOut(since: passes)
    }

    /// Where the files' content stands: the tree and its list, and an open file. What a toast never moves.
    static func contentStands(_ bench: FilesBench) -> [NSRect] {
        bench.layoutSubtreeIfNeeded()
        return ([bench.panel?.frame, bench.panel?.list.frame, bench.pane?.frame] as [NSRect?]).compactMap(\.self)
    }

    /// The toasts float: the tree and its list stand as they did before a drop is said, while it is and once it is not, none of
    /// them laid out by it, so nothing under it moves. A toast stands in the files' bottom trailing corner, over the tree's foot.
    /// A click on it is its own, a click beside or above it the content's, and nothing of it takes the keys.
    @Test func theToastsFloatOverContentThatNeverMovesAndTakeOnlyTheirOwnClicks() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (bench, panel) = try await Self.bench(door, waits)
        bench.toasts.motion = Motion(reduced: false)
        func stands() -> [NSRect] {
            bench.layoutSubtreeIfNeeded()
            return [panel.frame, panel.list.frame]
        }
        func hit(_ x: Double, _ y: Double) -> NSView? {
            bench.hitTest(bench.superview?.convert(NSPoint(x: x, y: y), from: bench) ?? NSPoint(x: x, y: y))
        }
        let before = stands(), alone = try Self.laidOutByToastsAlone(in: bench)
        #expect(alone.isSubset(of: Self.toastsOwn), "toasts alone, shown, changed and gone with nothing else changing, laid out \(alone.subtracting(Self.toastsOwn).sorted())")
        let keys = bench.window?.firstResponder
        let paused = DropPause(door)
        panel.drop(files: [try Self.scratch("big.bin", [UInt8](repeating: 5, count: DropPause.unsent)).path], into: "")
        await waits.end(Self.quiet)
        try #require(await Support.until(10) { paused.reached && bench.said?.action == "Stop" }, "said: \(bench.said?.words ?? "nothing")")
        #expect(stands() == before, "the toast moved the content: \(stands()) from \(before)")
        let toast = try #require(bench.toasts.toasts.last), box = try Self.corner(bench), stop = toast.action
        #expect(Self.inTheCorner(box, of: bench.bounds) && panel.convert(panel.bounds, to: bench).intersects(box), "the toast stands at \(box) in the files at \(bench.bounds), the panel at \(panel.convert(panel.bounds, to: bench))")
        let order = bench.subviews, above = try #require(order.firstIndex(of: bench.toasts)), under = try #require(order.firstIndex(of: panel))
        #expect(above > under, "the toasts are under the files' content")
        let onStop = bench.convert(NSPoint(x: stop.bounds.midX, y: stop.bounds.midY), from: stop)
        #expect(hit(Double(onStop.x), Double(onStop.y))?.isDescendant(of: stop) == true, "a click on Stop reaches \(String(describing: hit(Double(onStop.x), Double(onStop.y))))")
        #expect(hit(Double(box.minX) + 20, Double(box.midY))?.isDescendant(of: toast) == true, "a click on the toast reaches what is under it")
        for (where_, x, y) in [("beside", Double(box.minX) - 4, Double(box.midY)), ("above", Double(box.midX), Double(box.minY) - 4), ("under", Double(box.midX), Double(box.maxY) + 4)] {
            #expect(hit(x, y)?.isDescendant(of: panel) == true, "a click \(where_) the toast reaches \(String(describing: hit(x, y)))")
        }
        #expect(!bench.toasts.acceptsFirstResponder && !toast.acceptsFirstResponder && bench.window?.firstResponder === keys, "the toast took the keys from \(String(describing: keys))")
        try Self.press("Stop", in: bench)
        paused.go()
        try #require(await Support.until(10) { bench.toasts.items.isEmpty && door.dropped.last == "cancel" }, "said: \(bench.said?.words ?? "nothing")")
        #expect(toast.superview === bench.toasts && hit(Double(box.midX), Double(box.midY))?.isDescendant(of: panel) == true, "a toast that is going still takes the click")
        bench.toasts.settle()
        #expect(stands() == before, "the toast going moved the content: \(stands()) from \(before)")
        #expect(bench.toasts.subviews.isEmpty && bench.window?.firstResponder === keys)
    }

    /// A drop of nothing that is there fails at once, and its failure stays said until closed: the
    /// toast that stays longest.
    static func failedDrop(in bench: FilesBench) async throws {
        bench.stage.dropsMade().add(DropRequest(project: "harbor", workspace: "dock", folder: FileName(Self.root), place: "dock", sources: ["/nowhere/gone-\(UUID()).txt"]))
        try #require(await Support.until(10) { bench.said?.state == .failed }, "said: \(bench.said?.words ?? "nothing")")
    }

    /// An open file and the tree under it stand whole under a toast, which stands in the files'
    /// corner over the file's foot, as they did before it and do after: neither is framed or laid
    /// out by it.
    @Test func anOpenFileAndTheTreeStandWholeUnderAToast() async throws {
        let (door, _, bench, panel, pane) = try await FilePaneTests.opened(Array("let tide = 1\n".utf8))
        bench.stage.slide?.finish()
        try #require(await Support.until(10) { pane.editor.isEditable }, "the file never came whole")
        bench.layoutSubtreeIfNeeded()
        let whole = pane.frame, beside = panel.frame
        try await Self.failedDrop(in: bench)
        let corner = try Self.corner(bench)
        #expect(pane.frame == whole && panel.frame == beside && Self.inTheCorner(corner, of: bench.bounds), "under a toast at \(corner) the file stands at \(pane.frame) of \(whole), the tree at \(panel.frame) of \(beside)")
        bench.closeToast()
        bench.toasts.settle()
        bench.layoutSubtreeIfNeeded()
        #expect(bench.toasts.items.isEmpty && pane.frame == whole && panel.frame == beside, "the toast going moved the file or the tree: \(pane.frame), \(panel.frame)")
        let alone = try Self.laidOutByToastsAlone(in: bench)
        #expect(alone.isSubset(of: Self.toastsOwn), "over an open file toasts alone, shown, changed and gone with nothing else changing, laid out \(alone.subtracting(Self.toastsOwn).sorted())")
        #expect(pane.frame == whole && panel.frame == beside)
        bench.toggleFiles(nil)
        try await Self.failedDrop(in: bench)
        let closed = try Self.corner(bench)
        #expect(Self.inTheCorner(closed, of: bench.bounds), "with the files toggled the toast stands at \(closed) in \(bench.bounds)")
        _ = door
    }

    /// Until `holds`, asked as the files' jobs change: the wait is the model's own word that
    /// something changed, so it ends with the change and no time is counted. A test cancelled
    /// meanwhile, by its limit, stops waiting and fails naming the `change` that never came.
    static func jobs(of bench: FilesBench, until change: String, _ holds: @escaping @MainActor () -> Bool) async throws {
        let drops = try #require(bench.stage.drops), shown = drops.onChange, came = Gate()
        defer { drops.onChange = shown }
        drops.onChange = {
            shown()
            if holds() { came.open() }
        }
        if !holds() { await came.wait() }
        try #require(holds(), "\(change) never came: the toasts say \(bench.toastsSaid)")
    }

    /// Each wait here is for the model's own change, so the minute is no part of what is
    /// proven: it only names this test, where a change that never comes fails it. Stop is pressed
    /// once the door holds part of the drop, so it ends a drop that streams.
    @Test(.timeLimit(.minutes(1))) func tryAgainCloseAndStopInAToastDoWhatTheySay() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (bench, panel) = try await Self.bench(door, waits)
        let file = try Self.scratch("notes.txt", [1, 2, 3])
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let refusal = Toast.Says(.failed, words: "The workspace's disk has no room for this drop. Nothing was added.", action: "Try again")
        door.refuseNextDrop(.noSpace, saying: refusal.words)
        panel.drop(files: [file.path], into: "")
        await waits.end(Self.quiet)
        try await Self.jobs(of: bench, until: "the refusal") { bench.said == refusal }
        let first = try #require(bench.toasts.items.last?.id)
        door.refuseNextDrop(.noSpace, saying: refusal.words)
        try Self.press("Try again", in: bench)
        #expect(bench.toasts.items.isEmpty, "the failure sent again is still said: \(bench.toastsSaid)")
        await waits.end(Self.quiet)
        try await Self.jobs(of: bench, until: "the refusal of the drop sent again") { bench.said == refusal }
        #expect(bench.toasts.items.map(\.id) == [first + 1] && door.dropped.count { $0 == "begin" } == 2, "sent again it is not a new job: \(bench.toasts.items), door \(door.dropped)")
        try Self.press("Close", in: bench)
        #expect(bench.toasts.items.isEmpty && door.file(Self.root + "/notes.txt") == nil)
        let paused = DropPause(door)
        panel.drop(files: [try Self.scratch("big.bin", [UInt8](repeating: 9, count: DropPause.unsent)).path], into: "")
        await waits.end(Self.quiet)
        try await Self.jobs(of: bench, until: "Stop") { bench.said?.action == "Stop" }
        try #require(await Support.until(10) { paused.reached }, "the door never held any of the drop: \(bench.toastsSaid)")
        try Self.press("Stop", in: bench)
        paused.go()
        try await Self.jobs(of: bench, until: "the stopped drop's end") { bench.toasts.items.isEmpty }
        await door.heard("cancel")
        #expect(door.dropped.last == "cancel" && door.file(Self.root + "/big.bin") == nil, "Stop did not reach the door: \(door.dropped.suffix(3))")
    }

    @Test func aFileDownloadedFromItsRowIsSaidAtTheFootWithShowInFinder() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (bench, panel) = try await Self.bench(door, waits)
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-down-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var shown: [[String]] = []
        bench.downloadsFolder = folder.path
        bench.showInFinder = { shown.append($0) }
        door.setFile(Self.root + "/notes.md", Array("notes".utf8))
        let notes = FileName(Self.root + "/notes.md"), docs = FileName(Self.root + "/docs")
        try #require(await Support.until(10) { panel.tree.rows.contains { $0.path == notes } }, "the row never came")
        #expect(panel.rowActions(notes).map(\.title) == ["New file", "New folder", "Rename", "Reveal in terminal", "Download", "Delete", "Up one level"])
        let download = try #require(panel.rowActions(notes).first { $0.title == "Download" })
        #expect(download.enabled() && download.named?() == "Download" && download.key == "s" && download.modifiers == [.shift, .command])
        #expect(panel.rowActions(docs).first { $0.title == "Download" }?.enabled() == false, "a folder's Download is offered before folders download")
        download.run()
        let done = Toast.Says(.done, words: "Downloaded notes.md", detail: "to \(folder.lastPathComponent)", action: "Show in Finder")
        try #require(await Support.until(10) { bench.said == done }, "said: \(bench.said?.words ?? "nothing")")
        #expect(try String(contentsOf: folder.appending(path: "notes.md"), encoding: .utf8) == "notes")
        try Self.press("Show in Finder", in: bench)
        #expect(shown == [[folder.appending(path: "notes.md").path]])
        await waits.end(Self.said)
        #expect(await Support.until { bench.toasts.items.isEmpty }, "the toast stayed: \(bench.said?.words ?? "")")
        door.beforeRead { _ in door.dropFiles() }
        download.run()
        let lost = Toast.Says(.failed, words: "Lost dock while downloading.", action: "Try again")
        try #require(await Support.until(10) { bench.said?.action == "Try again" }, "said: \(bench.said?.words ?? "nothing")")
        #expect(bench.said?.words.hasPrefix("Lost ") == true && bench.said?.state == lost.state)
        door.beforeRead(nil)
        try Self.press("Try again", in: bench)
        try #require(await Support.until(10) { bench.said?.words == "Downloaded notes 2.md" && bench.said?.detail == "to \(folder.lastPathComponent)" }, "said: \(bench.said?.words ?? "nothing")")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["notes 2.md", "notes.md"])
    }

    /// The File menu's Download goes to whoever holds the keys: the open file while its pane does,
    /// the tree's chosen row while the tree does, dimmed there with no row chosen.
    @Test func theFileMenusDownloadActsOnTheOpenFileOrTheTreesChosenRowByWhoHoldsTheKeys() async throws {
        let (door, _, bench, panel, pane) = try await FilePaneTests.opened(Array("let tide = 1\n".utf8))
        let shell = try Support.shell(.light)
        var asked: [[FileName]] = []
        panel.onDownload = { asked.append($0) }
        let item = NSMenuItem(title: "Download", action: #selector(FilesPanel.downloadFiles(_:)), keyEquivalent: "S")
        try #require(bench.window?.makeFirstResponder(pane.editor) == true)
        #expect(pane.validateMenuItem(item) && item.title == "Download" && !panel.validateMenuItem(item), "the tree answers while the file holds the keys")
        #expect(pane.editor.tryToPerform(#selector(FilePane.downloadFiles(_:)), with: nil))
        #expect(asked == [[pane.path]])
        try #require(bench.window?.makeFirstResponder(panel.list) == true)
        panel.list.choose(pane.path.key)
        #expect(panel.validateMenuItem(item) && item.title == "Download")
        panel.downloadFiles(nil)
        #expect(asked == [[pane.path], [pane.path]])
        panel.list.choose(nil)
        #expect(!panel.validateMenuItem(item), "Download is offered with no row chosen")
        item.title = "Download 3 Items"
        #expect(!shell.validateMenuItem(item) && item.title == "Download", "with the keys elsewhere the item kept what it last said: \(item.title)")
        _ = door
    }

    /// The app quits with a download under way in the open thread's Files: it is stopped as the app goes, nothing of it is
    /// placed, and the Files' drops are ended (which removes every temporary file: `DropsTests`).
    @Test func quittingMidDownloadStopsItAndPlacesNothing() async throws {
        let (shell, _, _) = try ChannelsViewTests.shell()
        shell.flow.show(AccountModelTests.someone)
        shell.showWork()
        let (bench, door, _, files) = try await ThreadFilesTests.opened(view: shell.channels)
        let stage = try #require(files.stage), panel = try #require(stage.panel)
        try FileManager.default.createDirectory(at: ThreadFilesTests.downloads, withIntermediateDirectories: true)
        let name = "notes-\(UUID().uuidString.prefix(8)).md", notes = FileName(Self.root + "/" + name), goOn = DispatchSemaphore(value: 0), asked = Mutex(false)
        door.setFile(notes.shown, Array("notes".utf8))
        door.setFolder(Self.root, [FilesPanelTests.file("README.md"), FilesPanelTests.file(name)])
        door.beforeRead { _ in
            asked.withLock { $0 = true }
            goOn.wait()
        }
        try #require(await Support.until(10) { panel.tree.rows.contains { $0.path == notes } }, "the row never came")
        panel.rowActions(notes).first { $0.title == "Download" }?.run()
        ThreadFilesTests.answer(try await bench.asked(ThreadFilesTests.ticket), at: door)
        try #require(await Support.until(10) { asked.withLock { $0 } }, "the download never asked for its bytes")
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(stage.drops == nil)
        goOn.signal()
        try #require(await Support.until(10) { door.filesConnections <= 1 }, "the download's connection stayed open")
        let placed = (try? FileManager.default.contentsOfDirectory(atPath: ThreadFilesTests.downloads.path)) ?? []
        #expect(!placed.contains { $0.hasPrefix(String(name.dropLast(3))) }, "the download was placed: \(placed)")
    }

    /// The strip is the files': it stays, where it stood, with the files hidden and across a change of look; the files ended,
    /// their drop ends.
    @Test func theStripStaysWithTheFilesAndFilesEndedEndTheirDrop() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (bench, panel) = try await Self.bench(door, waits)
        let paused = DropPause(door)
        panel.drop(files: [try Self.scratch("big.bin", [UInt8](repeating: 5, count: DropPause.unsent)).path], into: "")
        await waits.end(Self.quiet)
        try #require(await Support.until(10) { paused.reached && bench.said?.action == "Stop" })
        let corner = try Self.corner(bench), toast = try #require(bench.toasts.toasts.last)
        bench.toggleFiles(nil)
        let closed = try Self.corner(bench)
        #expect(bench.toasts.toasts == [toast] && closed == corner, "the toast went or moved with the files: \(closed) from \(corner)")
        bench.look = .dark
        let dark = try Self.corner(bench)
        #expect(bench.toasts.look == .dark && toast.look == .dark && bench.toasts.toasts == [toast] && dark == corner, "a change of look lost the toast")
        bench.stage.end()
        #expect(bench.stage.drops == nil)
        paused.go()
        #expect(await Support.until(10) { door.dropped.last == "cancel" }, "the ended files' drop ran on: \(door.dropped.suffix(3))")
    }
}
