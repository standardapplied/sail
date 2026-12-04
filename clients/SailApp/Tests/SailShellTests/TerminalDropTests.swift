import AppKit
import Foundation
@testable import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// Files, folders and images dropped on a runner's terminal or pasted into it, through a played
/// runner door: what lands in the session's drops folder, what reaches the session's keyboard and
/// when, what the tab's strip says, and what is refused with nothing sent; then a terminal of this
/// Mac, which is sent nothing.
@MainActor @Suite(.serialized) struct TerminalDropTests {
    static let session = "uday-dock-1", folder = "/home/dev/.sail/drops/uday-dock-1"

    /// A shell on `door` whose tab holds one terminal, attached and holding the keyboard, the waits
    /// of its tab's drops held.
    static func bench(_ door: FakeRunnerDoor, _ waits: HeldWaits) async throws -> (ShellApp, WorkbenchView, TerminalPane) {
        door.hold(Self.session)
        let (shell, bench) = try FilesPanelTests.shell(door)
        bench.dropWait = { await waits.sleep($0) }
        let pane = try #require(bench.model.selectedTab.flatMap { bench.panes[$0.focused] })
        try #require(await RunnerTabTests.until(10) { door.attached(Self.session) && pane.attachedOnce }, "the terminal never attached")
        return (shell, bench, pane)
    }

    static func typed(_ door: FakeRunnerDoor) -> String {
        String(decoding: door.typed(into: Self.session), as: UTF8.self)
    }

    static func files(_ paths: [String]) -> NSPasteboard {
        FilesDropTests.board(paths.map { URL(filePath: $0) as NSURL })
    }

    /// A pasteboard listing `flavors` in this order, as its writer would.
    static func board(_ flavors: [(NSPasteboard.PasteboardType, Data)]) -> NSPasteboard {
        let board = FilesDropTests.board([])
        board.declareTypes(flavors.map(\.0), owner: nil)
        for (type, data) in flavors { board.setData(data, forType: type) }
        return board
    }

    static func png() throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    static let nothing = StatusStrip.Line(words: "Nothing on the clipboard can be pasted here.", wrong: true, closes: true)
    static let html = Data("<img src=\"https://example.com/shot.png\">".utf8)

    @Test func aFileDroppedOnATerminalLandsInItsSessionAndItsPathIsTypedWithNoNewline() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, pane) = try await Self.bench(door, waits)
        let file = try FilesDropTests.scratch("my shot.png", [UInt8](repeating: 7, count: 412 << 10))
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let grid = pane.terminal.grid, frame = pane.terminal.frame
        #expect(pane.drag(over: Self.files([file.path])) == .copy && !pane.dropEdge.isHidden, "a drag of files shows no target")
        #expect(pane.take(Self.files([file.path])))
        #expect(pane.drag(over: nil) == [] && pane.dropEdge.isHidden)
        try #require(await RunnerTabTests.until(10) { !Self.typed(door).isEmpty && bench.status.line != nil }, "typed \(Self.typed(door)), said \(bench.status.line?.words ?? "nothing"), door \(door.dropped)")
        #expect(Self.typed(door) == "\(Self.folder)/1-my-shot.png ")
        #expect(door.file("/drops/\(Self.session)/1-my-shot.png")?.count == 412 << 10)
        #expect(bench.status.line == StatusStrip.Line(words: "Uploaded my shot.png (412 KB) to dock"))
        #expect(pane.terminal.grid == grid && pane.terminal.frame == frame, "the upload resized the terminal")
        await waits.end(FilesDropTests.said)
        #expect(await RunnerTabTests.until { bench.status.line == nil })
        _ = shell
    }

    /// The whole of a drag as AppKit sends it to the pane, one that is dropped and one that leaves.
    /// The pane passes none of it up: a call up to a method no class above has throws, and ends
    /// this process as it cuts AppKit's end of a real drag short, after which no app can begin one.
    /// What the pane does not hear (prepare, conclude) AppKit does not send.
    @Test func theWholeDragIsHeardFromEnteredToEnded() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, _, pane) = try await Self.bench(door, HeldWaits())
        let file = try FilesDropTests.scratch("shot.png", [7])
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let drag = Dragged(Self.files([file.path]))
        #expect(pane.draggingEntered(drag) == .copy && pane.draggingUpdated(drag) == .copy && !pane.dropEdge.isHidden, "a drag of files shows no target")
        if pane.responds(to: #selector(NSDraggingDestination.prepareForDragOperation(_:))) { #expect(pane.prepareForDragOperation(drag)) }
        #expect(pane.performDragOperation(drag))
        if pane.responds(to: #selector(NSDraggingDestination.concludeDragOperation(_:))) { pane.concludeDragOperation(drag) }
        pane.draggingEnded(drag)
        #expect(pane.dropEdge.isHidden, "the edge outlived the drop")
        try #require(await RunnerTabTests.until(10) { !Self.typed(door).isEmpty }, "the dropped file's path was never typed")
        #expect(Self.typed(door) == "\(Self.folder)/1-shot.png ")
        #expect(pane.draggingEntered(drag) == .copy && !pane.dropEdge.isHidden)
        pane.draggingExited(drag)
        pane.draggingEnded(drag)
        #expect(pane.dropEdge.isHidden && Self.typed(door) == "\(Self.folder)/1-shot.png ", "a drag that left typed \(Self.typed(door))")
        _ = shell
    }

    @Test func aDragOfTextOrOverAnEndedTerminalShowsNoTarget() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, _, pane) = try await Self.bench(door, HeldWaits())
        #expect(pane.drag(over: FilesDropTests.board(["notes" as NSString])) == [] && pane.dropEdge.isHidden)
        pane.terminal.inert = true
        #expect(pane.drag(over: Self.files(["/tmp"])) == [] && pane.dropEdge.isHidden)
        _ = shell
    }

    @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func theTargetIsTheAccentsEdgeOnThePaneAndTakesNoClick(_ name: String, _ look: Look) async throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench, pane) = try await Self.bench(door, HeldWaits())
        bench.look = look
        bench.layoutSubtreeIfNeeded()
        #expect(pane.drag(over: Self.files(["/tmp"])) == .copy)
        #expect(pane.dropEdge.frame == pane.bounds && pane.dropEdge.accent == look.accent, "\(name): the edge is not the pane's, in the accent")
        #expect(pane.hitTest(pane.superview?.convert(NSPoint(x: 1, y: 1), from: pane) ?? .zero) !== pane.dropEdge, "\(name): the edge takes a click")
        let image = try #require(pane.dropEdge.bitmapImageRepForCachingDisplay(in: pane.dropEdge.bounds))
        pane.dropEdge.cacheDisplay(in: pane.dropEdge.bounds, to: image)
        #expect(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.alphaComponent == 0, "\(name): the edge fills the pane")
        #expect(image.colorAt(x: image.pixelsWide / 2, y: 0)?.alphaComponent != 0, "\(name): no edge is drawn")
    }

    @Test func commandVWithAnImageUploadsItAsAScreenshotAndWithTextPastesTheText() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, pane) = try await Self.bench(door, waits)
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.black.setFill()
            rect.fill()
            return true
        }
        pane.terminal.pasteboard = FilesDropTests.board([image])
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        #expect(pane.terminal.validateMenuItem(paste), "Paste is not offered for an image")
        pane.terminal.paste(nil)
        try #require(await RunnerTabTests.until(10) { !Self.typed(door).isEmpty }, "said \(bench.status.line?.words ?? "nothing"), door \(door.dropped)")
        #expect(Self.typed(door) == "\(Self.folder)/1-screenshot.png ")
        let landed = try #require(door.file("/drops/\(Self.session)/1-screenshot.png"))
        #expect(landed.prefix(4) == [0x89, 0x50, 0x4E, 0x47], "what landed is no PNG")
        #expect(bench.status.line?.words.hasPrefix("Uploaded screenshot.png (") == true)
        let sent = door.dropped.count
        pane.terminal.pasteboard = FilesDropTests.board(["echo hi" as NSString])
        pane.terminal.paste(nil)
        try #require(await RunnerTabTests.until(10) { Self.typed(door).hasSuffix("echo hi") }, "typed \(Self.typed(door))")
        #expect(door.dropped.count == sent, "text was uploaded")
        _ = shell
    }

    /// ⌘V goes by what the pasteboard's writer listed first that a terminal can paste: an image, a
    /// file, or text in any flavour that gives some. One holding none of them (nothing at all, or a
    /// browser's HTML alone) is said so, never met with silence.
    @Test func commandVPastesTheFirstThingListedThatCanBePastedAndSaysWhenNothingCan() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, pane) = try await Self.bench(door, waits)
        let png = try Self.png(), words = NSAttributedString(string: "echo rich")
        let rtf = try #require(words.rtf(from: NSRange(location: 0, length: words.length)))
        func pasted(_ flavors: [(NSPasteboard.PasteboardType, Data)]) {
            pane.terminal.pasteboard = Self.board(flavors)
            pane.terminal.paste(nil)
        }
        let unreadable: [[(NSPasteboard.PasteboardType, Data)]] = [[], [(.html, Self.html)]]
        for flavors in unreadable {
            pasted(flavors)
            #expect(bench.status.line == Self.nothing, "\(flavors.map(\.0.rawValue))")
            bench.dropClosed()
            #expect(bench.status.line == nil)
        }
        #expect(door.dropped.isEmpty && Self.typed(door).isEmpty)
        pasted([(.rtf, rtf)])
        try #require(await RunnerTabTests.until(10) { Self.typed(door).hasSuffix("echo rich") }, "rich text alone: typed \(Self.typed(door).debugDescription)")
        pasted([(.string, Data("echo first".utf8)), (.png, png)])
        try #require(await RunnerTabTests.until(10) { Self.typed(door).hasSuffix("echo first") }, "text before an image: typed \(Self.typed(door).debugDescription)")
        #expect(door.dropped.isEmpty, "text listed first was uploaded")
        pasted([(.html, Self.html), (.png, png)])
        try #require(await RunnerTabTests.until(10) { Self.typed(door).hasSuffix("\(Self.folder)/1-screenshot.png ") }, "a browser's copied image: typed \(Self.typed(door).debugDescription), said \(bench.status.line?.words ?? "nothing")")
        pasted([(.png, png), (.string, Data("its address".utf8))])
        try #require(await RunnerTabTests.until(10) { Self.typed(door).hasSuffix("\(Self.folder)/2-screenshot.png ") }, "an image before text: typed \(Self.typed(door).debugDescription)")
        let file = try FilesDropTests.scratch("a.txt", [1])
        pane.terminal.pasteboard = FilesDropTests.board([file as NSURL, "a.txt" as NSString])
        pane.terminal.paste(nil)
        try #require(await RunnerTabTests.until(10) { Self.typed(door).hasSuffix("\(Self.folder)/3-a.txt ") }, "a file before its name: typed \(Self.typed(door).debugDescription)")
        #expect(!Self.typed(door).contains("its address"))
        _ = shell
    }

    /// A drop is its files, whatever else the drag's writer listed before them.
    @Test func aDropOfFilesListedAfterTextIsStillItsFiles() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, _, pane) = try await Self.bench(door, HeldWaits())
        let file = try FilesDropTests.scratch("a.txt", [1])
        let board = FilesDropTests.board(["a.txt" as NSString, file as NSURL])
        #expect(pane.drag(over: board) == .copy && pane.take(board, dropped: true))
        try #require(await RunnerTabTests.until(10) { !Self.typed(door).isEmpty }, "door \(door.dropped)")
        #expect(Self.typed(door) == "\(Self.folder)/1-a.txt ")
        _ = shell
    }

    @Test func anImageThatCannotBeReadAndFilesOverTheLimitAreSaidAndNothingIsSent() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench, pane) = try await Self.bench(door, HeldWaits())
        #expect(pane.take(Self.board([(.png, Data())])))
        #expect(bench.status.line == StatusStrip.Line(words: "The image on the clipboard could not be read.", wrong: true, closes: true))
        bench.dropClosed()
        let big = try FilesDropTests.scratch("big.bin", [])
        defer { try? FileManager.default.removeItem(at: big.deletingLastPathComponent()) }
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 257 << 20)
        try handle.close()
        #expect(pane.take(Self.files([big.path])))
        #expect(bench.status.line == StatusStrip.Line(words: "At most 256 MB are uploaded at once; this is 257 MB.", wrong: true, closes: true))
        #expect(door.dropped.isEmpty && Self.typed(door).isEmpty && pane.taken == 0)
        _ = shell
    }

    /// A refusal the person can change offers Try Again, and its path is typed once, after it
    /// landed; one the same files would meet again offers only Close.
    @Test func tryAgainUploadsThenTypesOnceAndARefusalForGoodOffersOnlyClose() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench, pane) = try await Self.bench(door, HeldWaits())
        let file = try FilesDropTests.scratch("a.png", [1])
        door.refuseNextDrop(.noSpace, saying: "No room.")
        #expect(pane.take(Self.files([file.path])))
        try #require(await RunnerTabTests.until(10) { bench.status.line != nil }, "nothing was said")
        #expect(bench.status.line == StatusStrip.Line(words: "No room.", wrong: true, action: "Try Again", closes: true) && Self.typed(door).isEmpty)
        bench.dropActed()
        try #require(await RunnerTabTests.until(10) { !Self.typed(door).isEmpty && bench.status.line?.wrong == false }, "typed \(Self.typed(door).debugDescription)")
        #expect(Self.typed(door) == "\(Self.folder)/1-a.png ")
        door.refuseNextDrop(.tooLarge, saying: "A drop into a session holds up to 256 MB.")
        #expect(pane.take(Self.files([file.path])))
        try #require(await RunnerTabTests.until(10) { bench.status.line?.wrong == true }, "said \(bench.status.line?.words ?? "nothing")")
        #expect(bench.status.line == StatusStrip.Line(words: "A drop into a session holds up to 256 MB.", wrong: true, closes: true))
        #expect(Self.typed(door) == "\(Self.folder)/1-a.png ")
        _ = shell
    }

    @Test func thePathsAreBracketedWhenTheProgramAskedAndTwoDropsTypeInTheOrderDropped() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, pane) = try await Self.bench(door, waits)
        door.print(Self.session, "\u{1b}[?2004h")
        let first = try FilesDropTests.scratch("a.png", [1]), second = try FilesDropTests.scratch("b", [2])
        let paused = DropPause(door)
        #expect(pane.take(Self.files([first.path])) && pane.take(Self.files([second.deletingLastPathComponent().path, second.path])))
        await waits.end(FilesDropTests.quiet)
        try #require(await RunnerTabTests.until(10) { paused.reached && bench.status.line?.action == "Stop" }, "said \(bench.status.line?.words ?? "nothing")")
        #expect(bench.status.line?.words == "Uploading 1 file to dock · 0 bytes of 1 byte · 1 more waiting")
        #expect(Self.typed(door).isEmpty, "a path was typed before its upload landed")
        paused.go()
        let folder = second.deletingLastPathComponent().lastPathComponent
        let wanted = "\u{1b}[200~\(Self.folder)/1-a.png \u{1b}[201~\u{1b}[200~\(Self.folder)/2-\(folder) \(Self.folder)/3-b \u{1b}[201~"
        try #require(await RunnerTabTests.until(10) { Self.typed(door).count >= wanted.count }, "typed \(Self.typed(door).debugDescription)")
        #expect(Self.typed(door) == wanted)
        #expect(door.file("/drops/\(Self.session)/2-\(folder)/b") == [2], "the folder did not land as a tree")
        _ = shell
    }

    /// What landed is typed only in the terminal whose session it landed in: one of another
    /// session, of another workspace, or dropped into a folder is typed nowhere.
    @Test func aLandedDropIsTypedOnlyInTheTerminalOfItsSession() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench, pane) = try await Self.bench(door, HeldWaits())
        let drops = bench.drops(of: try #require(bench.model.selectedTab).id)
        func terminal(_ workspace: String, _ session: String) -> DropRequest {
            .session(project: "harbor", workspace: workspace, session: session, sources: ["/tmp/a.png"], taken: 0)
        }
        #expect(pane.holds(terminal("dock", Self.session)))
        drops.onLanded(terminal("dock", "uday-dock-2"), ["1-a.png"])
        drops.onLanded(terminal("pier", Self.session), ["1-a.png"])
        drops.onLanded(DropRequest(project: "harbor", workspace: "dock", folder: "/home/dev/workspace", place: "dock", sources: ["/tmp/a.png"]), ["a.png"])
        drops.onLanded(terminal("dock", Self.session), ["1-b.png"])
        try #require(await RunnerTabTests.until(10) { !Self.typed(door).isEmpty }, "nothing was typed")
        #expect(Self.typed(door) == "\(Self.folder)/1-b.png ")
        _ = shell
    }

    @Test func aPaneOnlyWatchedSendsNothingAndSaysToTakeTheKeyboard() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, pane) = try await Self.bench(door, waits)
        door.takeKeyboard(Self.session, by: "ada")
        try #require(await RunnerTabTests.until(10) { pane.keyboardElsewhere }, "the keyboard never left")
        let file = try FilesDropTests.scratch("a.png", [1])
        #expect(pane.take(Self.files([file.path])))
        #expect(bench.status.line == StatusStrip.Line(words: "Take the keyboard to paste files.", wrong: true, closes: true))
        #expect(door.dropped.isEmpty && Self.typed(door).isEmpty && pane.taken == 0)
        bench.dropClosed()
        #expect(bench.status.line == nil)
        _ = shell
    }

    @Test func theKeyboardTakenWhileTheUploadRunsLeavesTheFileThereAndTypesNothing() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, pane) = try await Self.bench(door, waits)
        let paused = DropPause(door)
        #expect(pane.take(Self.files([try FilesDropTests.scratch("a.png", [1]).path])))
        try #require(await RunnerTabTests.until(10) { paused.reached }, "no drop reached the door")
        door.takeKeyboard(Self.session, by: "ada")
        try #require(await RunnerTabTests.until(10) { pane.keyboardElsewhere }, "the keyboard never left")
        paused.go()
        try #require(await RunnerTabTests.until(10) { bench.status.line?.wrong == true }, "said \(bench.status.line?.words ?? "nothing")")
        #expect(bench.status.line?.words == "Take the keyboard to paste files." && Self.typed(door).isEmpty)
        #expect(door.file("/drops/\(Self.session)/1-a.png") == [1])
        _ = shell
    }

    @Test func moreThanThirtyTwoItemsAreRefusedInWordsAndNothingIsSent() async throws {
        let door = try FakeRunnerDoor(person: "uday")
        let (shell, bench, pane) = try await Self.bench(door, HeldWaits())
        #expect(pane.take(Self.files((1 ... 33).map { "/tmp/sail-none-\($0)" })))
        #expect(bench.status.line?.words == "At most 32 items are uploaded at once; these are 33.")
        #expect(door.dropped.isEmpty && Self.typed(door).isEmpty)
        _ = shell
    }

    @Test func stopMidUploadTypesNothing() async throws {
        let door = try FakeRunnerDoor(person: "uday"), waits = HeldWaits()
        let (shell, bench, pane) = try await Self.bench(door, waits)
        let paused = DropPause(door)
        #expect(pane.take(Self.files([try FilesDropTests.scratch("big.bin", [UInt8](repeating: 5, count: DropPause.unsent)).path])))
        await waits.end(FilesDropTests.quiet)
        try #require(await RunnerTabTests.until(10) { paused.reached && bench.status.line?.action == "Stop" }, "said \(bench.status.line?.words ?? "nothing")")
        bench.dropActed()
        paused.go()
        try #require(await RunnerTabTests.until(10) { bench.status.line == nil && door.dropped.contains("cancel") }, "door \(door.dropped)")
        #expect(Self.typed(door).isEmpty && door.file("/drops/\(Self.session)/1-big.bin") == nil)
        _ = shell
    }

    /// A terminal of this Mac: the files' own paths are typed at its prompt, escaped, with no newline,
    /// and nothing is asked of the tab's drops; an image, which it has nowhere to store, is said to
    /// be nothing it can paste.
    @Test func aTerminalOfThisMacTypesTheFilesOwnPathsAndUploadsNothing() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let bench = try await ThisMacEndingTests.workbench(at: door, tabs: 1)
        let pane = try #require(bench.model.selectedTab.flatMap { bench.panes[$0.focused] })
        var asked = 0
        pane.onDrop = { _ in asked += 1 }
        #expect(pane.drag(over: Self.files(["/tmp/a b.png"])) == .copy)
        #expect(pane.take(Self.files(["/tmp/a b.png", "/tmp/c.png"]), dropped: true))
        try #require(await RunnerTabTests.until(10) { !door.typed(into: pane.name).isEmpty }, "nothing was typed; inert \(pane.terminal.inert), said \(pane.status.says ?? "nothing")")
        #expect(String(decoding: door.typed(into: pane.name), as: UTF8.self) == "/tmp/a\\ b.png /tmp/c.png ")
        #expect(asked == 0 && bench.status.line == nil, "a terminal of this Mac asked for an upload")
        let image = Self.board([(.png, try Self.png())])
        #expect(pane.take(image) && asked == 0 && bench.status.line == Self.nothing)
        #expect(pane.terminal.pasteTypes == [.string, .rtf, .fileURL])
    }
}

/// A drag as AppKit hands it to a view it is over, holding `draggingPasteboard`.
@MainActor final class Dragged: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard

    init(_ pasteboard: NSPasteboard) {
        draggingPasteboard = pasteboard
    }

    var draggingSource: Any? { nil }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation {
        get { .default }
        set {}
    }
    var animatesToDestination: Bool {
        get { false }
        set {}
    }
    var numberOfValidItemsForDrop: Int {
        get { 1 }
        set {}
    }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to _: NSPoint) {}
    func enumerateDraggingItems(
        options _: NSDraggingItemEnumerationOptions, for _: NSView?, classes _: [AnyClass], searchOptions _: [NSPasteboard.ReadingOptionKey: Any],
        using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    func resetSpringLoading() {}
}
