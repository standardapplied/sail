import Foundation
import SailAPI
import SailDesign
import SailPanels
@testable import SailPhoneKnowledge
import SwiftUI
import Testing
import UIKit

/// The phone's rich editor over its real text view: a file opens byte for byte and is untouched until typed in; an act edits only
/// its marks and undoes as one step to the file's exact bytes; a change of mode keeps the words and the steps; the paint hides marks
/// in rich text and shows them in Markdown text; the choice of mode is kept per person.
@MainActor
@Suite struct MarkdownEditingTests {
    private static let file = "# Pricing\r\n\r\nWhat we **charge**.\r\n\r\n- Team\r\n- [ ] Call Ada\r\n\r\n| a | b |\r\n|---|---|\r\n| 1 | 2 |"

    private func opened(_ text: String = file, mode: MarkdownMode = .rich) async -> (MarkdownEditing, () -> Int) {
        let editing = MarkdownEditing(mode: mode)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.addSubview(editing.view)
        editing.view.frame = window.bounds
        window.makeKeyAndVisible()
        var touched = 0
        editing.touched = { touched += 1 }
        await editing.open(text, dress: MarkdownDress(look: .light, traits: UITraitCollection(userInterfaceStyle: .light)))
        editing.view.becomeFirstResponder()
        return (editing, { touched })
    }

    private func at(_ words: String, in editing: MarkdownEditing, plus: Int = 0) -> NSRange {
        let found = (editing.text as NSString).range(of: words)
        return NSRange(location: found.location + plus, length: 0)
    }

    /// One turn of the main run loop, which closes the text view's step as a real event's end does.
    private func turn() {
        RunLoop.main.run(until: Date())
    }

    @Test func aFileOpensByteForByteAndUntouched() async {
        let (editing, touched) = await opened()
        #expect(editing.text == Self.file)
        #expect(touched() == 0 && !editing.canUndo)
    }

    @Test func boldUndoesToTheFilesExactBytes() async {
        let (editing, touched) = await opened()
        editing.view.selectedRange = at("Team", in: editing, plus: 1)
        editing.perform(.bold)
        #expect(editing.text == Self.file.replacingOccurrences(of: "- Team", with: "- **Team**"))
        #expect(touched() > 0 && editing.state.bold)
        turn()
        editing.undo()
        #expect(editing.text == Self.file)
    }

    @Test func aChangeOfModeKeepsTheWordsAndTheirSteps() async {
        let (editing, _) = await opened()
        editing.view.selectedRange = at("Call", in: editing)
        editing.perform(.checklist)
        let changed = editing.text
        #expect(changed.contains("\r\nCall Ada") && !changed.contains("[ ]"))
        turn()
        await editing.show(.text)
        #expect(editing.mode == .text && editing.text == changed)
        editing.undo()
        #expect(editing.text == Self.file)
        await editing.show(.rich)
        editing.redo()
        #expect(editing.text == changed)
    }

    @Test func returnInAListGoesOnInTheFilesMarkerAndLineBreak() async {
        let (editing, _) = await opened()
        let end = at("Team", in: editing, plus: 4)
        editing.view.selectedRange = end
        let typed = editing.view.delegate?.textView?(editing.view, shouldChangeTextIn: end, replacementText: "\n")
        #expect(typed == false)
        #expect(editing.text == Self.file.replacingOccurrences(of: "- Team\r\n", with: "- Team\r\n- \r\n"))
    }

    @Test func richTextHidesTheMarksAndMarkdownTextShowsThem() async {
        let (editing, _) = await opened()
        let storage = editing.view.textStorage
        let hash = at("# Pricing", in: editing).location
        let star = at("**charge", in: editing).location
        let table = at("| a |", in: editing).location
        #expect(storage.attribute(MarkdownKey.hidden, at: hash, effectiveRange: nil) != nil)
        #expect(storage.attribute(MarkdownKey.hidden, at: star, effectiveRange: nil) != nil)
        #expect(storage.attribute(MarkdownKey.hidden, at: table, effectiveRange: nil) == nil, "a table is drawn as its text")
        await editing.show(.text)
        #expect(storage.attribute(MarkdownKey.hidden, at: hash, effectiveRange: nil) == nil)
        #expect(storage.attribute(MarkdownKey.hidden, at: star, effectiveRange: nil) == nil)
    }

    @Test func typingMarksTheDraftAndRepaintsTheBlockTyped() async {
        let (editing, touched) = await opened()
        let caret = at("charge", in: editing, plus: 6)
        editing.view.selectedRange = caret
        editing.view.insertText("d")
        #expect(editing.text == Self.file.replacingOccurrences(of: "**charge**", with: "**charged**"))
        #expect(touched() == 1)
        #expect(editing.view.textStorage.attribute(MarkdownKey.hidden, at: caret.location + 1, effectiveRange: nil) != nil, "the closing marks stay hidden")
    }

    @Test func theModeIsKeptPerPerson() throws {
        let defaults = try #require(UserDefaults(suiteName: "markdown.mode.\(UUID().uuidString)"))
        #expect(EditorModeMemory.mode(for: "fde_1", in: defaults) == .rich)
        EditorModeMemory.remember(.text, for: "fde_1", in: defaults)
        #expect(EditorModeMemory.mode(for: "fde_1", in: defaults) == .text)
        #expect(EditorModeMemory.mode(for: "fde_2", in: defaults) == .rich)
    }

    @Test func backspaceAfterAHiddenMarkNeverCutsIt() async {
        let (editing, _) = await opened("a **bold** b")
        editing.view.selectedRange = NSRange(location: 10, length: 0)
        editing.view.deleteBackward()
        #expect(editing.text == "a **bol** b")
        editing.view.selectedRange = NSRange(location: 2, length: 0)
        editing.view.deleteBackward()
        #expect(editing.text == "a**bol** b")
    }

    @Test func pastedLinesAndADeletedSelectionKeepEveryMark() async {
        let (editing, _) = await opened("x **bold** y")
        editing.view.selectedRange = NSRange(location: 6, length: 5)
        editing.view.type("Z\nnew")
        #expect(editing.text == "x **boZ**\n**new**y")
    }

    /// Typing the editor makes (Return in a list, words on a blank line, Backspace lowering a heading) mixed with acts: undone step by
    /// step back to the file's exact bytes. The text view's own typing keeps its own steps, which only a keyboard registers (a test's
    /// `insertText` registers none), so it is not in this walk.
    @Test func undoWalksBackThroughTypingAndActsToTheFilesBytes() async {
        let (editing, _) = await opened()
        editing.view.selectedRange = at("Team", in: editing, plus: 4)
        editing.view.type("\n")
        turn()
        editing.view.selectedRange = at("Call", in: editing)
        editing.perform(.italic)
        turn()
        editing.view.selectedRange = at("Pricing", in: editing)
        editing.view.deleteBackward()
        turn()
        let blank = (editing.text as NSString).range(of: "\r\n\r\n").location + 2
        editing.view.selectedRange = NSRange(location: blank, length: 0)
        editing.view.type("x")
        turn()
        #expect(editing.text.hasPrefix("Pricing") && editing.text.contains("*Call*"))
        while editing.view.history.canUndo {
            editing.undo()
            turn()
        }
        #expect(editing.text == Self.file)
        while editing.view.history.canRedo {
            editing.redo()
            turn()
        }
        #expect(editing.text.hasPrefix("Pricing") && editing.text.contains("*Call*"))
    }

    @Test func typingAfterABoldRunGoesOnInIt() async {
        let (editing, _) = await opened("**bold** x")
        editing.view.selectedRange = NSRange(location: 8, length: 0)
        #expect(editing.view.selectedRange == NSRange(location: 6, length: 0) && editing.state.bold)
        editing.view.insertText("er")
        #expect(editing.text == "**bolder** x")
    }

    @Test func aFileOpenedAgainHoldsItsNewWordsAndNoOldSteps() async {
        let (editing, _) = await opened("old words")
        editing.view.selectedRange = NSRange(location: 3, length: 0)
        editing.view.insertText("!")
        turn()
        await editing.open("their words", dress: MarkdownDress(look: .light, traits: UITraitCollection(userInterfaceStyle: .light)))
        #expect(editing.text == "their words" && !editing.canUndo)
    }

    @Test func aSaveWaitsForTheEditorToOpen() {
        let editing = MarkdownEditing(mode: .rich)
        #expect(!KnowledgeEditScreen.sends(editing) && KnowledgeEditScreen.sends(nil))
    }

    @Test func voiceOverReadsNoHiddenMark() async {
        let (editing, _) = await opened("# Head\n\n**bold** [l](u)")
        #expect(editing.view.accessibilityValue == "Head\n\nbold l")
    }

    @Test func boldWaitsForWordsAndPutsInNoEmptyMarks() async {
        let (editing, _) = await opened("a ")
        editing.view.selectedRange = NSRange(location: 2, length: 0)
        editing.perform(.bold)
        #expect(editing.text == "a " && editing.state.bold)
        editing.view.type("x")
        #expect(editing.text == "a **x**")
        editing.view.type(" ")
        #expect(editing.text == "a **x** " && !editing.state.bold)
        editing.perform(.bold)
        editing.perform(.bold)
        #expect(editing.text == "a **x** ", "on and off again with nothing typed puts nothing in")
    }

    @Test func aCopyIsTheWordsShownAndACutTakesThemSafely() async {
        let (editing, _) = await opened("a **bold** b")
        editing.view.selectedRange = NSRange(location: 4, length: 5)
        #expect(editing.view.copied(editing.view.selectedRange) == "bold")
        await editing.show(.text)
        #expect(editing.view.copied(NSRange(location: 4, length: 5)) == "bold*")
    }

    @Test func anEditTheEditorDidNotAnswerIsHeldToTheRule() async {
        let (editing, _) = await opened("a *em* b")
        editing.view.textStorage.replaceCharacters(in: NSRange(location: 3, length: 0), with: " ")
        editing.view.delegate?.textViewDidChange?(editing.view)
        #expect(editing.text == "a  *em* b")
    }

    @Test func theEditorIsLetGoWhenItsPageGoes() async {
        weak var gone: MarkdownEditing?
        do {
            let editing = MarkdownEditing(mode: .rich)
            gone = editing
            let host = MarkdownEditorHost(editing: editing, bar: UIHostingController(rootView: AnyView(MarkdownBarStack(editing: editing))))
            host.teardown()
        }
        turn()
        #expect(gone == nil)
    }

    @Test func anEmptyAnswerIsNoStepOfTheUndo() async {
        let (editing, _) = await opened("ab")
        editing.view.selectedRange = NSRange(location: 0, length: 0)
        editing.view.deleteBackward()
        turn()
        #expect(!editing.canUndo && editing.text == "ab")
    }

    /// The bytes rule through every editor (WIRE.md 4zw, AA6): a file read exactly opens as it was stored (a final line break, none, CRLF,
    /// an empty file), a save of it untouched writes nothing, and a word typed at the end of its first line changes that line alone in
    /// what the save sends. It fails where an editor rewrites a byte the person did not touch.
    @Test(arguments: ["# Sales Decisions\n\n- Offer annual billing on Team.\n", "Team\r\n- b\r\n", "Team\n- b", ""])
    func everyEditorSavesOnlyTheBytesThePersonTouched(stored: String) async {
        let expected = stored.isEmpty ? "s" : stored.replacingOccurrences(of: "Team", with: "Teams")
        let first = (stored as NSString).range(of: "Team")
        let caret = NSRange(location: first.location == NSNotFound ? 0 : first.location + first.length, length: 0)
        for mode in [MarkdownMode.rich, .text] {
            let (editing, touched) = await opened(stored, mode: mode)
            #expect(editing.text == stored && touched() == 0, "\(mode) opens the bytes as stored")
            #expect(saved(stored, editor: editing.text) == nil, "\(mode) untouched saves nothing")
            editing.view.selectedRange = caret
            editing.view.insertText("s")
            #expect(saved(stored, editor: editing.text) == expected, "\(mode) changes the typed line alone")
        }
        let plain = PlainTextEditing()
        var told = 0
        plain.touched = { told += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.addSubview(plain.view)
        plain.view.frame = window.bounds
        plain.open(stored, look: .light, traits: UITraitCollection(userInterfaceStyle: .light))
        #expect(plain.text == stored && told == 0, "the plain editor opens the bytes as stored")
        #expect(saved(stored, editor: plain.text) == nil)
        plain.view.selectedRange = caret
        plain.view.insertText("s")
        #expect(saved(stored, editor: plain.text) == expected && told == 1, "the plain editor changes the typed line alone")
    }

    /// The plain editor changes no word unasked: smart quotes, dashes and insert-delete, autocorrection, spell check and capitals are off.
    @Test func thePlainEditorChangesNoWordUnasked() {
        let view = PlainTextEditing().view
        #expect(view.smartQuotesType == .no && view.smartDashesType == .no && view.smartInsertDeleteType == .no)
        #expect(view.autocorrectionType == .no && view.spellCheckingType == .no && view.autocapitalizationType == .none)
    }

    /// What a draft of `stored` sends with the editor's words in it, nil for nothing.
    private func saved(_ stored: String, editor words: String) -> String? {
        var draft = KnowledgeDraft(scope: .company, path: "a.md", file: "knw_a", revision: 1, content: stored)
        draft.touch()
        draft.text = words
        return draft.save()?.content
    }

    @Test func theEditorReadsItsFileExactly() {
        #expect(KnowledgeEditScreen.reading("knw_a").request.path == "/v1/knowledge/knw_a?raw=true")
    }
}

