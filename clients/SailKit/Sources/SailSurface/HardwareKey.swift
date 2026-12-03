import SailVT

/// A key event of a keyboard with keys on an iPhone or an iPad, as `UIKey` gives it, so the rules
/// that turn it into a ``KeyInput`` are checked without UIKit.
public struct HardwareKeyEvent: Equatable, Sendable {
    /// `UIKey.keyCode`: the key's usage on the HID keyboard page, its place on the keyboard.
    public var usage: Int
    /// `UIKeyModifierFlags.rawValue`, the bits `NSEvent`'s flags use.
    public var modifierFlags: Int
    /// `UIKey.characters`.
    public var characters: String
    /// `UIKey.charactersIgnoringModifiers`: the key's own character.
    public var unmodified: String

    public init(usage: Int, modifierFlags: Int = 0, characters: String = "", unmodified: String = "") {
        self.usage = usage
        self.modifierFlags = modifierFlags
        self.characters = characters
        self.unmodified = unmodified
    }

    /// Whether the key presses again while it is held: every key but a modifier and Caps Lock.
    public var repeats: Bool {
        !(0xE0 ... 0xE7).contains(usage) && Typing.key(usage: usage) != .capsLock
    }
}

/// Where a pressed key of a keyboard with keys goes, so each goes one way and types once.
public enum HardwareRoute: Equatable, Sendable {
    /// To the screen's key encoder, and again while it is held.
    case send(KeyInput)
    /// To the system's text input, which composes it, repeats it and inserts its text.
    case text
    /// To the app's own commands: ⌘ is held.
    case command
}

extension Typing {
    /// Where `event`'s press goes. A key with ⌘ held is the app's. While text is composed every
    /// key is the input method's. A key that types a character with no Ctrl held is the text
    /// system's, so dead keys and input methods compose it. Every other key (Ctrl chords, arrows,
    /// Return, Tab, Escape, delete, function keys, a modifier alone) is the encoder's, with the
    /// modifiers held: only there is Shift-Return another key than Return.
    public static func route(_ event: HardwareKeyEvent, composing: Bool) -> HardwareRoute {
        let held = modifiers(UInt(event.modifierFlags))
        if held.contains(.super) { return .command }
        if composing { return .text }
        let typed = typedText(event.characters)
        if typed != nil, !held.contains(.control) { return .text }
        let text = (typed == nil ? typedText(event.unmodified) : typed) ?? ""
        let consumed: Modifiers = text.isEmpty ? [] : held.subtracting([.control, .rightControl])
        return .send(KeyInput(
            key: key(usage: event.usage), modifiers: held, consumedModifiers: consumed, text: text, unshifted: typedText(event.unmodified).flatMap(\.unicodeScalars.first)
        ))
    }

    /// `characters` where they are text a key types: not a control character, and not one of the
    /// names UIKit gives a key that types nothing (`UIKeyInputUpArrow`, `UIKeyInputEscape`).
    private static func typedText(_ characters: String) -> String? {
        guard !characters.isEmpty, !characters.hasPrefix("UIKeyInput"), !characters.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        return characters
    }

    /// The key at `usage` of the HID keyboard page, `.unidentified` for one this table does not name.
    public static func key(usage: Int) -> Key {
        usages[usage] ?? .unidentified
    }

    private static let usages: [Int: Key] = [
        0x04: .a, 0x05: .b, 0x06: .c, 0x07: .d, 0x08: .e, 0x09: .f, 0x0A: .g, 0x0B: .h, 0x0C: .i, 0x0D: .j, 0x0E: .k, 0x0F: .l, 0x10: .m,
        0x11: .n, 0x12: .o, 0x13: .p, 0x14: .q, 0x15: .r, 0x16: .s, 0x17: .t, 0x18: .u, 0x19: .v, 0x1A: .w, 0x1B: .x, 0x1C: .y, 0x1D: .z,
        0x1E: .digit1, 0x1F: .digit2, 0x20: .digit3, 0x21: .digit4, 0x22: .digit5, 0x23: .digit6, 0x24: .digit7, 0x25: .digit8, 0x26: .digit9,
        0x27: .digit0, 0x28: .enter, 0x29: .escape, 0x2A: .backspace, 0x2B: .tab, 0x2C: .space, 0x2D: .minus, 0x2E: .equal, 0x2F: .bracketLeft,
        0x30: .bracketRight, 0x31: .backslash, 0x32: .backslash, 0x33: .semicolon, 0x34: .quote, 0x35: .backquote, 0x36: .comma, 0x37: .period,
        0x38: .slash, 0x39: .capsLock, 0x3A: .f1, 0x3B: .f2, 0x3C: .f3, 0x3D: .f4, 0x3E: .f5, 0x3F: .f6, 0x40: .f7, 0x41: .f8, 0x42: .f9,
        0x43: .f10, 0x44: .f11, 0x45: .f12, 0x49: .insert, 0x4A: .home, 0x4B: .pageUp, 0x4C: .delete, 0x4D: .end, 0x4E: .pageDown,
        0x4F: .arrowRight, 0x50: .arrowLeft, 0x51: .arrowDown, 0x52: .arrowUp, 0x53: .numLock, 0x54: .numpadDivide, 0x55: .numpadMultiply,
        0x56: .numpadSubtract, 0x57: .numpadAdd, 0x58: .numpadEnter, 0x59: .numpad1, 0x5A: .numpad2, 0x5B: .numpad3, 0x5C: .numpad4,
        0x5D: .numpad5, 0x5E: .numpad6, 0x5F: .numpad7, 0x60: .numpad8, 0x61: .numpad9, 0x62: .numpad0, 0x63: .numpadDecimal,
        0x64: .intlBackslash, 0x65: .contextMenu, 0x67: .numpadEqual, 0x68: .f13, 0x69: .f14, 0x6A: .f15, 0x85: .numpadComma, 0x87: .intlRo,
        0x89: .intlYen, 0xE0: .controlLeft, 0xE1: .shiftLeft, 0xE2: .altLeft, 0xE3: .metaLeft, 0xE4: .controlRight, 0xE5: .shiftRight,
        0xE6: .altRight, 0xE7: .metaRight,
    ]
}

extension KeyInput {
    /// This key pressing itself again while it is held.
    public var repeated: KeyInput {
        var key = self
        key.action = .repeat
        return key
    }

    /// This key let go: it types nothing, and the encoder tells a program that asked for releases.
    public var released: KeyInput {
        var key = self
        key.action = .release
        key.text = ""
        key.consumedModifiers = []
        return key
    }
}
