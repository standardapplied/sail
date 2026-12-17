import AppKit
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// A change of look changes colours only: with the keys in each surface a person types in (a terminal, the jump field open, a file's
/// text, the composer, a sheet's field, a kit menu open by the keys), two changes of look, to the other and back, leave the keys with
/// the same holder, its words and selection as they were, no edit ended, the menu or list open with the same row highlighted, and
/// the window at the same place, its history and the channel it keeps for the next launch as they were.
@MainActor @Suite(.serialized) struct LookKeepsKeysTests {
    init() {
        ExitWatch.install()
    }

    /// What a change of look must leave as it found: who holds `window`'s keys, the selection and words of the text holding them,
    /// and `more`, the surface's own (the place, a list's row).
    struct Held: Equatable, CustomStringConvertible {
        let holder: ObjectIdentifier?
        let named: String
        let selection: NSRange?
        let words: String?
        let more: String

        @MainActor init(_ window: NSWindow, _ more: String = "") {
            let responder = window.firstResponder, holder = KeyHolder.of(responder)
            self.holder = holder.map(ObjectIdentifier.init)
            named = holder.map { String(describing: type(of: $0)) } ?? "nothing"
            let text = responder as? NSTextView
            selection = text?.selectedRange()
            words = text?.string
            self.more = more
        }

        var description: String {
            "keys with \(named), selected \(selection.map { NSStringFromRange($0) } ?? "nothing") of \(words.map { $0.debugDescription } ?? "no text"); \(more)"
        }
    }

    /// The look changed to the other and back as the system's switch changes it: the app's appearance set, which every window's
    /// views and the floating boxes follow, and `apply` given each look, the windows drawn after each; all in one turn, so no other
    /// test sees the app's appearance changed. The app's appearance as it was after.
    static func switchTwice(from look: Look, _ windows: [NSWindow], _ apply: (Look) -> Void) {
        let was = NSApp.appearance
        defer { NSApp.appearance = was }
        for next in [look == .dark ? Look.light : .dark, look] {
            NSApp.appearance = NSAppearance(named: next.isDark ? .darkAqua : .aqua)
            apply(next)
            for window in windows {
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
        }
    }

    /// Counts the edits of `field` that end, until stopped: a change of look ends none.
    @MainActor final class EndsWatch {
        private(set) var ended = 0
        private var token: (any NSObjectProtocol)?

        init(_ field: NSTextField) {
            token = NotificationCenter.default.addObserver(forName: NSControl.textDidEndEditingNotification, object: field, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.ended += 1 }
            }
        }

        func stop() {
            token.map(NotificationCenter.default.removeObserver)
            token = nil
        }
    }

    /// The place the shell is at, the history it walks and the channel it keeps for the next launch.
    static func place(_ shell: ShellApp) -> String {
        "at \(String(describing: shell.currentPlace)), history \(shell.history.entries), last channel \(shell.lastChannel ?? "none")"
    }

    /// A turn of the main loop, for what a change of look sent on to come.
    static func aTurn() async {
        _ = await Support.until(0.2) { false }
    }

    /// The terminal holding the keys keeps them, and the place, history and last channel stay.
    @Test func aTerminalKeepsTheKeys() async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let (shell, _) = try await NavigationTests.terminals(1, at: door)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        shell.settle()
        let before = Held(shell.window, Self.place(shell))
        try #require(before.named == "TerminalView", "the terminal does not hold the keys: \(before)")
        Self.switchTwice(from: shell.look, [shell.window], shell.apply)
        await Self.aTurn()
        shell.settle()
        #expect(Held(shell.window, Self.place(shell)) == before, "before: \(before); after: \(Held(shell.window, Self.place(shell)))")
    }

    /// The jump field open over a terminal, empty (its placeholder showing) or words typed in it and some selected, stays open
    /// holding the keys, its words, selection and list as they were; Escape after gives the keys back to the terminal (the drive's
    /// `w-the-keys-back-in-the-terminal`).
    @Test(arguments: ["", "hom"])
    func theJumpFieldStaysOpenWithTheKeys(_ typed: String) async throws {
        let door = try FakeRunnerDoor(thisMac: true)
        defer { door.stop() }
        let (shell, _) = try await NavigationTests.terminals(1, at: door)
        shell.window.orderFront(nil)
        defer { shell.window.orderOut(nil) }
        shell.settle()
        let terminal = try #require(KeyHolder.of(shell.window.firstResponder))
        shell.jump(nil)
        let editor = try #require(shell.line.field.currentEditor())
        editor.insertText(typed)
        editor.selectedRange = NSRange(location: typed.isEmpty ? 0 : 1, length: typed.isEmpty ? 0 : 2)
        let ends = EndsWatch(shell.line.field)
        defer { ends.stop() }
        func jumping() -> String {
            "open \(shell.jumpField.isOpen), editing \(shell.line.editing), listed \(shell.jumpField.listed.map { $0?.title ?? "nothing" }), list open \(shell.jumpField.picker.isOpen) at \(String(describing: shell.jumpField.picker.list.highlighted)); \(Self.place(shell))"
        }
        let before = Held(shell.window, jumping())
        try #require(before.holder == ObjectIdentifier(shell.line.field) && shell.jumpField.isOpen, "the jump field did not take the keys: \(before)")
        Self.switchTwice(from: shell.look, [shell.window], shell.apply)
        await Self.aTurn()
        #expect(Held(shell.window, jumping()) == before && ends.ended == 0, "before: \(before); after: \(Held(shell.window, jumping())), \(ends.ended) edits ended")
        #expect(Self.ink(of: shell.line.field) == NSColor(shell.look.textTertiary).cgColor, "the placeholder is not drawn in the look's ink")
        shell.jumpField.leave()
        #expect(KeyHolder.of(shell.window.firstResponder) === terminal && !shell.line.editing, "Escape left the keys with \(Held(shell.window))")
    }

    /// A file's text holding the keys, a range selected, keeps them and its selection, and is no more unsaved than it was.
    @Test func aFilesTextKeepsTheKeys() async throws {
        let (door, window, bench, _, pane) = try await FilePaneTests.opened(Array("one\ntwo\n".utf8))
        defer { door.stop() }
        try #require(await Support.until(10) { pane.editor.isEditable && pane.settled }, "the file was never shown")
        try #require(window.makeFirstResponder(pane.editor))
        pane.editor.setSelectedRange(NSRange(location: 1, length: 4))
        let before = Held(window, "unsaved \(pane.unsaved)")
        Self.switchTwice(from: bench.look, [window]) { bench.look = $0 }
        await Self.aTurn()
        #expect(Held(window, "unsaved \(pane.unsaved)") == before, "before: \(before); after: \(Held(window, "unsaved \(pane.unsaved)"))")
    }

    /// The composer holding the keys, words typed and some selected, keeps them, its words and its selection.
    @Test func theComposerKeepsTheKeys() async throws {
        let (bench, pane) = try await ComposerAgentsTests.writing()
        ComposerAgentsTests.type("Ship it", in: pane.composer)
        pane.composer.field.setSelectedRange(NSRange(location: 0, length: 4))
        let before = Held(bench.window)
        try #require(before.holder == ObjectIdentifier(pane.composer.field), "the composer does not hold the keys: \(before)")
        Self.switchTwice(from: bench.view.look, [bench.window]) { bench.view.look = $0 }
        await Self.aTurn()
        #expect(Held(bench.window) == before, "before: \(before); after: \(Held(bench.window))")
    }

    /// A sheet's kit field holding the keys, empty (its placeholder showing) or a key pasted and part of it selected, keeps them,
    /// its words and its selection, and no edit of it ends: its placeholder takes the look's ink without AppKit ending the edit and
    /// starting it again.
    @Test(arguments: ["", "sk-ant-fake"])
    func aSheetsFieldKeepsTheKeys(_ typed: String) throws {
        let sheet = try LoginSheetTests.sheet(try LoginSheetTests.model())
        defer { sheet.orderOut(nil) }
        let field = sheet.field.field
        try #require(sheet.makeFirstResponder(field))
        let editor = try #require(field.currentEditor())
        editor.insertText(typed)
        editor.selectedRange = NSRange(location: typed.isEmpty ? 0 : 3, length: typed.isEmpty ? 0 : 3)
        let ends = EndsWatch(field)
        defer { ends.stop() }
        let before = Held(sheet)
        Self.switchTwice(from: sheet.look, [sheet]) { sheet.look = $0 }
        #expect(Held(sheet) == before && ends.ended == 0, "before: \(before); after: \(Held(sheet)), \(ends.ended) edits ended")
        sheet.look = .dark
        #expect(Self.ink(of: field) == NSColor(Look.dark.textTertiary).cgColor, "the placeholder kept the other look's ink")
    }

    /// The ink `field`'s placeholder is drawn in now.
    static func ink(of field: NSTextField) -> CGColor? {
        (field.placeholderAttributedString?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.cgColor
    }

    /// A kit field's placeholder, its look changed while it held no keys, is drawn to the pixel as one made in that look.
    @Test func aPlaceholderRecolouredIsDrawnAsOneMadeInTheLook() throws {
        let mono = try LabelFont(directory: LookTests.fonts), content = NSView()
        let window = LookSwitchTests.window(content, NSSize(width: 360, height: 120))
        defer { window.orderOut(nil) }
        func field(_ look: Look) -> SailTextField {
            let made = SailTextField(label: nil, placeholder: "Paste the ticket", look: look, mono: mono)
            made.frame = NSRect(origin: NSPoint(x: 20, y: 20), size: NSSize(width: 300, height: made.intrinsicContentSize.height))
            content.addSubview(made)
            return made
        }
        let recoloured = field(.light)
        for look in [Look.dark, .light, .dark] {
            recoloured.look = look
            let made = field(look)
            content.layoutSubtreeIfNeeded()
            let drawn = try Support.drawn(recoloured.field, scale: 2).tiffRepresentation, fresh = try Support.drawn(made.field, scale: 2).tiffRepresentation
            #expect(drawn != nil && drawn == fresh, "a placeholder recoloured to \(look.isDark ? "dark" : "light") is not drawn as one made in it")
            made.removeFromSuperview()
        }
        let dark = try Support.drawn(recoloured.field, scale: 2).tiffRepresentation
        recoloured.look = .light
        #expect(try Support.drawn(recoloured.field, scale: 2).tiffRepresentation != dark, "the placeholder is drawn alike in both looks: the comparison sees no colour")
    }

    /// A kit menu open by the keys over a window, a row highlighted, stays open on that row, the window's keys where they were.
    @Test func aKitMenuStaysOpenOnItsRow() async throws {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 320)), window = KeyWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = content
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let menu = MenuPresenter([.row(MenuChoice("copy", "Copy")), .row(MenuChoice("paste", "Paste")), .row(MenuChoice("close", "Close"))], look: .light, byKeys: true) { _ in }
        menu.open(in: window, anchor: nil, trigger: CGRect(x: 40, y: 40, width: 20, height: 20), .popUp)
        defer { menu.close() }
        try #require(await Support.until { menu.isShowing }, "the menu never showed")
        func shown() -> String {
            "open \(menu.isShowing) on \(menu.highlighted ?? "nothing")"
        }
        let before = Held(window, shown())
        Self.switchTwice(from: .light, [window]) { _ in }
        await Self.aTurn()
        #expect(Held(window, shown()) == before, "before: \(before); after: \(Held(window, shown()))")
    }
}
