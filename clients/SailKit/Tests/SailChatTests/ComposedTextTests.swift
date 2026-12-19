@testable import SailChat
import Foundation
import Testing

/// What a person composes, written as the Markdown that is sent and read back from it.
@Suite struct ComposedTextTests {
    typealias Line = ComposedText.Line
    typealias Span = ComposedText.Span

    private func written(_ lines: Line...) -> String {
        ComposedText(lines).markdown
    }

    /// Plain words are sent as they were typed: nothing is escaped that Markdown would not read.
    @Test func plainWordsStandAsTyped() {
        #expect(written(Line(.paragraph, "Rename file_name to new_name, then 2 * 3 < 7 and a ~ b.")) == "Rename file_name to new_name, then 2 * 3 < 7 and a ~ b.")
        #expect(written(Line(.paragraph, "one"), Line(.paragraph, "two")) == "one\ntwo")
        #expect(written(Line(.paragraph, "one"), Line(), Line(), Line(.paragraph, "two")) == "one\n\ntwo")
        #expect(written(Line(), Line(.paragraph, "  "), Line(.paragraph, "words"), Line()) == "words")
    }

    /// A mark typed as a word is escaped where Markdown would read it.
    @Test func typedMarksAreEscaped() {
        #expect(written(Line(.paragraph, "a *b* and _c_ and `d` and [e](f) and ~~g~~ ~ h")) == #"a \*b\* and \_c\_ and \`d\` and \[e](f) and \~\~g\~\~ ~ h"#)
        #expect(written(Line(.paragraph, "<b> <@id> </p> <!-- a\\*")) == #"\<b> \<@id> \</p> \<!-- a\\\*"#)
        #expect(written(Line(.paragraph, "# not a heading")) == "\\# not a heading")
        #expect(written(Line(.paragraph, "#hashtag"), Line(.paragraph, "- dash"), Line(.paragraph, "-5 degrees")) == "#hashtag\n\\- dash\n-5 degrees")
        #expect(written(Line(.paragraph, "1. first"), Line(.paragraph, "2) second"), Line(.paragraph, "3.14")) == "1\\. first\n2\\) second\n3.14")
        #expect(written(Line(.paragraph, "> quoted"), Line(.paragraph, "---"), Line(.paragraph, "===")) == "\\> quoted\n\\---\n\\===")
    }

    /// Each style is its Markdown; a styled run's spaces stay outside its marks; marks close inside out.
    @Test func stylesAreTheirMarks() {
        #expect(written(Line(.paragraph, [Span("a "), Span("bold", strong: true), Span(" and "), Span("stressed", emphasis: true), Span(" and "), Span("struck", struck: true)])) == "a **bold** and *stressed* and ~~struck~~")
        #expect(written(Line(.paragraph, [Span("say "), Span(" hello ", strong: true), Span("now")])) == "say  **hello** now")
        #expect(written(Line(.paragraph, [Span("a ", strong: true), Span("b", strong: true, emphasis: true), Span(" c", emphasis: true)])) == "**a** ***b*** *c*")
        #expect(written(Line(.paragraph, [Span("see ", strong: true), Span("the docs", strong: true, link: URL(string: "https://sail.dev/a b)"))])) == "**see [the docs](<https://sail.dev/a%20b)>)**")
    }

    /// A mark never opens or closes against a word from punctuation, where Markdown would not read it: the punctuation at a styled
    /// word's edge is left outside the style.
    @Test func marksStandAgainstWords() {
        #expect(written(Line(.paragraph, [Span("un"), Span("(done)", strong: true), Span("ly")])) == "un(**done**)ly")
        #expect(written(Line(.paragraph, [Span("it is "), Span("(done)", strong: true), Span(" now")])) == "it is **(done)** now")
        #expect(written(Line(.paragraph, [Span("a\\", strong: true), Span("b")])) == "**a**\\b")
    }

    /// Code is in backticks longer than any it holds, its words as typed.
    @Test func codeKeepsItsWords() {
        #expect(written(Line(.paragraph, [Span("run "), Span("a*b_c", code: true)])) == "run `a*b_c`")
        #expect(written(Line(.paragraph, [Span("x`y", code: true), Span(" "), Span("`z`", code: true)])) == "``x`y`` `` `z` ``")
        #expect(written(Line(.code, "let a = `b`"), Line(.code, ""), Line(.code, "```")) == "````\nlet a = `b`\n\n```\n````")
    }

    /// Lists, quotes and code are blocks, a blank line between two of different kinds.
    @Test func blocksAreSetApart() {
        let text = written(
            Line(.paragraph, "Steps:"), Line(.numbered, "build"), Line(.numbered, [Span("test", strong: true)]), Line(.bullet, "a"), Line(.bullet, "b"),
            Line(.quote, "said"), Line(.quote, ""), Line(.quote, "# so"), Line(.code, "x"), Line(.paragraph, "done")
        )
        #expect(text == "Steps:\n\n1. build\n2. **test**\n\n- a\n- b\n\n> said\n>\n> \\# so\n\n```\nx\n```\n\ndone")
    }

    /// Blank words go nowhere.
    @Test func blankLinesAreNoneToSend() {
        #expect(!ComposedText([Line(), Line(.paragraph, " ")]).hasWords && ComposedText([Line(.bullet, "a")]).hasWords && !ComposedText().hasWords)
        #expect(ComposedText().markdown.isEmpty)
    }

    #if canImport(Darwin)
    /// Styles that Markdown cannot write as composed (two that change inside one word) are dropped before a word is: the words go as
    /// typed.
    @Test func wordsOutliveTheirStyles() {
        let text = written(Line(.paragraph, [Span("a", strong: true), Span("b", strong: true, emphasis: true), Span("c", emphasis: true)]))
        #expect(ComposedText(markdown: text).lines.map(\.text) == ["abc"])
    }

    /// What is written is read back as it was composed.
    @Test func whatIsWrittenIsReadBack() {
        let composed = [
            ComposedText([Line(.paragraph, "Rename file_name, 2 * 3 < 7, a *b* _c_ `d` [e](f) ~~g~~ <b> # x")]),
            ComposedText([Line(.paragraph, [Span("a "), Span("bold", strong: true), Span(" "), Span("both", strong: true, emphasis: true), Span("half", emphasis: true), Span(" x"), Span("y", struck: true)])]),
            ComposedText([Line(.paragraph, [Span("un", emphasis: true), Span("believable "), Span("a`b", code: true), Span(" "), Span("docs", link: URL(string: "https://sail.dev/x"))])]),
            ComposedText([Line(.paragraph, "one"), Line(.paragraph, "two"), Line(), Line(.paragraph, "# three"), Line(.paragraph, "- four"), Line(.paragraph, "1. five")]),
            ComposedText([Line(.paragraph, "Steps:"), Line(.numbered, "build"), Line(.numbered, "test"), Line(.bullet, "a"), Line(.quote, "said"), Line(.code, "let a = `b`"), Line(.code, "  indented"), Line(.paragraph, "done")]),
        ]
        for text in composed {
            let read = ComposedText(markdown: text.markdown)
            #expect(read.markdown == text.markdown, "\(text.markdown)")
            #expect(read.lines.map(\.kind) == text.lines.map(\.kind), "\(text.markdown)")
            #expect(read.lines.map { ComposedText.joined($0.spans) } == text.lines.map { ComposedText.joined($0.spans) }, "\(text.markdown)")
        }
    }

    /// Words of marks and letters in every style come back as composed, whatever stands beside what.
    @Test func anyWordsInAnyStyleComeBack() {
        var seed: UInt64 = 0x5A11
        func next(_ below: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(below))
        }
        let pieces = ["a", "b", "word", " ", " ", "*", "_", "`", "~", "[", "]", "(", ")", "<", ">", "#", "-", "1.", "\\", "!", "@x", "é", "🙂"]
        var styled = 0, kept = 0
        for _ in 0 ..< 2000 {
            let spans = (0 ..< 1 + next(5)).map { _ -> Span in
                let text = (0 ..< 1 + next(4)).compactMap { _ in pieces.dropFirst(next(pieces.count)).first }.joined()
                let style = next(6)
                return Span(text, strong: style == 1 || style == 4, emphasis: style == 2 || style == 4, struck: style == 3, code: style == 5)
            }
            let words = spans.map(\.text).joined()
            guard !words.allSatisfy(\.isWhitespace) else { continue }
            let text = ComposedText([Line(.paragraph, spans)]), read = ComposedText(markdown: text.markdown)
            #expect(read.lines.map { $0.text.trimmingCharacters(in: .whitespaces) } == [words.trimmingCharacters(in: .whitespaces)], "\(text.markdown)")
            guard spans.contains(where: { $0.strong || $0.emphasis || $0.struck }) else { continue }
            styled += 1
            if read.lines.flatMap(\.spans).contains(where: { $0.strong || $0.emphasis || $0.struck }) { kept += 1 }
        }
        #expect(kept * 10 >= styled * 6, "\(kept) of \(styled) lines of marks among punctuation kept a style")
    }
    #endif
}
