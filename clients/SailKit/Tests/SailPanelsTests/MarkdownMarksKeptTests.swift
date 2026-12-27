import Foundation
import SailAPI
@testable import SailPanels
import Testing

/// The rule the rich editor serves, held at every edit the text view makes (review of 26 Dec): no edit ever touches part of a mark.
/// A deletion that reaches one mark of a pair keeps it, unless its partner goes too; a run whose words all go goes whole; Backspace
/// at a line's visible start joins it to the line before and leaves its marks alone. Each test gives the exact text and the exact
/// text after.
@Suite struct MarkdownMarksKeptTests {
    private func after(_ text: String, _ make: (MarkdownEditor) -> MarkdownChange?) -> String? {
        make(MarkdownEditor(text: text as NSString))?.applied(to: text)
    }

    private func caret(_ at: Int) -> NSRange {
        NSRange(location: at, length: 0)
    }

    // MARK: 1. Marks are never cut

    @Test func backspaceAtALinesVisibleStartLeavesItsOpeningMark() {
        #expect(after("**bold** x") { $0.backspace(caret(2)) } == "**bold** x")
        #expect(after("`c` x") { $0.backspace(caret(1)) } == "`c` x")
        #expect(after("\\*a") { $0.backspace(caret(1)) } == "\\*a")
    }

    @Test func backspaceAtALinesVisibleStartJoinsItToTheLineBefore() {
        #expect(after("one\n**bold** x") { $0.backspace(caret(6)) } == "one**bold** x")
    }

    @Test func forwardDeleteOfAHiddenMarkTakesTheNextLetterAfterIt() {
        #expect(after("a **bold** x") { $0.replace(NSRange(location: 8, length: 1), with: "", selection: caret(8)) } == "a **bold**x")
        #expect(after("[ab](u) x") { $0.replace(NSRange(location: 3, length: 1), with: "", selection: caret(3)) } == "[ab](u)x")
    }

    @Test func aSelectionIntoAClosingMarkKeepsTheMark() {
        #expect(after("**bold** x") { $0.replace(NSRange(location: 4, length: 3), with: "", selection: NSRange(location: 4, length: 3)) } == "**bo** x")
        #expect(after("**bold** x") { $0.replace(NSRange(location: 4, length: 3), with: "X", selection: NSRange(location: 4, length: 3)) } == "**boX** x")
    }

    @Test func deletingEveryWordOfARunTakesItWhole() {
        #expect(after("**bold** x") { $0.replace(NSRange(location: 2, length: 4), with: "", selection: NSRange(location: 2, length: 4)) } == " x")
        #expect(after("**bold** x") { $0.replace(NSRange(location: 0, length: 7), with: "", selection: NSRange(location: 0, length: 7)) } == " x")
        #expect(after("a `c` b") { $0.replace(NSRange(location: 3, length: 1), with: "", selection: NSRange(location: 3, length: 1)) } == "a  b")
    }

    @Test func plainTypingIsAnsweredAsItsOwnEdit() throws {
        let editor = MarkdownEditor(text: "plain words" as NSString)
        let change = editor.replace(caret(5), with: "x", selection: caret(5))
        #expect(change.isPlain(caret(5), "x"))
    }

    // MARK: 3. A link's address

    @Test func changingAnAngledAddressReplacesTheWholeDestination() {
        #expect(after("[x](<a b>) y") { $0.link("c d", caret(1)) } == "[x](<c d>) y")
        #expect(after("[x](<a b>) y") { $0.link("c", caret(1)) } == "[x](c) y")
    }

    // MARK: 4. Escapes

    @Test func theCaretNeverRestsBetweenAnEscapeAndItsCharacter() {
        let editor = MarkdownEditor(text: "\\*a\n" as NSString)
        #expect(editor.snap(caret(1), from: caret(0)) == caret(2))
        #expect(editor.snap(caret(1), from: caret(3)) == caret(0))
        #expect(after("\\*a* b*") { $0.replace(caret(1), with: "x", selection: caret(1)) } == "x\\*a* b*")
    }

    @Test func backspaceAfterAnEscapedCharacterTakesTheEscape() {
        #expect(after("\\*a") { $0.backspace(caret(2)) } == "a")
    }

    // MARK: 5. Opaque inline runs

    @Test func autolinksHTMLAndImagesHideNothing() {
        for text in ["x <https://a/*b*> y", "a <span title=\"*x*\">", "![*alt*](a_b_.png)"] {
            let source = text as NSString
            let marks = MarkdownOutline(source).marks(line: 0, in: source)
            #expect(marks.spans.isEmpty && marks.hidden.isEmpty, "\(text): \(marks.spans)")
        }
        let after = "a <x@y.z> *a*" as NSString
        #expect(MarkdownOutline(after).marks(line: 0, in: after).spans.map(\.kind) == [.emphasis])
    }

    // MARK: 6. Intraword emphasis

    @Test func wrappingInsideAWordUsesStarsWhereTheFileUsesUnderscores() {
        let text = "Use __this__ and foobarbaz.\n"
        let source = text as NSString
        #expect(after(text) { $0.toggle(.bold, source.range(of: "bar")) } == "Use __this__ and foo**bar**baz.\n")
        #expect(after(text) { $0.toggle(.bold, source.range(of: "and")) } == "Use __this__ __and__ foobarbaz.\n")
    }

    // MARK: 7. Code across lines

    @Test func codeAcrossLinesIsRefusedWhereALineIsNotPlainWords() {
        #expect(after("> a\n> b\n") { $0.toggle(.code, NSRange(location: 2, length: 5)) } == nil)
        #expect(after("- a\n- b\n") { $0.toggle(.code, NSRange(location: 2, length: 5)) } == nil)
        #expect(after("```\na\nb\n```\n") { $0.toggle(.code, NSRange(location: 4, length: 3)) } == nil)
    }

    @Test func codeAcrossLinesUsesTheFilesFenceLongerThanAnyInside() {
        #expect(after("a ```b\nc\n") { $0.toggle(.code, NSRange(location: 0, length: 8)) } == "````\na ```b\nc\n````\n")
        let tilde = "~~~\nx\n~~~\n\none\ntwo\n"
        #expect(after(tilde) { $0.toggle(.code, (tilde as NSString).range(of: "one\ntwo")) } == "~~~\nx\n~~~\n\n~~~\none\ntwo\n~~~\n")
    }

    // MARK: 8. Lowering a heading keeps the next block apart

    @Test func aHeadingLoweredToWordsKeepsTheLineAfterItApart() {
        #expect(after("# Foo\n---\n") { $0.style(.body, caret(3)) } == "Foo\n\n---\n")
        #expect(after("# Foo\nbar\n") { $0.style(.body, caret(3)) } == "Foo\n\nbar\n")
        #expect(after("# Foo\n\nbar\n") { $0.style(.body, caret(3)) } == "Foo\n\nbar\n")
        #expect(after("# Foo\nbar") { $0.backspace(caret(2)) } == "Foo\n\nbar")
        #expect(after("Two\nlines\n===\nnext\n") { $0.style(.body, caret(1)) } == "Two\nlines\n\nnext\n")
    }

    @Test func aTwoLineSetextHeadingIsNotMadeASubheading() {
        #expect(after("Two\nlines\n===\n") { $0.style(.subheading, caret(1)) } == nil)
    }

    // MARK: 9. Return copies the line's own lead

    @Test func returnInAQuoteOrAListCopiesTheLinesOwnLead() {
        #expect(after("> > deep") { $0.returnKey(caret(8)) } == "> > deep\n> > ")
        #expect(after("> - a") { $0.returnKey(caret(5)) } == "> - a\n> - ")
        #expect(after("-   a") { $0.returnKey(caret(5)) } == "-   a\n-   ")
        #expect(after("- a\r- b") { $0.returnKey(caret(7)) } == "- a\r- b\r- ")
    }

    // MARK: 10. A numbered task keeps its box

    @Test func aNumberedTaskMadeAChecklistKeepsItsTick() {
        #expect(after("1. [x] done\n") { $0.list(.checklist, caret(8)) } == "- [x] done\n")
        #expect(after("1. [x] done\n") { $0.list(.bullets, caret(8)) } == "- done\n")
    }

    // MARK: 11. A reference link's address

    @Test func aReferenceLinksAddressIsReadFromItsDefinitionAndNotEditable() throws {
        let text = "See [the terms][t] and [Ada][].\n\n[t]: https://terms.example\n[ada]: <https://ada.example>\n"
        let editor = MarkdownEditor(text: text as NSString)
        let terms = try #require(editor.link(at: caret(8)))
        #expect(terms.text == "the terms" && terms.address == "https://terms.example" && !terms.editable)
        let ada = try #require(editor.link(at: caret(25)))
        #expect(ada.address == "https://ada.example" && !ada.editable)
        let inline = try #require(MarkdownEditor(text: "[a](b)" as NSString).link(at: caret(1)))
        #expect(inline.editable && inline.address == "b")
    }

    // MARK: 12. Backspace on a list item's next line

    @Test func backspaceAtAContinuationLinesStartJoinsItToTheItem() {
        #expect(after("- a\n  b\n") { $0.backspace(caret(6)) } == "- ab\n")
    }

    // MARK: 16. The period shortcut

    @Test func aDoubleSpaceStaysTwoSpaces() {
        #expect(after("word \n") { $0.replace(NSRange(location: 4, length: 1), with: ". ", selection: caret(5)) } == "word  \n")
    }

    // MARK: 17. Work in proportion to the edit

    @Test func anUnclosedFrontMatterIsNotReadFromTheTopAtEveryKey() {
        let text = "---\n" + String(repeating: "words\n\n", count: 4000) as NSString
        var outline = MarkdownOutline(text)
        let at = text.length / 2
        let edited = text.replacingCharacters(in: NSRange(location: at, length: 0), with: "x") as NSString
        outline.edited(edited, replaced: NSRange(location: at, length: 0), length: 1)
        #expect(outline.lastRead <= 8)
        #expect(outline == MarkdownOutline(edited))
    }

    @Test func aHugeLineIsWordsWithNoRunsRead() {
        let line = String(repeating: "word **strong** ", count: 2000) as NSString
        let marks = MarkdownOutline(line).marks(line: 0, in: line)
        #expect(line.length > MarkdownInline.longest && marks.spans.isEmpty && marks.hidden.isEmpty)
    }

    @Test func theStateOfAHugeSelectionReadsItsEndsAlone() {
        let text = String(repeating: "- item\n", count: 5000) as NSString
        let editor = MarkdownEditor(text: text)
        #expect(editor.state(NSRange(location: 0, length: text.length - 1)).bullets)
        #expect(MarkdownEditor.stateLines == 200)
    }

    // MARK: 19. Typing after bold goes on in bold

    @Test func theCaretAfterABoldRunTypesInIt() {
        let editor = MarkdownEditor(text: "**bold** x" as NSString)
        #expect(editor.snap(caret(8), from: caret(10)) == caret(6))
        #expect(editor.snap(caret(8), from: caret(6)) == caret(8))
        #expect(editor.state(caret(6)).bold)
        let exit = editor.toggle(.bold, caret(6))
        #expect(exit?.edits == [] && exit?.selection == caret(8))
    }

    // MARK: Nits

    @Test func editsOfAChangeSortStablyByPlace() {
        let change = MarkdownChange(edits: [MarkdownEdit(range: caret(2), text: "b"), MarkdownEdit(range: caret(2), text: "a")], selection: caret(0))
        #expect(change.edits.map(\.text) == ["b", "a"])
    }

    @Test func aLoneCRFileBreaksWithCR() {
        #expect(MarkdownEditor(text: "a\rb" as NSString).lineBreak == "\r")
    }
}

/// What a knowledge draft does around a save (review of 26 Dec): words typed while a save is on its way stay unsaved and are sent
/// next; what counts as unchanged is the same bytes, never text that only looks the same.
@Suite struct KnowledgeDraftSaveTests {
    private let file = KnowledgeFile(
        id: "knw_a", scope: .known(.company), path: "a.md", sizeBytes: 7, lineCount: 1, revision: 2, protected: false,
        createdBy: "fde_1", createdAt: .distantPast, updatedBy: "fde_1", updatedByName: "Bob", updatedAt: .distantPast
    )

    @Test func wordsTypedWhileASaveIsOnItsWayStayUnsavedAndAreSentNext() {
        var draft = KnowledgeDraft(scope: .company, path: "a.md", file: "knw_a", revision: 1, content: "one", sizeBytes: 3)
        draft.text = "one two"
        #expect(draft.save() == .whole(content: "one two", over: 1))
        draft.text = "one two three"
        draft.saved(file)
        #expect(draft.changed && draft.original == "one two" && draft.revision == 2)
        #expect(draft.save() == .whole(content: "one two three", over: 2))
    }

    @Test func aTouchWhileSavingKeepsTheDraftChanged() {
        var draft = KnowledgeDraft(scope: .company, path: "a.md", file: "knw_a", revision: 1, content: "one", sizeBytes: 3)
        draft.text = "one two"
        _ = draft.save()
        draft.touch()
        draft.saved(file)
        #expect(draft.changed)
    }

    @Test func wordsThatOnlyLookTheSameAreAChange() {
        let composed = "caf\u{E9}", decomposed = "cafe\u{301}"
        var draft = KnowledgeDraft(scope: .company, path: "a.md", file: "knw_a", revision: 1, content: composed, sizeBytes: composed.utf8.count)
        draft.text = decomposed
        #expect(draft.save() == .whole(content: decomposed, over: 1))
        #expect(KnowledgeSpan.find(from: "a\n" + composed, to: "a\n" + decomposed) == .span(KnowledgeSpan(old: composed, new: decomposed)))
    }
}
