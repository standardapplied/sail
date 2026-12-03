import Foundation
import SailAPI
@testable import SailChat
import SailKitTestSupport
import Testing

@Suite struct ChatRowFormTests {
    static func rows(_ golden: String) throws -> [ChatModel.Row] {
        var model = ChatModel()
        model.take(try page(golden).items, ended: false)
        return model.rows
    }

    @Test func everyRowOfTheServersOwnItemsTakesOneForm() throws {
        var model = ChatModel()
        model.take(try written().items, ended: false)
        let forms = Set(model.rows.map(\.kind.form))
        #expect(forms.isSuperset(of: [.said, .text, .tool, .failed, .line, .signedOut]), "\(forms)")
        for row in model.rows {
            switch row.kind {
            case .said: #expect(row.kind.form == .said)
            case .text: #expect(row.kind.form == .text)
            case .tool: #expect(row.kind.form == .tool && row.kind.listed && !row.kind.asks)
            case let .request(request): #expect(row.kind.form == (request.asksOnACard ? .card : .line))
            case .note: #expect(row.kind.form == .line && !row.kind.listed)
            case .failed: #expect(row.kind.form == .failed && !row.kind.listed)
            case .signedOut: #expect(row.kind.form == .signedOut)
            }
        }
    }

    @Test func anOpenRequestAsksOnACardAndAnAnsweredOneFoldsIntoAListedLine() throws {
        let open = try #require(try Self.rows("chat-items-listed-needs-you").first { $0.kind.asks })
        #expect(open.kind.form == .card && !open.kind.listed)
        #expect(ChatWords.line(open.kind, harness: "Claude Code", person: "dana", on: .iPhone(.faceID)) == nil)
        guard case var .request(refused) = open.kind else { return }
        refused.closed = .refused
        let kept = ChatModel.Kind.request(refused)
        #expect(kept.form == .card && !kept.asks && !kept.listed, "a card the server refused an answer to waits for no answer")
        let answered = try Self.rows("chat-items-answered")
        let folded = try #require(answered.first { if case .request = $0.kind { true } else { false } })
        #expect(folded.kind.form == .line && folded.kind.listed && !folded.kind.asks)
        guard case let .request(request) = folded.kind else { return }
        let said = ChatWords.folded(request, harness: "Claude Code", person: "dana", on: .iPhone(.faceID))
        let line = try #require(ChatWords.line(folded.kind, harness: "Claude Code", person: "dana", on: .iPhone(.faceID)))
        #expect(line == ChatLine(words: said.line, tone: .tertiary, lead: said.asked, leadTone: .secondary) && line.words.hasPrefix(line.lead))
    }

    @Test func aNoteIsOneTertiaryLineAndARequestThisAppCannotReadSaysItNeedsThePerson() throws {
        let note = ChatModel.Kind.note(.stopped)
        #expect(ChatWords.line(note, harness: "Claude Code", person: nil, on: .mac) == ChatLine(words: "Stopped", tone: .tertiary, lead: "", leadTone: .tertiary))
        let unreadable = ChatModel.Kind.request(ChatModel.Request(asked: .unreadable))
        #expect(unreadable.form == .line && !unreadable.listed && !unreadable.asks)
        #expect(ChatWords.line(unreadable, harness: "Claude Code", person: nil, on: .mac) == ChatLine(words: ChatWords.unreadableAsking, tone: .secondary, lead: ChatWords.needsYou, leadTone: .needsYou))
        #expect(ChatWords.line(.said("hi"), harness: "Claude Code", person: nil, on: .mac) == nil)
    }

    /// A card's request on one line says that it needs the person once, then what the agent asks,
    /// for each thing asked; closed, it folds as an answered request does and needs no one.
    @Test func aCardOnOneLineSaysNeedsYouOnceAndFoldsOnceClosed() throws {
        var model = ChatModel()
        model.take(try page("chat-items-answered").items, ended: false)
        let asks = ["wants to run a command": Int64(6), "has a question": 12, "has a plan": 14]
        for (what, seq) in asks {
            var request = try #require(model.card(seq))
            request.closed = nil
            let line = ChatWords.cardLine(request, harness: "Claude Code", person: "dana", on: .iPhone(.faceID))
            #expect(line == ChatLine(words: "Needs you · Claude Code \(what)", tone: .secondary, lead: "Needs you", leadTone: .needsYou))
            #expect(line.words.components(separatedBy: ChatWords.needsYou).count == 2, "\(line.words)")
            request.closed = .refused
            let closed = ChatWords.cardLine(request, harness: "Claude Code", person: "dana", on: .iPhone(.faceID)), folded = ChatWords.folded(request, harness: "Claude Code", person: "dana", on: .iPhone(.faceID))
            #expect(closed == ChatLine(words: folded.line, tone: .tertiary, lead: folded.asked, leadTone: .secondary) && !closed.words.contains(ChatWords.needsYou), "\(closed.words)")
        }
        let waiting = try #require(try Self.rows("chat-items-listed-needs-you").first { $0.kind.asks })
        guard case let .request(open) = waiting.kind else { return }
        #expect(ChatWords.cardLine(open, harness: "Claude Code", person: "uday", on: .iPhone(.faceID)).words == "Needs you · Claude Code wants to run a command")
    }

    @Test func whatIsSendingAndNotQueuedIsPendingAndAChatWithNothingSaidIsBlank() {
        var model = ChatModel()
        #expect(model.blank && model.pending.isEmpty)
        _ = model.send("first")
        #expect(!model.blank && model.pending == ["first"])
    }

    @Test func aLinkOpensOnlyOverHttpHttpsOrMail() throws {
        let opened = ["https://example.com/d", "HTTP://example.com", "mailto:dock@example.com"], kept = ["javascript:alert(1)", "file:///etc/passwd", "sail://x", "example.com"]
        #expect(try opened.allSatisfy { InlineText.opens(try #require(URL(string: $0))) != nil })
        #expect(try kept.allSatisfy { InlineText.opens(try #require(URL(string: $0))) == nil })
    }

    #if canImport(Darwin)
    @Test func inlineMarkdownIsReadIntoRunsAndAnImageIsItsLinkNeverFetched() {
        let runs = InlineText.runs("plain **strong** *stressed* ~~struck~~ `code` [docs](https://example.com/d) [app](sail://x) ![pic](https://example.com/p.png)")
        func run(_ text: String) -> InlineText.Run? { runs.first { $0.text == text } }
        #expect(runs.map(\.text).joined() == "plain strong stressed struck code docs app pic")
        #expect(run("strong")?.strong == true && run("stressed")?.emphasis == true && run("struck")?.struck == true && run("code")?.code == true)
        #expect(run("docs")?.link?.absoluteString == "https://example.com/d" && run("app")?.link == nil && run("pic")?.link?.absoluteString == "https://example.com/p.png")
        #expect(run("plain ") == InlineText.Run(text: "plain "))
        #expect(InlineText.runs("two  spaces\nand a line").map(\.text).joined() == "two  spaces\nand a line")
    }
    #endif
}
