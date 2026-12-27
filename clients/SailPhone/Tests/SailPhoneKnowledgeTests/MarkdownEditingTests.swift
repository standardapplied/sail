import Foundation
import SailDesign
import SailPanels
@testable import SailPhoneKnowledge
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
}
