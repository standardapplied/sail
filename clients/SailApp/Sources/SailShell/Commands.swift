import AppKit
import SailAPI
import SailControls
import SailDesign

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
    /// A terminal's context menu: the edit commands, then Close for that terminal. Copy and Paste stay, dimmed when they do not
    /// apply, the exception Apple's guidelines make ("Hide unavailable menu items, don't dim them").
    func menu(for session: String) -> NSMenu {
        let close = SystemMenu.item(TerminalsWords.close, action: #selector(closeFromMenu(_:)), target: self)
        close.representedObject = session
        return TerminalPane.menu(closing: close)
    }

    @objc private func closeFromMenu(_ sender: NSMenuItem) {
        guard let session = sender.representedObject as? String else { return }
        close(session)
    }
}

extension TerminalPane {
    /// A terminal's context menu, every route's: the edit commands, then `close` where closing it means something there. Copy and
    /// Paste stay, dimmed when they do not apply, the exception Apple's guidelines make ("Hide unavailable menu items, don't dim
    /// them").
    static func menu(closing close: NSMenuItem?) -> NSMenu {
        let edit = [Command.copy.item(target: nil, keyed: false), Command.paste.item(target: nil, keyed: false), Command.selectAll.item(target: nil, keyed: false)]
        return SystemMenu.menu(groups: [edit] + (close.map { [[$0]] } ?? []))
    }
}
