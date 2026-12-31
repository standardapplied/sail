@testable import SailDesign
import Testing

/// The shortcut registry (DESIGN-SYSTEM.md section 6a): one key an action, no two actions on one key where both can fire, each
/// context resolving its own keys, and a terminal holding the keys passing every chord but a ⌘ one to the shell.
@Suite struct KeysTests {
    /// Two bindings clash where their chords are one and their contexts can hold at once: the window's holds with every other.
    @Test func noTwoActionsShareAKeyInOneContext() {
        for (index, one) in Keys.all.enumerated() {
            for other in Keys.all.dropFirst(index + 1) where one.chord == other.chord {
                let together = one.contexts.contains(.everywhere) || other.contexts.contains(.everywhere) || !one.contexts.isDisjoint(with: other.contexts)
                let alias = [one.action, other.action].sorted { $0.id < $1.id } == [.sidebar, .sidebarAlias].sorted { $0.id < $1.id }
                #expect(!together || alias, "\(one.action) and \(other.action) are both \(one.chord.said)")
            }
        }
        #expect(Set(Keys.all.map(\.action)).count == Keys.all.count, "an action is declared twice")
    }

    /// Each context resolves its own keys: the destinations on ⌥⌘1 to ⌥⌘4 everywhere, ⌘1 to ⌘9 only in Terminals, the drawers in
    /// a thread (Files in Terminals too), the sibling views where there are any, F2 in a list, ⌘S on an open file.
    @Test func eachContextResolvesItsKeys() {
        let window: Set<KeyContext> = [.everywhere]
        #expect(Keys.destinations.enumerated().allSatisfy { Keys.resolve(KeyChord("\($0.offset + 1)", option: true), in: window) == $0.element })
        #expect(Keys.resolve(KeyChord("1"), in: window) == nil && Keys.resolve(KeyChord("1"), in: [.terminals]) == .pickTerminal(1))
        #expect(Keys.resolve(KeyChord("9"), in: [.terminals]) == .pickTerminal(9))
        #expect(Keys.resolve(KeyChord("f", option: true), in: window) == nil && Keys.resolve(KeyChord("f", option: true), in: [.thread]) == .files)
        #expect(Keys.resolve(KeyChord("f", option: true), in: [.terminals]) == .files && Keys.resolve(KeyChord("t", option: true), in: [.terminals]) == nil)
        #expect(Keys.resolve(KeyChord("{", shift: true), in: [.siblings]) == .previousView && Keys.resolve(KeyChord("{", shift: true), in: window) == nil)
        #expect(Keys.resolve(KeyChord("\u{F705}", command: false), in: [.list]) == .rename && Keys.resolve(KeyChord("\u{F705}", command: false), in: window) == nil)
        #expect(Keys.resolve(KeyChord("s"), in: [.fileOpen]) == .save && Keys.resolve(KeyChord("s"), in: window) == nil)
        #expect(Keys.resolve(KeyChord("n"), in: window) == .newThread && Keys.resolve(KeyChord("n", control: true), in: window) == .newChannel)
        #expect(Keys.resolve(KeyChord("n", option: true), in: [.filesList]) == .newFile && Keys.resolve(KeyChord("w"), in: window) == .closeTab)
        #expect(Keys.resolve(KeyChord("s", control: true), in: window) == .sidebarAlias && Keys.resolve(KeyChord(","), in: window) == .settings)
        #expect(Keys.resolve(KeyChord("5", option: true), in: window) == nil, "Settings is a window, on ⌘, alone")
    }

    /// While a terminal holds the keys only a ⌘ chord fires: F2, a ⌃-only or ⌥-only chord and Return go to the shell, even where
    /// a list or the composer would take them; every key of the window, a place or its drawers has ⌘, so it reaches over one.
    @Test func aTerminalTakesEveryChordButACommandOne() {
        let overTerminal: Set<KeyContext> = [.everywhere, .terminals, .terminalFocused, .list]
        #expect(Keys.resolve(KeyChord("\u{F705}", command: false), in: overTerminal) == nil)
        #expect(Keys.resolve(KeyChord("\r", command: false), in: overTerminal.union([.composer])) == nil)
        #expect(Keys.resolve(KeyChord("c", command: false, control: true), in: overTerminal) == nil)
        #expect(Keys.resolve(KeyChord("t"), in: overTerminal) == .newTerminal && Keys.resolve(KeyChord("+"), in: overTerminal) == .bigger)
        let placed: Set<KeyContext> = [.everywhere, .terminals, .thread, .siblings]
        for binding in Keys.all where !binding.contexts.isDisjoint(with: placed) {
            #expect(binding.chord.firesOverTerminal, "\(binding.action) does not reach over a terminal")
        }
    }

    /// The composer's formats (section 5, Composer) fire while the composer holds the keys and nowhere else: ⌘B and ⌘I, ⇧⌘X, ⇧⌘U
    /// for a link since ⌘K jumps to a place, ⇧⌘7, ⇧⌘8 and ⇧⌘9 for the lists and a quote, ⇧⌘C and ⌥⇧⌘C for code and a block of
    /// it; ⌘C, ⌘X and ⌘K stay Copy, Cut and Jump there.
    @Test func theComposersFormatsFireInTheComposerAlone() {
        let formats: [(KeyChord, KeyAction, String)] = [
            (KeyChord("b"), .bold, "⌘B"), (KeyChord("i"), .italic, "⌘I"), (KeyChord("X", shift: true), .strikethrough, "⇧⌘X"), (KeyChord("U", shift: true), .link, "⇧⌘U"),
            (KeyChord("&", shift: true), .numberedList, "⇧⌘7"), (KeyChord("*", shift: true), .bulletedList, "⇧⌘8"), (KeyChord("(", shift: true), .quote, "⇧⌘9"),
            (KeyChord("C", shift: true), .code, "⇧⌘C"), (KeyChord("C", option: true, shift: true), .codeBlock, "⌥⇧⌘C"),
        ]
        for (chord, action, said) in formats {
            #expect(Keys.resolve(chord, in: [.composer]) == action && Keys.resolve(chord, in: [.everywhere, .thread, .terminals]) == nil, "\(action)")
            #expect(Keys.chord(action).said == said && Keys.said(action) == nil && Keys.said(action, in: [.composer]) == said, "\(action)")
        }
        #expect(Keys.resolve(KeyChord("c"), in: [.composer]) == .copy && Keys.resolve(KeyChord("x"), in: [.composer]) == .cut && Keys.resolve(KeyChord("k"), in: [.composer]) == .jump)
    }

    /// A key says itself as a person reads it: the sibling views as ⇧⌘[ and ⇧⌘], not the shifted brace AppKit matches.
    @Test func aKeySaysItselfAsAPersonReadsIt() {
        #expect(Keys.chord(.previousView).said == "⇧⌘[" && Keys.chord(.nextView).said == "⇧⌘]" && Keys.chord(.home).said == "⌥⌘1")
        #expect(Keys.chord(.rename).said == "F2" && Keys.chord(.newChannel).said == "⌃⌘N" && Keys.chord(.closeWindow).said == "⇧⌘W")
        #expect(Keys.said(.files) == nil && Keys.said(.files, in: [.thread]) == "⌥⌘F" && Keys.said(.newThread) == "⌘N")
    }

    /// The split keys fire in Terminals alone, each with ⌘ so it reaches over a terminal, and none takes a key macOS or the app
    /// holds: ⌘[ and ⌘] stay Back and Forward, ⌥⌘W stays macOS's Close All.
    @Test func theSplitKeysAreTerminalsOwn() {
        let splits: [KeyAction] = [
            .splitRight, .splitDown, .zoomSplit, .equalizeSplits, .selectSplitLeft, .selectSplitRight, .selectSplitAbove, .selectSplitBelow,
            .moveDividerLeft, .moveDividerRight, .moveDividerUp, .moveDividerDown,
        ]
        let terminals: Set<KeyContext> = [.everywhere, .terminals, .terminalFocused]
        for action in splits {
            #expect(Keys.binding(action).contexts == [.terminals] && Keys.chord(action).firesOverTerminal)
            #expect(Keys.resolve(Keys.chord(action), in: terminals) == action && Keys.resolve(Keys.chord(action), in: [.everywhere]) == nil)
        }
        #expect(splits.map { Keys.chord($0).said } == ["⌘D", "⇧⌘D", "⇧⌘⏎", "⌃⌘=", "⌥⌘←", "⌥⌘→", "⌥⌘↑", "⌥⌘↓", "⌃⌘←", "⌃⌘→", "⌃⌘↑", "⌃⌘↓"])
        #expect(Keys.resolve(KeyChord("["), in: terminals) == .back && Keys.resolve(KeyChord("]"), in: terminals) == .forward)
        #expect(Keys.resolve(KeyChord("w", option: true), in: terminals) == nil && Keys.resolve(KeyChord("="), in: terminals) == .biggerAlias)
    }

    /// ⌘W closes the file holding the keys first, else the terminal in front, else nothing while a company or Terminals show, and
    /// the window only where neither does; the File menu says which, off where it does nothing.
    @Test func commandWClosesTheTabInFocusNeverTheWindowOverTheWork() {
        for work in [true, false] {
            #expect(Closing.of(fileHoldsKeys: true, terminalInFront: true, workShows: work) == .file)
            #expect(Closing.of(fileHoldsKeys: false, terminalInFront: true, workShows: work) == .terminal)
        }
        #expect(Closing.of(fileHoldsKeys: false, terminalInFront: false, workShows: true) == .nothing)
        #expect(Closing.of(fileHoldsKeys: false, terminalInFront: false, workShows: false) == .window)
        #expect([Closing.file, .terminal, .nothing, .window].map(\.title) == ["Close File", "Close Terminal", "Close", "Close Window"])
        #expect([Closing.file, .terminal, .nothing, .window].map(\.acts) == [true, true, false, true])
    }
}
