import SailVT

/// A key of the row over a phone's keyboard: the keys a terminal needs and that keyboard lacks.
public enum RowKey: Equatable, Sendable, CaseIterable {
    case escape, tab, control, left, down, up, right

    /// The key it presses; none for Ctrl, which is held for the key after it.
    public var key: Key? {
        switch self {
        case .escape: .escape
        case .tab: .tab
        case .control: nil
        case .left: .arrowLeft
        case .down: .arrowDown
        case .up: .arrowUp
        case .right: .arrowRight
        }
    }

    /// The word on it; none for an arrow, which is drawn.
    public var word: String? {
        switch self {
        case .escape: "esc"
        case .tab: "tab"
        case .control: "ctrl"
        case .left, .down, .up, .right: nil
        }
    }

    /// Whether it goes on pressing itself while a finger rests on it: the arrows.
    public var repeats: Bool {
        key != nil && word == nil
    }
}

/// The row's Ctrl, which no finger can hold while another types: a tap holds it for the next key
/// alone, a second tap soon after locks it until it is tapped again, and a second tap later lets
/// it go, as the Shift of the phone's own keyboard does.
public struct StickyControl: Equatable, Sendable {
    public enum Hold: Equatable, Sendable {
        case off, once, locked
    }

    /// How soon the second tap must follow the first to lock, in seconds.
    public static let doubleTap = 0.3

    public private(set) var hold = Hold.off
    private var tappedAt = 0.0

    public init() {}

    /// Ctrl was tapped at `time`, in seconds on any clock that only runs forward.
    public mutating func tapped(at time: Double) {
        switch hold {
        case .off: hold = .once
        case .once: hold = time - tappedAt <= Self.doubleTap ? .locked : .off
        case .locked: hold = .off
        }
        tappedAt = time
    }

    /// The modifiers the next key takes, Ctrl let go where it was held for one key.
    public mutating func spent() -> Modifiers {
        defer { if hold == .once { hold = .off } }
        return hold == .off ? [] : .control
    }
}

/// How a phone types into a terminal: what its own keyboard inserts and erases and what the row
/// over it presses, each with the row's Ctrl where it is held, handed to the screen's key encoder,
/// which alone makes bytes.
public struct TouchTyping: Equatable, Sendable {
    public private(set) var control = StickyControl()
    private var pressedWith: Modifiers = []

    public init() {}

    public mutating func controlTapped(at time: Double) {
        control.tapped(at: time)
    }

    /// What the keyboard inserted: Return and Tab as their keys, any other text as it is; with
    /// Ctrl held, each character it is held for as its chord, which the encoder names by the
    /// character alone: a letter in its small form, so Ctrl then c is the interrupt though the
    /// keyboard shifted it. The characters after the one Ctrl was held for go as they were typed.
    public mutating func typed(_ text: String) -> [KeyInput] {
        switch text {
        case "\n", "\r": return [KeyInput(key: .enter, modifiers: control.spent())]
        case "\t": return [KeyInput(key: .tab, modifiers: control.spent())]
        default: break
        }
        guard control.hold != .off else { return Typing.inserted(text).map { [$0] } ?? [] }
        return text.map { character in
            let held = control.spent()
            return KeyInput(key: .unidentified, modifiers: held, text: held.isEmpty ? String(character) : character.lowercased())
        }
    }

    /// The keyboard's delete key.
    public mutating func erased() -> KeyInput {
        KeyInput(key: .backspace, modifiers: control.spent())
    }

    /// A key of the row pressed, then pressing itself again under a resting finger or let go,
    /// with what its press held; nothing for Ctrl, which ``controlTapped(at:)`` takes.
    public mutating func pressed(_ key: RowKey, action: KeyAction = .press) -> KeyInput? {
        guard let pressed = key.key else { return nil }
        if action == .press { pressedWith = control.spent() }
        return KeyInput(key: pressed, modifiers: pressedWith, action: action)
    }
}
