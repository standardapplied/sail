import AppKit
import Foundation
import SailControls
import SailFiles
import SailKitTestSupport
import SailLook
import SailShell
import Synchronization

/// The steps that drop files of this Mac on the files panel or a terminal and read the tab's toasts: the
/// door held in the middle of a drop so its toast can be shot, a drop said done held said so its
/// toast can be shot in both looks, a drop refused, and a toast's buttons clicked as a person does.
extension Driver {
    static let toastStays = Duration.seconds(Look.Timing.toastStays)
    /// Where the drive's downloads land on this Mac.
    static let downloads = FileManager.default.temporaryDirectory.appending(path: "sail-drive-downloads")

    /// Why `step` is skipped: it drags for real on a macOS whose drag loop does not follow mouse
    /// events on the app's queue, or it is a later step of that drag's group, the steps whose
    /// names begin as the drag's does through `-drag-`: they set the drag up or read what it did,
    /// and the group is run whole or not at all. macOS 27 follows the events (the build Macs);
    /// macOS 15 ends the drag where it began (CI's runner, 4 December 2026); nothing between was
    /// seen, so only 27 and later are said to. The system's version decides, never how a drag
    /// ended: a drag the app left unfinished must fail, not skip.
    func unled(_ step: Step, named name: String) -> String? {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        guard system.majorVersion < 27 else { return nil }
        if step.filesDrag != nil || step.terminalDrag != nil || step.chatDrag != nil {
            unledGroups.insert(name.range(of: "-drag-").map { String(name[..<$0.upperBound]) } ?? name)
        }
        guard unledGroups.contains(where: name.hasPrefix) else { return nil }
        return "skipped: a real drag cannot be led on macOS \(system.majorVersion).\(system.minorVersion); proven by the unit sequence tests here and by the drive on the build Macs"
    }

    /// A file of `name` and 600 KiB made on this Mac to be dropped: where it is, nil when it could
    /// not be made.
    private static func dropFile(_ name: String) -> String? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-drive-drops")
        let file = folder.appending(path: name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 600 << 10).write(to: file)
        } catch {
            return nil
        }
        return file.path
    }

    /// What a chat step drops, made on this Mac: a picture for a name ending `.png`, so its chip
    /// has a thumbnail; a folder of two files, 372 KiB then 228 KiB, for a name ending `/`, so a
    /// door stopped between them holds 62% of it; else a file of 600 KiB.
    private static func chatItem(_ name: String) -> String? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sail-drive-drops")
        if name.hasSuffix("/") {
            let held = folder.appending(path: String(name.dropLast()))
            do {
                try FileManager.default.createDirectory(at: held, withIntermediateDirectories: true)
                try Data(repeating: 7, count: 372 << 10).write(to: held.appending(path: "1-tide.csv"))
                try Data(repeating: 7, count: 228 << 10).write(to: held.appending(path: "2-wind.csv"))
            } catch {
                return nil
            }
            return held.path
        }
        guard name.hasSuffix(".png") else { return dropFile(name) }
        let wide = 320, high = 200
        var pixels = [UInt8](repeating: 0, count: wide * high * 4)
        for y in 0 ..< high {
            for x in 0 ..< wide {
                let at = (y * wide + x) * 4
                pixels[at] = UInt8(x * 255 / wide)
                pixels[at + 1] = UInt8(y * 255 / high)
                pixels[at + 2] = UInt8(255 - x * 255 / wide)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: wide, height: high, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: wide * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { return nil }
        let file = folder.appending(path: name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: file)
        } catch {
            return nil
        }
        return file.path
    }

    /// The steps on the chat in front's files: a drag over it, a drop, a chip's control clicked, a
    /// real drag.
    private func performChatDrop(_ step: Step) async -> (Bool, String)? {
        if let name = step.chatTarget {
            guard let dragged = Self.dropFile("dragged.png") else { return (false, "no file to drag could be made on this Mac") }
            var drawn = true
            let (taken, said) = await inBothLooks(name) { file in
                drawn = self.workbench.chatTarget(files: [dragged]) && drawn
                await self.captureIfAsked(.window(self.shell.window.windowNumber), to: file)
            }
            return (!workbench.chatTarget(files: []) && drawn && taken, drawn ? said : "a drag of files over the chat showed no edge")
        }
        if let names = step.chatDropFiles {
            let refused = names.last == "refused", items = names.dropLast(refused ? 1 : 0)
            let files = items.compactMap(Self.chatItem)
            guard files.count == items.count else { return (false, "\(items) could not all be made on this Mac") }
            let taken = workbench.chatDrop(files: files)
            return (taken != refused, "\(items.joined(separator: ", ")) dropped on the chat: \(taken ? "taken" : "taken by nothing")")
        }
        if let chip = step.chatChipClick, chip.count == 2 {
            let found = { self.workbench.chatChip(chip[0], control: chip[1]) }
            guard await waitUntil(step.seconds ?? 10, { found() != nil }), let control = found() else { return (false, "the chat's box shows no \(chip[1]) on \(chip[0])") }
            return (await click(control, at: NSPoint(x: control.bounds.midX, y: control.bounds.midY)), "clicked \(chip[1]) on \(chip[0])")
        }
        if let drag = step.chatDrag, drag.count == 2 {
            guard let place = workbench.chatDropPlace(box: drag[1] == "box") else { return (false, "no chat in front") }
            let (ended, failed) = await realDrag(of: drag[0], to: NSPoint(x: place.visibleRect.midX, y: place.visibleRect.midY), in: place, within: step.seconds ?? 10)
            guard let ended else { return (false, failed) }
            return (ended == .copy, "\(drag[0]) dragged over the chat's \(drag[1]) and let go: \(ended == .copy ? "taken" : "taken by nothing")")
        }
        return nil
    }

    func performDrop(_ step: Step) async -> (Bool, String)? {
        if let done = await performChatDrop(step) { return done }
        if let target = step.filesTarget, target.count == 2 {
            var drawn = true
            let (taken, said) = await inBothLooks(target[1]) { file in
                drawn = self.workbench.filesTarget(target[0]) && drawn
                await self.captureIfAsked(.window(self.shell.window.windowNumber), to: file)
            }
            return (workbench.filesTarget("") && drawn && taken, drawn ? said : "no row \(target[0]) to draw as a drag's target")
        }
        if let drop = step.filesDropFile, drop.count == 2 {
            guard let file = Self.dropFile(drop[0]) else { return (false, "\(drop[0]) could not be made on this Mac") }
            return (workbench.filesDrop(files: [file], on: drop[1]), "\(drop[0]) dropped on \(drop[1].isEmpty ? "the empty area" : drop[1])")
        }
        if let drag = step.filesDrag, drag.count >= 2 {
            return await filesDrag(drag[0], over: drag[1], taken: drag.count == 2, within: step.seconds ?? 10)
        }
        if let name = step.terminalDrag {
            return await terminalDrag(name, within: step.seconds ?? 10)
        }
        if let name = step.terminalTarget {
            guard let dragged = Self.dropFile("dragged.png") else { return (false, "no file to drag could be made on this Mac") }
            var drawn = true
            let (taken, said) = await inBothLooks(name) { file in
                drawn = self.workbench.terminalTarget(files: [dragged]) && drawn
                await self.captureIfAsked(.window(self.shell.window.windowNumber), to: file)
            }
            return (workbench.terminalTarget(files: []) && drawn && taken, drawn ? said : "a drag of files over the terminal showed no edge")
        }
        if let name = step.terminalDropFile {
            guard let file = Self.dropFile(name) else { return (false, "\(name) could not be made on this Mac") }
            return (workbench.terminalDrop(files: [file]), "\(name) dropped on the terminal")
        }
        if let held = step.dropHeld {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            if held {
                let waits = dropWaits, said = Self.toastStays
                workbench.dropWait = { length in
                    if length == said { await waits.sleep(length) } else { try await Task.sleep(for: length) }
                }
                dropPause = DropPause(door, after: step.dropHeldKiB.map { $0 << 10 } ?? 1)
                return (true, "the door holds the next drop at its first bytes")
            }
            if let paused = dropPause {
                guard await waitUntil(step.seconds ?? 10, { paused.reached }) else { return (false, "no drop reached the door") }
                paused.go()
                dropPause = nil
                return (true, "the door reads on")
            }
            let waits = dropWaits, said = Self.toastStays, within = Duration.seconds(step.seconds ?? 10)
            let ended = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    await waits.end(said)
                    return true
                }
                group.addTask {
                    try? await Task.sleep(for: within)
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            return (ended, ended ? "a drop said done is said no longer" : "no drop is said done: none to let go on")
        }
        if let file = step.downloadFile, file.count == 2, let size = Int(file[1]) {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            do {
                try? FileManager.default.removeItem(at: Self.downloads)
                try FileManager.default.createDirectory(at: Self.downloads, withIntermediateDirectories: true)
            } catch {
                return (false, "no scratch folder for downloads could be made on this Mac")
            }
            workbench.downloadsFolder = Self.downloads.path
            workbench.showInFinder = { [weak self] in self?.shownInFinder = $0 }
            door.setFile(Self.filesPath(file[0]), (0 ..< size << 10).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            door.setFolder(Self.filesRoot, (door.folder(Self.filesRoot) ?? []).filter { $0.name.shown != file[0] } + [Self.fileEntry(file[0])])
            return (true, "\(file[0]) of \(size) KiB is in the workspace; downloads land in \(Self.downloads.lastPathComponent)")
        }
        if let held = step.downloadHeld {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            if held {
                let waits = dropWaits, said = Self.toastStays
                workbench.dropWait = { length in
                    if length == said { await waits.sleep(length) } else { try await Task.sleep(for: length) }
                }
                readPause = ReadPause(door, before: 2)
                return (true, "the door holds the next download before its second read")
            }
            guard let paused = readPause, await waitUntil(step.seconds ?? 20, { paused.reached }) else { return (false, "no download reached the door's second read") }
            door.beforeRead(nil)
            paused.go()
            readPause = nil
            return (true, "the door reads on")
        }
        if let landed = step.downloadLanded, landed.count == 2 {
            let path = Self.downloads.appending(path: landed[0]).path
            guard let here = FileManager.default.contents(atPath: path), let there = GoldenDesk.door?.file(Self.filesPath(landed[1])) else {
                return (false, "\(landed[0]) is not in the scratch folder, which holds \((try? FileManager.default.contentsOfDirectory(atPath: Self.downloads.path)) ?? [])")
            }
            let marked = getxattr(path, FileDownload.quarantined, nil, 0, 0, 0) > 0
            let whole = Array(here) == there, shown = shownInFinder == [path]
            return (whole && marked && shown, "\(here.count) bytes landed, \(whole ? "the workspace's own" : "not the workspace's"); \(marked ? "marked as downloaded" : "not marked"); Show in Finder was given \(shownInFinder.count) path(s)")
        }
        if let words = step.dropRefused {
            guard let door = GoldenDesk.door else { return (false, "the drive's runner door could not listen") }
            door.refuseNextDrop(.noSpace, saying: words)
            return (true, "")
        }
        if let words = step.toastSays {
            let said = await waitUntil(step.seconds ?? 10) { words.isEmpty ? self.workbench.toastsSaid.isEmpty : self.workbench.toastsSaid.contains(words) }
            return (said, "the toasts say \(workbench.toastsSaid)")
        }
        if let words = step.toastsSay {
            let said = await waitUntil(step.seconds ?? 10) { self.workbench.toastsSaid == words }
            return (said, "the toasts say \(workbench.toastsSaid)")
        }
        if let count = step.toastsStand {
            let stand = workbench.toastsStand, wide = min(ToastMeasure.width, stand.room.width - 2 * ToastMeasure.inset)
            var foot = ToastMeasure.inset, stood = stand.toasts.count == count
            for toast in stand.toasts.reversed() {
                stood = stood && [toast.trailing - ToastMeasure.inset, toast.foot - foot, toast.width - wide].allSatisfy { abs($0) < 0.01 } && toast.foot + toast.height <= stand.room.height
                foot += toast.height + ToastMeasure.between
            }
            let said = stand.toasts.map { String(format: "%.1f wide and %.1f tall, %.1f pt from the trailing edge, %.1f pt from the foot", $0.width, $0.height, $0.trailing, $0.foot) }
            return (stood, "in a tab \(stand.room.width) by \(stand.room.height): \(said)")
        }
        if let rightToLeft = step.workbenchRightToLeft {
            workbench.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
            workbench.setFrameSize(workbench.frame.size)
            workbench.layoutSubtreeIfNeeded()
            return (true, "the workbench is laid out \(rightToLeft ? "right to left" : "left to right")")
        }
        if let scene = step.contentKept {
            let stands = workbench.contentStands
            guard let stood = contentStood[scene] else {
                contentStood[scene] = stands
                return (!stands.isEmpty, "the content stands at \(stands)")
            }
            return (stood == stands, "the content stands at \(stands), and stood at \(stood)")
        }
        if let title = step.toastClick {
            guard let button = workbench.toastButton(title) else { return (false, "no toast shows \(title)") }
            return (await click(button, at: NSPoint(x: button.bounds.midX, y: button.bounds.midY)), "clicked \(title)")
        }
        return nil
    }

    /// `name` dragged for real over the tree's `row` ("" past the rows) and let go there: taken,
    /// or taken by nothing, as `taken` says it must be.
    private func filesDrag(_ name: String, over row: String, taken: Bool, within seconds: Double) async -> (Bool, String) {
        guard let list = filesShown?.list else { return (false, "no files panel on screen") }
        var target = NSPoint(x: list.visibleRect.midX, y: list.visibleRect.maxY - 6)
        if row.isEmpty {
            guard list.row(at: target) < 0 else { return (false, "the rows fill the tree: no empty area to drop on") }
        } else {
            guard let found = workbench.filesRow(named: row), let index = list.entries.firstIndex(where: { if case let .item(item) = $0 { item.id == found.id } else { false } }) else {
                return (false, "no row \(row)")
            }
            let rect = list.rect(ofRow: index)
            target = NSPoint(x: rect.midX, y: rect.midY)
            guard list.visibleRect.contains(target) else { return (false, "row \(row) is not in sight") }
        }
        let (ended, failed) = await realDrag(of: name, to: target, in: list, within: seconds)
        guard let ended else { return (false, failed) }
        return ((ended == .copy) == taken, "\(name) dragged over \(row.isEmpty ? "the empty area" : row) and let go: \(ended == .copy ? "taken" : "taken by nothing")")
    }

    /// `name` dragged for real over the middle of the focused terminal and let go there.
    private func terminalDrag(_ name: String, within seconds: Double) async -> (Bool, String) {
        guard let pane else { return (false, "no terminal focused") }
        let (ended, failed) = await realDrag(of: name, to: NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), in: pane, within: seconds)
        guard let ended else { return (false, failed) }
        return (ended == .copy, "\(name) dragged over the terminal and let go: \(ended == .copy ? "taken" : "taken by nothing")")
    }

    /// A real dragging session, as a drag from Finder is one: begun in a small window of the
    /// drive's own, led to `target` of `view` by mouse events on the app's own queue, which
    /// AppKit's drag loop follows, and let go there (``DragSource``). AppKit finds the view under
    /// it, asks it as the drag moves, drops, and ends the drag in every view it touched. How it
    /// ended; nil, with why, for a drag that never ended, as none begins while an earlier one was
    /// left unfinished, and for one that was not led to the target, so that a drop some other view
    /// took is never read as the target's.
    private func realDrag(of name: String, to target: NSPoint, in view: NSView, within seconds: Double) async -> (ended: NSDragOperation?, failed: String) {
        guard let shell = view.window else { return (nil, "nothing on screen to drag over") }
        guard let file = Self.dropFile(name) else { return (nil, "\(name) could not be made on this Mac") }
        let onScreen = shell.convertPoint(toScreen: view.convert(target, to: nil))
        let window = NSWindow(contentRect: NSRect(x: shell.frame.minX, y: shell.frame.minY, width: 24, height: 24), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.unregisterDraggedTypes()
        window.orderFront(nil)
        defer { window.close() }
        func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            )
        }
        let start = NSPoint(x: 12, y: 12), end = NSPoint(x: onScreen.x - window.frame.minX, y: onScreen.y - window.frame.minY)
        let way = (1 ... 4).map { step -> NSPoint in
            let part = CGFloat(step) / 4
            return NSPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
        }
        let moves = way.compactMap { mouse(.leftMouseDragged, at: $0) }
        guard let down = mouse(.leftMouseDown, at: start), let there = mouse(.leftMouseDragged, at: end), let up = mouse(.leftMouseUp, at: end), moves.count == way.count else {
            return (nil, "AppKit gave no mouse events")
        }
        let source = DragSource(frame: NSRect(x: 0, y: 0, width: 24, height: 24), way: moves, there: there, up: up, target: onScreen)
        window.contentView = source
        let item = NSDraggingItem(pasteboardWriter: URL(filePath: file) as NSURL)
        item.setDraggingFrame(source.bounds, contents: NSImage(size: source.bounds.size))
        source.beginDraggingSession(with: [item], event: down, source: source)
        if !(await waitUntil(seconds, { source.ended != nil })) {
            source.letGo()
            guard await waitUntil(3, { source.ended != nil }) else { return (nil, "the drag never ended: none can begin while an earlier one was left unfinished; \(source.said)") }
        }
        guard let ended = source.ended, source.arrived, DragSource.near(ended.at, onScreen) else { return (nil, "the drag was not led to its target: \(source.said)") }
        return (ended.operation, "")
    }
}

/// Where a real drag of the drive begins, and what leads it once it began: one mouse event at a
/// time while the drag's own loop runs, along `way`, then `there`, at the target, again and again
/// until the session says the drag moved there, and only then the button's release, so that a
/// drag is never let go before it is where the step lets it go. Queued before the session began,
/// the app's own loop takes the events.
@MainActor
private final class DragSource: NSView, NSDraggingSource {
    private var way: [NSEvent]
    private let there: NSEvent, up: NSEvent, target: NSPoint
    private var moved = 0, last: NSPoint?
    private(set) var arrived = false
    private var reached = false
    private(set) var ended: (operation: NSDragOperation, at: NSPoint)?

    init(frame: NSRect, way: [NSEvent], there: NSEvent, up: NSEvent, target: NSPoint) {
        self.way = way
        self.there = there
        self.up = up
        self.target = target
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Whether two places the session tells of are one: it may tell the drag image's corner, which
    /// is within the image of the pointer.
    static func near(_ point: NSPoint, _ other: NSPoint) -> Bool {
        abs(point.x - other.x) <= 24 && abs(point.y - other.y) <= 24
    }

    private static func place(_ point: NSPoint?) -> String {
        point.map { "\(Int($0.x)),\(Int($0.y))" } ?? "nowhere"
    }

    /// What the session told of the drag, for a step that failed.
    var said: String {
        let end = ended.map { "ended at \(Self.place($0.at)) \($0.operation == .copy ? "taken" : "taken by nothing")" } ?? "not ended"
        return "led to \(Self.place(target)), it moved \(moved) times, last to \(Self.place(last)), \(end); the pointer is at \(Self.place(NSEvent.mouseLocation))"
    }

    /// The button's release comes next, for a drag never told to have reached its target: no
    /// drag is left held.
    func letGo() {
        way = []
        reached = true
    }

    func draggingSession(_: NSDraggingSession, willBeginAt _: NSPoint) {
        Timer.onMain(every: 0.01) { [weak self] in
            guard let self, ended == nil else { return true }
            let lettingGo = way.isEmpty && reached
            NSApp.postEvent(lettingGo ? up : way.isEmpty ? there : way.removeFirst(), atStart: false)
            return lettingGo
        }
    }

    func draggingSession(_: NSDraggingSession, movedTo point: NSPoint) {
        moved += 1
        last = point
        if way.isEmpty, Self.near(point, target) { (arrived, reached) = (true, true) }
    }

    func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        ended = (operation, point)
    }
}

/// The door held before the read numbered `read` of those it is asked from now, until told to go on.
final class ReadPause: Sendable {
    private let gate = DispatchSemaphore(value: 0)
    private let asked = Mutex((reads: 0, reached: false))

    init(_ door: FakeRunnerDoor, before read: Int) {
        door.beforeRead { [self] _ in
            let stop = asked.withLock { asked in
                asked.reads += 1
                asked.reached = asked.reached || asked.reads == read
                return asked.reads == read
            }
            if stop { gate.wait() }
        }
    }

    var reached: Bool {
        asked.withLock { $0.reached }
    }

    func go() {
        gate.signal()
    }
}
