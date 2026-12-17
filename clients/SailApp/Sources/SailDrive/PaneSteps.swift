import AppKit
import Foundation
import SailDesign
import SailShell
import SailTerminalView

/// The drive's steps on what every terminal is wired to, whatever shows it (``TerminalPane/wire(_:)``): this Mac's on Terminals, a
/// Cloud session's there or in its thread's drawer. Each acts on the terminal the place shown shows (``Driver/pane``) through the
/// app's own event path: a drop as AppKit hands one to the pane, a ⌘-click and a right-click queued for the app as a person's arrive,
/// a drag of the Files' divider as the pointer makes it; and reads what came of it where a person sees it.
extension Driver {
    func performPane(_ step: Step) async -> (Bool, String)? {
        if let name = step.terminalDropFile {
            return await dropOnTerminal(name, within: step.seconds ?? 10)
        }
        if let name = step.terminalDropUnlanded {
            return await dropOnTerminal(name, within: 0, landing: false)
        }
        if let text = step.terminalPrints {
            guard let door = GoldenDesk.door, let pane, let session = pane.session?.state.session else { return (false, "no Cloud terminal shows, for the runner's door to print in") }
            door.print(session, text + "\r\n")
            let shown = await waitUntil(step.seconds ?? 10) { pane.terminal.visibleText.contains(text) }
            return (shown, "\(session) printed \(text.debugDescription); the terminal shows \(pane.terminal.visibleText.suffix(120).debugDescription)")
        }
        if let wanted = step.terminalTyped {
            guard let door = GoldenDesk.door, let session = pane?.session?.state.session else { return (false, "no Cloud terminal shows, whose typing the runner's door reads") }
            let text = wanted.replacingOccurrences(of: "<session>", with: session), typed = { String(decoding: door.typed(into: session), as: UTF8.self) }
            let done = await waitUntil(step.seconds ?? 10) { typed().hasSuffix(text) }
            return (done, "\(session) was typed \(typed().suffix(160).debugDescription); one ending \(text.debugDescription) wanted")
        }
        if let text = step.fileCommandClick {
            guard let view = pane?.terminal, let cell = view.cell(of: text) else { return (false, "the terminal shows no \(text.debugDescription)") }
            let clicked = await click(view, at: view.point(of: cell), modifiers: .command)
            return (clicked, "⌘-clicked \(text.debugDescription) at column \(cell.x + 1), row \(cell.y + 1)")
        }
        if let line = step.fileAtLine {
            let file = { self.filesHere?.filePaneShown }
            let there = await waitUntil(step.seconds ?? 10) { file()?.editable == true && file()?.atLine == line && file()?.caretLine == line }
            let said = [pane?.status.says, filesHere?.filesOnScreen?.words].compactMap(\.self).joined(separator: "; ")
            return (there, (file().map { "the file pane: the band at \($0.atLine.map(String.init) ?? "no line"), the caret on line \($0.caretLine)" } ?? "no file pane open") + "; said: \(said)")
        }
        if let pair = step.urlCommandClick, pair.count == 2 {
            guard let view = pane?.terminal, let cell = view.cell(of: pair[0]) else { return (false, "the terminal shows no \(pair[0].debugDescription)") }
            var opened: [String] = []
            let browser = view.openURL
            view.openURL = { opened.append($0.absoluteString) }
            defer { view.openURL = browser }
            let clicked = await click(view, at: view.point(of: cell), modifiers: .command)
            let done = await waitUntil(step.seconds ?? 5) { !opened.isEmpty }
            return (clicked && done && opened == [pair[1]], "⌘-clicked \(pair[0].debugDescription) at column \(cell.x + 1), row \(cell.y + 1): opened \(opened)")
        }
        if let titles = step.terminalMenu {
            guard let view = pane?.terminal, !view.isHiddenOrHasHiddenAncestor else { return (false, "no terminal shows") }
            let menu = MenuTracked(holding: "Copy")
            guard rightClick(NSPoint(x: view.bounds.midX, y: view.bounds.midY), in: view) else {
                menu.abandon()
                return (false, "no right-click could be made in the terminal")
            }
            let opened = await menu.chosen(within: step.seconds ?? 3, by: self)
            return (opened && menu.titles == titles, opened ? "the terminal's menu offers \(menu.titles); \(titles) wanted" : "a right-click opened no menu of the terminal's")
        }
        if let by = step.filesWiden {
            return await widenFiles(by: by, within: step.seconds ?? 5)
        }
        if let titles = step.windowMenuTerminals {
            let listed = { (NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []).filter { ShellApp.isListed($0) && !$0.isSeparatorItem && !$0.isHidden }.map(\.title) }
            let said = await waitUntil(step.seconds ?? 5) { listed() == titles }
            return (said, "the Window menu lists \(listed()); \(titles) wanted")
        }
        return nil
    }

    /// A file of `name` made on this Mac dropped on the terminal shown, as AppKit hands a drag from Finder to the pane it is over
    /// (its edge shown as the drag enters, then the drop), or on `target`, one of a split's, and its path typed at the prompt: this
    /// Mac's path in its own shell; on a
    /// Cloud session, once it landed in the session's drops folder, the stored path, as the runner's door reads its typing.
    func dropOnTerminal(_ name: String, within seconds: Double, landing: Bool = true, on target: TerminalPane? = nil) async -> (Bool, String) {
        guard let pane = target ?? pane else { return (false, "no terminal shows") }
        guard let file = Self.dropFile(name) else { return (false, "\(name) could not be made on this Mac") }
        let board = NSPasteboard(name: NSPasteboard.Name("sail.drive.drop.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([URL(filePath: file) as NSURL])
        let drag = Dragged(board)
        guard pane.draggingEntered(drag) == .copy else { return (false, "the terminal took no files over it") }
        guard pane.performDragOperation(drag) else { return (false, "the terminal refused the drop") }
        guard landing else { return (true, "\(name) dropped on the terminal") }
        guard pane.place.onRunner else {
            let shown = { pane.terminal.visibleText.replacingOccurrences(of: "\n", with: "") }
            let typed = await waitUntil(seconds) { shown().contains(file) }
            return (typed, typed ? "\(name) dropped: its path typed at the prompt" : "\(name) dropped; the terminal shows \(pane.terminal.visibleText.suffix(160).debugDescription)")
        }
        guard let door = GoldenDesk.door, let session = pane.session?.state.session else { return (false, "the Cloud terminal has no session at the runner's door") }
        let typed = { String(decoding: door.typed(into: session), as: UTF8.self) }
        let landed = await waitUntil(seconds) { typed().contains("/\(session)/") && typed().contains(name) }
        let toasts = filesHere?.toastsSaid ?? []
        return (landed, "\(name) dropped on \(session): typed \(typed().suffix(160).debugDescription); the Files say \(toasts)")
    }

    /// The divider on the Files' inner edge dragged `by` points outward, from its middle, as the pointer drags it (a press, a drag,
    /// a release queued for the app): the Files shown that much wider, or narrower for a negative `by`.
    private func widenFiles(by: Double, within seconds: Double) async -> (Bool, String) {
        guard let files = filesHere as? NSView, !files.isHiddenOrHasHiddenAncestor, let window = files.window, let content = window.contentView else { return (false, "no Files show") }
        let label = ThreadWords.width(of: ThreadPart.files.said)
        guard let divider = Self.views(in: content).first(where: { $0.accessibilityLabel() == label && !$0.isHiddenOrHasHiddenAncestor }) else { return (false, "the Files show no divider") }
        let before = Double(files.frame.width), outward = files.userInterfaceLayoutDirection == .rightToLeft ? by : -by
        let start = clickPoint(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), in: divider), end = NSPoint(x: Double(start.x) + outward, y: Double(start.y))
        for (type, at) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ) else { return (false, "no drag could be made") }
            NSApp.postEvent(event, atStart: false)
        }
        let widened = await waitUntil(seconds) {
            files.superview?.layoutSubtreeIfNeeded()
            return abs(Double(files.frame.width) - before - by) <= 0.5
        }
        return (widened, "the Files' divider dragged \(by) pt out: \(before) pt wide, then \(files.frame.width)")
    }
}
