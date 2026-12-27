import Foundation
@testable import SailPanels
import Testing

/// What the rich editor does to a Markdown file (``MarkdownEditor``): every act edits only the lines of the block it acts on, in
/// the file's own marks (its list marker, its heading's style, its emphasis marker, its line breaks); everything else stays byte
/// for byte. Each test asserts the whole text after, and which lines of the file changed.
@Suite struct MarkdownEditingTests {
    static let file = """
    ---
    title: Pricing
    ---
    Pricing
    =======

    What we charge and why.\u{20}\u{20}
    Agents read this _before_ quoting.

    * Team: $20 per seat
    * Scale: $34 per seat

    | tier | price |
    |------|-------|
    | team | 20    |

    3) third
    4) fourth

    - [ ] call Ada
    - [x] send terms

    See [the terms][t] and <https://x.example>.

    [t]: https://terms.example

    """

    private func editor(_ text: String) -> MarkdownEditor {
        MarkdownEditor(text: text as NSString)
    }

    /// The offset of the first `mark` in `text`, plus `plus`.
    private func at(_ mark: String, in text: String = file, plus: Int = 0) -> Int {
        (text as NSString).range(of: mark).location + plus
    }

    private func caret(_ mark: String, in text: String = file, plus: Int = 0) -> NSRange {
        NSRange(location: at(mark, in: text, plus: plus), length: 0)
    }

    private func range(_ mark: String, in text: String = file) -> NSRange {
        (text as NSString).range(of: mark)
    }

    @Test func openingAndAskingNothingChangesNothing() {
        let editor = editor(Self.file)
        #expect(editor.text as String == Self.file)
        #expect(MarkdownChange(edits: [], selection: NSRange(location: 0, length: 0)).applied(to: Self.file) == Self.file)
    }

    @Test func typingInAParagraphChangesOnlyItsLine() {
        let typed = MarkdownEdit(range: caret("why.", plus: 3), text: " exactly")
        let after = MarkdownChange(edits: [typed], selection: caret("why.", plus: 11)).applied(to: Self.file)
        #expect(after == Self.file.replacingOccurrences(of: "and why.", with: "and why exactly."))
        #expect(MarkdownDiff.changedLines(Self.file, after) == [6])
    }

    @Test func plainTypingIsLeftToTheTextView() {
        #expect(editor(Self.file).replace(caret("why."), with: "x", selection: caret("why.")).isPlain(caret("why."), "x"))
    }

    @Test func boldingAWordWrapsItInTheFilesStrongMarker() throws {
        let change = try #require(editor(Self.file).toggle(.bold, caret("charge", plus: 2)))
        let after = change.applied(to: Self.file)
        #expect(after == Self.file.replacingOccurrences(of: "we charge", with: "we **charge**"))
        #expect(MarkdownDiff.changedLines(Self.file, after) == [6])
        #expect(change.selection == NSRange(location: at("charge", plus: 4), length: 0))
    }

    @Test func boldingWhereTheFileUsesUnderscoresUsesThem() throws {
        let text = "Some __strong__ words and more.\n"
        let change = try #require(editor(text).toggle(.bold, range("more", in: text)))
        #expect(change.applied(to: text) == "Some __strong__ words and __more__.\n")
    }

    @Test func unboldingRemovesOnlyTheMarks() throws {
        let text = "Keep **this** as it is.\n"
        let change = try #require(editor(text).toggle(.bold, caret("this", in: text, plus: 2)))
        #expect(change.applied(to: text) == "Keep this as it is.\n")
        #expect(change.selection == NSRange(location: 7, length: 0))
    }

    @Test func italicKeepsTheFilesEmphasisMarker() throws {
        let change = try #require(editor(Self.file).toggle(.italic, range("Agents")))
        let after = change.applied(to: Self.file)
        #expect(after == Self.file.replacingOccurrences(of: "Agents read", with: "_Agents_ read"))
        #expect(MarkdownDiff.changedLines(Self.file, after) == [7])
    }

    @Test func codeWrapsInBackticksAndAcrossLinesMakesAFence() throws {
        let text = "one two\nthree\n"
        let inline = try #require(editor(text).toggle(.code, range("two", in: text)))
        #expect(inline.applied(to: text) == "one `two`\nthree\n")
        let fenced = try #require(editor(text).toggle(.code, NSRange(location: 2, length: 8)))
        #expect(fenced.applied(to: text) == "```\none two\nthree\n```\n")
    }

    @Test func aLineBecomesAHeadingAndTheSetextTitleKeepsItsStyle() throws {
        let heading = try #require(editor(Self.file).style(.heading, caret("Agents read")))
        let after = heading.applied(to: Self.file)
        #expect(after == Self.file.replacingOccurrences(of: "Agents read", with: "## Agents read"))
        #expect(MarkdownDiff.changedLines(Self.file, after) == [7])
        let subtitle = try #require(editor(Self.file).style(.heading, caret("Pricing\n=", plus: 2)))
        let underlined = subtitle.applied(to: Self.file)
        #expect(underlined == Self.file.replacingOccurrences(of: "Pricing\n=======", with: "Pricing\n-------"))
        #expect(MarkdownDiff.changedLines(Self.file, underlined) == [4])
    }

    @Test func bodyTakesAHeadingsMarksAwayAndOnlyThem() throws {
        let text = "intro\n\n## Sub ##\n\nend\n"
        let change = try #require(editor(text).style(.body, caret("Sub", in: text)))
        #expect(change.applied(to: text) == "intro\n\nSub\n\nend\n")
        let setext = try #require(editor(Self.file).style(.body, caret("Pricing\n=")))
        let after = setext.applied(to: Self.file)
        #expect(after == Self.file.replacingOccurrences(of: "Pricing\n=======\n", with: "Pricing\n"))
        #expect(MarkdownDiff.changedLines(Self.file, after).count == 1)
    }

    @Test func returnInAnItemAddsOneInTheListsOwnMarker() throws {
        let bullet = try #require(editor(Self.file).returnKey(caret("$34 per seat", plus: 12)))
        let after = bullet.applied(to: Self.file)
        #expect(after == Self.file.replacingOccurrences(of: "$34 per seat\n", with: "$34 per seat\n* \n"))
        #expect(MarkdownDiff.inserted(Self.file, after) == ["* "])
        let numbered = try #require(editor(Self.file).returnKey(caret("fourth", plus: 6)))
        #expect(numbered.applied(to: Self.file) == Self.file.replacingOccurrences(of: "4) fourth\n", with: "4) fourth\n5) \n"))
        let task = try #require(editor(Self.file).returnKey(caret("send terms", plus: 10)))
        #expect(task.applied(to: Self.file) == Self.file.replacingOccurrences(of: "send terms\n", with: "send terms\n- [ ] \n"))
    }

    @Test func returnOnAnEmptyItemEndsTheList() throws {
        let text = "- a\n- \n"
        let change = try #require(editor(text).returnKey(NSRange(location: 6, length: 0)))
        #expect(change.applied(to: text) == "- a\n\n")
        #expect(change.selection == NSRange(location: 4, length: 0))
    }

    @Test func returnAtAParagraphsEndStartsABlockAfterABlankLine() throws {
        let text = "One.\n\nTwo.\n"
        let change = try #require(editor(text).returnKey(NSRange(location: 4, length: 0)))
        #expect(change.applied(to: text) == "One.\n\n\n\nTwo.\n")
        #expect(change.selection == NSRange(location: 6, length: 0))
    }

    @Test func tickingABoxChangesItsOneCharacter() throws {
        let line = MarkdownEditor(text: Self.file as NSString).outline.line(at: at("call Ada"))
        let change = try #require(editor(Self.file).tick(line: line))
        let after = change.applied(to: Self.file)
        #expect(after == Self.file.replacingOccurrences(of: "- [ ] call Ada", with: "- [x] call Ada"))
        #expect(MarkdownDiff.changedLines(Self.file, after) == [line])
        let undone = try #require(editor(after).tick(line: line + 1))
        #expect(undone.applied(to: after) == after.replacingOccurrences(of: "- [x] send terms", with: "- [ ] send terms"))
    }

    @Test func aListAddedTakesTheFilesBulletAndAChecklistItsBox() throws {
        let text = "* one\n\nalpha\nbeta\n"
        let bullets = try #require(editor(text).list(.bullets, NSRange(location: 8, length: 6)))
        #expect(bullets.applied(to: text) == "* one\n\n* alpha\n* beta\n")
        let tasks = try #require(editor(text).list(.checklist, caret("one", in: text)))
        #expect(tasks.applied(to: text) == "* [ ] one\n\nalpha\nbeta\n")
        let off = try #require(editor(text).list(.bullets, caret("one", in: text)))
        #expect(off.applied(to: text) == "one\n\nalpha\nbeta\n")
    }

    @Test func aLinkIsAddedInlineAndAnExistingOnesAddressChanged() throws {
        let text = "Read the docs today.\n"
        let added = try #require(editor(text).link("https://docs.example", range("docs", in: text)))
        #expect(added.applied(to: text) == "Read the [docs](https://docs.example) today.\n")
        let linked = "Read [the docs](https://old.example \"Title\") now.\n"
        let found = try #require(editor(linked).link(at: caret("docs", in: linked)))
        #expect(found.text == "the docs" && found.address == "https://old.example")
        let changed = try #require(editor(linked).link("https://new.example", caret("docs", in: linked)))
        #expect(changed.applied(to: linked) == "Read [the docs](https://new.example \"Title\") now.\n")
        let removed = try #require(editor(linked).link("", caret("docs", in: linked)))
        #expect(removed.applied(to: linked) == "Read the docs now.\n")
    }

    @Test func aReferenceLinksAddressIsNotRewritten() throws {
        let change = editor(Self.file).link("https://other.example", caret("the terms"))
        #expect(change == nil)
    }

    @Test func aBlockTypedBetweenTwoParagraphsStandsApartFromBoth() {
        let text = "One.\n\nTwo.\n"
        let change = editor(text).replace(NSRange(location: 5, length: 0), with: "N", selection: NSRange(location: 5, length: 0))
        #expect(change.applied(to: text) == "One.\n\nN\n\nTwo.\n")
        #expect(MarkdownDiff.inserted(text, change.applied(to: text)) == ["", "N"] || MarkdownDiff.inserted(text, change.applied(to: text)) == ["N", ""])
    }

    @Test func blocksAddedAtTheStartAndTheEndTouchNoOtherLine() {
        let text = "# Title\n\nBody\n"
        let start = editor("\n" + text).replace(NSRange(location: 0, length: 0), with: "Lead", selection: NSRange(location: 0, length: 0))
        #expect(start.applied(to: "\n" + text) == "Lead\n\n# Title\n\nBody\n")
        let tail = NSRange(location: (text as NSString).length, length: 0)
        let end = editor(text).replace(tail, with: "Tail", selection: tail)
        #expect(end.applied(to: text) == "# Title\n\nBody\n\nTail")
        let after = NSRange(location: (text as NSString).length + 1, length: 0)
        #expect(editor(text + "\n").replace(after, with: "Tail", selection: after).isPlain(after, "Tail"))
    }

    @Test func deletingABlockLeavesEveryOtherLine() {
        let text = "a\n\n## gone\n\nb\n"
        let block = range("## gone\n\n", in: text)
        let change = editor(text).replace(block, with: "", selection: block)
        #expect(change.applied(to: text) == "a\n\nb\n")
    }

    @Test func backspaceAtAHeadingsStartMakesItAParagraph() {
        let text = "x\n\n### Head\n"
        let change = editor(text).backspace(NSRange(location: 7, length: 0))
        #expect(change.applied(to: text) == "x\n\nHead\n")
        let item = "- [ ] task\n"
        let lowered = editor(item).backspace(NSRange(location: 6, length: 0))
        #expect(lowered.applied(to: item) == "task\n")
    }

    @Test func backspaceAfterAHiddenMarkTakesTheWordsLastLetter() {
        let text = "a **bold** b\n"
        let change = editor(text).backspace(NSRange(location: 10, length: 0))
        #expect(change.applied(to: text) == "a **bol** b\n")
        let last = "a **b** c\n"
        let emptied = editor(last).backspace(NSRange(location: 7, length: 0))
        #expect(emptied.applied(to: last) == "a  c\n")
    }

    @Test func deletingAcrossOneMarkKeepsThatMark() {
        let text = "x **bold** y\n"
        let change = editor(text).replace(NSRange(location: 6, length: 5), with: "", selection: NSRange(location: 6, length: 5))
        #expect(change.applied(to: text) == "x **bo**y\n")
    }

    @Test func aSelectionStartingAtAHeadingsHiddenMarksKeepsThem() {
        let text = "## Title\n"
        let change = editor(text).replace(NSRange(location: 0, length: 4), with: "", selection: NSRange(location: 0, length: 4))
        #expect(change.applied(to: text) == "## itle\n")
    }

    @Test func typedBoxShorthandBecomesATask() {
        let text = "[ ]\n"
        let change = editor(text).replace(NSRange(location: 3, length: 0), with: " ", selection: NSRange(location: 3, length: 0))
        #expect(change.applied(to: text) == "- [ ] \n")
        #expect(change.selection == NSRange(location: 6, length: 0))
    }

    @Test func aCRLFFileGetsCRLFBreaks() throws {
        let text = "- a\r\n- b\r\n"
        let change = try #require(editor(text).returnKey(NSRange(location: 8, length: 0)))
        #expect(change.applied(to: text) == "- a\r\n- b\r\n- \r\n")
        let typed = editor(text).replace(NSRange(location: 3, length: 0), with: "x\ny", selection: NSRange(location: 3, length: 0))
        #expect(typed.applied(to: text) == "- ax\r\ny\r\n- b\r\n")
    }

    @Test func theCaretNeverRestsInsideHiddenMarks() {
        let text = "## Head\n**bo**\n"
        let editor = editor(text)
        #expect(editor.snap(NSRange(location: 0, length: 0), from: NSRange(location: 0, length: 0)) == NSRange(location: 3, length: 0))
        #expect(editor.snap(NSRange(location: 9, length: 0), from: NSRange(location: 8, length: 0)) == NSRange(location: 10, length: 0))
        #expect(editor.snap(NSRange(location: 13, length: 0), from: NSRange(location: 12, length: 0)) == NSRange(location: 14, length: 0))
        #expect(editor.snap(NSRange(location: 13, length: 0), from: NSRange(location: 14, length: 0)) == NSRange(location: 12, length: 0))
    }

    @Test func theStateSaysWhatTheSelectionHas() {
        let text = "## Head\n\n- [ ] **bold** and [l](u) `c`\n"
        let editor = editor(text)
        #expect(editor.state(NSRange(location: 4, length: 0)).style == .heading)
        let bold = editor.state(caret("old", in: text))
        #expect(bold.bold && bold.checklist && !bold.bullets && !bold.italic && bold.style == .body)
        #expect(editor.state(caret("l](", in: text)).link)
        #expect(editor.state(caret("c`", in: text)).code)
    }

    @Test func theMarkdownBarInsertsMarks() throws {
        let text = "word\n"
        let heading = editor(text).mark(.heading, NSRange(location: 2, length: 0))
        #expect(heading.applied(to: text) == "# word\n")
        let strong = editor(text).mark(.bold, NSRange(location: 0, length: 4))
        #expect(strong.applied(to: text) == "**word**\n")
        let task = editor(text).mark(.checklist, NSRange(location: 4, length: 0))
        #expect(task.applied(to: text) == "- [ ] word\n")
        let link = editor(text).mark(.link, NSRange(location: 0, length: 4))
        #expect(link.applied(to: text) == "[word]()\n")
        #expect(link.selection == NSRange(location: 7, length: 0))
    }

    /// Random acts on random lines of every awkward file, typing and deleting as the text view does among them: each changes no
    /// line outside the block it acted on; no edit touches part of a mark; bold and italic change no visible word.
    @Test func randomActsNeverChangeALineOutsideTheirBlock() {
        var random = MarkdownCorpus.Seeded(seed: 11)
        var acted = 0
        for (name, text) in MarkdownCorpus.awkward + [("file", Self.file)] where !text.isEmpty {
            let editor = editor(text)
            let length = editor.text.length
            for _ in 0 ..< 120 {
                let at = random.next(in: 0 ... length)
                let span = random.next(in: 0 ... min(40, length - at))
                let selection = NSRange(location: at, length: span)
                guard MarkdownCorpus.splitsNoPair(editor.text, selection) else { continue }
                let act = random.next(in: 0 ... 15)
                let change = Self.act(act, editor: editor, selection: selection)
                guard let change, change.applied(to: text) != text else { continue }
                acted += 1
                let ends = change.edits.map(\.range.location).dropFirst()
                let starts = change.edits.map { NSMaxRange($0.range) }.dropLast()
                #expect(zip(starts, ends).allSatisfy { $0 <= $1 }, "\(name): act \(act) edits overlap")
                let after = change.applied(to: text)
                #expect(NSMaxRange(change.selection) <= (after as NSString).length, "\(name): act \(act) selection past the end")
                if act >= 8, act != 10, act != 11, act != 12 {
                    #expect(Self.cutMark(editor, change) == nil, "\(name): act \(act) at \(selection) cuts a mark: \(Self.cutMark(editor, change) ?? "")")
                }
                if act <= 1, change.edits.count != 1 {
                    #expect(Self.visible(text) == Self.visible(after), "\(name): act \(act) at \(selection) changed visible words")
                }
                let first = editor.outline.block(atLine: editor.outline.line(at: selection.location))
                let last = editor.outline.block(atLine: editor.outline.line(at: NSMaxRange(selection)))
                let allowed = Self.lines(editor.outline, blocks: first ... last, act: act)
                let touched = MarkdownDiff.touched(text, after)
                let kept = touched.added ? touched.lines.contains { allowed.contains($0) } : touched.lines.allSatisfy { allowed.contains($0) }
                #expect(kept, "\(name): act \(act) at \(selection) changed \(touched.lines), allowed \(allowed)")
            }
        }
        #expect(acted > 1000)
    }

    /// The lines an act on `blocks` may change: theirs, and for typing, pasting and Return, which may put a blank line between
    /// blocks or join a line to the one before, the blocks either side.
    private static func lines(_ outline: MarkdownOutline, blocks: ClosedRange<Int>, act: Int) -> Range<Int> {
        let reach = [8, 9, 10, 13, 14, 15].contains(act) ? 1 : 0
        let low = outline.blocks[max(0, blocks.lowerBound - reach)].lines.lowerBound
        let high = outline.blocks[min(outline.blocks.count - 1, blocks.upperBound + reach)].lines.upperBound
        return low ..< high
    }

    /// A mark an edit of `change` takes part of (a run's opening or closing marks, an escape, a line's hidden lead or a heading's
    /// closing marks), said; nil where every edit takes each mark whole or leaves it.
    private static func cutMark(_ editor: MarkdownEditor, _ change: MarkdownChange) -> String? {
        for edit in change.edits where edit.range.length > 0 {
            let lines = editor.outline.line(at: edit.range.location) ... editor.outline.line(at: NSMaxRange(edit.range) - 1)
            for index in lines {
                let marks = editor.outline.marks(line: index, in: editor.text)
                let ranges = marks.spans.flatMap { [$0.open, $0.close] } + [marks.lead, marks.tail]
                for mark in ranges where mark.length > 0 {
                    let cut = NSIntersectionRange(mark, edit.range).length
                    if cut > 0, cut < mark.length { return "\(mark) by \(edit.range)" }
                }
            }
        }
        return nil
    }

    /// The words a text shows in the rich editor: every hidden mark taken out.
    private static func visible(_ text: String) -> String {
        let source = text as NSString
        let outline = MarkdownOutline(source)
        let shown = NSMutableString(string: text)
        for index in outline.lines.indices.reversed() {
            for hidden in outline.marks(line: index, in: source).hidden.sorted(by: { $0.location > $1.location }) {
                shown.replaceCharacters(in: hidden, with: "")
            }
        }
        return shown as String
    }

    private static func act(_ act: Int, editor: MarkdownEditor, selection: NSRange) -> MarkdownChange? {
        let caret = NSRange(location: selection.location, length: 0)
        switch act {
        case 0: return editor.toggle(.bold, selection)
        case 1: return editor.toggle(.italic, selection)
        case 2: return editor.toggle(.code, selection)
        case 3: return editor.style(.heading, selection)
        case 4: return editor.style(.body, selection)
        case 5: return editor.list(.bullets, selection)
        case 6: return editor.list(.checklist, selection)
        case 7: return editor.link("https://a.example", selection)
        case 8: return editor.backspace(caret)
        case 9: return editor.replace(selection, with: "typed", selection: selection)
        case 10: return editor.returnKey(caret)
        case 11: return editor.style(.title, selection)
        case 12: return editor.tick(line: editor.outline.line(at: selection.location))
        case 13:
            guard selection.location < editor.text.length else { return nil }
            let step = editor.text.rangeOfComposedCharacterSequence(at: selection.location)
            return editor.replace(step, with: "", selection: caret)
        case 14: return editor.replace(selection, with: "", selection: selection)
        default: return editor.replace(selection, with: "x\n**y** z", selection: selection)
        }
    }
}

/// Which lines of a text changed: the lines that are not in the common head and tail of the two texts' lines.
enum MarkdownDiff {
    /// The lines of `text`, each with its own break (`\n`, `\r\n` or `\r`), so a change of break is a change of line.
    static func split(_ text: String) -> [String] {
        var lines: [String] = []
        var line = ""
        for character in text {
            line.append(character)
            if character == "\n" || character == "\r\n" || character == "\r" {
                lines.append(line)
                line = ""
            }
        }
        lines.append(line)
        return lines
    }

    /// The indices, in the text before, of the lines that changed or were taken away; where lines were only added, the line they
    /// were added after.
    static func changedLines(_ before: String, _ after: String) -> [Int] {
        let (head, old, _) = window(before, after)
        if old.isEmpty { return [max(0, head - 1)] }
        return Array(old)
    }

    /// The lines a change touched, in the text before: those changed or taken away; where it only added lines, the two lines they
    /// stand between (`added`).
    static func touched(_ before: String, _ after: String) -> (lines: [Int], added: Bool) {
        let (head, old, _) = window(before, after)
        guard old.isEmpty else { return (Array(old), false) }
        let count = split(before).count
        return ([head - 1, head].filter { $0 >= 0 && $0 < count }, true)
    }

    /// The lines added, where the change only added lines.
    static func inserted(_ before: String, _ after: String) -> [String] {
        let (_, _, new) = window(before, after)
        return split(after)[new].map { (line: String) -> String in line.last?.isNewline == true ? String(line.dropLast()) : line }
    }

    private static func window(_ before: String, _ after: String) -> (Int, Range<Int>, Range<Int>) {
        let one = split(before), two = split(after)
        var head = 0
        while head < one.count, head < two.count, one[head] == two[head] { head += 1 }
        var tail = 0
        while tail < one.count - head, tail < two.count - head, one[one.count - 1 - tail] == two[two.count - 1 - tail] { tail += 1 }
        return (head, head ..< (one.count - tail), head ..< (two.count - tail))
    }
}
