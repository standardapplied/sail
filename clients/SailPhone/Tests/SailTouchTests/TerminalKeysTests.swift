import SailDesign
import SailRenderer
import SailSurface
import SailTerminal
@testable import SailTouch
import SailVT
import Testing
import UIKit

/// Typing into a terminal on the phone: what its keyboard inserts, the row over it, a keyboard
/// with keys, input methods, and a paste. Each is driven by what UIKit calls on the view, and
/// read as the bytes the session was handed, in order.
@Suite(.serialized) @MainActor struct TerminalKeysTests {
    private static let shift = 1 << 17, control = 1 << 18, command = 1 << 20

    private func bench() throws -> TerminalBench {
        let bench = try TerminalBench()
        bench.view.row = KeyRow(type: try TouchType(directory: TouchTests.fonts))
        bench.show(CGSize(width: 390, height: 600))
        bench.view.attach(bench.link)
        bench.view.input.sync {}
        return bench
    }

    private func bytes(_ bench: TerminalBench) -> [UInt8] {
        bench.view.input.sync {}
        return bench.link.bytes
    }

    @Test func whatTheKeyboardInsertsAndErasesReachesTheSessionInOrderOnce() throws {
        let bench = try bench(), view = bench.view
        view.insertText("l")
        view.insertText("s")
        view.insertText(" -la")
        view.insertText("\n")
        view.deleteBackward()
        #expect(bytes(bench) == Array("ls -la\r".utf8) + [0x7F])
        #expect(view.hasText, "the delete key is always live: the terminal keeps the text, not the view")
    }

    @Test func theKeyboardCorrectsCapitalisesAndSwapsNothing() throws {
        let view = try bench().view
        #expect(view.autocorrectionType == .no && view.autocapitalizationType == .none && view.spellCheckingType == .no)
        #expect(view.smartQuotesType == .no && view.smartDashesType == .no && view.smartInsertDeleteType == .no && view.inlinePredictionType == .no)
    }

    /// Ctrl of the row is held for the key after it, shown as held, and let go by that key; a
    /// second tap soon after the first locks it.
    @Test func ctrlOfTheRowIsHeldForOneKeyAndShownSo() throws {
        let bench = try bench(), view = bench.view, row = try #require(view.row), ctrl = try #require(row.keys[.control])
        ctrl.sendActions(for: .touchUpInside)
        #expect(row.control == .once && ctrl.held == .once)
        view.insertText("c")
        #expect(row.control == .off && ctrl.held == .off)
        view.insertText("c")
        #expect(bytes(bench) == [0x03, 0x63])
        ctrl.sendActions(for: .touchUpInside)
        ctrl.sendActions(for: .touchUpInside)
        #expect(row.control == .locked && ctrl.held == .locked)
        view.insertText("a")
        view.insertText("e")
        #expect(row.control == .locked)
        ctrl.sendActions(for: .touchUpInside)
        view.insertText("a")
        #expect(bytes(bench) == [0x03, 0x63, 0x01, 0x05, 0x61] && row.control == .off)
    }

    /// Held for one key, Ctrl takes the first character of what the keyboard inserts at once or
    /// an input method keeps, and no more: the rest goes as it was typed, capitals and all.
    @Test func ctrlHeldForOneKeyLeavesTheRestOfWhatIsInsertedAsTyped() throws {
        let bench = try bench(), view = bench.view, row = try #require(view.row), ctrl = try #require(row.keys[.control])
        let sent = [0x07] + Array("it Push".utf8)
        ctrl.sendActions(for: .touchUpInside)
        view.insertText("Git Push")
        #expect(bytes(bench) == sent && row.control == .off)
        ctrl.sendActions(for: .touchUpInside)
        view.setMarkedText("Git Push", selectedRange: NSRange(location: 8, length: 0))
        view.unmarkText()
        #expect(bytes(bench) == sent + sent && row.control == .off)
    }

    /// Esc and Tab press when the finger lifts; an arrow when it lands, and goes on pressing
    /// until it lifts, wherever it lifts. Each is let go after its press, which a program that
    /// asked for releases hears.
    @Test func theRowsKeysSendTheirKeysAndAnArrowRepeatsWhileAFingerRests() throws {
        let bench = try bench(), view = bench.view, row = try #require(view.row)
        try #require(row.keys[.escape]).sendActions(for: .touchUpInside)
        try #require(row.keys[.tab]).sendActions(for: .touchUpInside)
        #expect(bytes(bench) == [0x1B, 0x09] && !view.repeats.isHeld)
        #expect(bench.link.keys.map(\.action) == [.press, .release, .press, .release])
        for (key, sent) in [(RowKey.left, "D"), (.down, "B"), (.up, "A"), (.right, "C")] {
            let cap = try #require(row.keys[key]), before = bytes(bench).count
            cap.sendActions(for: .touchDown)
            #expect(Array(bytes(bench).dropFirst(before)) == Array("\u{1b}[\(sent)".utf8) && view.repeats.isHeld)
            cap.sendActions(for: key == .up ? .touchUpOutside : key == .down ? .touchCancel : .touchUpInside)
            #expect(!view.repeats.isHeld)
            #expect(Array(bytes(bench).dropFirst(before)) == Array("\u{1b}[\(sent)".utf8) && bench.link.keys.last == KeyInput(key: key.key ?? .unidentified, action: .release), "its release is told and types nothing")
        }
        #expect(row.keys.count == 7 && row.enableInputClicksWhenVisible)
    }

    @Test func theRowIsOverTheKeyboard() throws {
        let view = try bench().view
        #expect(view.inputAccessoryView === view.row && view.row != nil)
    }

    /// Nine keys, each as tall as a finger needs: as wide too where the phone is wide enough,
    /// and sharing its width evenly where it is not.
    @Test(arguments: [(375.0, 375.0 / 9), (402.0, 44.0), (874.0, 44.0)]) func theRowsKeysAreFingerSized(width: Double, each: Double) throws {
        let row = KeyRow(type: try TouchType(directory: TouchTests.fonts))
        row.frame = CGRect(x: 0, y: 0, width: width, height: Look.touchTarget)
        row.layoutIfNeeded()
        let caps: [UIView] = RowKey.allCases.compactMap { row.keys[$0] } + [row.paste, row.hide]
        #expect(caps.count == 9 && caps.allSatisfy { abs(Double($0.frame.width) - each) < 0.01 }, "\(caps.map(\.frame.width))")
        #expect(caps.allSatisfy { abs(Double($0.frame.height) - Look.touchTarget) < 0.01 }, "\(caps.map(\.frame.height))")
        let places = caps.map { $0.convert($0.bounds, to: row) }
        #expect(zip(places, places.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 0.01 } && (places.last?.maxX ?? 0) <= width + 0.01)
    }

    /// What an input method composes is drawn and never sent; what it commits is sent once,
    /// whether it inserts the commit or unmarks what it composed.
    @Test func composedTextIsSentOnceWhenItIsCommitted() throws {
        let bench = try bench(), view = bench.view
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
        view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0))
        #expect(bytes(bench).isEmpty && view.markedTextRange != nil && view.composition.marked == "にほ")
        #expect(view.markedTextRange.flatMap(view.text(in:)) == "にほ")
        view.deleteBackward()
        #expect(bytes(bench).isEmpty && view.composition.marked == "に", "delete edits what is composed, and sends nothing")
        view.insertText("日本")
        #expect(bytes(bench) == Array("日本".utf8) && view.markedTextRange == nil)
        view.unmarkText()
        #expect(bytes(bench) == Array("日本".utf8), "nothing composed: unmarking sends nothing")
        view.setMarkedText("abc", selectedRange: NSRange(location: 3, length: 0))
        view.unmarkText()
        view.unmarkText()
        #expect(bytes(bench) == Array("日本abc".utf8) && view.markedTextRange == nil)
        view.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0))
        view.setMarkedText(nil, selectedRange: NSRange(location: 0, length: 0))
        #expect(bytes(bench) == Array("日本abc".utf8) && view.markedTextRange == nil, "a composition given up sends nothing")
    }

    /// A key of a keyboard with keys goes one way: a chord, an arrow and Return to the encoder
    /// with their modifiers, and again while held; a character to the text system, which inserts
    /// it; ⌘ to the app. Its release follows only a press the terminal took.
    @Test func aKeyOfAKeyboardWithKeysTypesOnce() throws {
        let bench = try bench(), view = bench.view
        #expect(view.keyDown(HardwareKeyEvent(usage: 0x06, modifierFlags: Self.control, characters: "\u{3}", unmodified: "c")))
        #expect(bytes(bench) == [0x03] && view.repeats.isHeld)
        #expect(view.keyUp(usage: 0x06) && !view.repeats.isHeld)
        #expect(bytes(bench) == [0x03] && bench.link.keys.last?.action == .release, "its release is told and types nothing")
        #expect(!view.keyDown(HardwareKeyEvent(usage: 0x04, characters: "a", unmodified: "a")) && !view.keyUp(usage: 0x04))
        #expect(!view.keyDown(HardwareKeyEvent(usage: 0x19, modifierFlags: Self.command, characters: "v", unmodified: "v")))
        #expect(bytes(bench) == [0x03], "a character and a command are not the encoder's: nothing typed twice")
        #expect(view.keyDown(HardwareKeyEvent(usage: 0x52, characters: "UIKeyInputUpArrow", unmodified: "UIKeyInputUpArrow")))
        #expect(view.keyDown(HardwareKeyEvent(usage: 0x28, characters: "\r", unmodified: "\r")))
        #expect(bytes(bench) == [0x03] + Array("\u{1b}[A\r".utf8) && view.repeats.isHeld)
        #expect(view.keyUp(usage: 0x52) && view.repeats.isHeld, "the last key down is the one repeating")
        #expect(view.keyUp(usage: 0x28) && !view.repeats.isHeld)
        #expect(view.keyDown(HardwareKeyEvent(usage: 0xE0, modifierFlags: Self.control)) && !view.repeats.isHeld, "a modifier alone repeats nothing")
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
        #expect(!view.keyDown(HardwareKeyEvent(usage: 0x28, characters: "\r", unmodified: "\r")), "while text is composed Return is the input method's")
    }

    /// A modifier pressed alone types nothing, so it leaves the history where a finger put it,
    /// as on the Mac; a key that types returns the view to the last line.
    @Test func aModifierAloneLeavesTheHistoryWhereAFingerPutIt() throws {
        let bench = try bench(), view = bench.view
        bench.link.output((1 ... 100).map { "line \($0)" }.joined(separator: "\r\n"))
        let line = Double(view.metrics.height) / view.metrics.scale
        view.finger.contentOffset.y -= 10.5 * line
        view.input.sync {}
        view.refresh()
        let held = view.visibleText
        try #require(held.contains("line 80") && !held.contains("line 100"), "the view was given nothing to draw on, or the history did not scroll")
        #expect(view.keyDown(HardwareKeyEvent(usage: 0xE1, modifierFlags: Self.shift)) && view.keyUp(usage: 0xE1))
        view.input.sync {}
        view.refresh()
        #expect(view.visibleText == held && bench.link.keys.map(\.action) == [.press, .release])
        #expect(view.keyDown(HardwareKeyEvent(usage: 0x52, characters: "UIKeyInputUpArrow", unmodified: "UIKeyInputUpArrow")) && view.keyUp(usage: 0x52))
        view.input.sync {}
        view.refresh()
        #expect(view.visibleText.contains("line 100"))
    }

    /// A paste goes through the screen's encoder: as it is where it cannot run, bracketed where
    /// the program asked, and asked of the person first where it could run in one that did not.
    @Test func aPasteThatWouldRunIsAskedFirstAndSentOnlyIfConfirmed() async throws {
        let bench = try bench(), view = bench.view
        let (asked, tell) = AsyncStream.makeStream(of: PasteQuestion.self)
        var answers: [@MainActor (Bool) -> Void] = [], questions = asked.makeAsyncIterator()
        view.confirmPaste = { question, answer in
            answers.append(answer)
            tell.yield(question)
        }
        view.paste(text: "echo hi")
        #expect(bytes(bench) == Array("echo hi".utf8))
        view.paste(text: "")
        view.paste(text: "cd /\nls\n")
        #expect(await questions.next() == PasteQuestion(lines: 2))
        #expect(bytes(bench) == Array("echo hi".utf8), "nothing is sent while the person is asked")
        answers.removeFirst()(false)
        #expect(bytes(bench) == Array("echo hi".utf8))
        view.paste(text: "make\n")
        #expect(await questions.next() == PasteQuestion(lines: 1))
        answers.removeFirst()(true)
        #expect(bytes(bench) == Array("echo himake\r".utf8))
        bench.link.output("\u{1b}[?2004h")
        view.paste(text: "cd /\nls\n")
        #expect(bytes(bench) == Array("echo himake\r\u{1b}[200~cd /\nls\n\u{1b}[201~".utf8))
        #expect(answers.isEmpty, "a program that asked for pastes is asked nothing")
    }

    /// A session that ended takes no keys: nothing is sent, and the view will not hold them.
    @Test func anEndedSessionTakesNoKeys() throws {
        let bench = try bench(), view = bench.view
        var keys: [Bool] = []
        view.onKeys = { keys.append($0) }
        #expect(view.canBecomeFirstResponder)
        view.inert = true
        view.insertText("ls")
        view.deleteBackward()
        view.paste(text: "ls")
        try #require(view.row?.keys[.escape]).sendActions(for: .touchUpInside)
        #expect(bytes(bench).isEmpty && !view.canBecomeFirstResponder && keys.isEmpty)
        view.inert = false
        view.detach()
        #expect(!view.canBecomeFirstResponder && !view.repeats.isHeld)
    }

    /// A long press's word is selected and copied as the screen formats it; a tap lets a
    /// selection go, and only with none does it reach the screen as the person asking to type.
    @Test func aSelectionIsCopiedAndATapLetsItGo() throws {
        let bench = try bench(), view = bench.view
        var taps = 0
        view.onTap = { taps += 1 }
        bench.link.output("make harbor")
        #expect(!view.canPerformAction(#selector(UIResponder.copy(_:)), withSender: nil))
        #expect(bench.link.screen.select(.word(at: CellPoint(x: 6, y: 0))))
        #expect(view.canPerformAction(#selector(UIResponder.copy(_:)), withSender: nil))
        let board = UIPasteboard.withUniqueName()
        view.pasteboard = board
        #expect(!view.canPerformAction(#selector(UIResponder.paste(_:)), withSender: nil), "nothing to paste")
        view.copy(nil)
        #expect(board.string == "harbor" && !bench.link.screen.hasSelection)
        #expect(view.canPerformAction(#selector(UIResponder.paste(_:)), withSender: nil))
        view.paste(nil)
        #expect(bytes(bench) == Array("harbor".utf8), "Paste from the menu pastes the pasteboard's text")
        try #require(view.row).paste.sendActions(for: .touchUpInside)
        #expect(bytes(bench) == Array("harborharbor".utf8), "and so does the row's Paste")
        #expect(bench.link.screen.select(.word(at: CellPoint(x: 0, y: 0))))
        view.perform(NSSelectorFromString("tapped"))
        #expect(taps == 0 && !bench.link.screen.hasSelection)
        view.perform(NSSelectorFromString("tapped"))
        #expect(taps == 1)
        #expect(!view.canPerformAction(#selector(UIResponder.selectAll(_:)), withSender: nil))
    }

    @Test func aSheetThatAsksAnswersOnce() throws {
        var answers: [Bool] = []
        let type = try TouchType(directory: TouchTests.fonts)
        let sheet = AskSheet("Paste 2 lines?", detail: PasteQuestion.detail, action: PasteQuestion.action, type: type) { answers.append($0) }
        sheet.loadViewIfNeeded()
        #expect(sheet.text == ["Paste 2 lines?", PasteQuestion.detail, "Paste", "Cancel"])
        sheet.confirm.sendActions(for: .touchUpInside)
        sheet.cancel.sendActions(for: .touchUpInside)
        sheet.viewDidDisappear(false)
        #expect(answers == [true])
        let swiped = AskSheet("Paste this line?", detail: PasteQuestion.detail, action: PasteQuestion.action, type: type) { answers.append($0) }
        swiped.loadViewIfNeeded()
        swiped.viewDidDisappear(false)
        #expect(answers == [true, false])
    }

    @Test func aSheetSaysWhenItHasGone() throws {
        var gone = 0
        let type = try TouchType(directory: TouchTests.fonts)
        let sheets: [any PartingSheet] = [AskSheet("Paste 2 lines?", detail: PasteQuestion.detail, action: PasteQuestion.action, type: type) { _ in }, PickerSheet(title: "dock", type: type)]
        for sheet in sheets {
            sheet.onGone = { gone += 1 }
            sheet.loadViewIfNeeded()
            sheet.viewDidDisappear(false)
        }
        #expect(gone == 2)
    }
}
