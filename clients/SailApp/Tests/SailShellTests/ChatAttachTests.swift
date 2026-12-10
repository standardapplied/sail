import AppKit
import Foundation
import SailAPI
import SailChat
@testable import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// Files dropped on a chat or pasted into its box: the drag as AppKit sends it to the pane and to
/// the box's field, what becomes a chip and what stays text, what a chip says in each state, how
/// the box grows with them, and what the sent message shows.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ChatAttachTests {
    /// A chat pane whose box attaches over `door`, the words its strip was given, and the paths
    /// its box deleted.
    @MainActor final class Bench {
        let desk: ChatDesk, door: FakeRunnerDoor, disk: DropDisk
        let pane: ChatPane
        var refused: [String] = []
        var deleted: [String] = []

        init(_ desk: ChatDesk, chat: String? = ChatPaneTests.five, look: Look = .light) throws {
            let door = try FakeRunnerDoor()
            (self.desk, self.door, disk) = (desk, door, try DropDisk())
            var bench = Workbench()
            let id = bench.newChat(in: ChatPaneTests.dock, agent: ChatPaneTests.claude)
            if let chat { bench.bind(id, to: chat) }
            let readers = ChatReaders(), calls = ChatPaneTests.client(desk)
            readers.signedIn(calls)
            let conversation = ChatConversation(chat: chat, place: ChatPaneTests.dock, agent: ChatPaneTests.claude) { calls }
            var removed: @MainActor (String) -> Void = { _ in }
            conversation.attachments = ChatAttachments(start: { FileDrop($0, door: .runner(RunnerTickets(door)), on: .mac) }, delete: { removed($0) })
            pane = ChatPane(
                try #require(bench.panes[id]), conversation: conversation, readers: readers, look: look, mono: try LabelFont(directory: LookTests.fonts),
                titles: try TitleFont(directory: LookTests.fonts)
            )
            pane.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
            pane.onRefused = { [unowned self] in refused.append($0) }
            removed = { [unowned self] in deleted.append($0) }
            pane.follow()
            pane.layoutSubtreeIfNeeded()
        }

        var chips: [ChatAttachments.Chip] {
            pane.conversation.attachments?.chips ?? []
        }

        /// Every chip landed and drawn.
        func landed() async -> Bool {
            await pane.attaching?.value
            let all = await RunnerTabTests.until { self.pane.conversation.attachments?.uploading == false }
            pane.drawNow()
            pane.layoutSubtreeIfNeeded()
            return all
        }
    }

    /// A drag's pasteboard holding the files at `paths`, as Finder writes them: their URLs, and
    /// their paths as text too, which is what a text view would take.
    static func dragged(files paths: [String]) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("sail-test-\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects(paths.map { URL(filePath: $0) as NSURL })
        board.addTypes([.string], owner: nil)
        board.setString(paths.joined(separator: "\n"), forType: .string)
        return board
    }

    static func dragged(text: String) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("sail-test-\(UUID().uuidString)"))
        board.clearContents()
        board.setString(text, forType: .string)
        return board
    }

    /// The whole of a drag that is dropped, as AppKit sends it to `target`: each message only
    /// where the target answers it, as AppKit asks. What entering and dropping answered.
    static func drop(_ board: NSPasteboard, on target: NSView) -> (entered: NSDragOperation, taken: Bool) {
        let drag = Dragging(board)
        let entered = target.draggingEntered(drag)
        _ = target.draggingUpdated(drag)
        let prepared = !target.responds(to: #selector(NSDraggingDestination.prepareForDragOperation(_:))) || target.prepareForDragOperation(drag)
        let taken = prepared && target.performDragOperation(drag)
        if target.responds(to: #selector(NSDraggingDestination.concludeDragOperation(_:))) { target.concludeDragOperation(drag) }
        if target.responds(to: #selector(NSDraggingDestination.draggingEnded(_:))) { target.draggingEnded(drag) }
        return (entered, taken)
    }

    /// The whole of a drag that comes over `target` and leaves again.
    static func pass(_ board: NSPasteboard, over target: NSView, during: () -> Void) -> NSDragOperation {
        let drag = Dragging(board)
        let entered = target.draggingEntered(drag)
        during()
        target.draggingExited(drag)
        if target.responds(to: #selector(NSDraggingDestination.draggingEnded(_:))) { target.draggingEnded(drag) }
        return entered
    }

    static func edge(_ pane: ChatPane) -> NSColor? {
        pane.composer.box.layer?.borderColor.flatMap { NSColor(cgColor: $0) }
    }

    @Test(arguments: [false, true]) func aDragOfFilesOverTheChatEdgesItsBoxAndDroppedBecomesAChipNeverItsPath(onField: Bool) async throws {
        let bench = try Bench(try ChatDesk("chat-items")), pane = bench.pane
        let target: NSView = onField ? pane.composer.field : pane
        let shot = try bench.disk.file("dock shot.png", [9, 9, 9]), board = Self.dragged(files: [shot])
        defer { board.releaseGlobally() }
        let quiet = Self.edge(pane)
        let passed = Self.pass(board, over: target) {
            #expect(pane.composer.over && Self.edge(pane) == NSColor(Tint(pane.look.accent)), "the box wears the accent's edge while the drag is over")
        }
        #expect(passed == .copy && !pane.composer.over && Self.edge(pane) == quiet && bench.chips.isEmpty, "a drag that leaves attaches nothing")
        let dropped = Self.drop(board, on: target)
        #expect(dropped.entered == .copy && dropped.taken && !pane.composer.over && Self.edge(pane) == quiet)
        #expect(await bench.landed())
        let stored = try #require(bench.chips.first.flatMap { if case let .landed(path) = $0.state { path } else { nil } }, "\(bench.chips)")
        #expect(bench.chips.map(\.name) == ["dock shot.png"] && stored.hasPrefix("/home/dev/.sail/drops/\(ChatPaneTests.five)/1-dock") && stored.hasSuffix("shot.png"))
        #expect(pane.composer.text.isEmpty, "the file's path is never typed")
        #expect(pane.composer.attached.chips.count == 1 && pane.composer.send.isEnabled, "Send sends what is attached with no words")
        let again = Self.drop(board, on: target)
        #expect(again.taken, "the next drag is taken at once")
        #expect(await bench.landed() && bench.chips.count == 2 && bench.refused.isEmpty)
        pane.stopFollowing()
    }

    @Test func aDragOfTextIsTheFieldsAndNoneOfTheChats() async throws {
        let bench = try Bench(try ChatDesk("chat-items")), pane = bench.pane
        let board = Self.dragged(text: "berth widths")
        defer { board.releaseGlobally() }
        #expect(pane.draggingEntered(Dragging(board)) == [] && !pane.composer.over)
        _ = Self.pass(board, over: pane.composer.field) {
            #expect(!pane.composer.field.attaching && !pane.composer.over)
        }
        let field = pane.composer.field, drag = Dragging(board)
        let passedUp = [#selector(NSDraggingDestination.draggingEntered(_:)), #selector(NSDraggingDestination.draggingUpdated(_:)), #selector(NSDraggingDestination.draggingExited(_:)), #selector(NSDraggingDestination.prepareForDragOperation(_:)), #selector(NSDraggingDestination.performDragOperation(_:)), #selector(NSDraggingDestination.concludeDragOperation(_:))]
        #expect(passedUp.allSatisfy(NSTextView.instancesRespond(to:)), "the field passes a drag of text up to a method this macOS's text view lacks")
        _ = field.draggingEntered(drag)
        _ = field.draggingUpdated(drag)
        _ = field.prepareForDragOperation(drag)
        field.concludeDragOperation(drag)
        #expect(bench.chips.isEmpty && pane.attaching == nil)
        pane.stopFollowing()
    }

    @Test func pastedFilesAndAnImageAreAttachedAndTextIsLeftToTheField() async throws {
        let bench = try Bench(try ChatDesk("chat-items")), pane = bench.pane, field = pane.composer.field
        let files = Self.dragged(files: [try bench.disk.file("survey.pdf", [1, 2]), try bench.disk.file("build.log", [3])])
        let text = Self.dragged(text: "plain words")
        let image = NSPasteboard(name: NSPasteboard.Name("sail-test-\(UUID().uuidString)"))
        image.clearContents()
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        image.setData(try #require(bitmap.representation(using: .png, properties: [:])), forType: .png)
        defer { [files, text, image].forEach { $0.releaseGlobally() } }
        #expect(field.readablePasteboardTypes.contains(.fileURL) && field.readablePasteboardTypes.contains(.png), "⌘V is offered for files and an image")
        #expect(!pane.paste(text) && pane.attaching == nil, "text is the field's to paste")
        field.pasteboard = files
        field.paste(nil)
        #expect(await bench.landed() && bench.chips.map(\.name) == ["survey.pdf", "build.log"])
        field.pasteboard = image
        field.paste(nil)
        #expect(await bench.landed() && bench.chips.map(\.name) == ["survey.pdf", "build.log", "screenshot.png"])
        #expect(pane.composer.text.isEmpty && bench.refused.isEmpty)
        #expect(pane.composer.attached.chips.last?.view.thumbnail != nil && pane.composer.attached.chips.first?.view.thumbnail == nil, "an image shows its thumbnail, a file its mark")
        pane.stopFollowing()
    }

    @Test func aChatThatEndedIsNoTargetAndItsStripSaysWhy() async throws {
        let bench = try Bench(try ChatDesk("chat-items")), pane = bench.pane
        bench.desk.end(ChatPaneTests.five)
        #expect(await RunnerTabTests.until { pane.conversation.model.ended })
        pane.drawNow()
        let board = Self.dragged(files: [try bench.disk.file("shot.png", [9])])
        defer { board.releaseGlobally() }
        let dropped = Self.drop(board, on: pane)
        #expect(dropped.entered == [] && !dropped.taken && !pane.composer.over && bench.chips.isEmpty)
        #expect(bench.refused == [ChatWords.attachEnded], "said once as the drag comes, not at each move")
        pane.stopFollowing()
    }

    @Test func removingAChipRemovesItsFileAndTheBoxShrinksBack() async throws {
        let bench = try Bench(try ChatDesk("chat-items")), pane = bench.pane
        let bare = Double(pane.composer.box.frame.height)
        pane.attach([try bench.disk.file("shot.png", [9])])
        #expect(await bench.landed())
        let chip = try #require(pane.composer.attached.chips.first?.view)
        #expect(chip.content.detail == OpenFile.amount(1))
        #expect(Double(pane.composer.box.frame.height) == bare + FileChipMeasure.height + Look.Space.m, "the chips stand over the text, the box as much taller")
        #expect(pane.composer.fieldScroll.frame.minY >= pane.composer.attached.frame.maxY + Look.Space.m)
        chip.remove.sendAction(chip.remove.action, to: chip.remove.target)
        pane.drawNow()
        pane.layoutSubtreeIfNeeded()
        #expect(bench.deleted == ["/home/dev/.sail/drops/\(ChatPaneTests.five)/1-shot.png"] && bench.chips.isEmpty)
        #expect(pane.composer.attached.chips.isEmpty && Double(pane.composer.box.frame.height) == bare && !pane.composer.send.isEnabled)
        pane.stopFollowing()
    }

    @Test(arguments: [Look.light, .dark]) func aChipSaysItsStateInWords(look: Look) throws {
        let uploading = FileChip(FileChip.Content(name: "survey.pdf", detail: "62%", progress: 0.62, removes: true), look: look)
        let landed = FileChip(FileChip.Content(name: "survey.pdf", detail: "412 KB", removes: true), look: look)
        let refused = FileChip(FileChip.Content(name: "survey.pdf", detail: "The link was lost for two minutes, so the upload stopped.", wrong: true, action: "Try Again", removes: true), look: look)
        let carried = FileChip(FileChip.Content(carried: "/home/dev/.sail/drops/s7/12-survey.pdf"), look: look)
        #expect(uploading.detail.stringValue == "62%" && uploading.action.isHidden && !uploading.remove.isHidden)
        #expect(landed.detail.stringValue == "412 KB" && landed.detail.textColor == NSColor(look.textTertiary))
        #expect(refused.detail.textColor == NSColor(Tint(look.error)) && !refused.action.isHidden && refused.action.title == "Try Again")
        #expect(carried.name.stringValue == "survey.pdf" && carried.detail.isHidden && carried.remove.isHidden && carried.action.isHidden)
        #expect(carried.mark == .file && FileChip(FileChip.Content(name: "site", folder: true), look: look).mark == .folder, "a file's mark is a sheet, never the copy action's glyph")
        var asked = 0, removed = 0
        refused.onAction = { asked += 1 }
        refused.onRemove = { removed += 1 }
        refused.action.sendAction(refused.action.action, to: refused.action.target)
        refused.remove.sendAction(refused.remove.action, to: refused.remove.target)
        #expect(asked == 1 && removed == 1)
        #expect(refused.width(in: 560) > FileChipMeasure.widest && refused.width(in: 300) == 300 && landed.width(in: 560) < FileChipMeasure.widest, "a refusal is as wide as its sentence, up to its row")
        let long = FileChip(FileChip.Content(name: String(repeating: "berth-survey-", count: 12) + ".pdf", detail: "1 MB"), look: look)
        #expect(long.width(in: 560) == FileChipMeasure.widest, "a long name is cut, the chip no wider than its most")
    }

    @Test func aChipAsWideAsItAsksShowsItsWordsWhole() throws {
        let contents = [
            FileChip.Content(name: "harbor.png", detail: "1.6 KB", removes: true), FileChip.Content(name: "charts", detail: "62%", progress: 0.62, removes: true),
            FileChip.Content(carried: "/home/dev/.sail/drops/s7/2-survey.pdf"),
            FileChip.Content(name: "tide.pdf", detail: "The workspace's disk has no room for this drop. Nothing was uploaded.", wrong: true, action: "Try Again", removes: true),
        ]
        for content in contents {
            let chip = FileChip(content, look: .light)
            chip.frame = NSRect(x: 0, y: 0, width: chip.width(in: 900), height: FileChipMeasure.height)
            chip.layoutSubtreeIfNeeded()
            for label in [chip.name, chip.detail] where !label.isHidden {
                #expect(label.cell?.expansionFrame(withFrame: label.bounds, in: label) == .zero, "“\(label.stringValue)” is cut in a chip \(chip.frame.width) pt wide")
            }
        }
    }

    @Test func aFolderInTheBoxWearsTheFoldersMarkAndAFileTheSheet() async throws {
        let bench = try Bench(try ChatDesk("chat-items"))
        try bench.disk.file("charts/tide.csv", [1])
        bench.pane.attach([bench.disk.path("charts"), try bench.disk.file("survey.pdf", [2])])
        #expect(await bench.landed())
        #expect(bench.pane.composer.attached.chips.map(\.view.mark) == [.folder, .file])
        bench.pane.stopFollowing()
    }

    @Test func sendsLineSaysWhyItWaitsWholeBeforeSend() throws {
        let bench = try Bench(try ChatDesk("chat-items")), composer = bench.pane.composer
        composer.show(bench.pane.conversation.composer, placeholder: "", answering: false, queued: [], line: nil, ended: nil, holds: true, waits: ChatWords.waitingForUploads)
        bench.pane.needsLayout = true
        ChatPaneTests.settle(bench.pane)
        let waiting = composer.waiting
        #expect(!waiting.isHidden && waiting.stringValue == "Waiting for uploads")
        #expect(waiting.cell?.expansionFrame(withFrame: waiting.bounds, in: waiting) == .zero, "the words are cut in \(waiting.frame.width) pt")
        #expect(waiting.alignmentRect(forFrame: waiting.frame).maxX < composer.send.alignmentRect(forFrame: composer.send.frame).minX)
        bench.pane.stopFollowing()
    }

    @Test(arguments: [false, true]) func chipsWrapAndPastTheirRowsTheyScroll(rightToLeft: Bool) throws {
        let chips = (1 ... 9).map { FileChip(FileChip.Content(name: String(repeating: "n", count: 40) + "\($0).log", detail: "1 KB", removes: true), look: .light) }
        let height = FileChip.flow(chips, width: 520, rightToLeft: rightToLeft)
        #expect(chips.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= 520 })
        #expect(chips[0].frame.minY == 0 && chips[2].frame.minY == FileChipMeasure.height + FileChipMeasure.gap, "two to a row at this width")
        #expect(rightToLeft ? chips[0].frame.maxX == 520 && chips[1].frame.maxX < chips[0].frame.minX : chips[0].frame.minX == 0 && chips[1].frame.minX > chips[0].frame.maxX)
        #expect(height == 5 * FileChipMeasure.height + 4 * FileChipMeasure.gap)
    }

    @Test func theSentMessageShowsWhatItCarried() throws {
        let ink = try ChatPaneTests.ink, plain = SaidCard(ink: ink), carrying = SaidCard(ink: ink), alone = SaidCard(ink: ink)
        plain.say("Check it against this survey.")
        carrying.say("Check it against this survey.", carrying: ["/home/dev/.sail/drops/s7/1-screenshot.png", "/home/dev/.sail/drops/s7/2-survey.pdf"])
        alone.say("", carrying: ["/home/dev/.sail/drops/s7/3-build.log"])
        let bare = plain.fit(600), tall = carrying.fit(600), only = alone.fit(600)
        #expect(carrying.carried.map(\.name.stringValue) == ["screenshot.png", "survey.pdf"])
        #expect(tall == bare + Look.Space.s + FileChipMeasure.height, "its chips stand under its words, in one row here")
        #expect(carrying.carried.allSatisfy { carrying.box.bounds.insetBy(dx: ConversationMeasure.saidPadding.x - 1, dy: ConversationMeasure.saidPadding.y - 1).contains($0.frame) })
        #expect(only == FileChipMeasure.height + 2 * ConversationMeasure.saidPadding.y && alone.text.isHidden, "a message of files alone is its chips")
    }
}

/// What a drag says to a view it is over: its pasteboard; nothing else is asked.
@MainActor final class Dragging: NSObject, @preconcurrency NSDraggingInfo {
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
