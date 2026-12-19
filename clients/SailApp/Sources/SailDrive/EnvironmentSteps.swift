import AppKit
import Foundation
import SailAPI
import SailControls
import SailLook
import SailShell

/// The drive's steps on a channel's Environment: what its page says, or the template's edit session standing in its place; the
/// Change Environment sheet typed into and clicked as a person does and read as facts; and the template's actions, sheets and
/// terminal.
extension Driver {
    func performEnvironment(_ step: Step) async -> (Bool, String)? {
        let pane = shell.channels.environment
        let sheet = { pane.sheet.flatMap { $0.sheetParent == nil ? nil : $0 } }
        if let lines = step.environmentSays {
            let said = { pane.edit.session?.said ?? pane.page.said }
            let says = await waitUntil(step.seconds ?? 10) { Set(lines).isSubset(of: said()) }
            return (says, "the Environment says \(said()); \(lines) wanted")
        }
        if let done = await performTemplate(step) { return done }
        if let pick = step.environmentSheetType, pick.count == 2 {
            guard let up = sheet(), let field = Self.field(pick[0], in: up.rows) else { return (false, "Change Environment shows no field \(pick[0])") }
            let typed = await typeIn(pick[1], into: field, named: pick[0], of: up, seconds: step.seconds ?? 5)
            return (typed.0, typed.1 + "; " + Self.facts(of: up).joined(separator: ", "))
        }
        if let title = step.environmentSheetClick {
            guard let up = sheet(), let content = up.contentView, let found = Self.target(title, in: content, rows: up.rows) else { return (false, "Change Environment shows no \(title)") }
            guard await click(found.view, at: found.point) else { return (false, "\(title) could not be clicked") }
            return (true, "clicked \(title)")
        }
        if let wanted = step.environmentSheetIs {
            let facts = { sheet().map { Self.facts(of: $0) } ?? ["closed"] }
            let found = await waitUntil(step.seconds ?? 5) { Set(wanted).isSubset(of: facts()) }
            return (found, "Change Environment: " + facts().joined(separator: ", "))
        }
        return nil
    }

    /// Change Environment as the drive reads it, a fact each.
    private static func facts(of sheet: ChangeEnvironmentSheet) -> [String] {
        let model = sheet.model, primary = sheet.save.title
        var facts = ["open", sheet.title, sheet.save.isEnabled && sheet.save.busyWord == nil ? "\(primary) on" : "\(primary) off", model.fields.size.rawValue]
        for (at, field) in sheet.rows.urls.enumerated() {
            facts += ["url \(at + 1) \(field.field.stringValue)", "path \(at + 1) \(sheet.rows.paths[at].field.stringValue)"]
            if let refused = sheet.rows.paths[at].error { facts.append("path \(at + 1) refused \(refused)") }
            if let refused = field.error { facts.append("url \(at + 1) refused \(refused)") }
        }
        if let banner = sheet.refusal {
            facts.append("\(banner.tone == .warning ? "warning" : "refused") \(banner.said.string.components(separatedBy: "\n").first ?? "")")
            if banner.action?.title == EnvironmentWords.startOver { facts.append("\(EnvironmentWords.startOver) offered") }
        }
        if let busy = sheet.save.busyWord { facts.append(busy) }
        return facts
    }
}

/// The template's steps: its actions clicked where they stand, its sheets read, typed into and clicked, and its terminal.
extension Driver {
    private func performTemplate(_ step: Step) async -> (Bool, String)? {
        let pane = shell.channels.environment, edit = pane.edit
        let asking = { [edit.saveSheet, edit.discardSheet, edit.takeOverSheet].compactMap(\.self).first { $0.window.sheetParent != nil } }
        if let title = step.templateClick {
            pane.layoutSubtreeIfNeeded()
            let found = { Self.views(in: pane).compactMap { $0 as? SailButton }.first { $0.title == title && $0.busyWord == nil && $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor } }
            let empty = { Self.views(in: pane).compactMap { $0 as? EmptyState }.contains { $0.action?.title == title && !$0.isHiddenOrHasHiddenAncestor } }
            guard await waitUntil(step.seconds ?? 10, { found() != nil || empty() }) else { return (false, "the Environment offers no \(title): \(pane.edit.session?.said ?? pane.page.said)") }
            guard let button = found() else { return pressEmpty(title, in: pane) }
            // As a person scrolls to what they press: the page may hold its build card's Build Again under its fold.
            button.scrollToVisible(button.bounds.insetBy(dx: -Look.Space.s, dy: -Look.Space.s))
            let clicked = await clickWhenReached { (button, NSPoint(x: button.bounds.midX, y: button.bounds.midY)) }
            return (clicked, clicked ? "clicked \(title)" : "\(title) could not be reached")
        }
        if let wanted = step.defaultAgentMenu {
            pane.layoutSubtreeIfNeeded()
            guard let button = pane.page.defaultAgent, !button.isHiddenOrHasHiddenAncestor else { return (false, "the Environment shows no default agent: \(pane.page.said)") }
            button.scrollToVisible(button.bounds.insetBy(dx: -Look.Space.s, dy: -Look.Space.s))
            guard await clickWhenReached({ (button, NSPoint(x: button.bounds.midX, y: button.bounds.midY)) }) else { return (false, "the default agent's button could not be reached") }
            let menu = pane.page.picker
            let rows = { menu.isOpen ? menu.list.items.map { $0.row.current == true ? "\($0.row.title) ✓" : $0.row.title } : [] }
            let says = await waitUntil(step.seconds ?? 5) { rows() == wanted }
            return (says, "the default agent's menu lists \(rows()); \(wanted) wanted")
        }
        if let title = step.defaultAgentChoose {
            let menu = pane.page.picker
            let row = { menu.isOpen ? menu.list.rows.first { $0.content.title == title } : nil }
            guard await waitUntil(step.seconds ?? 5, { row() != nil }), let found = row() else { return (false, "the default agent's menu lists no \(title)") }
            return (await click(found), "clicked \(title) in the default agent's menu")
        }
        if step.environmentTop == true {
            guard let scroll = pane.page.column?.enclosingScrollView, let document = scroll.documentView else { return (false, "the Environment shows no sections") }
            document.scroll(.zero)
            let top = await waitUntil(step.seconds ?? 5) { scroll.contentView.bounds.origin.y == 0 }
            return (top, "the Environment stands \(Double(scroll.contentView.bounds.origin.y)) pt from its top")
        }
        if let wanted = step.templateSheetIs {
            let facts = { asking().map(Self.facts) ?? ["closed"] }
            let found = await waitUntil(step.seconds ?? 5) { Set(wanted).isSubset(of: facts()) }
            return (found, "the template's sheet: " + facts().joined(separator: ", "))
        }
        if let text = step.templateSheetType {
            guard let up = asking(), let field = up.field else { return (false, "no sheet of the template's shows a field") }
            let typed = await typeIn(text, into: field, named: "the note", of: up.window, seconds: step.seconds ?? 5)
            return (typed.0, typed.1 + "; " + Self.facts(of: up).joined(separator: ", "))
        }
        if let title = step.templateSheetClick {
            guard let up = asking(), let button = [up.confirm, up.cancel].first(where: { $0.title == title }), await click(button) else { return (false, "no sheet of the template's shows \(title)") }
            return (true, "clicked \(title)")
        }
        let terminal = { edit.terminal?.pane }
        if let text = step.templateTerminalPrints {
            guard let door = GoldenDesk.door else { return (false, "no runner serves the drive") }
            let session = { terminal()?.session?.state.session }
            let attached = await waitUntil(step.seconds ?? 10) { session().map(door.attached) ?? false }
            guard attached, let name = session() else { return (false, "the template's terminal \(session() ?? "has no session") never attached; the door holds \(door.sessions)") }
            door.print(name, text)
            let shown = await waitUntil(step.seconds ?? 10) { terminal()?.terminal.visibleText.contains(text) == true }
            return (shown, "\(name) printed \(text.debugDescription); the terminal shows \(terminal()?.terminal.visibleText.suffix(80).debugDescription ?? "nothing")")
        }
        if let wanted = step.templateTerminalTyped {
            guard let door = GoldenDesk.door, let name = terminal()?.session?.state.session else { return (false, "the template's terminal has no session on the runner's door") }
            let typed = { String(decoding: door.typed(into: name), as: UTF8.self) }
            let same = await waitUntil(step.seconds ?? 5) { typed() == wanted }
            return (same, "\(name) was typed \(typed().debugDescription); \(wanted.debugDescription) wanted")
        }
        if let wanted = step.templateKeys {
            let holder = { () -> String in
                guard let view = KeyHolder.of(self.shell.window.firstResponder) as? NSView, let held = edit.terminal, view.isDescendant(of: held) else { return "elsewhere" }
                return "terminal"
            }
            let holds = await waitUntil(step.seconds ?? 5) { holder() == wanted }
            return (holds, "the keys are \(holder() == "terminal" ? "in the template's terminal" : "elsewhere"); \(wanted) wanted, first responder \(String(describing: shell.window.firstResponder))")
        }
        if let wanted = step.templateTerminalIs {
            let facts = { () -> String in
                guard let held = edit.terminal else { return "none" }
                return held.pane == nil ? held.saidTitle ?? "asked" : "open"
            }
            let found = await waitUntil(step.seconds ?? 10) { facts() == wanted }
            return (found, "the template's terminal: \(facts()); \(wanted) wanted")
        }
        return nil
    }

    /// A sheet of the template's as the drive reads it, a fact each: "open", its title, "<confirm> on" or "<confirm> off", its
    /// word in flight, and what it says under its note, "refused <words>" or "help <words>".
    private static func facts(of sheet: Sheet) -> [String] {
        let confirm = sheet.confirm
        var facts = ["open", sheet.window.title, "\(confirm.title) \(confirm.isEnabled && confirm.busyWord == nil ? "on" : "off")"]
        if let busy = confirm.busyWord { facts.append(busy) }
        if let refused = sheet.said.error { facts.append("refused \(refused)") }
        if let help = sheet.said.help { facts.append("help \(help)") }
        return facts
    }
    /// The field of REPOSITORIES or SIZE a step names: "url N" or "path N" (from 1), "cores", "memory" or "disk".
    static func field(_ named: String, in rows: RepositoryRows) -> SailTextField? {
        let parts = named.split(separator: " "), row = parts.count == 2 ? Int(parts[1]).map { $0 - 1 } : nil
        switch (parts.first, row) {
        case let ("url"?, row?): return rows.urls.indices.contains(row) ? rows.urls[row] : nil
        case let ("path"?, row?): return rows.paths.indices.contains(row) ? rows.paths[row] : nil
        default: return rows.custom.first { "\($0.part)" == named }?.field
        }
    }

    /// What a click titled `title` lands on in a sheet's `content` holding `rows`: a button or link by its title, or a size by its
    /// name; and the point in it.
    static func target(_ title: String, in content: NSView, rows: RepositoryRows) -> (view: NSView, point: NSPoint)? {
        if let button = views(in: content).compactMap({ $0 as? NSButton }).first(where: { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }) {
            return (view: button, point: NSPoint(x: button.bounds.midX, y: button.bounds.midY))
        }
        guard let size = RepositoriesAndSize.Size(rawValue: title), let index = RepositoriesAndSize.Size.allCases.firstIndex(of: size) else { return nil }
        let rect = rows.sizes.rects[index]
        return (view: rows.sizes, point: NSPoint(x: rect.midX, y: rect.midY))
    }

    /// `text` typed into `field` of `sheet`, named `named`, as a person types it: the field clicked, what it held chosen, a key at a
    /// time; whether it holds `text` within `seconds`.
    func typeIn(_ text: String, into field: SailTextField, named: String, of sheet: NSWindow, seconds: Double) async -> (Bool, String) {
        guard await click(field.field) else { return (false, "\(named) could not be clicked") }
        let editing = await waitUntil(seconds) { (sheet.firstResponder as? NSTextView)?.delegate === field.field }
        guard editing, let editor = sheet.firstResponder as? NSTextView else { return (false, "a click on \(named) gave it no keys") }
        editor.selectAll(nil)
        for character in text {
            key(character)
            await Task.yield()
        }
        let typed = await waitUntil(seconds) { field.field.stringValue == text }
        return (typed, "\(named) holds '\(field.field.stringValue)'")
    }
}

extension JSONValue {
    /// The value as `JSONSerialization` holds one.
    var plain: Any {
        switch self {
        case .null: NSNull()
        case let .bool(bool): bool
        case let .integer(integer): integer
        case let .number(number): number
        case let .string(string): string
        case let .array(array): array.map(\.plain)
        case let .object(object): object.mapValues(\.plain)
        }
    }

    /// `object` with the value at `path`, its keys joined by dots, given anew: every key but the last must be there.
    static func set(_ value: JSONValue, at path: Substring, in object: inout [String: Any]) {
        guard let dot = path.firstIndex(of: ".") else { return object[String(path)] = value.plain }
        guard var inner = object[String(path[..<dot])] as? [String: Any] else { return }
        set(value, at: path[path.index(after: dot)...], in: &inner)
        object[String(path[..<dot])] = inner
    }
}
