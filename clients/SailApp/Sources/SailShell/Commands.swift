import AppKit
import SailAPI
import SailControls

/// A command of the menu bar that a context menu offers too, defined once (P1): both places make
/// their item from it, with the same action and target, so both are validated alike. A context
/// menu's item carries no key, as Apple's guidelines ask ("Show keyboard shortcuts in your app's
/// main menus, not in context menus").
@MainActor
struct Command {
    let title: String
    let action: Selector
    let key: String
    var modifiers: NSEvent.ModifierFlags = .command

    /// The menu bar's item, keyed and in its title case; else a context menu's, with no key and in sentence case, as every
    /// word inside the window is.
    func item(target: AnyObject?, keyed: Bool = true) -> NSMenuItem {
        SystemMenu.item(keyed ? title : title.prefix(1) + title.dropFirst().lowercased(), key: keyed ? key : "", modifiers: keyed ? modifiers : [], action: action, target: target)
    }

    /// Its key as a tooltip says it: the one declaration the menu bar fires, so a tooltip never names a key that does nothing.
    var said: String? {
        Shortcut.said(key, control: modifiers.contains(.control), option: modifiers.contains(.option), shift: modifiers.contains(.shift), command: modifiers.contains(.command))
    }

    static let copy = Command(title: "Copy", action: #selector(NSText.copy(_:)), key: "c")
    static let paste = Command(title: "Paste", action: #selector(NSText.paste(_:)), key: "v")
    static let selectAll = Command(title: "Select All", action: #selector(NSText.selectAll(_:)), key: "a")
    static let newTerminal = Command(title: "New Terminal", action: #selector(ShellApp.newTerminal(_:)), key: "t")
    static let closeTerminal = Command(title: "Close Terminal", action: #selector(ShellApp.closeTerminal(_:)), key: "w")
}

extension TerminalsView {
    /// A terminal's context menu: the edit commands, then Close for that terminal. Copy and Paste stay, dimmed when they do not
    /// apply, the exception Apple's guidelines make ("Hide unavailable menu items, don't dim them").
    func menu(for session: String) -> NSMenu {
        let close = SystemMenu.item(TerminalsWords.close, action: #selector(closeFromMenu(_:)), target: self)
        close.representedObject = session
        return SystemMenu.menu(groups: [
            [Command.copy.item(target: nil, keyed: false), Command.paste.item(target: nil, keyed: false), Command.selectAll.item(target: nil, keyed: false)],
            [close],
        ])
    }

    @objc private func closeFromMenu(_ sender: NSMenuItem) {
        guard let session = sender.representedObject as? String else { return }
        close(session)
    }
}
