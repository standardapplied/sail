import SailChat
import SailTouchLook
import SwiftUI
import Testing
import UIKit
@testable import SailTouchChat

@Suite("Message text")
struct TextTests {
    @Test("runs map to attributes: strike, link, wells")
    func mapping() {
        let runs: [InlineText.Run] = [
            .init(text: "plain "), .init(text: "struck", struck: true), .init(text: " "), .init(text: "code", code: true),
            .init(text: " "), .init(text: "site", link: URL(string: "https://example.com")), .init(text: " "), .init(text: "@Jon", mention: true),
        ]
        let attributed = MessageInline.attributed(runs, look: .dark, words: TouchWords(.body, size: 17))
        #expect(String(attributed.characters) == "plain struck code site @Jon")
        let byText = Dictionary(attributed.runs.map { (String(attributed[$0.range].characters), $0) }, uniquingKeysWith: { first, _ in first })
        #expect(byText["struck"]?.strikethroughStyle == .single)
        #expect(byText["plain "]?.strikethroughStyle == nil)
        #expect(byText["code"]?.backgroundColor != nil)
        #expect(byText["@Jon"]?.backgroundColor != nil)
        #expect(byText["site"]?.link == URL(string: "https://example.com"))
        #expect(byText["site"]?.underlineStyle == .single)
        #expect(byText["plain "]?.backgroundColor == nil)
    }

    @Test("mention tokens become mention runs")
    func mentions() {
        let runs = MessageInline.runs("hi <@p-jon>!", names: ["p-jon": "Jon"])
        #expect(runs.contains { $0.mention && $0.text == "@Jon" })
    }

    @MainActor
    @Test("streaming keeps the settled blocks' places and values")
    func identity() {
        let stream = BlockStream()
        let full = "# Title\n\nFirst paragraph.\n\n- one\n- two\n\nLast words that keep arriving"
        var previous: [PlacedBlock] = []
        for end in stride(from: 1, through: full.count, by: 3) + [full.count] {
            let blocks = stream.blocks(for: String(full.prefix(end)))
            // Every block but the open ones is what it was, in the same place.
            for old in previous.dropLast(2) where blocks.indices.contains(old.id) { #expect(blocks[old.id] == old) }
            #expect(blocks.map(\.id) == Array(0 ..< blocks.count))
            previous = blocks
        }
        #expect(previous.count == 4)
        #expect(stream.blocks(for: "other") != previous)
    }

    @Test("a cursor stands after the last words of lists, quotes and code, and on its own after a table")
    func cursor() {
        #expect(PlacedBlock.endsInWords(.paragraph("a")))
        #expect(PlacedBlock.endsInWords(.code(language: "", text: "x")))
        #expect(PlacedBlock.endsInWords(.list(start: nil, items: [[.paragraph("a")], [.paragraph("b")]])))
        #expect(PlacedBlock.endsInWords(.quote([.paragraph("a")])))
        #expect(!PlacedBlock.endsInWords(.rule))
        #expect(!PlacedBlock.endsInWords(.table(.init(alignments: [.none], header: ["h"], rows: []))))
        #expect(!PlacedBlock.endsInWords(.list(start: nil, items: [])))
        #expect(PlacedBlock.endsInWords(MessageBlocks.split("- one\n- two").last!))
    }

    @MainActor
    @Test("code and mentions are marked as wells for the shared layout manager; the cursor is a run after the words")
    func wells() {
        let runs: [InlineText.Run] = [.init(text: "see "), .init(text: "ls", code: true), .init(text: " "), .init(text: "@Jon", mention: true), .init(text: " now", strong: true)]
        let words = RichInline.attributed(runs, look: .dark, style: .body, quiet: false, cursor: 0.5, traits: UITraitCollection())
        #expect(words.string == "see ls @Jon now\u{258D}")
        func marked(_ at: String) -> Bool {
            words.attribute(messageWell, at: (words.string as NSString).range(of: at).location, effectiveRange: nil) != nil
        }
        #expect(marked("ls") && marked("@Jon") && !marked("see") && !marked("now"))
        #expect(RichInline.attributed(runs, look: .dark, style: .body, quiet: false, cursor: nil, traits: UITraitCollection()).string == "see ls @Jon now")
    }

    @Test("a paragraph drawn again is not read again")
    func runsAreRemembered() {
        let words = "unique words for the cache \(UUID().uuidString) with `code` and <@p-jon>"
        let names = ["p-jon": "Jon"]
        #expect(!MessageInline.remembers(words, names: names))
        let first = MessageInline.runs(words, names: names)
        #expect(MessageInline.remembers(words, names: names))
        #expect(MessageInline.runs(words, names: names) == first)
        #expect(!MessageInline.remembers(words, names: ["p-jon": "Jonathan"]))
    }
}
