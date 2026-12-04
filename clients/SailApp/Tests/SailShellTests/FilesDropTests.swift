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
/// played runner door, the strip floating over the tab's foot while a drop runs, once it landed,
/// when it was refused, with the files panel closed and across a change of look, on a tab selected
/// again, and a tab that closes. A drop stopped mid-way is of `DropPause.unsent` bytes, so its end is not written when it is stopped.
@MainActor @Suite(.serialized) struct FilesDropTests {
    static let root = FilesPanelTests.root
    static let quiet = Duration.seconds(Look.Timing.dropQuiet), said = Duration.seconds(Look.Timing.dropSaid)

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

    @Test func aDropGoesIntoTheFolderRowAFilesFolderOrTheRootAndTheTreeGuessesNothing() throws {
        let played = try Self.played(), panel = played.panel, asked = Asked(panel)
        let docs = Self.root + "/docs", sources = ["/Users/me/report.pdf", "/Users/me/shots"]
        for over in [docs, docs + "/inner.md", Self.root + "/a.ts", nil] {
            panel.drop(files: sources, into: try #require(panel.landing(over)))
        }
        #expect(asked.requests.map(\.folder) == [FileName(docs), FileName(docs), FileName(Self.root), FileName(Self.root)])
        #expect(asked.requests.map(\.place) == ["docs", "docs", "dock", "dock"])
        #expect(asked.requests.allSatisfy { $0.project == "harbor" && $0.workspace == "dock" && $0.sources == sources })
        #expect(panel.tree.rows.map(\.name) == ["docs", "inner.md", "a.ts"] && played.changes.isEmpty && panel.question == nil, "the tree guessed: \(panel.tree.rows.map(\.name))")
    }

    @Test func aNameAlreadyThereIsAskedOnceForAllAndStopSendsNothing() async throws {
        let played = try Self.played(beside: [FilesPanelTests.file("report.pdf"), FilesPanelTests.folder("shots")]), panel = played.panel, asked = Asked(panel)
        panel.drop(files: ["/Users/me/report.pdf", "/Users/me/new.txt"], into: "")
        let one = try #require(panel.question)
        #expect(one.title.stringValue == "report.pdf is already in dock." && one.body.stringValue == "Keep Both adds it under a new name.")
        #expect(one.confirm.title == "Keep Both" && one.confirm.kind == .primary && one.confirm.isDefault && one.cancel.title == "Stop", "the default is not Keep Both")
        #expect(asked.requests.isEmpty, "sent before the answer")
        panel.drop(files: ["/Users/me/other.txt"], into: "")
        #expect(panel.question === one && asked.requests.isEmpty, "a second drop went past the question")
        one.cancel.performClick(nil)
        #expect(await RunnerTabTests.until { panel.question == nil } && asked.requests.isEmpty, "Stop sent the drop")
        let sources = ["/Users/me/report.pdf", "/Users/me/shots", "/Users/me/new.txt"]
        panel.drop(files: sources, into: "")
        let several = try #require(panel.question)
        #expect(several.title.stringValue == "2 items are already in dock." && several.body.stringValue == "Keep Both adds them under new names.")
        several.confirm.performClick(nil)
        #expect(await RunnerTabTests.until { asked.requests.count == 1 } && panel.question == nil)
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
        #expect(await RunnerTabTests.until { asked.requests.count == 1 } && asked.requests.first?.sources == ["/Users/me/report.pdf"])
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
        #expect(panel.takesFiles && panel.list.registeredDraggedTypes.contains(.fileURL))
    }

    @Test func aWorkspaceOfThisMacTakesNoFilesYet() throws {
        let local = LocalWorkspace(path: NSTemporaryDirectory(), name: "ws", shownPath: "~/ws", isHome: false, presence: .found)
        let panel = FilesPanel(local: local, home: NSHomeDirectory(), look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        let asked = Asked(panel), files = Self.board([NSURL(fileURLWithPath: "/Users/me/shot.png")])
        panel.pasteboard = { files }
        #expect(!panel.takesFiles && panel.list.registeredDraggedTypes.contains(.fileURL), "a panel of this Mac's takes files, or never hears of a drag of them")
        panel.paste(nil)
        panel.list.moves?.refused()
        #expect(asked.requests.isEmpty && panel.refused == FilesPanel.onThisMac, "said: \(panel.refused ?? "nothing")")
    }

    /// A workspace on this Mac has its files here: its rows offer Show in Finder, folders too, and
    /// never Download.
    @Test func aWorkspaceOfThisMacShowsItsFilesInFinder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-here-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let local = LocalWorkspace(path: folder.path, name: "ws", shownPath: "~/ws", isHome: false, presence: .found)
        let panel = FilesPanel(local: local, home: NSHomeDirectory(), look: .light, mono: try LabelFont(directory: LookTests.fonts), titleFont: try TitleFont(directory: LookTests.fonts))
        var shown: [[String]] = [], asked: [[FileName]] = []
        panel.onShowInFinder = { shown.append($0) }
        panel.onDownload = { asked.append($0) }
        let path = FileName(folder.path + "/docs"), actions = panel.rowActions(path)
        #expect(!actions.contains { $0.title == "Download" })
        let show = try #require(actions.first { $0.title == "Show in Finder" })
        #expect(show.enabled() && show.key.isEmpty && show.named == nil)
        show.run()
        #expect(shown == [[folder.path + "/docs"]] && asked.isEmpty)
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

    /// A shell on `door` with its files panel open on a root holding docs, and the waits of its
    /// tabs' drops held.
    static func bench(_ door: FakeRunnerDoor, _ waits: HeldWaits) async throws -> (ShellApp, WorkbenchView, FilesPanel) {
        door.setFolder(Self.root, [FilesPanelTests.folder("docs")])
        door.setFolder(Self.root + "/docs", [])
        let (shell, bench) = try FilesPanelTests.shell(door)
        bench.dropWait = { await waits.sleep($0) }
        bench.toggleFiles(nil)
        let panel = try #require(FilesPanelTests.panel(bench))
        try #require(await RunnerTabTests.until(10) { panel.list.numberOfRows == 1 }, "the tree never came: \(panel.shownLine?.words ?? "no line")")
        return (shell, bench, panel)
    }

    static func scratch(_ name: String, _ bytes: [UInt8]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-drop-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try Data(bytes).write(to: file)
        return file
    }

    @Test func aDropIsSaidAtTheTabsFootUntilItsRowsArriveThroughTheWatch() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, panel) = try await Self.bench(door, waits)
        let tab = try #require(bench.model.selectedTab), view = try #require(bench.tabViews[tab.id]), whole = view.frame
        let file = try Self.scratch("big.bin", [UInt8](repeating: 7, count: 600 << 10))
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let paused = DropPause(door), docs = Self.root + "/docs"
        panel.drop(files: [file.path], into: docs)
        #expect(bench.status.line == nil && view.frame == whole, "the strip shows before a drop has run 300 ms")
        await waits.end(Self.quiet)
        try #require(await RunnerTabTests.until(10) { paused.reached && bench.status.line?.words.hasPrefix("Copying 1 of") == true }, "said: \(bench.status.line?.words ?? "nothing")")
        #expect(bench.status.line == StatusStrip.Line(words: "Copying 1 of 1 to docs · 0 bytes of 600 KB", progress: 0, action: "Stop"))
        let foot = NSRect(x: 0, y: Double(whole.maxY) - StatusStrip.height, width: Double(whole.width), height: StatusStrip.height)
        #expect(!bench.status.isHidden && bench.status.frame == foot && view.frame == whole, "strip \(bench.status.frame), tab \(view.frame) of \(whole)")
        #expect(panel.frame.maxY <= view.bounds.maxY && panel.tree.rows.map(\.name) == ["docs"], "a row was shown while its bytes stream: \(panel.tree.rows.map(\.name))")
        paused.go()
        try #require(await RunnerTabTests.until(10) { bench.status.line == StatusStrip.Line(words: "Copied 1 item to docs") }, "said: \(bench.status.line?.words ?? "nothing")")
        let landed = FileName(docs + "/big.bin")
        try #require(await RunnerTabTests.until(10) { panel.tree.rows.contains { $0.path == landed } }, "the row never arrived: \(panel.tree.rows.map(\.name))")
        #expect(!panel.shownNew.contains(landed) && door.file(docs + "/big.bin")?.count == 600 << 10)
        await waits.end(Self.said)
        #expect(await RunnerTabTests.until { bench.status.line == nil } && view.frame == whole, "the strip stayed: \(bench.status.line?.words ?? "")")
        _ = shell
    }

    /// The kinds of view laid out since `before`.
    static func laidOut(since before: [ObjectIdentifier: (kind: NSView.Type, passes: Int)]) -> Set<String> {
        Set(LayoutPasses.ran.filter { $0.value.passes > (before[$0.key]?.passes ?? 0) }.map { "\($0.value.kind)" })
    }

    /// The strip's own views: all that is laid out as it comes, changes and goes.
    static let stripsOwn: Set<String> = ["StatusStrip", "ShadowView", "ProgressLine", "SailButton"]

    /// The kinds laid out by the strip alone: a refusal said and closed with nothing else changing,
    /// in one turn of the main thread, the window laid out whole before, between and after. A drop
    /// that runs also changes what is under the strip (a file lands and the tree lists it, a file
    /// opens and its tabs are laid out), at a moment the machine chooses, so its passes cannot say
    /// which change laid a view out; here only the strip changes.
    static func laidOutByTheStripAlone(in bench: WorkbenchView) throws -> Set<String> {
        let tab = try #require(bench.model.selectedTab)
        func settle() {
            bench.window?.layoutIfNeeded()
            bench.layoutSubtreeIfNeeded()
        }
        try #require(bench.status.line == nil, "the strip already says \(bench.status.line?.words ?? "")")
        settle()
        let passes = LayoutPasses.ran
        bench.drops(of: tab.id).refuse("No room.")
        settle()
        try #require(bench.status.line?.closes == true && !bench.status.isHidden, "the refusal was not said")
        bench.dropClosed()
        bench.status.settle()
        settle()
        try #require(bench.status.line == nil && bench.status.isHidden, "the strip did not go")
        return laidOut(since: passes)
    }

    /// The strip floats: the tab, its terminal, the terminal's grid and the files panel stand as
    /// they did before a drop is said, while it is and once it is not, none of them laid out by it,
    /// so nothing under it moves and a program in the terminal is never resized by a drop. It
    /// comes and goes fading with its shadow. A click on it is its own, a click above it the
    /// content's.
    @Test func theStripFloatsOverContentThatNeverMovesAndTakesOnlyItsOwnClicks() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, panel) = try await Self.bench(door, waits)
        let tab = try #require(bench.model.selectedTab), view = try #require(bench.tabViews[tab.id]), pane = try #require(bench.panes[tab.focused])
        let motion = Motion.shared, was = motion.reduced
        motion.reduced = false
        defer { motion.reduced = was }
        func stands() -> [NSRect] {
            bench.layoutSubtreeIfNeeded()
            return [view.frame, pane.frame, pane.terminal.frame, panel.frame, panel.list.frame]
        }
        func hit(_ x: Double, _ y: Double) -> NSView? {
            bench.hitTest(bench.superview?.convert(NSPoint(x: x, y: y), from: bench) ?? NSPoint(x: x, y: y))
        }
        let before = stands(), grid = pane.terminal.grid, alone = try Self.laidOutByTheStripAlone(in: bench)
        #expect(alone.isSubset(of: Self.stripsOwn), "the strip alone, said and closed with nothing else changing, laid out \(alone.subtracting(Self.stripsOwn).sorted())")
        let paused = DropPause(door)
        panel.drop(files: [try Self.scratch("big.bin", [UInt8](repeating: 5, count: DropPause.unsent)).path], into: "")
        await waits.end(Self.quiet)
        try #require(await RunnerTabTests.until(10) { paused.reached && bench.status.line?.action == "Stop" }, "said: \(bench.status.line?.words ?? "nothing")")
        #expect(stands() == before && pane.terminal.grid == grid, "the strip moved the content: \(stands()) from \(before), grid \(String(describing: pane.terminal.grid)) from \(String(describing: grid))")
        #expect(bench.status.layer?.frame == bench.status.frame, "the strip's layer does not stand where the strip does, so its rise is not from its foot")
        let strip = bench.status.frame, stop = bench.status.action
        #expect(strip == NSRect(x: view.frame.minX, y: view.frame.maxY - StatusStrip.height, width: view.frame.width, height: StatusStrip.height), "the strip stands at \(strip) over \(view.frame)")
        let order = bench.subviews, above = try #require(order.firstIndex(of: bench.status)), under = try #require(order.firstIndex(of: view))
        #expect(above > under, "the strip is under the tab's content")
        let shadow = bench.status.raised
        #expect(order.firstIndex(of: shadow) == above - 1 && shadow.frame == strip && !shadow.isHidden && shadow.depth == .raised, "the strip casts no raised shadow")
        let onStop = bench.convert(NSPoint(x: stop.bounds.midX, y: stop.bounds.midY), from: stop)
        let overTerminal = Double(bench.convert(NSPoint(x: pane.bounds.midX, y: 0), from: pane).x), overPanel = Double(bench.convert(NSPoint(x: panel.bounds.midX, y: 0), from: panel).x)
        #expect(hit(Double(onStop.x), Double(onStop.y))?.isDescendant(of: stop) == true, "a click on Stop reaches \(String(describing: hit(Double(onStop.x), Double(onStop.y))))")
        #expect(hit(overTerminal, Double(strip.midY)) === bench.status && hit(overPanel, Double(strip.midY)) === bench.status, "a click on the strip reaches what is under it")
        #expect(hit(overTerminal, Double(strip.minY) - 2)?.isDescendant(of: pane) == true, "a click above the strip reaches \(String(describing: hit(overTerminal, Double(strip.minY) - 2)))")
        stop.performClick(nil)
        paused.go()
        try #require(await RunnerTabTests.until(10) { bench.status.line == nil && door.dropped.last == "cancel" }, "said: \(bench.status.line?.words ?? "nothing")")
        bench.status.settle()
        #expect(stands() == before && pane.terminal.grid == grid, "the strip going moved the content: \(stands()) from \(before)")
        #expect(bench.status.line == nil && hit(overTerminal, Double(strip.midY))?.isDescendant(of: pane) == true && shadow.isHidden, "a strip that went still takes clicks, or left its shadow")
        _ = shell
    }

    /// A drop of nothing that is there fails at once, and its failure stays said until closed: the
    /// strip that covers most, for longest.
    static func failedDrop(in bench: WorkbenchView) async throws -> (strip: NSRect, foot: Double) {
        let tab = try #require(bench.model.selectedTab), view = try #require(bench.tabViews[tab.id])
        bench.drops(of: tab.id).add(DropRequest(project: "harbor", workspace: "dock", folder: FileName(Self.root), place: "dock", sources: ["/nowhere/gone-\(UUID()).txt"]))
        try #require(await RunnerTabTests.until(10) { bench.status.line?.closes == true }, "said: \(bench.status.line?.words ?? "nothing")")
        bench.layoutSubtreeIfNeeded()
        return (bench.status.frame, Double(view.convert(bench.status.frame, from: bench).minY))
    }

    /// An open file and the tree beside it stand whole under the strip, at the tab's foot, as
    /// they did before it and do after: neither is framed or laid out by it.
    @Test func anOpenFileAndTheTreeStandWholeUnderTheStrip() async throws {
        let (door, shell, bench, panel, pane) = try await FilePaneTests.opened(Array("let tide = 1\n".utf8))
        let view = try #require(bench.model.selectedTab.flatMap { bench.tabViews[$0.id] })
        view.fileSlide?.finish()
        try #require(await RunnerTabTests.until(10) { pane.editor.isEditable }, "the file never came whole")
        bench.layoutSubtreeIfNeeded()
        let whole = pane.frame, beside = panel.frame
        let (strip, foot) = try await Self.failedDrop(in: bench)
        #expect(pane.frame == whole && panel.frame == beside && foot + StatusStrip.height == Double(view.bounds.maxY), "under a strip at \(strip) the file stands at \(pane.frame) of \(whole), the tree at \(panel.frame) of \(beside)")
        bench.dropClosed()
        bench.status.settle()
        bench.layoutSubtreeIfNeeded()
        #expect(bench.status.line == nil && pane.frame == whole && panel.frame == beside, "the strip going moved the file or the tree: \(pane.frame), \(panel.frame)")
        let alone = try Self.laidOutByTheStripAlone(in: bench)
        #expect(alone.isSubset(of: Self.stripsOwn), "over an open file the strip alone, said and closed with nothing else changing, laid out \(alone.subtracting(Self.stripsOwn).sorted())")
        #expect(pane.frame == whole && panel.frame == beside)
        _ = (door, shell)
    }

    /// A drop that fails while another tab is selected is said by neither tab's strip until its own
    /// tab is selected again: then it is there, with what it offers.
    @Test func aFailureWaitsOnItsTabUntilTheTabIsSelectedAgain() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, panel) = try await Self.bench(door, waits)
        let first = try #require(bench.model.selectedTab)
        let file = try Self.scratch("notes.txt", [1, 2, 3])
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let refusal = StatusStrip.Line(words: "The workspace's disk has no room for this drop. Nothing was added.", wrong: true, action: "Try Again", closes: true)
        door.refuseNextDrop(.noSpace, saying: refusal.words)
        panel.drop(files: [file.path], into: "")
        let id = bench.model.newTab(session: "uday-dock-2", place: .workspace(project: "harbor", name: "dock"))
        bench.makeView(try #require(bench.model.panes[id]), start: .attach, points: 15)
        bench.apply()
        #expect(bench.model.selectedTab?.id != first.id && bench.tabDrops[first.id]?.said == nil)
        try #require(await RunnerTabTests.until(10) { bench.tabDrops[first.id]?.said?.kind == .failed(again: true) }, "the drop never failed: \(door.dropped)")
        #expect(bench.status.line == nil, "another tab says this tab's failure: \(bench.status.line?.words ?? "")")
        bench.model.select(first.id)
        bench.apply()
        #expect(!bench.status.isHidden && bench.status.line == refusal, "the failure was gone when its tab came back: \(bench.status.line?.words ?? "nothing")")
        _ = shell
    }

    @Test func tryAgainCloseAndStopInTheStripDoWhatTheySay() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, panel) = try await Self.bench(door, waits)
        let file = try Self.scratch("notes.txt", [1, 2, 3])
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let refusal = StatusStrip.Line(words: "The workspace's disk has no room for this drop. Nothing was added.", wrong: true, action: "Try Again", closes: true)
        door.refuseNextDrop(.noSpace, saying: refusal.words)
        panel.drop(files: [file.path], into: "")
        await waits.end(Self.quiet)
        try #require(await RunnerTabTests.until(10) { bench.status.line == refusal }, "said: \(bench.status.line?.words ?? "nothing")")
        door.refuseNextDrop(.noSpace, saying: refusal.words)
        bench.status.action.performClick(nil)
        await waits.end(Self.quiet)
        try #require(await RunnerTabTests.until(10) { door.dropped.count { $0 == "begin" } == 2 && bench.status.line == refusal })
        bench.status.close.performClick(nil)
        #expect(bench.status.line == nil && door.file(Self.root + "/notes.txt") == nil)
        panel.drop(files: [file.path], into: "")
        try #require(await RunnerTabTests.until(10) { door.file(Self.root + "/notes.txt") == [1, 2, 3] && panel.tree.rows.contains { $0.name == "notes.txt" } })
        let paused = DropPause(door)
        panel.drop(files: [try Self.scratch("big.bin", [UInt8](repeating: 9, count: DropPause.unsent)).path], into: "")
        await waits.end(Self.quiet)
        await waits.end(Self.quiet)
        try #require(await RunnerTabTests.until(10) { paused.reached && bench.status.line?.action == "Stop" })
        bench.status.action.performClick(nil)
        paused.go()
        try #require(await RunnerTabTests.until(10) { bench.status.line == nil && door.dropped.last == "cancel" }, "said: \(bench.status.line?.words ?? "nothing"), door: \(door.dropped.suffix(3))")
        #expect(door.file(Self.root + "/big.bin") == nil && door.dropsHeld == 0)
        _ = shell
    }

    /// Download on a file's row brings it to the Downloads folder: nothing is said while it is
    /// quick, then where it is, with Show in Finder, for a few seconds. A folder's Download is
    /// dimmed, the File menu's item does what the row's does, and a failure offers Try Again.
    @Test func aFileDownloadedFromItsRowIsSaidAtTheFootWithShowInFinder() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, panel) = try await Self.bench(door, waits)
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-down-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var shown: [[String]] = []
        bench.downloadsFolder = folder.path
        bench.showInFinder = { shown.append($0) }
        door.setFile(Self.root + "/notes.md", Array("notes".utf8))
        let notes = FileName(Self.root + "/notes.md"), docs = FileName(Self.root + "/docs")
        try #require(await RunnerTabTests.until(10) { panel.tree.rows.contains { $0.path == notes } }, "the row never came")
        #expect(panel.rowActions(notes).map(\.title) == ["New File", "New Folder", "Rename", "Reveal in Terminal", "Download", "Delete"])
        let download = try #require(panel.rowActions(notes).first { $0.title == "Download" })
        #expect(download.enabled() && download.named?() == "Download" && download.key == "s" && download.modifiers == [.shift, .command])
        #expect(panel.rowActions(docs).first { $0.title == "Download" }?.enabled() == false, "a folder's Download is offered before folders download")
        download.run()
        let done = StatusStrip.Line(words: "Downloaded notes.md to \(folder.lastPathComponent)", action: "Show in Finder")
        try #require(await RunnerTabTests.until(10) { bench.status.line == done }, "said: \(bench.status.line?.words ?? "nothing")")
        #expect(try String(contentsOf: folder.appending(path: "notes.md"), encoding: .utf8) == "notes")
        bench.status.action.sendAction(bench.status.action.action, to: bench.status.action.target)
        #expect(shown == [[folder.appending(path: "notes.md").path]])
        await waits.end(Self.said)
        #expect(await RunnerTabTests.until { bench.status.line == nil }, "the strip stayed: \(bench.status.line?.words ?? "")")
        door.beforeRead { _ in door.dropFiles() }
        download.run()
        let lost = StatusStrip.Line(words: "Lost dock while downloading.", wrong: true, action: "Try Again", closes: true)
        try #require(await RunnerTabTests.until(10) { bench.status.line?.action == "Try Again" }, "said: \(bench.status.line?.words ?? "nothing")")
        #expect(bench.status.line?.words.hasPrefix("Lost ") == true && bench.status.line?.wrong == lost.wrong && bench.status.line?.closes == lost.closes)
        door.beforeRead(nil)
        bench.status.action.sendAction(bench.status.action.action, to: bench.status.action.target)
        try #require(await RunnerTabTests.until(10) { bench.status.line?.words == "Downloaded notes 2.md to \(folder.lastPathComponent)" }, "said: \(bench.status.line?.words ?? "nothing")")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["notes 2.md", "notes.md"])
        _ = shell
    }

    /// The File menu's Download goes to whoever holds the keys: the open file while its pane does,
    /// the tree's chosen row while the tree does, dimmed there with no row chosen.
    @Test func theFileMenusDownloadActsOnTheOpenFileOrTheTreesChosenRowByWhoHoldsTheKeys() async throws {
        let (door, shell, bench, panel, pane) = try await FilePaneTests.opened(Array("let tide = 1\n".utf8))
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
        #expect(!shell.validateMenuItem(item) && item.title == "Download", "with the keys in a terminal the item kept what it last said: \(item.title)")
        _ = door
    }

    /// The app quits with a download under way: it is stopped as the app goes, nothing of it is
    /// placed, and the tab's drops are ended (which removes every temporary file: `DropsTests`).
    @Test func quittingMidDownloadStopsItAndPlacesNothing() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, panel) = try await Self.bench(door, waits)
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-down-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        bench.downloadsFolder = folder.path
        door.setFile(Self.root + "/notes.md", Array("notes".utf8))
        let notes = FileName(Self.root + "/notes.md"), goOn = DispatchSemaphore(value: 0), asked = Mutex(false)
        door.beforeRead { _ in
            asked.withLock { $0 = true }
            goOn.wait()
        }
        try #require(await RunnerTabTests.until(10) { panel.tree.rows.contains { $0.path == notes } }, "the row never came")
        panel.rowActions(notes).first { $0.title == "Download" }?.run()
        try #require(await RunnerTabTests.until(10) { asked.withLock { $0 } }, "the download never asked for its bytes")
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(bench.tabDrops.isEmpty)
        goOn.signal()
        try #require(await RunnerTabTests.until(10) { door.filesConnections <= 1 }, "the download's connection stayed open")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func theStripIsItsOwnTabsAndAClosedTabsDropEnds() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, panel) = try await Self.bench(door, waits)
        let first = try #require(bench.model.selectedTab), pane = first.focused
        let paused = DropPause(door)
        panel.drop(files: [try Self.scratch("big.bin", [UInt8](repeating: 5, count: DropPause.unsent)).path], into: "")
        await waits.end(Self.quiet)
        try #require(await RunnerTabTests.until(10) { paused.reached && !bench.status.isHidden })
        let foot = bench.status.frame
        bench.toggleFiles(nil)
        #expect(!bench.status.isHidden && bench.status.frame == foot, "the strip went with the files panel")
        bench.look = .dark
        #expect(bench.status.look == .dark && bench.status.line?.action == "Stop" && bench.status.frame == foot, "a change of look lost the strip")
        bench.look = .light
        let id = bench.model.newTab(session: "uday-dock-2", place: .workspace(project: "harbor", name: "dock"))
        bench.makeView(try #require(bench.model.panes[id]), start: .attach, points: 15)
        bench.apply()
        let second = try #require(bench.model.selectedTab)
        #expect(second.id != first.id && bench.status.line == nil && bench.tabViews[second.id]?.frame.height == bench.room.height, "another tab shows this tab's drop")
        bench.model.select(first.id)
        bench.apply()
        #expect(bench.status.line?.action == "Stop")
        bench.model.close(pane)
        bench.apply()
        #expect(bench.tabDrops[first.id] == nil && bench.status.line == nil)
        paused.go()
        #expect(await RunnerTabTests.until(10) { door.dropped.last == "cancel" }, "the closed tab's drop ran on: \(door.dropped.suffix(3))")
        _ = shell
    }
}
