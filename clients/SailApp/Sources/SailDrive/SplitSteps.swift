import AppKit
import Foundation
import SailShell
import SailTerminal

/// The drive's steps on this Mac's terminals split in Terminals: the split as it shows (each terminal's frame against the model's,
/// the washes, the keys, the side panel's rows), a click on one of its terminals, a divider dragged by the pointer and moved by
/// its key, a line drawn in one of them, a file dropped on one, a row clicked, and the Window menu's split items as AppKit
/// validates them. Every pointer event is queued for the app as a person's arrives; every key goes through the app's `sendEvent`.
extension Driver {
    func performSplits(_ step: Step) async -> (Bool, String)? {
        if let wanted = step.splits, wanted.count == 2 {
            var said = ""
            let shows = await waitUntil(step.seconds ?? 5) {
                said = self.splitSaid(count: wanted[0], focused: wanted[1])
                return said.isEmpty
            }
            return (shows, shows ? "the split shows \(splitPanes.map(\.name)), \(shell.terminals.model.chosen ?? "none") focused" : said)
        }
        if let zoomed = step.splitZoomed {
            let place = shell.terminals
            let shows = await waitUntil(step.seconds ?? 5) {
                guard let split = place.model.shownSplit else { return false }
                return (split.zoomed != nil) == zoomed && place.shownSessions.count == (zoomed ? 1 : split.sessions.count)
                    && place.panes.values.filter { !$0.isHidden }.count == place.shownSessions.count
            }
            return (shows, "the split's zoomed terminal: \(place.model.shownSplit?.zoomed ?? "none"); shown \(place.shownSessions.sorted())")
        }
        if step.splitsEqual == true {
            let place = shell.terminals, room = place.terminalRoom, scale = Double(shell.window.backingScaleFactor)
            let size = SplitLayout.Size(width: Double(room.width), height: Double(room.height))
            let equal = { () -> Bool in
                guard var split = place.model.shownSplit else { return false }
                let before = split.layout
                split.equalize(in: size, minimum: .zero, scale: scale)
                return split.layout == before
            }
            let shares = await waitUntil(step.seconds ?? 5) { equal() }
            return (shares, "the split's terminals \(shares ? "have" : "do not have") equal shares: \(place.model.shownSplit.map { "\($0.layout)" } ?? "no split")")
        }
        if let index = step.clickSplit {
            guard let pane = splitPane(index) else { return (false, "the split has no terminal \(index): \(splitPanes.map(\.name))") }
            let clicked = await click(pane, at: NSPoint(x: pane.bounds.midX, y: pane.bounds.midY))
            let focused = await waitUntil(step.seconds ?? 5) { self.shell.terminals.model.chosen == pane.name && self.shell.window.firstResponder === pane.terminal }
            return (clicked && focused, "clicked the split's terminal \(index), \(pane.name): \(shell.terminals.model.chosen ?? "none") chosen")
        }
        if let drag = step.dragDivider, drag.count == 2 {
            return await dragDivider(Int(drag[0]), by: drag[1], within: step.seconds ?? 5)
        }
        if let key = step.dividerKey, key.count == 2, let by = Double(key[1]) {
            return await dividerByKey(key[0], by: by, within: step.seconds ?? 5)
        }
        if let line = step.splitLine, line.count == 2, let index = Int(line[0]) {
            guard let pane = splitPane(index) else { return (false, "the split has no terminal \(index)") }
            let lines = { pane.terminal.visibleText.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
            let found = await waitUntil(step.seconds ?? 10) { lines().contains(line[1]) }
            return (found, found ? "\(pane.name) shows \(line[1].debugDescription)" : "\(pane.name) shows no line \(line[1].debugDescription): \(lines().suffix(4))")
        }
        if let drop = step.splitDrop, drop.count == 2, let index = Int(drop[0]) {
            guard let pane = splitPane(index), let window = pane.window, let content = window.contentView else { return (false, "the split has no terminal \(index)") }
            let middle = pane.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), to: nil)
            let hit = content.hitTest(content.superview?.convert(middle, from: nil) ?? middle)
            let under = hit.flatMap { sequence(first: $0, next: \.superview).lazy.compactMap { $0 as? TerminalPane }.first }
            guard under === pane else { return (false, "the window finds \(under?.name ?? "no terminal") under the middle of \(pane.name)") }
            let dropped = await dropOnTerminal(drop[1], within: step.seconds ?? 10, on: pane)
            return (dropped.0, "on \(pane.name), \(pane.name == shell.terminals.model.chosen ? "focused" : "not focused"): \(dropped.1)")
        }
        if let title = step.terminalRowClick {
            let place = shell.terminals
            guard let session = place.rows.first(where: { $0.title == title })?.session else { return (false, "the side panel lists no \(title): \(place.rows.map(\.title))") }
            guard let (content, point) = await middle(of: ShellIDs.terminal(session), within: step.seconds ?? 5) else { return (false, "no row of \(title) is shown") }
            let clicked = await click(content, at: point)
            let chosen = await waitUntil(step.seconds ?? 5) { place.model.chosen == session }
            return (clicked && chosen, "clicked the row \(title): \(terminalsSaid)")
        }
        if let wanted = step.windowMenuItem, wanted.count >= 2 {
            let window = NSApp.mainMenu?.items.last?.submenu?.items ?? []
            guard let found = (window + window.compactMap(\.submenu).flatMap(\.items)).first(where: { $0.title == wanted[0] }) else {
                return (false, "the Window menu has no \(wanted[0])")
            }
            let item: NSMenuItem = found
            let on = shell.validateMenuItem(item)
            let said = on ? "on" : "off"
            return (said == wanted[1] && (on || item.toolTip == wanted.dropFirst(2).first), "Window ▸ \(item.title) is \(said), saying \(item.toolTip ?? "nothing")")
        }
        return nil
    }

    /// The shown split's terminals in its reading order; this Mac's terminal chosen alone where it is in none.
    var splitPanes: [TerminalPane] {
        let place = shell.terminals
        let sessions = place.model.shownSplit?.sessions ?? place.model.chosen.map { [$0] } ?? []
        return sessions.compactMap { place.panes[$0] }
    }

    func splitPane(_ index: Int) -> TerminalPane? {
        splitPanes.indices.contains(index) ? splitPanes[index] : nil
    }

    /// What is not as a split of `count` terminals, its terminal `focused` focused, shows (``Step/splits``); empty where all is.
    private func splitSaid(count: Int, focused: Int) -> String {
        let place = shell.terminals, room = place.terminalRoom
        guard let chosen = place.model.chosen else { return "no terminal of this Mac's is chosen" }
        let sessions = place.model.shownSplit?.sessions ?? [chosen]
        var wrong: [String] = []
        if sessions.count != count { wrong.append("\(sessions.count) terminals in the split, \(count) wanted") }
        if sessions.firstIndex(of: chosen) != focused { wrong.append("terminal \(sessions.firstIndex(of: chosen) ?? -1) focused, \(focused) wanted") }
        let scale = Double(shell.window.backingScaleFactor)
        let size = SplitLayout.Size(width: Double(room.width), height: Double(room.height))
        let frames = place.model.shownSplit?.frames(in: size, scale: scale).panes.mapValues {
            NSRect(x: Double(room.minX) + $0.x, y: Double(room.minY) + $0.y, width: $0.width, height: $0.height)
        } ?? [chosen: room]
        for (session, pane) in place.panes {
            if let frame = frames[session] {
                if pane.isHidden { wrong.append("\(session) hidden") }
                if pane.frame != frame { wrong.append("\(session) at \(pane.frame), the model's \(frame)") }
                if pane.dimmed != (session != chosen) { wrong.append("\(session) \(pane.dimmed ? "washed" : "clear")") }
            } else if !pane.isHidden {
                wrong.append("\(session) shown outside the split")
            }
        }
        if shell.window.firstResponder !== place.panes[chosen]?.terminal { wrong.append("the keys are with \(shell.window.firstResponder.map { "\(type(of: $0))" } ?? "nothing"), not the focused terminal") }
        let rows = place.rows.map(\.session)
        if let first = rows.firstIndex(of: sessions[0]) ?? Optional(rows.count), Array(rows.dropFirst(first).prefix(sessions.count)) != sessions {
            wrong.append("the side panel lists \(rows), the split's \(sessions) not together")
        }
        if shell.channels.terminalsPanel.chosen != chosen { wrong.append("the side panel chose \(shell.channels.terminalsPanel.chosen ?? "none")") }
        return wrong.joined(separator: "; ")
    }

    /// The shown split's lines, from its model, laid out in the terminals' room.
    private var splitLines: [SplitLayout.Divider] {
        let place = shell.terminals, room = place.terminalRoom
        return place.model.shownSplit?.frames(in: SplitLayout.Size(width: Double(room.width), height: Double(room.height)), scale: Double(shell.window.backingScaleFactor)).dividers ?? []
    }

    private static func position(_ divider: SplitLayout.Divider) -> Double {
        divider.axis == .sideBySide ? divider.line.minX : divider.line.minY
    }

    /// The divider at `index` dragged `by` points along its axis, as the pointer drags it (a press, a drag, a release queued for
    /// the app): its line moves that far, and the terminals each side take their new frames.
    private func dragDivider(_ index: Int, by: Double, within seconds: Double) async -> (Bool, String) {
        guard let content = shell.window.contentView, let divider = Self.views(in: content).first(where: { $0.accessibilityIdentifier() == ShellIDs.splitDivider(index) }),
              splitLines.indices.contains(index)
        else { return (false, "the split shows no divider \(index)") }
        let line = splitLines[index], before = Self.position(line)
        let middle = NSPoint(x: divider.bounds.midX, y: divider.bounds.midY)
        let start = clickPoint(middle, in: divider)
        let end = divider.convert(line.axis == .sideBySide ? NSPoint(x: Double(middle.x) + by, y: Double(middle.y)) : NSPoint(x: Double(middle.x), y: Double(middle.y) + by), to: nil)
        for (type, at) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: shell.window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ) else { return (false, "no drag could be made") }
            NSApp.postEvent(event, atStart: false)
        }
        let moved = await waitUntil(seconds) {
            self.shell.window.layoutIfNeeded()
            return self.splitLines.indices.contains(index) && abs(Self.position(self.splitLines[index]) - before - by) <= 0.5 && self.splitSaid(count: self.splitPanes.count, focused: self.focusedIndex).isEmpty
        }
        let after = splitLines.indices.contains(index) ? Self.position(splitLines[index]) : .nan
        return (moved, "the divider \(index) dragged \(by) pt: at \(before), then \(after); \(splitSaid(count: splitPanes.count, focused: focusedIndex))")
    }

    private var focusedIndex: Int {
        splitPanes.firstIndex { $0.name == shell.terminals.model.chosen } ?? -1
    }

    /// ⌃⌘`arrow` pressed: the focused split's nearest divider across that way moves `by` points, and no other.
    private func dividerByKey(_ arrow: String, by: Double, within seconds: Double) async -> (Bool, String) {
        guard let key = Keys.named(arrow, modifiers: ["control", "command"]) else { return (false, "no key named \(arrow)") }
        let before = splitLines.map(Self.position)
        send(key)
        let moved = await waitUntil(seconds) { self.splitLines.map(Self.position) != before }
        let after = splitLines.map(Self.position)
        let changed = zip(before, after).filter { $0 != $1 }
        let right = changed.count == 1 && changed.allSatisfy { abs($1 - $0 - by) <= 0.5 }
        return (moved && right, "⌃⌘\(arrow): the dividers at \(before), then \(after); one moved \(by) wanted")
    }
}
