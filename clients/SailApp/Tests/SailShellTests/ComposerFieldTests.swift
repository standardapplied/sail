import AppKit
import SailChat
import SailControls
import SailDesign
import SailLook
@testable import SailShell
import Testing

/// The composer's field: what a person composes shown as it will read once sent. Its storage holds words and styles and no mark;
/// formats by a button, a key's command and a mark typed; Return and Backspace in a list, a quote and a code block; links, copy and
/// paste; undo for each; what stands beside the words drawn from the look; and no more work at a key than its own paragraph's.
@MainActor struct ComposerFieldTests {
    typealias Line = ComposedText.Line
    typealias Span = ComposedText.Span

    static func composer(_ look: Look = .light, defaults: UserDefaults? = nil) throws -> ComposerView {
        let composer = ComposerView(ink: ChatInk(look: look, mono: try LabelFont(directory: LookTests.fonts)), defaults: defaults)
        composer.show(Composer(verb: .send, stop: nil), placeholder: ThreadWords.reply, answering: false, line: nil)
        composer.pane = 900
        composer.frame = NSRect(x: 0, y: 0, width: 600, height: composer.fit(600))
        return composer
    }

    /// An event's end, as between two keys or two clicks: what was done since the last one is one undo step.
    static func turn(_ composer: ComposerView) async throws {
        let undo = try #require(composer.field.undoManager)
        for _ in 0 ..< 5000 {
            try await Task.sleep(for: .milliseconds(1))
            if undo.groupingLevel == 0 { return }
        }
        Issue.record("the undo group of the event never closed")
    }

    /// `text` typed a key at a time, as a keyboard types it, in place of the selection; a line break is Return.
    static func type(_ text: String, in composer: ComposerView) async throws {
        for character in text {
            if character == "\n" {
                composer.field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            } else {
                composer.field.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
        try await turn(composer)
    }

    /// `format` asked as its button or its key asks it.
    static func apply(_ format: ComposerFormat, in composer: ComposerView) async throws {
        composer.format(format)
        try await turn(composer)
    }

    /// The formatting row's button of `format` pressed, without AppKit's tracking of a click, which runs the run loop itself.
    static func press(_ format: ComposerFormat, in composer: ComposerView) throws {
        let button = try #require(composer.formatBar.button(format))
        try #require(button.isEnabled && button.sendAction(button.action, to: button.target))
    }

    static func key(_ command: Selector, in composer: ComposerView) async throws {
        composer.field.doCommand(by: command)
        try await turn(composer)
    }

    static func undo(_ composer: ComposerView) async throws {
        composer.field.undoManager?.undo()
        try await turn(composer)
    }

    static func redo(_ composer: ComposerView) async throws {
        composer.field.undoManager?.redo()
        try await turn(composer)
    }

    static func lines(_ composer: ComposerView) -> [Line] {
        composer.field.composed.lines
    }

    static func select(_ words: String, in composer: ComposerView) throws {
        let range = (composer.field.string as NSString).range(of: words)
        try #require(range.location != NSNotFound, "\(words) is not in \(composer.field.string)")
        composer.field.setSelectedRange(range)
    }

    // MARK: Styles in the storage

    /// What is composed is the storage's words and styles, both ways: no mark stands in the text, and each paragraph comes back
    /// the line it was.
    @Test func whatIsComposedIsTheStoragesWordsAndStylesBothWays() async throws {
        let composed = ComposedText([
            Line(.paragraph, [Span("a "), Span("bold", strong: true), Span(" and "), Span("both", strong: true, emphasis: true), Span(" x"), Span("y", struck: true)]),
            Line(.paragraph, [Span("run "), Span("a*b", code: true), Span(" see "), Span("docs", link: URL(string: "https://sail.dev/x"))]),
            Line(.numbered, "build"), Line(.numbered, [Span("test", emphasis: true)]), Line(.bullet, "a"), Line(.quote, "said"), Line(.quote, ""),
            Line(.code, "let a = `b`"), Line(.code, ""), Line(.paragraph, "done"), Line(.bullet, ""),
        ])
        let styled = ComposerStyle.styled(composed)
        #expect(styled.text.string == "a bold and both xy\nrun a*b see docs\nbuild\ntest\na\nsaid\n\nlet a = `b`\n\ndone\n" && styled.last == .bullet)
        #expect(ComposerStyle.composed(styled.text, last: styled.last) == composed)
        let composer = try Self.composer()
        composer.field.load(composed)
        #expect(composer.field.composed == composed && composer.field.string == styled.text.string && composer.field.lastKind == .bullet)
        #expect(composer.text == composed.markdown)
    }

    /// One pass dresses the styles: strong in the semibold, stressed slanted, a mention in the medium weight and slanted too where
    /// it is stressed, code and a code block in the mono face, struck words struck, a link underlined; and no colour is the
    /// storage's.
    @Test func oneDressingPassTurnsStylesIntoFonts() async throws {
        let composer = try Self.composer(), field = composer.field, storage = try #require(field.textStorage)
        field.picks = [Mentions.Pick(id: "fde_1", name: "Ada")]
        field.load(ComposedText([
            Line(.paragraph, [Span("hi @Ada and "), Span("@Ada too", emphasis: true), Span(" "), Span("bold", strong: true), Span(" "), Span("gone", struck: true), Span(" "), Span("x", code: true), Span(" "), Span("docs", link: URL(string: "https://sail.dev"))]),
            Line(.code, "let a"),
        ]))
        func font(_ words: String) throws -> NSFont {
            let range = (field.string as NSString).range(of: words)
            try #require(range.location != NSNotFound)
            return try #require(storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
        }
        func attribute(_ key: NSAttributedString.Key, _ words: String) -> Any? {
            let range = (field.string as NSString).range(of: words)
            return range.location == NSNotFound ? nil : storage.attribute(key, at: range.location, effectiveRange: nil)
        }
        let body = NSFont.interface(.body), medium = NSFont.interface(.body.weighted(.medium)), mono = try LabelFont(directory: LookTests.fonts).font(.code) as NSFont
        #expect(try font("hi") == body && font("bold") == body.stressed(strong: true, emphasis: false) && font("and") == body)
        #expect(try font("@Ada and") == medium, "a mention stands in the medium weight")
        #expect(try font("@Ada too") == medium.stressed(strong: false, emphasis: true) && font("too") == body.stressed(strong: false, emphasis: true))
        #expect(try font("x") == mono && font("let a") == mono)
        #expect(attribute(.strikethroughStyle, "gone") != nil && attribute(.strikethroughStyle, "bold") == nil)
        #expect(attribute(.underlineStyle, "docs") != nil && attribute(.underlineStyle, "hi") == nil)
        var colours = 0
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, _, _ in
            if attributes[.foregroundColor] != nil || attributes[.underlineColor] != nil || attributes[.backgroundColor] != nil { colours += 1 }
        }
        #expect(colours == 0, "\(colours) runs of the storage hold a colour")
    }

    /// The words stand in the middle of their line, so the caret and a selection, as tall as the line, stand evenly over them: the
    /// room over a line's tallest letters and the room under its lowest differ by less than two points (the words stand on whole
    /// points), in a paragraph and in code, for
    /// words loaded and for words typed after.
    @Test func wordsStandInTheMiddleOfTheirLine() async throws {
        let composer = try Self.composer(), field = composer.field, layout = try #require(field.layoutManager)
        field.load(ComposedText([Line(.paragraph, "Hfgp"), Line(.code, "let a")]))
        field.setSelectedRange(NSRange(location: 4, length: 0))
        field.insertText("y", replacementRange: field.selectedRange())
        for words in ["Hfgpy", "let a"] {
            let at = (field.string as NSString).range(of: words)
            try #require(at.location != NSNotFound)
            let glyph = layout.glyphIndexForCharacter(at: NSMaxRange(at) - 1), line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let font = try #require(field.textStorage?.attribute(.font, at: at.location, effectiveRange: nil) as? NSFont)
            let style = try #require(field.textStorage?.attribute(.paragraphStyle, at: at.location, effectiveRange: nil) as? NSParagraphStyle)
            let tall = Double(style.maximumLineHeight), under = Double(line.height) - Double(layout.location(forGlyphAt: glyph).y) + Double(font.descender)
            let over = tall - under - Double(font.ascender - font.descender)
            #expect(abs(over - under) < 2 && over >= 0 && under >= 0, "\(words): \(over) over, \(under) under, in a line \(tall) tall")
        }
    }

    // MARK: Formats by a button's command

    /// A style of words goes on over the selection, off again once all of it has it, and with nothing selected on for what is
    /// typed next; each is one undo step, redone as one.
    @Test func aStyleGoesOnAndOffOverTheSelectionAndForWhatIsTypedNext() async throws {
        let composer = try Self.composer(), field = composer.field
        try await Self.type("ship it now", in: composer)
        try Self.select("it", in: composer)
        try await Self.apply(.bold, in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("ship "), Span("it", strong: true), Span(" now")])] && field.has(.bold) && composer.text == "ship **it** now")
        try await Self.apply(.italic, in: composer)
        try await Self.apply(.strikethrough, in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("ship "), Span("it", strong: true, emphasis: true, struck: true), Span(" now")])])
        try await Self.undo(composer)
        try await Self.undo(composer)
        #expect(composer.text == "ship **it** now")
        try await Self.redo(composer)
        #expect(composer.text == "ship ***it*** now")
        try await Self.undo(composer)
        field.setSelectedRange(NSRange(location: 0, length: 11))
        #expect(!field.has(.bold), "part of the selection is not strong")
        try await Self.apply(.bold, in: composer)
        #expect(composer.text == "**ship it now**" && field.has(.bold))
        try await Self.apply(.bold, in: composer)
        #expect(composer.text == "ship it now" && !field.has(.bold))
        field.setSelectedRange(NSRange(location: 11, length: 0))
        try await Self.apply(.bold, in: composer)
        #expect(field.has(.bold))
        try await Self.type(" loud", in: composer)
        try await Self.apply(.bold, in: composer)
        try await Self.type(" then", in: composer)
        #expect(composer.text == "ship it now **loud** then")
    }

    /// Emptied, as a send empties it, the next words start in no style, though the last ones were styled; Edit's Undo and Redo
    /// are answered by the field from its own steps, and are off where it has none.
    @Test func emptiedItStartsPlainAndUndoIsItsOwn() async throws {
        let composer = try Self.composer(), field = composer.field
        let undo = NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"), redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        #expect(field.responds(to: Selector(("undo:"))) && !field.validateMenuItem(undo) && !field.validateMenuItem(redo))
        try await Self.apply(.italic, in: composer)
        try await Self.type("now", in: composer)
        try #require(Self.lines(composer) == [Line(.paragraph, [Span("now", emphasis: true)])] && field.has(.italic))
        #expect(field.validateMenuItem(undo) && !field.validateMenuItem(redo))
        field.undoStep(nil)
        try await Self.turn(composer)
        #expect(field.string.isEmpty && field.validateMenuItem(redo))
        field.redoStep(nil)
        try await Self.turn(composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("now", emphasis: true)])])
        composer.text = ""
        #expect(!field.has(.italic) && !field.validateMenuItem(undo), "a composer emptied has nothing to undo")
        try await Self.type("next", in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, "next")])
    }

    /// Each format is an undo step of its own though no event ended between it and what was typed or done before it.
    @Test func aFormatIsItsOwnUndoStepWithinOneEvent() throws {
        let composer = try Self.composer(), field = composer.field
        field.insertText("ship it", replacementRange: NSRange(location: NSNotFound, length: 0))
        try Self.select("it", in: composer)
        field.apply(.bold)
        field.apply(.italic)
        #expect(composer.text == "ship ***it***")
        field.undoStep(nil)
        #expect(composer.text == "ship **it**")
        field.undoStep(nil)
        #expect(composer.text == "ship it")
        field.redoStep(nil)
        field.redoStep(nil)
        #expect(composer.text == "ship ***it***")
    }

    /// Code holds no other style: made code, words lose them, and none is put on code; in a code block no style of words is
    /// offered, and why is said.
    @Test func codeHoldsNoOtherStyle() async throws {
        let composer = try Self.composer(), field = composer.field
        try await Self.type("run make now", in: composer)
        try Self.select("make", in: composer)
        try await Self.apply(.bold, in: composer)
        try await Self.apply(.code, in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("run "), Span("make", code: true), Span(" now")])] && field.has(.code) && !field.has(.bold))
        field.setSelectedRange(NSRange(location: 0, length: 12))
        try await Self.apply(.italic, in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("run ", emphasis: true), Span("make", code: true), Span(" now", emphasis: true)])] && field.has(.italic))
        try await Self.apply(.codeBlock, in: composer)
        #expect(Self.lines(composer) == [Line(.code, "run make now")] && field.has(.codeBlock))
        #expect(field.off(.bold) == ComposerFormat.plainInCode && field.off(.link) == ComposerFormat.plainInCode && field.off(.quote) == nil)
        try await Self.apply(.bold, in: composer)
        #expect(Self.lines(composer) == [Line(.code, "run make now")])
    }

    /// The lines the selection touches become the kind asked, and paragraphs again once all are; the empty last line too, which
    /// has no character to hold its kind.
    @Test func linesBecomeAListAQuoteOrCodeAndParagraphsAgain() async throws {
        let composer = try Self.composer(), field = composer.field
        try await Self.apply(.bulletedList, in: composer)
        #expect(Self.lines(composer) == [Line(.bullet)] && field.has(.bulletedList) && field.string.isEmpty && composer.placeholder.isHidden)
        try await Self.undo(composer)
        #expect(Self.lines(composer) == [Line(.paragraph)] && !composer.placeholder.isHidden)
        try await Self.redo(composer)
        #expect(Self.lines(composer) == [Line(.bullet)])
        try await Self.apply(.bulletedList, in: composer)
        field.load(ComposedText([Line(.paragraph, "one"), Line(.paragraph, "two"), Line(.paragraph, "three")]))
        field.setSelectedRange(NSRange(location: 1, length: 5))
        try await Self.apply(.numberedList, in: composer)
        #expect(Self.lines(composer) == [Line(.numbered, "one"), Line(.numbered, "two"), Line(.paragraph, "three")] && composer.text == "1. one\n2. two\n\nthree")
        field.setSelectedRange(NSRange(location: 0, length: 13))
        #expect(!field.has(.numberedList))
        try await Self.apply(.quote, in: composer)
        #expect(Self.lines(composer).map(\.kind) == [.quote, .quote, .quote] && field.string == "one\ntwo\nthree")
        try await Self.apply(.quote, in: composer)
        #expect(Self.lines(composer).map(\.kind) == [.paragraph, .paragraph, .paragraph])
    }

    // MARK: Return and Backspace

    /// In a list Return makes the next item, and on an empty item leaves the list; then Return sends, as in any paragraph.
    @Test func returnContinuesAListAndLeavesItFromAnEmptyItem() async throws {
        let composer = try Self.composer(), field = composer.field
        var sent: [String] = []
        composer.onSend = { sent.append($0) }
        try await Self.apply(.bulletedList, in: composer)
        try await Self.type("one\ntwo\n", in: composer)
        #expect(Self.lines(composer) == [Line(.bullet, "one"), Line(.bullet, "two"), Line(.bullet)] && sent.isEmpty)
        try await Self.type("\n", in: composer)
        #expect(Self.lines(composer) == [Line(.bullet, "one"), Line(.bullet, "two"), Line(.paragraph)] && sent.isEmpty)
        try await Self.undo(composer)
        #expect(Self.lines(composer).last == Line(.bullet))
        try await Self.redo(composer)
        try await Self.type("done\n", in: composer)
        #expect(sent == ["- one\n- two\n\ndone"])
    }

    /// Return splits an item where the caret stands in it, and in a quote and a code block makes their next line; an empty line
    /// leaves each.
    @Test func returnMakesTheNextLineOfAQuoteAndACodeBlock() async throws {
        let composer = try Self.composer(), field = composer.field
        try await Self.apply(.numberedList, in: composer)
        try await Self.type("onetwo", in: composer)
        field.setSelectedRange(NSRange(location: 3, length: 0))
        try await Self.type("\n", in: composer)
        #expect(Self.lines(composer) == [Line(.numbered, "one"), Line(.numbered, "two")])
        for format in [ComposerFormat.quote, .codeBlock] {
            let kind = try #require(format.kind)
            field.load(ComposedText())
            try await Self.apply(format, in: composer)
            try await Self.type("a\nb\n\n", in: composer)
            #expect(Self.lines(composer) == [Line(kind, "a"), Line(kind, "b"), Line(.paragraph)], "\(format)")
        }
    }

    /// Backspace at the start of an item, a quote's line or a code line makes it a paragraph, its words kept; anywhere else, and
    /// in a paragraph, it is the field's own.
    @Test func backspaceAtALinesStartMakesItAParagraph() async throws {
        let composer = try Self.composer(), field = composer.field
        let backspace = #selector(NSResponder.deleteBackward(_:))
        field.load(ComposedText([Line(.bullet, "one"), Line(.bullet, "two")]))
        field.setSelectedRange(NSRange(location: 4, length: 0))
        try await Self.key(backspace, in: composer)
        #expect(Self.lines(composer) == [Line(.bullet, "one"), Line(.paragraph, "two")] && field.selectedRange() == NSRange(location: 4, length: 0))
        try await Self.key(backspace, in: composer)
        #expect(Self.lines(composer) == [Line(.bullet, "onetwo")], "a paragraph's Backspace joins it to the line before")
        try await Self.key(backspace, in: composer)
        #expect(Self.lines(composer) == [Line(.bullet, "ontwo")])
        field.load(ComposedText([Line(.quote)]))
        try await Self.key(backspace, in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph)])
    }

    /// Shift Return makes a line and never sends or leaves a block; nothing acts while an input method composes.
    @Test func nothingActsWhileAnInputMethodComposes() async throws {
        let composer = try Self.composer(), field = composer.field
        var sent = 0
        composer.onSend = { _ in sent += 1 }
        try await Self.apply(.bulletedList, in: composer)
        field.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(field.hasMarkedText())
        #expect(!field.takes(#selector(NSResponder.insertNewline(_:))) && !field.takes(#selector(NSResponder.deleteBackward(_:))))
        #expect(!composer.textView(field, doCommandBy: #selector(NSResponder.insertNewline(_:))) && sent == 0)
        try await Self.apply(.bold, in: composer)
        try await Self.apply(.quote, in: composer)
        #expect(field.kind(at: 0) == .bullet && !field.has(.bold))
        field.insertText("你", replacementRange: field.markedRange())
        #expect(Self.lines(composer) == [Line(.bullet, "你")])
        try await Self.key(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), in: composer)
        try await Self.key(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), in: composer)
        #expect(Self.lines(composer) == [Line(.bullet, "你"), Line(.bullet), Line(.bullet)] && sent == 0)
    }

    // MARK: Marks typed

    /// A mark typed at a line's start starts its block, the mark taken out; one undo puts the typed mark back.
    @Test(arguments: [("- ", ComposedText.Kind.bullet), ("* ", .bullet), ("1. ", .numbered), ("> ", .quote), ("```", .code)])
    func aMarkTypedAtALinesStartStartsItsBlock(_ mark: String, _ kind: ComposedText.Kind) async throws {
        let composer = try Self.composer(), field = composer.field
        field.load(ComposedText([Line(.paragraph, "above"), Line(.paragraph)]))
        try await Self.type(mark, in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, "above"), Line(kind)])
        try await Self.type("x", in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, "above"), Line(kind, "x")])
        try await Self.undo(composer)
        try await Self.undo(composer)
        #expect(Self.lines(composer) == [Line(.paragraph, "above"), Line(.paragraph, mark)], "one undo leaves the mark as typed")
        field.load(ComposedText([Line(.paragraph, "tail")]))
        field.setSelectedRange(NSRange(location: 0, length: 0))
        try await Self.type(mark, in: composer)
        #expect(Self.lines(composer) == [Line(kind, "tail")] && field.selectedRange().location == 0)
    }

    /// Closing marks style the words between them and are taken out, the style not carried on to what is typed next; one undo
    /// puts the marks back as typed.
    @Test(arguments: [
        ("**bold**", Span("bold", strong: true)), ("*slanted*", Span("slanted", emphasis: true)), ("_slanted_", Span("slanted", emphasis: true)),
        ("~~gone~~", Span("gone", struck: true)), ("`code`", Span("code", code: true)),
    ])
    func closingMarksStyleTheWordsBetweenThem(_ typed: String, _ span: ComposedText.Span) async throws {
        let composer = try Self.composer(), field = composer.field
        try await Self.type("so " + typed, in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("so "), span])])
        try await Self.type(" on", in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("so "), span, Span(" on")])])
        try await Self.undo(composer)
        try await Self.undo(composer)
        #expect(Self.lines(composer) == [Line(.paragraph, "so " + typed)], "one undo leaves the marks as typed")
        try await Self.redo(composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("so "), span])])
    }

    /// No mark is a format's in code, a block's or inline; a sum and a name with marks in them stand as typed.
    @Test func marksStandAsTypedInCodeAndInsideWords() async throws {
        let composer = try Self.composer(), field = composer.field
        try await Self.apply(.codeBlock, in: composer)
        try await Self.type("- a **b** `c` > ", in: composer)
        #expect(Self.lines(composer) == [Line(.code, "- a **b** `c` > ")])
        field.load(ComposedText())
        try await Self.type("2*3*4 file_name_x a * b* ", in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, "2*3*4 file_name_x a * b* ")])
        field.load(ComposedText([Line(.paragraph, [Span("*a", code: true)])]))
        try await Self.type("*", in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("*a", code: true), Span("*")])], "a mark that would close over code closes nothing")
        field.load(ComposedText([Line(.bullet, "x")]))
        field.setSelectedRange(NSRange(location: 0, length: 0))
        try await Self.type("> ", in: composer)
        #expect(Self.lines(composer) == [Line(.bullet, "> x")], "a block's mark starts none in a line that is one already")
    }

    // MARK: Links

    /// Link acts on the selection, or on the link the caret is in; an address links the words, none removes the link; with no
    /// words selected outside a link it is off and says why.
    @Test func linkActsOnTheSelectionOrTheLinkTheCaretIsIn() async throws {
        let composer = try Self.composer(), field = composer.field
        var asked: [URL?] = [], answers: [URL?] = [URL(string: "https://sail.dev/docs"), URL(string: "https://sail.dev/new"), nil]
        composer.onLink = { current, answer in
            asked.append(current)
            answer(answers.removeFirst())
        }
        try await Self.type("read the docs now", in: composer)
        #expect(field.off(.link) == ComposerFormat.selectToLink && field.linkTarget == nil)
        try await Self.apply(.link, in: composer)
        #expect(asked.isEmpty)
        try Self.select("the docs", in: composer)
        try await Self.apply(.link, in: composer)
        #expect(composer.text == "read [the docs](https://sail.dev/docs) now" && field.has(.link))
        field.setSelectedRange(NSRange(location: 8, length: 0))
        #expect(field.linkTarget?.range == NSRange(location: 5, length: 8) && field.off(.link) == nil)
        try await Self.apply(.link, in: composer)
        #expect(composer.text == "read [the docs](https://sail.dev/new) now")
        field.setSelectedRange(NSRange(location: 13, length: 0))
        try await Self.apply(.link, in: composer)
        #expect(composer.text == "read the docs now" && asked == [nil, URL(string: "https://sail.dev/docs"), URL(string: "https://sail.dev/new")])
        try await Self.undo(composer)
        #expect(composer.text == "read [the docs](https://sail.dev/new) now")
    }

    /// What is typed at a link's end is not part of it; what is typed inside it is.
    @Test func aLinkIsNotCarriedOnPastItsEnd() async throws {
        let composer = try Self.composer(), field = composer.field
        field.load(ComposedText([Line(.paragraph, [Span("docs", link: URL(string: "https://sail.dev"))])]))
        try await Self.type("!", in: composer)
        field.setSelectedRange(NSRange(location: 2, length: 0))
        try await Self.type("x", in: composer)
        #expect(Self.lines(composer) == [Line(.paragraph, [Span("doxcs", link: URL(string: "https://sail.dev")), Span("!")])])
    }

    /// Link's sheet takes an address a message may link to, `https://` before a host typed bare, and nothing else.
    @Test func theSheetTakesOnlyAnAddressAMessageMayLinkTo() {
        #expect(LinkSheet.address(" https://sail.dev/a?b=1 ") == URL(string: "https://sail.dev/a?b=1") && LinkSheet.address("mailto:ada@sail.dev") == URL(string: "mailto:ada@sail.dev"))
        #expect(LinkSheet.address("sail.dev/docs") == URL(string: "https://sail.dev/docs") && LinkSheet.address("HTTP://x.dev") != nil)
        #expect(LinkSheet.address("ada@sail.dev") == URL(string: "mailto:ada@sail.dev"))
        for refused in ["", "docs", "ftp://sail.dev", "javascript:alert(1)", "file:///etc/passwd", "https://", "two words.dev", "sail:thread"] {
            #expect(LinkSheet.address(refused) == nil, "\(refused)")
        }
    }

    // MARK: Copy and paste

    private static func pasteboard() -> NSPasteboard {
        NSPasteboard.withUniqueName()
    }

    /// A paste is plain words, whatever else the pasteboard holds, its line ends of any sort line breaks, in the styles being
    /// typed where the caret is; no mark in it is read as a format.
    @Test func aPasteIsPlainWords() async throws {
        let composer = try Self.composer(), field = composer.field, board = Self.pasteboard()
        defer { board.releaseGlobally() }
        field.pasteboard = board
        board.declareTypes([.rtf, .html, .string], owner: nil)
        board.setData(try #require(NSAttributedString(string: "styled", attributes: [.font: NSFont.boldSystemFont(ofSize: 30)]).rtf(from: NSRange(location: 0, length: 6))), forType: .rtf)
        board.setString("<b>styled</b>", forType: .html)
        board.setString("**styled**\r\n- two\rthree", forType: .string)
        try await Self.apply(.bulletedList, in: composer)
        field.paste(nil)
        try await Self.turn(composer)
        #expect(Self.lines(composer) == [Line(.bullet, "**styled**"), Line(.bullet, "- two"), Line(.bullet, "three")])
        try await Self.undo(composer)
        #expect(Self.lines(composer) == [Line(.bullet)])
    }

    /// A copy from a composer is its plain words and, for a composer alone, its styles: pasted into one it comes back styled,
    /// whole lines as what they were and part of a line as words in the line it lands in.
    @Test func aCopyFromAComposerKeepsItsStyles() async throws {
        let composer = try Self.composer(), field = composer.field, board = Self.pasteboard()
        defer { board.releaseGlobally() }
        field.pasteboard = board
        let composed = ComposedText([Line(.paragraph, [Span("a "), Span("bold", strong: true), Span(" word")]), Line(.bullet, [Span("item", emphasis: true)]), Line(.code, "x = 1")])
        field.load(composed)
        field.selectAll(nil)
        field.copy(nil)
        #expect(board.string(forType: .string) == "a bold word\nitem\nx = 1" && board.string(forType: ComposerField.composedType) == composed.markdown)
        let other = try Self.composer()
        other.field.pasteboard = board
        other.field.paste(nil)
        try await Self.turn(other)
        #expect(Self.lines(other) == composed.lines)
        try await Self.undo(other)
        #expect(Self.lines(other) == [Line(.paragraph)])
        try Self.select("bold w", in: composer)
        field.cut(nil)
        try await Self.turn(composer)
        #expect(field.string == "a ord\nitem\nx = 1" && board.string(forType: .string) == "bold w")
        other.field.load(ComposedText([Line(.quote, "said: ")]))
        other.field.paste(nil)
        try await Self.turn(other)
        #expect(Self.lines(other) == [Line(.quote, [Span("said: "), Span("bold", strong: true), Span(" w")])])
        for line in [Line(.bullet, "item"), Line(.bullet), Line(.code, "x")] {
            other.field.load(ComposedText([line]))
            other.field.setSelectedRange(NSRange(location: 0, length: 0))
            other.field.paste(nil)
            try await Self.turn(other)
            let pasted = line.kind == .code ? [Span("bold w" + line.text)] : [Span("bold", strong: true), Span(" w" + line.text)]
            #expect(Self.lines(other) == [Line(line.kind, pasted)], "words pasted at the start of a \(line.kind) line")
        }
    }

    /// An address pasted over selected words links them and leaves the words; pasted with nothing selected, or over a code
    /// block's words, it is words.
    @Test func anAddressPastedOverSelectedWordsLinksThem() async throws {
        let composer = try Self.composer(), field = composer.field, board = Self.pasteboard()
        defer { board.releaseGlobally() }
        field.pasteboard = board
        board.declareTypes([.string], owner: nil)
        board.setString("https://sail.dev/docs\n", forType: .string)
        try await Self.type("see the docs", in: composer)
        try Self.select("the docs", in: composer)
        field.paste(nil)
        try await Self.turn(composer)
        #expect(composer.text == "see [the docs](https://sail.dev/docs)")
        try await Self.undo(composer)
        #expect(composer.text == "see the docs")
        field.setSelectedRange(NSRange(location: 12, length: 0))
        board.declareTypes([.string], owner: nil)
        board.setString("https://sail.dev", forType: .string)
        field.paste(nil)
        try await Self.turn(composer)
        #expect(Self.lines(composer) == [Line(.paragraph, "see the docshttps://sail.dev")])
    }

    // MARK: What is drawn

    /// A list's markers, a quote's bar and a code block's ground stand beside their lines: a number counts from 1 in its list,
    /// and a block's ground starts at its first line and ends at its last. Inline code has its wash.
    @Test func whatStandsBesideTheLinesIsFoundFromTheirKinds() async throws {
        let composer = try Self.composer(), field = composer.field
        field.load(ComposedText([
            Line(.paragraph, [Span("run "), Span("make", code: true)]), Line(.numbered, "one"), Line(.numbered, "two"), Line(.bullet, "dot"), Line(.numbered, "again"),
            Line(.quote, "said"), Line(.code, "a"), Line(.code, "b"), Line(.bullet),
        ]))
        composer.frame.size.height = composer.fit(600)
        composer.layoutSubtreeIfNeeded()
        let found = field.decorations(in: field.bounds)
        #expect(found.map(\.kind) == [.numbered, .numbered, .bullet, .numbered, .quote, .code, .code, .bullet])
        #expect(found.map(\.ordinal) == [1, 2, nil, 1, nil, nil, nil, nil])
        #expect(found.filter { $0.kind == .code }.map(\.first) == [true, false] && found.filter { $0.kind == .code }.map(\.last) == [false, true])
        #expect(zip(found, found.dropFirst()).allSatisfy { $0.bottom <= $1.top && $0.top < $0.bottom && $0.baseline > $0.top && $0.baseline < $0.bottom })
        let lower = field.decorations(in: NSRect(x: 0, y: try #require(found.dropFirst().first).top + 1, width: field.bounds.width, height: 2))
        #expect(lower.first?.ordinal == 2, "a number is counted from its list's start, not from the part drawn")
        let washes = field.washes(in: field.bounds)
        #expect(washes.count == 1 && (washes.first?.minX ?? 0) > 10 && (washes.first?.maxY ?? 100) <= ComposerView.lineHeight + 4)
        #expect(field.rooms.top == 0 && field.rooms.bottom == 0)
        field.load(ComposedText([Line(.code, "first"), Line(.code)]))
        #expect(field.rooms.top == ComposerDress.codeRoom.y && field.rooms.bottom == ComposerDress.codeRoom.y, "a code block at the text's ends keeps its ground's room")
        let block = field.decorations(in: field.bounds)
        #expect(block.map(\.kind) == [.code, .code] && block.first?.top == ComposerDress.codeRoom.y)
        #expect(field.textHeight(560) == 2 * ComposerDress.codeRoom.y + 2 * TextStyle.code.lineHeight)
    }

    /// A change of look draws the field's words and what stands beside them in the new look's inks, and neither edits its text
    /// nor lays anything out.
    @Test func aChangeOfLookRedrawsAndEditsNothing() async throws {
        let composer = try Self.composer(), field = composer.field
        let window = LookSwitchTests.window(FlippedView(), NSSize(width: 600, height: 400))
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(composer)
        composer.formatsPressed()
        field.load(ComposedText([Line(.paragraph, [Span("a "), Span("b", strong: true), Span(" "), Span("c", code: true), Span(" "), Span("d", link: URL(string: "https://sail.dev"))]), Line(.bullet, "e"), Line(.quote, "f"), Line(.code, "g")]))
        composer.frame = NSRect(x: 0, y: 0, width: 600, height: composer.fit(600))
        let found = try LookSwitchTests.laidOut(by: { composer.look = $0 }, in: window, from: .light)
        #expect(found.isEmpty, "\(found.joined(separator: "; "))")
        func ink(_ index: Int) throws -> (text: NSColor?, underline: NSColor?) {
            let layout = try #require(field.layoutManager)
            var range = NSRange()
            let drawn = field.layoutManager(layout, shouldUseTemporaryAttributes: [:], forDrawingToScreen: true, atCharacterIndex: index, effectiveRange: &range)
            return (drawn?[.foregroundColor] as? NSColor, drawn?[.underlineColor] as? NSColor)
        }
        composer.look = .dark
        #expect(try ink(0).text == NSColor(Look.dark.text) && ink(0).underline == nil && ink(6).underline == NSColor(ConversationPaint.linkUnderline(.dark)))
        composer.look = .light
        #expect(try ink(0).text == NSColor(Look.light.text) && ink(6).underline == NSColor(ConversationPaint.linkUnderline(.light)))
    }

    // MARK: What a key costs

    /// A key typed into a draft as long as a message may be dresses its own paragraph and the one after it, and lays the
    /// composer out once: nothing is done for the rest of the draft.
    @Test func aKeyInALongDraftDressesItsOwnParagraphAlone() async throws {
        let composer = try Self.composer(), field = composer.field
        let window = LookSwitchTests.window(FlippedView(), NSSize(width: 600, height: 900))
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(composer)
        let line = "Every line of this long draft has **strong** words, `code` and a [link](https://sail.dev) in it."
        var lines: [String] = []
        while lines.joined(separator: "\n").utf16.count + line.utf16.count < ComposerBox.longest - 200 {
            lines.append(lines.count % 7 == 3 ? "- " + line : line)
        }
        composer.text = lines.joined(separator: "\n")
        let length = try #require(field.textStorage?.length)
        try #require(composer.text.utf16.count > ComposerBox.longest - 600 && Self.lines(composer).count > 100)
        composer.frame = NSRect(x: 0, y: 0, width: 600, height: composer.fit(600))
        composer.layoutSubtreeIfNeeded()
        for place in [length / 2, 0, length] {
            field.setSelectedRange(NSRange(location: place, length: 0))
            let dressed = field.restyled, passes = LayoutPasses.ran[ObjectIdentifier(ComposerView.self)]?.passes ?? 0
            for key in "word *so* " {
                field.insertText(String(key), replacementRange: field.selectedRange())
                composer.layoutSubtreeIfNeeded()
            }
            let cost = field.restyled - dressed, laid = (LayoutPasses.ran[ObjectIdentifier(ComposerView.self)]?.passes ?? 0) - passes
            #expect(cost <= 2 * 10 + 2, "ten keys at \(place) dressed \(cost) paragraphs")
            #expect(laid <= 10 + 1, "ten keys at \(place) laid the composer out \(laid) times")
        }
        #expect(field.string.contains("word so"), "the mark typed made its style in the long draft")
    }

    /// Words that outgrow the composer scroll in it, the caret's line kept in sight as they are typed, a code block's last line
    /// with the room under it.
    @Test func theCaretStaysInSightAsTheWordsOutgrowTheComposer() async throws {
        let composer = try Self.composer(), field = composer.field
        let window = LookSwitchTests.window(FlippedView(), NSSize(width: 600, height: 400))
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(composer)
        composer.pane = 300
        for format in [ComposerFormat.bulletedList, .codeBlock] {
            field.load(ComposedText())
            field.apply(format)
            for line in 0 ..< 12 {
                field.insertText("line \(line)", replacementRange: NSRange(location: NSNotFound, length: 0))
                field.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
                composer.frame = NSRect(x: 0, y: 0, width: 600, height: composer.fit(600))
                composer.layoutSubtreeIfNeeded()
            }
            #expect(field.frame.height > composer.fieldScroll.frame.height + 40, "the words did not outgrow the composer: \(field.frame.height) in \(composer.fieldScroll.frame.height)")
            #expect(field.caretInSight, "\(format): the caret's line \(field.visibleRect) is out of sight")
            field.setSelectedRange(NSRange(location: 0, length: 0))
            #expect(!field.caretInSight || field.visibleRect.minY < 1)
        }
    }

    // MARK: Send, the limit, the row

    /// Send gives the words as Markdown, an empty line at their end left behind; words longer than a message may be are not
    /// sent, the line above the composer saying by how much, until they change.
    @Test func sendGivesMarkdownAndRefusesWordsTooLong() async throws {
        let composer = try Self.composer(), field = composer.field
        var sent: [String] = []
        composer.onSend = { sent.append($0) }
        field.load(ComposedText([Line(.paragraph, [Span("ship "), Span("it", strong: true)]), Line(.bullet, "a_b"), Line(.bullet)]))
        composer.textChanged()
        composer.sendPressed()
        #expect(sent == ["ship **it**\n\n- a_b"])
        composer.text = String(repeating: "word ", count: 3200) + "*"
        try #require(composer.text.utf16.count == ComposerBox.longest + 1, "\(composer.text.utf16.count)")
        composer.sendPressed()
        #expect(sent.count == 1 && !composer.notice.isHidden && composer.notice.stringValue == "A message is at most 16,000 characters. This one is 1 over.")
        field.setSelectedRange(NSRange(location: 0, length: 5))
        field.delete(nil)
        try await Self.turn(composer)
        #expect(composer.notice.isHidden)
        composer.sendPressed()
        #expect(sent.count == 2 && sent.last?.utf16.count == ComposerBox.longest - 4)
        field.load(ComposedText([Line(.bullet)]))
        composer.textChanged()
        #expect(!composer.send.isEnabled, "an empty item is nothing to send")
    }

    /// `Aa` shows and hides the formatting row, a choice kept on this Mac; each of its buttons is named, by its key too while the
    /// field holds the keys, and is on while the selection has its format; `@` types one where it starts a word.
    @Test func theFormattingRowIsShownByAaAndKeptOnThisMac() async throws {
        let suite = "sail.tests.composer.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let composer = try Self.composer(defaults: defaults), field = composer.field
        let window = LookSwitchTests.window(FlippedView(), NSSize(width: 600, height: 400))
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(composer)
        #expect(composer.formatBar.isHidden && !composer.formats.held && composer.formats.tip == ComposerView.showFormatting)
        let short = composer.fit(600)
        composer.formatsPressed()
        #expect(!composer.formatBar.isHidden && composer.formats.held && composer.formats.tip == ComposerView.hideFormatting)
        #expect(composer.fit(600) == short + ComposerView.bar + ComposerView.barGap && defaults.bool(forKey: ComposerView.formattingKey))
        #expect(try !Self.composer(defaults: defaults).formatBar.isHidden, "the choice is kept on this Mac")
        #expect(composer.formatBar.buttons.map { $0.accessibilityLabel() } == ["Bold", "Italic", "Strikethrough", "Link", "Numbered list", "Bulleted list", "Quote", "Code", "Code block"])
        #expect(composer.formatBar.button(.bold)?.tip == "Bold" && composer.formatBar.button(.codeBlock)?.tip == "Code block" && composer.mention.accessibilityLabel() == ComposerView.mentionSomeone)
        try #require(window.makeFirstResponder(field))
        try await Self.type("ship it", in: composer)
        try Self.select("it", in: composer)
        try Self.press(.bold, in: composer)
        try await Self.turn(composer)
        try Self.press(.quote, in: composer)
        try await Self.turn(composer)
        #expect(composer.text == "> ship **it**")
        #expect(zip(ComposerFormat.allCases, composer.formatBar.buttons).filter(\.1.held).map(\.0) == [.bold, .quote])
        field.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(zip(ComposerFormat.allCases, composer.formatBar.buttons).filter(\.1.held).map(\.0) == [.quote])
        #expect(try #require(composer.formatBar.button(.link)).isEnabled == false && composer.formatBar.button(.link)?.tip == ComposerFormat.selectToLink)
        field.setSelectedRange(NSRange(location: 7, length: 0))
        composer.mentionPressed()
        try await Self.turn(composer)
        #expect(field.string == "ship it @")
        field.load(ComposedText())
        composer.mentionPressed()
        try await Self.turn(composer)
        #expect(field.string == "@")
        composer.formatsPressed()
        #expect(composer.formatBar.isHidden && !defaults.bool(forKey: ComposerView.formattingKey))
    }

    /// VoiceOver is told what the caret's line is as it becomes another kind.
    @Test func voiceOverIsToldALinesKind() async throws {
        let composer = try Self.composer(), field = composer.field
        field.load(ComposedText([Line(.paragraph, "a"), Line(.bullet, "b"), Line(.numbered, "c"), Line(.quote, "d"), Line(.code, "e")]))
        var said: [String?] = []
        for place in [0, 2, 4, 6, 8, 0] {
            field.setSelectedRange(NSRange(location: place, length: 0))
            said.append(field.saidKind)
        }
        #expect(said == ["Paragraph", "Bulleted list item", "Numbered list item", "Quote", "Code block", "Paragraph"])
    }
}
