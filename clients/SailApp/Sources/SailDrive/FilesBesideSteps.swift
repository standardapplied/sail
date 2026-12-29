import AppKit
import SailControls
import SailFiles
import SailKitTestSupport
import SailShell

/// The drive's steps on a file standing beside the Files' tree, wherever the Files show (beside a terminal of this Mac, beside a
/// Cloud terminal, beside a thread's conversation), each through the app's own event path: Show Files, Close and Up One Level
/// pressed, the file's divider dragged as the pointer drags it, a drag of this Mac's files let go at a
/// point of the column and handed to the view AppKit finds there; and what came of it read where a person sees it.
extension Driver {
    func performFilesBeside(_ step: Step) async -> (Bool, String)? {
        let standing = { self.filesHere?.fileStanding }
        if let wanted = step.fileStands {
            let right = await waitUntil(step.seconds ?? 5) {
                guard let now = standing(), !now.close.isHiddenOrHasHiddenAncestor else { return false }
                return wanted == "beside" ? now.beside && now.showBehind.isHidden : !now.beside && !now.showBehind.isHiddenOrHasHiddenAncestor
            }
            let said = standing().map {
                "the file stands \($0.beside ? "beside" : "over") the tree at \(Int($0.pane.frame.width)) pt, its title \($0.close.isHiddenOrHasHiddenAncestor ? "without" : "with") Close and "
                    + "\($0.showBehind.isHiddenOrHasHiddenAncestor ? "without" : "with") Show Files"
            }
            return (right, "\(said ?? "no file stands"); \(wanted) wanted")
        }
        if step.fileShowBehind == true {
            guard let button = standing()?.showBehind, !button.isHiddenOrHasHiddenAncestor else { return (false, "the file's title offers no Show Files") }
            let pressed = await press(button, named: "Show Files")
            guard pressed.0 else { return pressed }
            let tree = await waitUntil(step.seconds ?? 5) { self.filesShown != nil && standing() == nil }
            return (tree, "\(pressed.1); " + (tree ? "the tree came forward, the file kept behind it" : "the tree stayed behind the file"))
        }
        if step.fileCloseClick == true {
            guard let close = standing()?.close, !close.isHiddenOrHasHiddenAncestor else { return (false, "the file shows no Close") }
            let pressed = await press(close, named: "Close")
            guard pressed.0 else { return pressed }
            let gone = await waitUntil(step.seconds ?? 5) { self.filesHere?.filePaneShown == nil }
            return (gone, "\(pressed.1); " + (gone ? "the file closed" : "the file stayed open"))
        }
        if let wanted = step.filesToastsSay {
            let said = { self.filesHere?.toastsSaid ?? [] }
            let says = await waitUntil(step.seconds ?? 10) { wanted.allSatisfy { word in said().contains { $0.contains(word) } } }
            return (says, "the Files' toasts say \(said()); \(wanted) wanted among them")
        }
        if step.fileGone == true {
            let gone = await waitUntil(step.seconds ?? 5) { self.filesHere?.filePaneShown == nil }
            return (gone, gone ? "no file is open" : "the file stayed open")
        }
        if let wanted = step.fileKeys {
            let holder = { self.shell.window.firstResponder as? NSView }
            let holds = await waitUntil(step.seconds ?? 5) {
                guard let holder = holder() else { return false }
                switch wanted {
                case "tree": return holder === self.filesShown?.list
                case "file": return standing().map { holder === $0.pane || holder.isDescendant(of: $0.pane) } ?? false
                default: return false
                }
            }
            return (holds, "the keys are with \(holder().map { "\(type(of: $0))" } ?? "nothing"); the \(wanted) wanted")
        }
        if let words = step.fileSays {
            let says = await waitUntil(step.seconds ?? 10) { self.filesHere?.filePaneShown?.sentence?.contains(words) == true }
            return (says, "the file says \(filesHere?.filePaneShown?.sentence?.debugDescription ?? "nothing"); \(words.debugDescription) wanted in it")
        }
        if let by = step.fileWiden {
            return await widenFile(by: by, within: step.seconds ?? 5)
        }
        if let place = step.dropAt, place.count == 2 {
            return await drop(place[1], at: place[0], into: step.into ?? "", within: step.seconds ?? 10)
        }
        if let name = step.filesChosen {
            let chosen = await waitUntil(step.seconds ?? 10) {
                guard let shown = self.filesShown, let key = shown.list.chosen else { return false }
                return key.hasSuffix("/" + name)
            }
            return (chosen, "the tree chose \(filesShown?.list.chosen ?? "nothing"); \(name) wanted")
        }
        if let words = step.filesHeadSays {
            let says = await waitUntil(step.seconds ?? 10) { self.filesShown?.head.root.stringValue == words }
            return (says, "the tree's head says \(filesShown?.head.root.stringValue.debugDescription ?? "nothing"); \(words.debugDescription) wanted")
        }
        if step.filesUpClick == true {
            guard let up = filesShown?.head.up, up.isEnabled, !up.isHiddenOrHasHiddenAncestor else { return (false, "the tree's head offers no Up One Level") }
            let before = filesShown?.root
            let pressed = await press(up, named: "Up One Level")
            guard pressed.0 else { return pressed }
            let moved = await waitUntil(step.seconds ?? 10) { self.filesShown?.root != before }
            return (moved, "\(pressed.1); the tree shows \(filesShown?.root ?? "nothing"), from \(before ?? "nothing")")
        }
        return nil
    }

    /// The divider at the file's leading edge dragged `by` points toward the surface beside the Files (a press, a drag, a release
    /// queued for the app): the file that much wider, or narrower for a negative `by`, the width remembered.
    private func widenFile(by: Double, within seconds: Double) async -> (Bool, String) {
        guard let now = filesHere?.fileStanding, now.beside, let divider = now.divider, let window = divider.window else { return (false, "no file stands beside the tree") }
        let before = Double(now.pane.frame.width), outward = divider.userInterfaceLayoutDirection == .rightToLeft ? by : -by
        let start = clickPoint(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), in: divider), end = NSPoint(x: Double(start.x) + outward, y: Double(start.y))
        for (type, at) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ) else { return (false, "no drag could be made") }
            NSApp.postEvent(event, atStart: false)
        }
        let width = { Double(self.filesHere?.fileStanding?.pane.frame.width ?? 0) }
        let widened = await waitUntil(seconds) { abs(width() - (before + by)) < 1 }
        let kept = UserDefaults.standard.double(forKey: "files.file.width")
        return (widened, "the file \(Int(before)) pt wide, then \(Int(width())) pt; \(Int(before + by)) wanted; \(Int(kept)) pt remembered")
    }

    /// A file of this Mac's called `name` dragged to `place` of the Files shown and let go: handed, as AppKit hands a drag, to the
    /// deepest view there that takes files (``FilesDrag``), then looked for in folder `into` ("" the folder the tree shows).
    /// `place`: "head" (the tree's head), "middle", "bottom" (the column's last points), "row:<name>" (that row's middle), "file"
    /// (the open file's middle).
    private func drop(_ name: String, at place: String, into: String, within seconds: Double) async -> (Bool, String) {
        guard let column = filesHere as? NSView, let window = column.window, let shown = filesShown else { return (false, "no Files show") }
        guard let file = Self.dropFile(name) else { return (false, "\(name) could not be made on this Mac") }
        window.layoutIfNeeded()
        let frame = column.convert(column.bounds, to: nil), root = shown.root
        let point: NSPoint
        switch place {
        case "head": point = shown.head.convert(NSPoint(x: shown.head.bounds.midX, y: shown.head.bounds.midY), to: nil)
        case "middle": point = NSPoint(x: frame.maxX - 40, y: frame.midY)
        case "bottom": point = NSPoint(x: frame.maxX - 40, y: frame.minY + 3)
        case "file":
            guard let pane = filesHere?.fileStanding?.pane else { return (false, "no file shows") }
            point = pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: nil)
        default:
            guard place.hasPrefix("row:"), let found = filesHere?.filesRow(named: String(place.dropFirst(4))),
                  let row = found.list.entries.indices.first(where: { SailList.id(found.list.entries[$0]) == found.id }) else { return (false, "no row for \(place)") }
            let rect = found.list.rect(ofRow: row)
            point = found.list.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        }
        let dropped = FilesDrag.drop([file], at: point, in: window)
        let reach = dropped.took ? "" : " (" + FilesDrag.reach(of: column, at: point) + ")"
        let folder = into.isEmpty ? root : root + "/" + into, landing = folder + "/" + name
        let onThisMac = shell.channels.terminalsChosen && shell.terminals.cloud == nil
        let landed = await waitUntil(seconds) {
            onThisMac ? FileManager.default.fileExists(atPath: landing) : GoldenDesk.door?.folder(folder)?.contains { $0.name.shown == name } == true
        }
        if onThisMac { try? FileManager.default.removeItem(atPath: landing) }
        return (
            dropped.took && landed,
            "let go at \(place) (\(Int(point.x)), \(Int(point.y))): \(dropped.said)\(reach); " + (landed ? "it landed in \(into.isEmpty ? "the folder shown" : into)" : "nothing at \(landing)")
        )
    }
}

/// A drag of this Mac's files let go at a point of a window, handed on as AppKit hands one: to the deepest view under the point,
/// front to back, whose registered types take files, as the window's own search finds it (it asks no view's `hitTest`, so a view
/// over others that takes no drags passes it on); told the drag entered, moved there and was let go. The tree's list is handed
/// what its table hands its data source (the row under the point, its proposal), as its own tracking would. No system drag session
/// runs (the drive cannot start one from another app): what is proven is the geometry and every destination's own handling.
@MainActor
enum FilesDrag {
    /// The view that takes a drag holding `types` at `point` (in the window's base coordinates): one registered for any of them.
    static func destination(at point: NSPoint, in window: NSWindow, holding types: Set<NSPasteboard.PasteboardType>) -> NSView? {
        guard let content = window.contentView else { return nil }
        return deepest(in: content, at: content.convert(point, from: nil), holding: types)
    }

    private static func deepest(in view: NSView, at point: NSPoint, holding types: Set<NSPasteboard.PasteboardType>) -> NSView? {
        guard !view.isHidden, view.alphaValue > 0, view.bounds.contains(point) || view === view.window?.contentView else { return nil }
        for sub in view.subviews.reversed() {
            if let found = deepest(in: sub, at: sub.convert(point, from: view), holding: types) { return found }
        }
        return Set(view.registeredDraggedTypes).isDisjoint(with: types) ? nil : view
    }

    /// Which of `view` and the views holding it stand over `point` (in the window's base coordinates), from the window's content
    /// down: what a drag there passes through, said where one does not hold the point.
    static func reach(of view: NSView, at point: NSPoint) -> String {
        sequence(first: view, next: \.superview).reversed().map { held in
            let at = held.convert(point, from: nil), inside = held.bounds.contains(at)
            return "\(type(of: held)) frame \(held.frame) bounds \(held.bounds) at \(at)\(held.isHidden ? " hidden" : "")\(inside ? "" : " MISSES")"
        }.joined(separator: " > ") + "; the window's hit test: " + (view.window?.contentView.map { content in
            content.hitTest(content.superview?.convert(point, from: nil) ?? point).map { "\(type(of: $0))" } ?? "nothing"
        } ?? "no window")
    }

    static func drop(_ paths: [String], at point: NSPoint, in window: NSWindow) -> (took: Bool, said: String) {
        let board = NSPasteboard(name: NSPasteboard.Name("sh.standardapplied.sail.drive.drag.\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects(paths.map { URL(filePath: $0) as NSURL })
        defer { board.releaseGlobally() }
        guard let view = destination(at: point, in: window, holding: Set(board.types ?? [])) else { return (false, "nothing there takes files") }
        let info = Dragged(board, at: point, in: window)
        if let list = view as? SailList {
            let entries = list.entries, row = list.row(at: list.convert(point, from: nil))
            let over = entries.indices.contains(row) ? SailList.id(entries[row]) : nil
            guard list.tableView(list, validateDrop: info, proposedRow: row, proposedDropOperation: .on) != [], let into = list.moves?.lands(over) else {
                return (false, "the tree's list took it not over row \(row)")
            }
            let dropRow = into.isEmpty ? -1 : entries.indices.first { SailList.id(entries[$0]) == into } ?? -1
            return (list.tableView(list, acceptDrop: info, row: dropRow, dropOperation: .on), "taken by the tree's list over row \(row), into \(into.isEmpty ? "the folder shown" : into)")
        }
        _ = view.draggingEntered(info)
        guard view.draggingUpdated(info) != [] else {
            view.draggingExited(info)
            return (false, "\(type(of: view)) took it not")
        }
        let took = view.prepareForDragOperation(info) && view.performDragOperation(info)
        return (took, "taken by \(type(of: view))")
    }
}
