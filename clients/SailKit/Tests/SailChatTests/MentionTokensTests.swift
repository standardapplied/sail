@testable import SailChat
import Foundation
import Testing

/// A mention as a message's text carries it (WIRE.md section 4s, K1h): written by the composer as its member's id, read back as
/// their name as it is now.
@Suite struct MentionTokensTests {
    typealias Line = ComposedText.Line
    typealias Span = ComposedText.Span

    private static let names = ["codex": "Codex", "fde_02": "Bob Stone", "claude-code": "Claude Code"]

    private static func name(_ id: String) -> String? {
        names[id]
    }

    @Test func aTokenOfAMemberIsNamedAndTheWordsAroundItStand() {
        #expect(MentionTokens.parts("<@codex> review this with <@fde_02>.", name: Self.name) == [
            .mention(id: "codex", name: "Codex"), .words(" review this with "), .mention(id: "fde_02", name: "Bob Stone"), .words("."),
        ])
        #expect(MentionTokens.named("<@codex> review this with <@fde_02>.", by: Self.name) == "@Codex review this with @Bob Stone.")
        #expect(MentionTokens.parts("no one named", name: Self.name) == [.words("no one named")] && MentionTokens.parts("", name: Self.name) == [.words("")])
        #expect(MentionTokens.named("<@codex><@claude-code>", by: Self.name) == "@Codex@Claude Code")
    }

    @Test func aTokenThatNamesNoMemberIsShownAsTyped() {
        #expect(MentionTokens.named("ask <@nobody> and <@codex>", by: Self.name) == "ask <@nobody> and @Codex")
        #expect(MentionTokens.parts("<@nobody>", name: Self.name) == [.words("<@nobody>")])
    }

    @Test func whatIsNoTokenStaysAsItIs() {
        for text in ["<@>", "<@ codex>", "<@co dex>", "<@codex", "a <@b <c>", "<@" + String(repeating: "a", count: 129) + ">", "<codex>", "@codex"] {
            #expect(MentionTokens.named(text, by: { _ in "Someone" }) == text, "\(text) was read as a token")
            #expect(MentionTokens.ids(in: text).isEmpty)
        }
        #expect(MentionTokens.named("<@a <@codex>", by: Self.name) == "<@a @Codex", "a token after a broken one is still read")
    }

    /// The composer escapes a `<@` a person typed: those are their words, not a mention; a backslash that is itself escaped
    /// escapes nothing.
    @Test func anEscapedTokenIsThePersonsOwnWords() {
        #expect(MentionTokens.named(#"\<@codex> and <@codex>"#, by: Self.name) == #"\<@codex> and @Codex"#)
        #expect(MentionTokens.named(#"\\<@codex>"#, by: Self.name) == #"\\@Codex"#)
        #expect(MentionTokens.named(#"\\\<@codex>"#, by: Self.name) == #"\\\<@codex>"#)
        #expect(MentionTokens.ids(in: #"\<@codex>"#).isEmpty)
    }

    @Test func theIdsATextNamesAreEachOnceInTheOrderTheyStand() {
        #expect(MentionTokens.ids(in: "<@fde_02> then <@codex>, <@fde_02> again, <@unknown>") == ["fde_02", "codex", "unknown"])
        #expect(MentionTokens.token("fde_02") == "<@fde_02>" && MentionTokens.shown("Bob Stone") == "@Bob Stone")
    }

    // MARK: What the composer writes

    private func written(_ lines: Line...) -> String {
        ComposedText(lines).markdown
    }

    @Test func aMentionIsWrittenAsItsMembersIdAndNeverEscaped() {
        let bob = Span("@Bob Stone", mention: "fde_02"), codex = Span("@Codex", mention: "codex")
        #expect(written(Line(.paragraph, [codex, Span(" review this with "), bob, Span(".")])) == "<@codex> review this with <@fde_02>.")
        #expect(written(Line(.paragraph, [Span("thanks "), bob])) == "thanks <@fde_02>")
        #expect(written(Line(.bullet, [codex, Span(" builds")]), Line(.quote, [bob, Span(" said so")])) == "- <@codex> builds\n\n> <@fde_02> said so")
        #expect(MentionTokens.named(written(Line(.paragraph, [codex, Span(" and "), bob])), by: Self.name) == "@Codex and @Bob Stone")
    }

    /// What a person typed that looks like a token is escaped, beside a mention that is not: only the mention is read back as one.
    @Test func aTypedTokenBesideAMentionStaysThePersonsWords() {
        let text = written(Line(.paragraph, [Span("<@codex> is not "), Span("@Codex", mention: "codex"), Span(" <")]))
        #expect(text == #"\<@codex> is not <@codex> <"#)
        #expect(MentionTokens.named(text, by: Self.name) == #"\<@codex> is not @Codex <"#)
        #expect(written(Line(.paragraph, [Span("a\\"), Span("@Codex", mention: "codex")])) == #"a\\<@codex>"#)
        #expect(MentionTokens.ids(in: #"a\\<@codex>"#) == ["codex"])
    }

    @Test func aMentionKeepsTheStyleItStandsInAndNothingOfItMovesOutOfIt() {
        let codex = Span("@Codex", strong: true, mention: "codex")
        #expect(written(Line(.paragraph, [Span("ask "), codex, Span(" now")])) == "ask **<@codex>** now")
        #expect(written(Line(.paragraph, [Span("ask ", strong: true), codex, Span(" now", strong: true)])) == "**ask <@codex> now**")
        let linked = Span("@Codex", link: URL(string: "https://sail.dev"), mention: "codex")
        #expect(written(Line(.paragraph, [Span("see "), linked])) == "see [<@codex>](https://sail.dev)")
        #expect(ComposedText.flanked([Span("🎉"), codex]) == [Span("🎉"), codex], "the mention's @ was moved out of it")
        #expect(ComposedText.joined([codex, codex, Span("a", strong: true)]) == [codex, codex, Span("a", strong: true)], "a mention was joined to its neighbour")
    }

    @Test func aMentionsWordsCountAsWordsToSendAndInACodeLineTheyAreCode() {
        #expect(ComposedText([Line(.paragraph, [Span("@Codex", mention: "codex")])]).hasWords)
        #expect(written(Line(.code, [Span("@Codex", mention: "codex")])) == "```\n@Codex\n```")
    }

    #if canImport(Darwin)
    /// The conversation reads the Markdown: a token is a run of its own that names its member, in the style it stands in; one in
    /// code, one escaped and one that names no member are words as typed.
    @Test func aMessagesTokensAreRunsThatNameTheirMembers() {
        func run(_ text: String, strong: Bool = false, code: Bool = false, mention: Bool = false) -> InlineText.Run {
            InlineText.Run(text: text, strong: strong, code: code, mention: mention)
        }
        #expect(InlineText.runs("<@codex> review **this with <@fde_02>** now", name: Self.name) == [
            run("@Codex", mention: true), run(" review "), run("this with ", strong: true), run("@Bob Stone", strong: true, mention: true), run(" now"),
        ])
        #expect(InlineText.runs("run `<@codex>` or \\<@codex> or <@nobody>", name: Self.name) == [run("run "), run("<@codex>", code: true), run(" or <@codex> or <@nobody>")])
        #expect(InlineText.runs("<@codex> and <@codex>", name: Self.name) == [run("@Codex", mention: true), run(" and "), run("@Codex", mention: true)])
        #expect(InlineText.runs("<@codex> stays", name: nil) == [run("<@codex> stays")] && InlineText.runs("<@codex> stays") == [run("<@codex> stays")])
        #expect(InlineText.runs("plain **words**", name: Self.name) == InlineText.runs("plain **words**"))
    }

    /// What the composer writes for a mention is read back as that mention, whatever style it stands in.
    @Test func whatTheComposerWritesForAMentionReadsBackAsIt() {
        let lines = [
            Line(.paragraph, [Span("ask "), Span("@Bob Stone", strong: true, mention: "fde_02"), Span(" and "), Span("@Codex", emphasis: true, mention: "codex")]),
            Line(.paragraph, [Span("(", strong: true), Span("@Codex", strong: true, mention: "codex"), Span(")", strong: true)]),
            Line(.paragraph, [Span("<@codex> typed, then "), Span("@Codex", mention: "codex")]),
        ]
        for line in lines {
            let runs = InlineText.runs(ComposedText([line]).markdown, name: Self.name)
            #expect(runs.map(\.text).joined() == line.text, "\(ComposedText([line]).markdown) reads as \(runs.map(\.text))")
            #expect(runs.filter(\.mention).map(\.text) == line.spans.filter { $0.mention != nil }.map(\.text))
        }
    }
    #endif
}
