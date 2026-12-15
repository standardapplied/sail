import AppKit
import Foundation
@testable import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailTerminal
import Testing

/// Files, folders and images dropped on a thread's terminal on the runner or pasted into it, through a played runner door: the
/// drag's target, what the pane asks to upload (``TerminalPane/onDrop``) and what it refuses in words (``TerminalPane/onRefused``)
/// with nothing sent, and what reaches the session's keyboard; then a terminal of this Mac, which is sent nothing.
@MainActor @Suite(.serialized) struct TerminalDropTests {
    /// What a terminal's pane asked to upload and what it refused, as it told them.
    @MainActor final class Told {
        var drops: [DropRequest] = []
        var refused: [String] = []

        init(_ pane: TerminalPane) {
            pane.onDrop = { [unowned self] in drops.append($0) }
            pane.onRefused = { [unowned self] in refused.append($0) }
        }
    }

    /// The benches the terminals stand in, kept while the suite runs.
    static var benches: [ThreadFilesTests.Bench] = []

    /// A thread's terminal on a played runner door, attached and holding the keyboard, and what its pane tells.
    static func bench() async throws -> (FakeRunnerDoor, TerminalPane, Told) {
        let (bench, door, _) = try await ThreadComputerTests.opened(width: ThreadComputerTests.wide)
        let pane = try #require(try await ThreadComputerTests.attached(bench, door).pane)
        Self.benches.append(bench)
        try #require(await Support.until(10) { pane.status.says == nil }, "the terminal never attached: \(pane.status.says ?? "")")
        return (door, pane, Told(pane))
    }

    /// What reached `pane`'s session's keyboard at `door`, as text.
    static func typed(_ door: FakeRunnerDoor, _ pane: TerminalPane) -> String {
        String(decoding: door.typed(into: pane.name), as: UTF8.self)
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

    static let html = Data("<img src=\"https://example.com/shot.png\">".utf8)

    /// The whole of a drag as AppKit sends it to the pane, one that is dropped and one that leaves. The pane passes none of it up:
    /// a call up to a method no class above has throws, and ends this process as it cuts AppKit's end of a real drag short, after
    /// which no app can begin one. What the pane does not hear (prepare, conclude) AppKit does not send. The drop asks to upload
    /// its file into the session; the drag that leaves asks nothing.
    @Test func theWholeDragIsHeardFromEnteredToEnded() async throws {
        let (_, pane, told) = try await Self.bench()
        let file = try FilesDropTests.scratch("shot.png", [7])
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let drag = Dragged(Self.files([file.path]))
        #expect(pane.draggingEntered(drag) == .copy && pane.draggingUpdated(drag) == .copy && !pane.dropEdge.isHidden, "a drag of files shows no target")
        if pane.responds(to: #selector(NSDraggingDestination.prepareForDragOperation(_:))) { #expect(pane.prepareForDragOperation(drag)) }
        #expect(pane.performDragOperation(drag))
        if pane.responds(to: #selector(NSDraggingDestination.concludeDragOperation(_:))) { pane.concludeDragOperation(drag) }
        pane.draggingEnded(drag)
        #expect(pane.dropEdge.isHidden, "the edge outlived the drop")
        #expect(told.drops.map(\.sources) == [[file.path]] && told.drops.first?.target == .session(pane.name), "the drop asked \(told.drops)")
        #expect(pane.draggingEntered(drag) == .copy && !pane.dropEdge.isHidden)
        pane.draggingExited(drag)
        pane.draggingEnded(drag)
        #expect(pane.dropEdge.isHidden && told.drops.count == 1, "a drag that left asked \(told.drops)")
    }

    @Test func aDragOfTextOrOverAnEndedTerminalShowsNoTarget() async throws {
        let (_, pane, _) = try await Self.bench()
        #expect(pane.drag(over: FilesDropTests.board(["notes" as NSString])) == [] && pane.dropEdge.isHidden)
        pane.terminal.inert = true
        #expect(pane.drag(over: Self.files(["/tmp"])) == [] && pane.dropEdge.isHidden)
    }

    @Test(arguments: [("dark", Look.dark), ("light", Look.light)])
    func theTargetIsTheAccentsEdgeOnThePaneAndTakesNoClick(_ name: String, _ look: Look) async throws {
        let (_, pane, _) = try await Self.bench()
        pane.look = look
        pane.layoutSubtreeIfNeeded()
        #expect(pane.drag(over: Self.files(["/tmp"])) == .copy)
        #expect(pane.dropEdge.frame == pane.bounds && pane.dropEdge.ink == look.text, "\(name): the edge is not the pane's, in the ink")
        #expect(pane.hitTest(pane.superview?.convert(NSPoint(x: 1, y: 1), from: pane) ?? .zero) !== pane.dropEdge, "\(name): the edge takes a click")
        let image = try #require(pane.dropEdge.bitmapImageRepForCachingDisplay(in: pane.dropEdge.bounds))
        pane.dropEdge.cacheDisplay(in: pane.dropEdge.bounds, to: image)
        #expect(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.alphaComponent == 0, "\(name): the edge fills the pane")
        #expect(image.colorAt(x: image.pixelsWide / 2, y: 0)?.alphaComponent != 0, "\(name): no edge is drawn")
    }

    /// ⌘V goes by what the pasteboard's writer listed first that a terminal can paste: an image, a file, or text in any flavour
    /// that gives some; an image or a file is asked to upload as a screenshot or itself, text is typed. One holding none of them
    /// (nothing at all, or a browser's HTML alone) is said so, never met with silence.
    @Test func commandVPastesTheFirstThingListedThatCanBePastedAndSaysWhenNothingCan() async throws {
        let (door, pane, told) = try await Self.bench()
        let png = try Self.png(), words = NSAttributedString(string: "echo rich")
        let rtf = try #require(words.rtf(from: NSRange(location: 0, length: words.length)))
        func pasted(_ flavors: [(NSPasteboard.PasteboardType, Data)]) {
            pane.terminal.pasteboard = Self.board(flavors)
            pane.terminal.paste(nil)
        }
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        pane.terminal.pasteboard = Self.board([(.png, png)])
        #expect(pane.terminal.validateMenuItem(paste), "Paste is not offered for an image")
        let unreadable: [[(NSPasteboard.PasteboardType, Data)]] = [[], [(.html, Self.html)]]
        for flavors in unreadable {
            told.refused = []
            pasted(flavors)
            #expect(told.refused == [TerminalPane.nothing], "\(flavors.map(\.0.rawValue)): \(told.refused)")
        }
        #expect(told.drops.isEmpty && Self.typed(door, pane).isEmpty)
        pasted([(.rtf, rtf)])
        try #require(await Support.until(10) { Self.typed(door, pane).hasSuffix("echo rich") }, "rich text alone: typed \(Self.typed(door, pane).debugDescription)")
        pasted([(.string, Data("echo first".utf8)), (.png, png)])
        try #require(await Support.until(10) { Self.typed(door, pane).hasSuffix("echo first") }, "text before an image: typed \(Self.typed(door, pane).debugDescription)")
        #expect(told.drops.isEmpty, "text listed first was uploaded")
        pasted([(.html, Self.html), (.png, png)])
        #expect(told.drops.count == 1 && told.drops.last?.names.map(\.shown) == ["1-screenshot.png"], "a browser's copied image asked \(told.drops)")
        pasted([(.png, png), (.string, Data("its address".utf8))])
        #expect(told.drops.count == 2 && told.drops.last?.names.map(\.shown) == ["2-screenshot.png"], "an image before text asked \(told.drops)")
        let file = try FilesDropTests.scratch("a.txt", [1])
        pane.terminal.pasteboard = FilesDropTests.board([file as NSURL, "a.txt" as NSString])
        pane.terminal.paste(nil)
        #expect(told.drops.count == 3 && told.drops.last?.sources == [file.path] && told.drops.last?.names.map(\.shown) == ["3-a.txt"], "a file before its name asked \(told.drops)")
        #expect(!Self.typed(door, pane).contains("its address") && told.refused == [TerminalPane.nothing])
    }

    /// A drop is its files, whatever else the drag's writer listed before them.
    @Test func aDropOfFilesListedAfterTextIsStillItsFiles() async throws {
        let (door, pane, told) = try await Self.bench()
        let file = try FilesDropTests.scratch("a.txt", [1])
        let board = FilesDropTests.board(["a.txt" as NSString, file as NSURL])
        #expect(pane.drag(over: board) == .copy && pane.take(board, dropped: true))
        #expect(told.drops.map(\.sources) == [[file.path]] && told.drops.first?.names.map(\.shown) == ["1-a.txt"] && Self.typed(door, pane).isEmpty, "the drop asked \(told.drops)")
    }

    @Test func anImageThatCannotBeReadAndFilesOverTheLimitAreSaidAndNothingIsSent() async throws {
        let (door, pane, told) = try await Self.bench()
        #expect(pane.take(Self.board([(.png, Data())])))
        #expect(told.refused == ["The image on the clipboard could not be read."])
        let big = try FilesDropTests.scratch("big.bin", [])
        defer { try? FileManager.default.removeItem(at: big.deletingLastPathComponent()) }
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 257 << 20)
        try handle.close()
        #expect(pane.take(Self.files([big.path])))
        #expect(told.refused == ["The image on the clipboard could not be read.", "At most 256 MB are uploaded at once; this is 257 MB."])
        #expect(told.drops.isEmpty && door.dropped.isEmpty && Self.typed(door, pane).isEmpty && pane.taken == 0)
    }

    @Test func aPaneOnlyWatchedSendsNothingAndSaysToTakeTheKeyboard() async throws {
        let (door, pane, told) = try await Self.bench()
        door.takeKeyboard(pane.name, by: "ana")
        try #require(await Support.until(10) { pane.status.offers == [Keyboard.take] }, "the keyboard never left")
        let file = try FilesDropTests.scratch("a.png", [1])
        #expect(pane.take(Self.files([file.path])))
        #expect(told.refused == ["Take the keyboard to paste files."])
        #expect(told.drops.isEmpty && door.dropped.isEmpty && Self.typed(door, pane).isEmpty && pane.taken == 0)
    }

    @Test func moreThanThirtyTwoItemsAreRefusedInWordsAndNothingIsSent() async throws {
        let (door, pane, told) = try await Self.bench()
        #expect(pane.take(Self.files((1 ... 33).map { "/tmp/sail-none-\($0)" })))
        #expect(told.refused == ["At most 32 items are uploaded at once; these are 33."])
        #expect(told.drops.isEmpty && door.dropped.isEmpty && Self.typed(door, pane).isEmpty)
    }

    /// A terminal of this Mac, in Terminals: the files' own paths are typed at its prompt, escaped, with no newline, and nothing
    /// is asked to upload; an image, which it has nowhere to store, is said in its card to be nothing it can paste.
    @Test func aTerminalOfThisMacTypesTheFilesOwnPathsAndUploadsNothing() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-mac-drop-\(UUID().uuidString.prefix(8))")
        let host = LocalHost(binary: nil, address: .tcp(host: "127.0.0.1", port: door.port), log: folder.appending(path: "host.log").path, copies: folder)
        let terminals = try ChannelsViewTests.terminals(.light, host: host)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = terminals
        terminals.restore()
        terminals.newTerminal()
        try #require(await Support.until(10) { terminals.listing == .listed && terminals.chosen != nil }, "no terminal opened: \(terminals.listing)")
        let pane = try #require(terminals.chosen)
        try #require(await Support.until(10) { pane.attachedOnce && pane.status.says == nil }, "attached: \(pane.status.says ?? "nothing said")")
        var asked = 0
        pane.onDrop = { _ in asked += 1 }
        #expect(pane.drag(over: Self.files(["/tmp/a b.png"])) == .copy)
        #expect(pane.take(Self.files(["/tmp/a b.png", "/tmp/c.png"]), dropped: true))
        try #require(await Support.until(10) { !door.typed(into: pane.name).isEmpty }, "nothing was typed; inert \(pane.terminal.inert), said \(pane.status.says ?? "nothing")")
        #expect(String(decoding: door.typed(into: pane.name), as: UTF8.self) == "/tmp/a\\ b.png /tmp/c.png ")
        #expect(asked == 0, "a terminal of this Mac asked for an upload")
        let image = Self.board([(.png, try Self.png())])
        #expect(pane.take(image) && asked == 0 && pane.status.says == TerminalPane.nothing)
        #expect(pane.terminal.pasteTypes == [.string, .rtf, .fileURL])
        terminals.detachAll()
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
