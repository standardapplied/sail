import SailSurface
import SailVT
import Synchronization
import Testing

@Suite struct TouchTypingTests {
    private func bytes(_ inputs: [KeyInput], on screen: Screen) -> [UInt8] {
        inputs.flatMap { screen.encode($0) }
    }

    /// The spec's first scenario: `ls` and Return typed on the phone's keyboard run; Ctrl of the
    /// row then `c` is the interrupt, and the key after it is plain again.
    @Test func wordsReturnAndCtrlCReachTheProgramAsATerminalSendsThem() throws {
        let screen = try screen(20, 2)
        var typing = TouchTyping()
        #expect(bytes(typing.typed("ls"), on: screen) == Array("ls".utf8))
        #expect(bytes(typing.typed("\n"), on: screen) == [0x0D])
        #expect(bytes(typing.typed("\t"), on: screen) == [0x09])
        #expect(bytes(typing.typed("日本語 é 👍🏽"), on: screen) == Array("日本語 é 👍🏽".utf8))
        #expect(typing.typed("").isEmpty)
        typing.controlTapped(at: 10)
        #expect(typing.control.hold == .once)
        #expect(bytes(typing.typed("c"), on: screen) == [0x03])
        #expect(typing.control.hold == .off)
        #expect(bytes(typing.typed("c"), on: screen) == [0x63])
        #expect(bytes([typing.erased()], on: screen) == [0x7F])
    }

    /// Ctrl with whatever the phone's keyboard shifted or not is the chord terminals name, and
    /// where the encoder names a chord by an escape sequence, the one the Mac's same chord sends.
    @Test func aChordIsItsCharactersWhateverTheKeyboardShifted() throws {
        let screen = try screen(20, 2)
        let chords: [(String, [UInt8])] = [
            ("c", [0x03]), ("C", [0x03]), ("d", [0x04]), ("z", [0x1A]), ("\\", [0x1C]), ("]", [0x1D]), ("@", [0x00]), ("2", [0x00]), (" ", [0x00]),
            ("_", [0x1F]), ("/", [0x1F]), ("?", [0x7F]), ("6", [0x1E]), ("^", [0x1E]), ("3", [0x1B]),
        ]
        for (typed, sent) in chords {
            var typing = TouchTyping()
            typing.controlTapped(at: 0)
            #expect(bytes(typing.typed(typed), on: screen) == sent, "Ctrl with \(typed)")
        }
        var typing = TouchTyping()
        typing.controlTapped(at: 0)
        let onTheMac = MacKeyEvent(keyCode: 0x21, modifierFlags: 1 << 18, characters: "\u{1b}", charactersWithoutControl: "[", unmodified: "[")
        #expect(bytes(typing.typed("["), on: screen) == bytes(Typing.inputs(for: onTheMac, committed: [], composedBefore: false, composingNow: false), on: screen))
        #expect(typing.control.hold == .off)
    }

    /// Held for one key, Ctrl takes the first character of what is inserted and no more: the
    /// rest (of a word slid over the keys, dictated, or composed and kept) goes as it was typed,
    /// capitals and all; locked, every one, until it is tapped again.
    @Test func ctrlHeldOnceTakesOneKeyAndLockedTakesEachUntilLetGo() throws {
        let screen = try screen(20, 2)
        var typing = TouchTyping()
        typing.controlTapped(at: 1)
        #expect(bytes(typing.typed("ab"), on: screen) == [0x01, 0x62])
        typing.controlTapped(at: 1.5)
        #expect(bytes(typing.typed("Git Push"), on: screen) == [0x07] + Array("it Push".utf8))
        #expect(typing.control.hold == .off)
        typing.controlTapped(at: 2)
        typing.controlTapped(at: 2 + StickyControl.doubleTap)
        #expect(typing.control.hold == .locked)
        #expect(bytes(typing.typed("ab"), on: screen) == [0x01, 0x02])
        #expect(bytes(typing.typed("\n"), on: screen) == bytes([KeyInput(key: .enter, modifiers: .control)], on: screen))
        #expect(typing.erased().modifiers == .control)
        #expect(typing.control.hold == .locked)
        typing.controlTapped(at: 9)
        #expect(typing.control.hold == .off)
        #expect(bytes(typing.typed("a"), on: screen) == [0x61])
    }

    @Test func aSecondTapSoonLocksCtrlAndALaterOneLetsItGo() {
        var control = StickyControl()
        #expect(control.hold == .off && control.spent().isEmpty)
        control.tapped(at: 5)
        #expect(control.hold == .once)
        control.tapped(at: 5 + StickyControl.doubleTap + 0.01)
        #expect(control.hold == .off, "a second tap after the double tap's time lets it go")
        control.tapped(at: 7)
        control.tapped(at: 7.1)
        #expect(control.hold == .locked)
        #expect(control.spent() == .control && control.spent() == .control && control.hold == .locked)
        control.tapped(at: 7.15)
        #expect(control.hold == .off, "a tap on a locked Ctrl lets it go, however soon")
        control.tapped(at: 8)
        #expect(control.spent() == .control && control.hold == .off && control.spent().isEmpty)
        control.tapped(at: 8.1)
        #expect(control.hold == .once, "a tap after the key it was held for holds it anew, never locks")
    }

    /// The row's keys are the screen's keys: an arrow is the cursor key the program asked for,
    /// with Ctrl where it is held, and a resting finger's repeats keep what the press held.
    @Test func theRowsKeysAreEncodedAsTheScreenAsks() throws {
        let screen = try screen(20, 2)
        var typing = TouchTyping()
        #expect(RowKey.allCases == [.escape, .tab, .control, .left, .down, .up, .right])
        #expect(RowKey.allCases.map(\.word) == ["esc", "tab", "ctrl", nil, nil, nil, nil])
        #expect(RowKey.allCases.filter(\.repeats) == [.left, .down, .up, .right])
        #expect(typing.pressed(.control) == nil)
        let plain = [RowKey.escape, .tab, .left, .down, .up, .right].map { key in bytes([typing.pressed(key)].compactMap(\.self), on: screen) }
        #expect(plain == [[0x1B], [0x09], Array("\u{1b}[D".utf8), Array("\u{1b}[B".utf8), Array("\u{1b}[A".utf8), Array("\u{1b}[C".utf8)])
        _ = screen.fed("\u{1b}[?1h")
        #expect(bytes([typing.pressed(.up)].compactMap(\.self), on: screen) == Array("\u{1b}OA".utf8))
        _ = screen.fed("\u{1b}[?1l")
        typing.controlTapped(at: 3)
        let held = typing.pressed(.right)
        #expect(held == KeyInput(key: .arrowRight, modifiers: .control) && typing.control.hold == .off)
        #expect(bytes([held].compactMap(\.self), on: screen) == Array("\u{1b}[1;5C".utf8))
        #expect(typing.pressed(.right, action: .repeat) == KeyInput(key: .arrowRight, modifiers: .control, action: .repeat))
        let letGo = typing.pressed(.right, action: .release)
        #expect(letGo == KeyInput(key: .arrowRight, modifiers: .control, action: .release))
        #expect(bytes([letGo].compactMap(\.self), on: screen).isEmpty, "a program that did not ask for releases hears none")
        _ = screen.fed("\u{1b}[>3u")
        #expect(bytes([letGo].compactMap(\.self), on: screen) == Array("\u{1b}[1;5:3C".utf8), "one that asked hears the key let go, with what its press held")
        _ = screen.fed("\u{1b}[<u")
        #expect(typing.pressed(.left) == KeyInput(key: .arrowLeft))
        #expect(typing.pressed(.left, action: .repeat) == KeyInput(key: .arrowLeft, action: .repeat))
    }
}

@Suite struct HardwareKeyTests {
    private let shift = 1 << 17, control = 1 << 18, option = 1 << 19, command = 1 << 20

    private func sent(_ event: HardwareKeyEvent, on screen: Screen) -> [UInt8]? {
        guard case let .send(key) = Typing.route(event, composing: false) else { return nil }
        return screen.encode(key)
    }

    /// Each key goes one way: a character is the text system's, which inserts it once; a chord, an
    /// arrow, Return, Tab, Escape and delete are the encoder's; ⌘ is the app's.
    @Test func aKeyGoesOneWaySoItTypesOnce() throws {
        let screen = try screen(20, 2)
        #expect(Typing.route(HardwareKeyEvent(usage: 0x04, characters: "a", unmodified: "a"), composing: false) == .text)
        #expect(Typing.route(HardwareKeyEvent(usage: 0x04, modifierFlags: shift, characters: "A", unmodified: "a"), composing: false) == .text)
        #expect(Typing.route(HardwareKeyEvent(usage: 0x08, modifierFlags: option, characters: "´", unmodified: "e"), composing: false) == .text)
        #expect(Typing.route(HardwareKeyEvent(usage: 0x2C, characters: " ", unmodified: " "), composing: false) == .text)
        #expect(Typing.route(HardwareKeyEvent(usage: 0x06, modifierFlags: command, characters: "c", unmodified: "c"), composing: false) == .command)
        #expect(Typing.route(HardwareKeyEvent(usage: 0x06, modifierFlags: command | control, characters: "\u{3}", unmodified: "c"), composing: false) == .command)
        #expect(sent(HardwareKeyEvent(usage: 0x06, modifierFlags: control, characters: "\u{3}", unmodified: "c"), on: screen) == [0x03])
        #expect(sent(HardwareKeyEvent(usage: 0x06, modifierFlags: control, characters: "c", unmodified: "c"), on: screen) == [0x03])
        #expect(sent(HardwareKeyEvent(usage: 0x28, characters: "\r", unmodified: "\r"), on: screen) == [0x0D])
        #expect(sent(HardwareKeyEvent(usage: 0x2B, characters: "\t", unmodified: "\t"), on: screen) == [0x09])
        #expect(sent(HardwareKeyEvent(usage: 0x2B, modifierFlags: shift, characters: "\t", unmodified: "\t"), on: screen) == Array("\u{1b}[Z".utf8))
        #expect(sent(HardwareKeyEvent(usage: 0x29, characters: "UIKeyInputEscape", unmodified: "UIKeyInputEscape"), on: screen) == [0x1B])
        #expect(sent(HardwareKeyEvent(usage: 0x2A, characters: "\u{8}", unmodified: "\u{8}"), on: screen) == [0x7F])
        #expect(sent(HardwareKeyEvent(usage: 0x52, characters: "UIKeyInputUpArrow", unmodified: "UIKeyInputUpArrow"), on: screen) == Array("\u{1b}[A".utf8))
        #expect(sent(HardwareKeyEvent(usage: 0x4F, modifierFlags: option, characters: "UIKeyInputRightArrow", unmodified: "UIKeyInputRightArrow"), on: screen) == Array("\u{1b}[1;3C".utf8))
        #expect(sent(HardwareKeyEvent(usage: 0x3A, characters: "UIKeyInputF1", unmodified: "UIKeyInputF1"), on: screen) == Array("\u{1b}OP".utf8))
        #expect(sent(HardwareKeyEvent(usage: 0xE0, modifierFlags: control), on: screen) == [], "a modifier alone is told only to a program that asked for every key")
    }

    /// While an input method composes, every key is its own: Return commits, an arrow picks.
    @Test func whileTextIsComposedEveryKeyIsTheInputMethods() {
        for event in [
            HardwareKeyEvent(usage: 0x28, characters: "\r", unmodified: "\r"), HardwareKeyEvent(usage: 0x52, characters: "UIKeyInputUpArrow", unmodified: "UIKeyInputUpArrow"),
            HardwareKeyEvent(usage: 0x06, modifierFlags: control, characters: "\u{3}", unmodified: "c"), HardwareKeyEvent(usage: 0x04, characters: "a", unmodified: "a"),
        ] {
            #expect(Typing.route(event, composing: true) == .text)
        }
        #expect(Typing.route(HardwareKeyEvent(usage: 0x06, modifierFlags: command, characters: "c", unmodified: "c"), composing: true) == .command)
    }

    @Test func aUsageNamesItsKey() {
        let named: [(Int, Key)] = [
            (0x04, .a), (0x1D, .z), (0x1E, .digit1), (0x27, .digit0), (0x28, .enter), (0x29, .escape), (0x2A, .backspace), (0x2B, .tab), (0x2C, .space),
            (0x31, .backslash), (0x32, .backslash), (0x35, .backquote), (0x3A, .f1), (0x45, .f12), (0x4C, .delete), (0x4A, .home), (0x4D, .end), (0x4B, .pageUp),
            (0x4E, .pageDown), (0x4F, .arrowRight), (0x50, .arrowLeft), (0x51, .arrowDown), (0x52, .arrowUp), (0x58, .numpadEnter), (0xE0, .controlLeft),
            (0xE2, .altLeft), (0xE3, .metaLeft), (0xE5, .shiftRight), (0xE7, .metaRight),
        ]
        for (usage, key) in named {
            #expect(Typing.key(usage: usage) == key, "usage \(usage)")
        }
        #expect(Typing.key(usage: 0x03) == .unidentified && Typing.key(usage: 0xFFFF) == .unidentified)
        let silent = [0xE0, 0xE1, 0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0x39]
        #expect(silent.allSatisfy { !HardwareKeyEvent(usage: $0).repeats } && [0x04, 0x28, 0x52, 0xDF, 0xE8].allSatisfy { HardwareKeyEvent(usage: $0).repeats })
    }

    /// A held key's repeat and its release are its press, told as such; a release types nothing.
    @Test func aRepeatAndAReleaseAreThePressToldAsSuch() throws {
        let screen = try screen(20, 2)
        let press = KeyInput(key: .c, modifiers: .control, consumedModifiers: [], text: "c", unshifted: "c")
        #expect(press.repeated == KeyInput(key: .c, modifiers: .control, text: "c", unshifted: "c", action: .repeat))
        #expect(screen.encode(press.repeated) == [0x03])
        #expect(press.released == KeyInput(key: .c, modifiers: .control, unshifted: "c", action: .release))
        #expect(screen.encode(press.released).isEmpty)
    }
}

@Suite @MainActor struct KeyRepeatTests {
    /// Sleeps a test ends: each is told as it is asked, and lasts until let through or cancelled.
    private final class Waits: Sendable {
        let asked: AsyncStream<Duration>
        private let tell: AsyncStream<Duration>.Continuation
        private let waiting = Mutex<[CheckedContinuation<Void, any Error>]>([])

        init() {
            (asked, tell) = AsyncStream.makeStream()
        }

        func sleep(_ duration: Duration) async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (wait: CheckedContinuation<Void, any Error>) in
                    waiting.withLock { $0.append(wait) }
                    tell.yield(duration)
                }
            } onCancel: {
                pass(throwing: CancellationError())
            }
        }

        func pass(throwing error: (any Error)? = nil) {
            let wait = waiting.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            if let error { wait?.resume(throwing: error) } else { wait?.resume() }
        }
    }

    /// A held key waits the delay, then presses every period; let go, it presses no more.
    @Test func aHeldKeyRepeatsAfterTheDelayAtASteadyPaceUntilLetGo() async {
        let waits = Waits(), keys = KeyRepeat(sleep: waits.sleep)
        var presses = 0, asked = waits.asked.makeAsyncIterator()
        #expect(!keys.isHeld)
        let repeating = keys.begin { presses += 1 }
        #expect(keys.isHeld)
        #expect(await asked.next() == KeyRepeat.delay && presses == 0)
        waits.pass()
        #expect(await asked.next() == KeyRepeat.period && presses == 1)
        waits.pass()
        #expect(await asked.next() == KeyRepeat.period && presses == 2)
        keys.end()
        #expect(!keys.isHeld)
        await repeating.value
        #expect(presses == 2)
    }

    /// Another key going down ends the first key's repeat: one key repeats at a time.
    @Test func theLastKeyDownIsTheOneThatRepeats() async {
        let waits = Waits(), keys = KeyRepeat(sleep: waits.sleep)
        var first = 0, second = 0, asked = waits.asked.makeAsyncIterator()
        let one = keys.begin { first += 1 }
        #expect(await asked.next() == KeyRepeat.delay)
        keys.begin { second += 1 }
        await one.value
        #expect(await asked.next() == KeyRepeat.delay)
        waits.pass()
        #expect(await asked.next() == KeyRepeat.period)
        #expect(first == 0 && second == 1)
        keys.end()
    }
}
