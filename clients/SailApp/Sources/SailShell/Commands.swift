import AppKit
import SailAPI
import SailControls
import SailDesign
import SailTerminal

/// A command of the menu bar that a context menu offers too, defined once (P1): both places make
/// their item from it, with the same action and target, so both are validated alike; its title and key are the shortcut
/// registry's (``Keys``). A context menu's item carries no key, as Apple's guidelines ask ("Show keyboard shortcuts in your app's
/// main menus, not in context menus").
@MainActor
struct Command {
    let key: KeyAction
    let action: Selector

    /// The menu bar's item, keyed and in its title case; else a context menu's, with no key and in sentence case, as every
    /// word inside the window is.
    func item(target: AnyObject?, keyed: Bool = true) -> NSMenuItem {
        guard !keyed else { return SystemMenu.item(key, selector: action, target: target) }
        let title = Keys.binding(key).title
        return SystemMenu.item(title.prefix(1) + title.dropFirst().lowercased(), modifiers: [], action: action, target: target)
    }

    /// Window ▸ Show Previous View and Show Next View's keys, as a strip of tabs they step names them on the tabs they reach.
    static var siblingKeys: (previous: String, next: String) {
        (Keys.chord(.previousView).said, Keys.chord(.nextView).said)
    }

    static let undo = Command(key: .undo, action: Selector(("undo:")))
    static let redo = Command(key: .redo, action: Selector(("redo:")))
    static let cut = Command(key: .cut, action: #selector(NSText.cut(_:)))
    static let copy = Command(key: .copy, action: #selector(NSText.copy(_:)))
    static let paste = Command(key: .paste, action: #selector(NSText.paste(_:)))
    static let selectAll = Command(key: .selectAll, action: #selector(NSText.selectAll(_:)))
    /// The text in front's find bar shown (the file pane's; a text view with none leaves it dimmed).
    static let find = Command(key: .find, action: #selector(NSResponder.performTextFinderAction(_:)))
}

extension TerminalsView {
    /// A terminal's context menu: the edit commands, then Split right and Split down, and Zoom split (Show all splits while it is
    /// zoomed) where it is one of a split's, then Close for that terminal. Copy and Paste stay, dimmed when they do not apply, the
    /// exception Apple's guidelines make ("Hide unavailable menu items, don't dim them"); Zoom split, which never applies to a
    /// terminal alone, is left out there.
    func menu(for session: String) -> NSMenu {
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let made = SystemMenu.item(title, action: action, target: self)
            made.representedObject = session
            return made
        }
        var splits = [item(TerminalsWords.splitRight, #selector(splitRightFromMenu(_:))), item(TerminalsWords.splitDown, #selector(splitDownFromMenu(_:)))]
        if let split = model.splits.view(holding: session) {
            splits.append(item(split.zoomed == nil ? TerminalsWords.zoomSplit : TerminalsWords.unzoomSplit, #selector(zoomFromMenu(_:))))
        }
        return TerminalPane.menu(closing: item(TerminalsWords.close, #selector(closeFromMenu(_:))), splits: splits)
    }

    /// Terminal `sender`'s split's command: that terminal chosen first, as the right-click that opened its menu focused it.
    private func chosen(by sender: NSMenuItem) -> Bool {
        guard let session = sender.representedObject as? String, model.terminal(session) != nil else { return false }
        choose(session)
        return true
    }

    @objc private func splitRightFromMenu(_ sender: NSMenuItem) {
        if chosen(by: sender) { split(.sideBySide) }
    }

    @objc private func splitDownFromMenu(_ sender: NSMenuItem) {
        if chosen(by: sender) { split(.stacked) }
    }

    @objc private func zoomFromMenu(_ sender: NSMenuItem) {
        if chosen(by: sender) { zoomSplit() }
    }

    @objc private func closeFromMenu(_ sender: NSMenuItem) {
        guard let session = sender.representedObject as? String else { return }
        close(session)
    }
}

extension TerminalPane {
    /// A terminal's context menu, every route's: the edit commands, then `splits` where it splits (this Mac's), then `close` where closing it means something there. Copy and
    /// Paste stay, dimmed when they do not apply, the exception Apple's guidelines make ("Hide unavailable menu items, don't dim
    /// them").
    static func menu(closing close: NSMenuItem?, splits: [NSMenuItem] = []) -> NSMenu {
        let edit = [Command.copy.item(target: nil, keyed: false), Command.paste.item(target: nil, keyed: false), Command.selectAll.item(target: nil, keyed: false)]
        return SystemMenu.menu(groups: [edit] + (splits.isEmpty ? [] : [splits]) + (close.map { [[$0]] } ?? []))
    }
}
