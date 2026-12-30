import AppKit
import SailDesign

public extension KeyChord {
    /// Its modifiers as AppKit's key equivalent takes them.
    var flags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if command { flags.insert(.command) }
        if option { flags.insert(.option) }
        if shift { flags.insert(.shift) }
        if control { flags.insert(.control) }
        return flags
    }

    /// Its key as a list's own key handling compares it with the key pressed (its characters with no modifier): lower case, ⇧
    /// in ``flags``.
    var listKey: String {
        key.lowercased()
    }

    /// Whether `event` is this chord pressed: its key, whatever the case ⇧ gives it, with exactly its modifiers.
    @MainActor
    func pressed(by event: NSEvent) -> Bool {
        event.type == .keyDown && event.charactersIgnoringModifiers?.lowercased() == listKey
            && event.modifierFlags.intersection([.command, .option, .shift, .control]) == flags
    }
}

extension SystemMenu {
    /// The menu bar's item for `action`, its title and chord from the shortcut registry (``Keys``), `title` in place of the
    /// registry's where the item says its state ("Hide Files"); marked with the action, so ``keyed(_:fires:)`` can let its key go.
    package static func item(_ action: KeyAction, title: String? = nil, selector: Selector?, target: AnyObject? = nil) -> NSMenuItem {
        let binding = Keys.binding(action)
        let made = item(title ?? binding.title, key: binding.chord.key, modifiers: binding.chord.flags, action: selector, target: target)
        made.identifier = NSUserInterfaceItemIdentifier(Self.prefix + action.id)
        return made
    }

    /// The registry's action of an item made by ``item(_:title:selector:target:)``; nil for any other.
    package static func action(of item: NSMenuItem) -> KeyAction? {
        guard let id = item.identifier?.rawValue, id.hasPrefix(prefix) else { return nil }
        return Keys.all.first { prefix + $0.action.id == id }?.action
    }

    /// `item` holding its key only while it fires where `active` holds, so a chord that does nothing here goes on to what holds
    /// the keys (a terminal among them): AppKit asks the menu bar for its items' state before it matches a key, and an item that
    /// keeps its key takes the chord.
    package static func keyed(_ item: NSMenuItem, fires active: Set<KeyContext>) {
        guard let action = action(of: item) else { return }
        let key = Keys.fires(action, in: active) ? Keys.chord(action).key : ""
        if item.keyEquivalent != key { item.keyEquivalent = key }
    }

    private static let prefix = "key."
}
