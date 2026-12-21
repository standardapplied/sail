import QuartzCore
import SailSurface
import SailTerminal
import SailVT
import UIKit

/// A keyboard with keys, the row over the phone's own, and the pasteboard.
extension TerminalView {
    /// A key of a keyboard with keys went down: answered by whether the terminal took it, as
    /// ``Typing/route(_:composing:)`` sends it. A key it took is the encoder's, and presses again
    /// while it is held; one it did not is the text system's or the app's, which the caller hands
    /// on, so no key types twice. A modifier alone types nothing and repeats nothing.
    func keyDown(_ event: HardwareKeyEvent) -> Bool {
        guard case let .send(key) = Typing.route(event, composing: composition.isComposing) else { return false }
        down[event.usage] = key
        guard event.repeats else {
            send(key, typed: false)
            return true
        }
        strike([key])
        repeating = event.usage
        repeats.begin { [weak self] in self?.strike([key.repeated]) }
        return true
    }

    /// A key went up: its release where its press was the terminal's, and its repeating over.
    func keyUp(usage: Int) -> Bool {
        guard let key = down.removeValue(forKey: usage) else { return false }
        if repeating == usage {
            repeating = nil
            repeats.end()
        }
        send(key.released)
        return true
    }

    override public func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let passed = presses.filter { press in press.key.map { !keyDown(HardwareKeyEvent($0)) } ?? true }
        if !passed.isEmpty { super.pressesBegan(passed, with: event) }
    }

    override public func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let passed = presses.filter { press in press.key.map { !keyUp(usage: $0.keyCode.rawValue) } ?? true }
        if !passed.isEmpty { super.pressesEnded(passed, with: event) }
    }

    override public func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let passed = presses.filter { press in press.key.map { !keyUp(usage: $0.keyCode.rawValue) } ?? true }
        if !passed.isEmpty { super.pressesCancelled(passed, with: event) }
    }

    /// A key of the row: Ctrl held or let go by the kit's rule, any other key sent with it, an
    /// arrow going on pressing under a finger that rests on it and let go when the finger
    /// leaves, the others let go as soon as pressed.
    func pressed(_ key: RowKey) {
        guard key != .control else {
            typing.controlTapped(at: CACurrentMediaTime())
            row?.control = typing.control.hold
            return
        }
        strike([typing.pressed(key)].compactMap(\.self))
        guard key.repeats else { return released(key) }
        repeats.begin { [weak self] in
            guard let self else { return }
            strike([typing.pressed(key, action: .repeat)].compactMap(\.self))
        }
    }

    /// A key of the row let go: it presses no more, and its release is the encoder's, which
    /// tells a program that asked for releases.
    func released(_ key: RowKey) {
        repeats.end()
        strike([typing.pressed(key, action: .release)].compactMap(\.self))
    }

    /// Keys typed, in order, the row's Ctrl shown as it now stands.
    func strike(_ keys: [KeyInput]) {
        keys.forEach { send($0) }
        row?.control = typing.control.hold
    }

    /// Sends what `key` encodes to, on the input queue, the view back at the bottom first for a
    /// key that types: a release or a modifier alone (`typed` false) only goes to the encoder,
    /// as on the Mac, and leaves the history where a finger put it. Nothing once the session
    /// ended.
    func send(_ key: KeyInput, typed: Bool = true) {
        guard let link, !inert else { return }
        if typed, key.action != .release { updateBlink(restart: true) }
        input.async { [weak self] in
            if typed, key.action != .release { link.screen.scrollToBottom() }
            link.send(key)
            Task { @MainActor in self?.needFrame() }
        }
    }

    /// Paste, from the row's key, the edit menu or ⌘V: the pasteboard's text.
    override public func paste(_: Any?) {
        guard let text = pasteboard.string else { return }
        paste(text: text)
    }

    /// `text` pasted at the cursor through the screen's paste encoder: bracketed when the program
    /// asked, and asked of the person first where it could run commands in one that did not.
    public func paste(text: String) {
        guard let link, !inert, !text.isEmpty else { return }
        input.async { [weak self] in
            link.screen.scrollToBottom()
            let outcome = link.paste(text, confirmed: false)
            Task { @MainActor [weak self] in
                guard let self else { return }
                needFrame()
                guard outcome == .needsConfirmation else { return }
                let input = input
                confirmPaste(PasteQuestion(pasting: text)) { confirmed in
                    guard confirmed else { return }
                    input.async { _ = link.paste(text, confirmed: true) }
                }
            }
        }
    }

    /// Copy: the selection as libghostty-vt formats it, wrapped lines joined, and the selection
    /// let go.
    override public func copy(_: Any?) {
        guard let link, let text = link.screen.selectedText(), !text.isEmpty else { return }
        pasteboard.string = text
        deselect()
    }

    override public func canPerformAction(_ action: Selector, withSender _: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)): link?.screen.hasSelection == true
        case #selector(paste(_:)): link != nil && !inert && pasteboard.hasStrings
        default: false
        }
    }
}

extension HardwareKeyEvent {
    @MainActor
    init(_ key: UIKey) {
        self.init(usage: key.keyCode.rawValue, modifierFlags: key.modifierFlags.rawValue, characters: key.characters, unmodified: key.charactersIgnoringModifiers)
    }
}
