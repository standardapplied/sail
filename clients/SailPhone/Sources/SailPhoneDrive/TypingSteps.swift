import SailDesign
import SailKitTestSupport
import SailPhoneShell
import SailSurface
import SailTerminal
import SailTerminalWire
import SailTouch
import SailVT
import UIKit

/// The drive's steps of typing into a terminal. Every key goes in as UIKit's text input hands it
/// to the view (`insertText`, `deleteBackward`, `setMarkedText`: the calls the system's keyboard
/// makes; the simulator gives a drive no way to touch that keyboard's own keys), the row's keys
/// by a touch on them, and each is read as the bytes the runner's door received, in order, once.
extension Drive {
    private func typedBytes(_ door: FakeRunnerDoor, since count: Int) -> [UInt8] {
        Array(door.typed(into: Planes.terminal).dropFirst(count))
    }

    func typed(_ screen: TerminalScreen, by door: FakeRunnerDoor) async throws {
        let view = screen.terminal, whole = view.grid, start = door.typed(into: Planes.terminal).count
        let down = screen.view.keyboardLayoutGuide.layoutFrame, told = door.resizes(of: Planes.terminal).count
        check("opening a terminal takes no keys and raises no keyboard", !view.isFirstResponder && door.typed(into: Planes.terminal).isEmpty, "")
        tapTerminal(view)
        await until("tapped, it holds the keys and the keyboard's guide rises under it") { view.isFirstResponder && down.minY - screen.view.keyboardLayoutGuide.layoutFrame.minY > 100 }
        await until("its cells end on the keyboard, in fewer rows, drawn") { abs(view.frame.maxY - screen.view.keyboardLayoutGuide.layoutFrame.minY) < 0.5 && (view.grid?.rows ?? .max) < (whole?.rows ?? 0) && view.isDrawnInFull }
        await until("the runner is told the size above the keyboard") { door.resizes(of: Planes.terminal).last == view.grid.map(Self.gridSize) }
        await settle()
        check("once, and no size on the way to it", Self.told(door, since: told) == [view.grid].compactMap { $0 }.map(Self.gridSize), "\(door.resizes(of: Planes.terminal).dropFirst(told))")
        check("the row the cursor is on is above the keyboard", view.cursorRect.maxY <= view.bounds.maxY && view.visibleText.contains("git sta"), "\(view.cursorRect) in \(view.bounds)")
        let above = view.grid
        guard let row = view.row, let control = row.keys[.control], let up = row.keys[.up], let escape = row.keys[.escape] else { return check("the terminal has its row of keys", false, "") }
        let rowIsUp = view.inputAccessoryView === row && row.window != nil && row.bounds.height >= Look.touchTarget && abs(row.bounds.width - window.bounds.width) < 0.5
        check("the row of keys is over the keyboard, across it, as tall as a finger needs", rowIsUp, "\(row.frame) in \(String(describing: row.window)), the view's row \(view.inputAccessoryView == nil ? "none" : "given")")
        guard rowIsUp else { return }
        check("the keyboard corrects and capitalises nothing", view.autocorrectionType == .no && view.autocapitalizationType == .none && view.smartQuotesType == .no && view.smartDashesType == .no, "")

        for key in ["t", "u", "s", "\n"] { view.insertText(key) }
        await until("what the keyboard inserts reaches the runner in order, once") { self.typedBytes(door, since: start) == Array("tus\r".utf8) }
        door.print(Planes.terminal, "tus\r\nOn branch main\r\n$ sleep 600\r\n")
        press(control)
        check("Ctrl tapped is held for the next key, and shown held", row.control == .once && control.held == .once, "\(row.control)")
        await until("what the session printed since is drawn") { view.visibleText.contains("sleep 600") && view.isDrawnInFull }
        await pictured("terminal-keyboard")
        view.insertText("c")
        await until("Ctrl then c is the interrupt, and Ctrl is let go") { self.typedBytes(door, since: start) == Array("tus\r".utf8) + [0x03] && row.control == .off && control.held == .off }
        press(control)
        press(control)
        check("tapped twice Ctrl is locked", row.control == .locked && control.held == .locked, "\(row.control)")
        view.insertText("d")
        view.insertText("l")
        press(control)
        view.insertText("l")
        view.deleteBackward()
        press(escape)
        await until("locked it holds for every key until tapped again; delete and Esc are their keys") { self.typedBytes(door, since: start) == Array("tus\r".utf8) + [0x03, 0x04, 0x0C, 0x6C, 0x7F, 0x1B] && row.control == .off }
        try await arrows(up, on: view, by: door)
        try await composed(view, by: door)
        let asked = door.resizes(of: Planes.terminal).count, keyboard = KeyboardNotices(over: screen)
        try await pasted(screen, by: door, noting: keyboard)
        await until("after the sheets its cells end on the keyboard as before") { view.grid == above && abs(view.frame.maxY - screen.view.keyboardLayoutGuide.layoutFrame.minY) < 0.5 }
        await settle()
        check("and the sheets told the runner no size", Self.told(door, since: asked, from: above).isEmpty, "\(door.resizes(of: Planes.terminal).dropFirst(asked))")
        await followed(screen, from: above, by: door, noting: keyboard)
        check("whenever the keyboard said anything of itself with nothing over the terminal, or a sheet was seen gone, the cells ended on the keyboard", keyboard.astray.isEmpty, "\(keyboard.astray.count) times they did not, of: \(keyboard.heard.joined(separator: "; "))")
        let scrolled = door.resizes(of: Planes.terminal).count, line = Double(view.metrics.height) / view.metrics.scale
        view.finger.contentOffset.y -= 2.5 * line
        await settle()
        check("a finger on the history leaves the keyboard up, and the runner is told no size", view.isFirstResponder && view.grid == above && view.finger.keyboardDismissMode == .none && Self.told(door, since: scrolled, from: above).isEmpty, "\(door.resizes(of: Planes.terminal).dropFirst(scrolled))")
        view.finger.contentOffset.y += 4 * line
        await settle()
        let hidden = door.resizes(of: Planes.terminal).count
        press(row.hide)
        await until("the row's last key puts the keyboard away") { !view.isFirstResponder }
        await until("and every row is cells again") { view.grid == whole && view.frame == screen.view.safeAreaLayoutGuide.layoutFrame }
        print("drive: measured the keyboard's guide at \(Int(screen.view.keyboardLayoutGuide.layoutFrame.minY)) once the keyboard had gone; it stood at \(Int(down.minY)) before it came")
        await until("and the runner is told the size it had") { door.resizes(of: Planes.terminal).last == whole.map(Self.gridSize) }
        await settle()
        check("once, and no size on the way down", Self.told(door, since: hidden, from: above) == [whole].compactMap { $0 }.map(Self.gridSize), "\(door.resizes(of: Planes.terminal).dropFirst(hidden))")
    }

    /// An arrow presses when the finger lands and goes on pressing while it rests, by the
    /// system's own clock; lifted, it presses no more.
    private func arrows(_ up: KeyCap, on view: TerminalView, by door: FakeRunnerDoor) async throws {
        let start = door.typed(into: Planes.terminal).count, arrow = Array("\u{1b}[A".utf8)
        press(up, .touchDown)
        await until("an arrow presses as the finger lands") { self.typedBytes(door, since: start) == arrow }
        await until("and again and again while the finger rests on it") { self.typedBytes(door, since: start).count >= 3 * arrow.count }
        press(up, .touchUpInside)
        await settle()
        let sent = typedBytes(door, since: start)
        check("every press is the arrow, whole", sent.count % arrow.count == 0 && sent == Array((0 ..< sent.count / arrow.count).flatMap { _ in arrow }), "\(sent)")
        await settle()
        await settle()
        check("lifted, it presses no more", typedBytes(door, since: start) == sent, "\(typedBytes(door, since: start).count - sent.count) more bytes")
    }

    /// What an input method composes is drawn at the cursor and sent only when it is committed,
    /// once.
    private func composed(_ view: TerminalView, by door: FakeRunnerDoor) async throws {
        let start = door.typed(into: Planes.terminal).count, frames = view.framesDrawn
        view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0))
        await until("what is composed is drawn") { view.framesDrawn > frames && view.isDrawnInFull }
        check("and not sent", typedBytes(door, since: start).isEmpty && view.markedTextRange != nil, "\(typedBytes(door, since: start))")
        try await shot("terminal-composing")
        view.insertText("日本")
        await until("committed, it is sent once") { self.typedBytes(door, since: start) == Array("日本".utf8) && view.markedTextRange == nil }
    }

    /// The keyboard moves after the sheets, as it does under a phone turned on its side: the cells
    /// end on it wherever it goes, and where they did once it is back.
    private func followed(_ screen: TerminalScreen, from above: GridSize?, by door: FakeRunnerDoor, noting keyboard: KeyboardNotices) async {
        let view = screen.terminal
        let onTheKeyboard = { () -> Bool in
            let guide = screen.view.keyboardLayoutGuide.layoutFrame
            return view.isFirstResponder && screen.view.safeAreaLayoutGuide.layoutFrame.maxY - guide.minY > Look.touchTarget && abs(view.frame.maxY - guide.minY) < 0.5
        }
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        await until("after the sheets the phone is turned on its side, its keyboard up") { self.window.bounds.width > self.window.bounds.height }
        await until("and the cells end on the keyboard where it is now, in the rows left over it") { onTheKeyboard() && (view.grid?.rows ?? .max) < (above?.rows ?? 0) && view.isDrawnInFull }
        keyboard.mark("on its side")
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        await until("upright again they end on the keyboard as before the sheets") { self.window.bounds.width < self.window.bounds.height && onTheKeyboard() && view.grid == above }
        await until("and the runner holds the size it had") { door.resizes(of: Planes.terminal).last == above.map(Self.gridSize) }
        keyboard.mark("upright")
    }

    /// A paste that would run is asked first on a sheet, in the Mac's words, and sent as the
    /// answer says; into a program that asked for pastes it is bracketed and nothing is asked.
    private func pasted(_ screen: TerminalScreen, by door: FakeRunnerDoor, noting keyboard: KeyboardNotices) async throws {
        let view = screen.terminal, start = door.typed(into: Planes.terminal).count, commands = "cd /srv\nmake\n"
        view.paste(text: commands)
        await until("a paste of two lines into a shell is asked first") { screen.asks?.viewIfLoaded?.window != nil }
        guard let asks = screen.asks else { return }
        check("in the Mac's words, with Paste and Cancel", asks.text == [PasteQuestion(lines: 2).question, PasteQuestion.detail, PasteQuestion.action, AskSheet.cancel] && typedBytes(door, since: start).isEmpty, "\(asks.text)")
        try await shot("terminal-paste-asks")
        keyboard.mark("Cancel")
        tap(asks.cancel)
        await until("cancelled, the sheet goes and nothing was sent") { screen.presentedViewController == nil && self.typedBytes(door, since: start).isEmpty }
        keyboard.mark("seen gone")
        view.paste(text: commands)
        await until("asked again") { screen.asks?.viewIfLoaded?.window != nil && screen.asks !== asks }
        guard let again = screen.asks else { return }
        keyboard.mark("Paste")
        tap(again.confirm)
        await until("confirmed, each line is sent once") { self.typedBytes(door, since: start) == Array("cd /srv\rmake\r".utf8) && screen.presentedViewController == nil }
        keyboard.mark("seen gone")
        door.print(Planes.terminal, "\u{1b}[?2004hvim>")
        await until("a program that asks for pastes is in front") { view.visibleText.contains("vim>") }
        view.paste(text: commands)
        await until("a paste into it is bracketed, and nothing is asked") { self.typedBytes(door, since: start) == Array("cd /srv\rmake\r\u{1b}[200~\(commands)\u{1b}[201~".utf8) && screen.presentedViewController == nil }
        door.print(Planes.terminal, "\u{1b}[?2004l\r\n$ git sta")
        await until("the shell is back") { view.visibleText.contains("$ git sta") }
        await until("the keys are the terminal's again after the sheets, under their row") { view.isFirstResponder && view.row?.window != nil }
    }

    /// The keyboard taken elsewhere: the phone says so in one line with Take Keyboard, above its
    /// cells. From the person's own other client a tap takes it back; from someone else only
    /// Take Keyboard does, and a tap raises nothing.
    func watched(_ screen: TerminalScreen, by door: FakeRunnerDoor) async throws {
        let view = screen.terminal, banner = screen.banner, whole = view.grid
        door.takeKeyboard(Planes.terminal, by: "uday")
        await until("the keyboard taken on the person's other device is said, with Take Keyboard") { banner.said == "Typing here is paused: you took the keyboard on another device." && banner.button.title == Keyboard.take && !banner.button.isHidden }
        await settle()
        check("the line has room of its own: no row of cells is under it", view.frame.minY >= banner.frame.maxY && !view.isFirstResponder, "\(banner.frame) and \(view.frame)")
        try await shot("terminal-watching")
        tapTerminal(view)
        await until("a tap takes it back from the person's own other device: the line goes and the keys are here") { banner.said == nil && view.isFirstResponder && screen.keyboard.elsewhere == nil && view.row?.window != nil }
        let start = door.typed(into: Planes.terminal).count
        view.insertText("w")
        await until("and what is typed reaches the runner") { self.typedBytes(door, since: start) == [0x77] }
        if let hide = view.row?.hide { press(hide) }
        await until("the keyboard away again") { !view.isFirstResponder }
        door.takeKeyboard(Planes.terminal, by: "ana")
        await until("with someone else, it says who") { banner.said == "Typing here is paused: the keyboard is with ana now." }
        tapTerminal(view)
        await settle()
        check("a tap does not take the keyboard from someone else, and raises nothing", banner.said != nil && !view.isFirstResponder && screen.keyboard.elsewhere == "ana", "\(banner.said ?? "nothing")")
        tap(banner.button)
        await until("Take Keyboard takes it: the line goes and the keys are here") { banner.said == nil && view.isFirstResponder && view.row?.window != nil }
        await until("and its cells end on the keyboard") { screen.view.safeAreaLayoutGuide.layoutFrame.maxY - screen.view.keyboardLayoutGuide.layoutFrame.minY > 100 && abs(view.frame.maxY - screen.view.keyboardLayoutGuide.layoutFrame.minY) < 0.5 }
        await settle()
        let above = view.grid, hidden = door.resizes(of: Planes.terminal).count
        if let hide = view.row?.hide { press(hide) }
        await until("the keyboard away, every row is cells as before") { !view.isFirstResponder && view.grid == whole && view.frame == screen.view.safeAreaLayoutGuide.layoutFrame }
        await until("and the runner holds the size of the whole screen") { door.resizes(of: Planes.terminal).last == whole.map(Self.gridSize) }
        await settle()
        check("told once, and no size on the way down", Self.told(door, since: hidden, from: above) == [whole].compactMap { $0 }.map(Self.gridSize), "\(door.resizes(of: Planes.terminal).dropFirst(hidden))")
    }

    static func gridSize(_ grid: GridSize) -> TerminalSize {
        TerminalSize(columns: Int32(grid.columns), rows: Int32(grid.rows))
    }

    /// The sizes the door was told after its first `count`, a size said again counted once.
    static func told(_ door: FakeRunnerDoor, since count: Int) -> [TerminalSize] {
        door.resizes(of: Planes.terminal).dropFirst(count).reduce(into: []) { sizes, size in
            if sizes.last != size { sizes.append(size) }
        }
    }

    /// The sizes the door was told after its first `count` that were news to a program at
    /// `grid`: that size said again first, as a size still held when the count was taken is, is
    /// none.
    static func told(_ door: FakeRunnerDoor, since count: Int, from grid: GridSize?) -> [TerminalSize] {
        Array(told(door, since: count).drop { $0 == grid.map(gridSize) })
    }
}

/// The keyboard's goings and comings over `screen`, as the system tells them, in order, each with
/// how the screen stood, laid out, when it was told: what was over it, where the keys went, where
/// the keyboard's guide began and where the cells ended. A terminal that holds the keys with
/// nothing over it ends on the keyboard at every one of them: one where it did not is `astray`.
@MainActor
private final class KeyboardNotices: NSObject {
    private(set) var heard: [String] = []
    private(set) var astray: [String] = []
    private let screen: TerminalScreen
    private static let names: [Notification.Name: String] = [
        UIResponder.keyboardWillShowNotification: "coming", UIResponder.keyboardDidShowNotification: "came",
        UIResponder.keyboardWillHideNotification: "going", UIResponder.keyboardDidHideNotification: "went",
    ]

    init(over screen: TerminalScreen) {
        self.screen = screen
        super.init()
        Self.names.keys.forEach { NotificationCenter.default.addObserver(self, selector: #selector(told), name: $0, object: nil) }
    }

    @objc private func told(_ notice: Notification) {
        mark(Self.names[notice.name] ?? notice.name.rawValue)
    }

    /// `what` happened, with how the screen stands now.
    func mark(_ what: String) {
        screen.view.layoutIfNeeded()
        let over = screen.presentedViewController, keys = screen.terminal.isFirstResponder
        let sheet = over.map { $0.isBeingDismissed ? "a sheet leaving" : $0.isBeingPresented ? "a sheet arriving" : "a sheet up" } ?? "nothing over"
        let guide = screen.view.keyboardLayoutGuide.layoutFrame.minY, cells = screen.terminal.frame.maxY
        let line = "\(what) (\(sheet), keys \(keys ? "here" : "away"), guide at \(Int(guide)), cells to \(Int(cells)))"
        heard.append(line)
        if over == nil, keys, abs(guide - cells) >= 0.5 { astray.append(line) }
    }
}
