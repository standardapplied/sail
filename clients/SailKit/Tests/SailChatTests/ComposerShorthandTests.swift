@testable import SailChat
import Testing

/// The marks a person types in place of a formatting button: what starts a block and what closes styled words.
@Suite struct ComposerShorthandTests {
    @Test func aMarkAtALinesStartStartsABlock() {
        #expect(ComposerShorthand.block("- ") == .bullet && ComposerShorthand.block("* ") == .bullet)
        #expect(ComposerShorthand.block("1. ") == .numbered && ComposerShorthand.block("> ") == .quote && ComposerShorthand.block("```") == .code)
    }

    @Test(arguments: ["-", "2. ", "a- ", " - ", "``", "````", ">", "+ ", ""])
    func anythingElseStartsNone(_ typed: String) {
        #expect(ComposerShorthand.block(typed) == nil)
    }

    @Test func aClosingMarkStylesTheWordsItCloses() {
        #expect(ComposerShorthand.closed("say **hello there**") == .init(style: .strong, open: 4 ..< 6, close: 17 ..< 19))
        #expect(ComposerShorthand.closed("*now*") == .init(style: .emphasis, open: 0 ..< 1, close: 4 ..< 5))
        #expect(ComposerShorthand.closed("is _it_") == .init(style: .emphasis, open: 3 ..< 4, close: 6 ..< 7))
        #expect(ComposerShorthand.closed("(~~gone~~") == .init(style: .struck, open: 1 ..< 3, close: 7 ..< 9))
        #expect(ComposerShorthand.closed("run `a * b_c `") == .init(style: .code, open: 4 ..< 5, close: 13 ..< 14))
        #expect(ComposerShorthand.closed("😀 **né**")?.words == 5 ..< 7)
    }

    /// A mark closes nothing where none opens at a word's start, where it does not stand alone, or where the words would start or
    /// end with a space or be none: sums, names and marks half typed stand as typed.
    @Test(arguments: [
        "2*3*", "file_name_", "a * b*", "*a *", "**", "****", "**a*", "*a**", "``", "~~a~", "word", "", "x**y**", "__a__",
    ])
    func aMarkThatClosesNothingStands(_ line: String) {
        #expect(ComposerShorthand.closed(line) == nil)
    }
}
