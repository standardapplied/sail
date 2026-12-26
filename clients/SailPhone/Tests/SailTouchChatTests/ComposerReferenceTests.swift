import Foundation
import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailTouchLook
import Testing
import UIKit
@testable import SailTouchChat

/// A thing referred to from the composer's words (WIRE.md 4zg): one unit as a mention is (put in whole, deleted whole, the caret
/// never inside it), its label alone in what is sent and the reference beside it, each thing once, at most 20, a 21st refused; spoken
/// as its words and its kind; kept in a draft and read back as it was, a draft kept before references were read as it always was.
@MainActor
@Suite("Composer references")
struct ComposerReferenceTests {
    private let model = ComposerReference(ref: MessageRef(kind: .known(.artifact), id: "art_q4", label: "Northwind Q4 board model"), symbol: .sheet)
    private let pricing = ComposerReference(ref: MessageRef(kind: .known(.file), id: "docs/northwind/pricing.md", label: "pricing.md"), symbol: .document)

    private func controller(_ markdown: String) -> ComposerController {
        let controller = ComposerController(look: .light)
        controller.textView.history.groupsByEvent = false
        controller.textView.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        controller.load(markdown: markdown, name: { _ in nil })
        return controller
    }

    @Test("a picked thing is one unit and a space, sent as its label's words with the reference beside them")
    func insert() {
        let controller = controller("Compare @north")
        #expect(controller.query?.typed == "north")
        #expect(controller.insertReference(model))
        let storage = controller.textView.textStorage
        #expect(storage.string == "Compare " + model.shown + " ")
        #expect(model.shown == "\u{FFFC}\u{202F}Northwind\u{00A0}Q4\u{00A0}board\u{00A0}model")
        #expect(controller.textView.selectedRange == NSRange(location: storage.length, length: 0))
        #expect(storage.attribute(.attachment, at: 8, effectiveRange: nil) is ReferenceGlyph)
        #expect(controller.markdown == "Compare Northwind Q4 board model ")
        #expect(controller.references == [model.ref])
        #expect(controller.query == nil)
    }

    @Test("deleting any of a reference deletes all of it, and the caret never stands inside it")
    func deleteWhole() {
        let controller = controller("see @no")
        controller.insertReference(model)
        let storage = controller.textView.textStorage
        let unit = (storage.string as NSString).range(of: model.shown)
        let allowed = controller.textView(controller.textView, shouldChangeTextIn: NSRange(location: NSMaxRange(unit) - 1, length: 1), replacementText: "")
        #expect(!allowed && storage.string == "see  ")
        #expect(controller.references == [])
        controller.textView.history.undo()
        #expect(controller.references == [model.ref])
        controller.textView.selectedRange = NSRange(location: unit.location + 3, length: 0)
        #expect(controller.textView.selectedRange == NSRange(location: unit.location, length: 0))
    }

    @Test("VoiceOver hears a reference as its words and its kind, never its glyph")
    func spoken() {
        let controller = controller("Compare @no")
        controller.insertReference(model)
        #expect(ComposerEditing.spoken(controller.textView.textStorage) == "Compare Northwind Q4 board model, artifact ")
        #expect(controller.textView.accessibilityValue == "Compare Northwind Q4 board model, artifact ")
    }

    @Test("a thing twice is sent once; twenty is the most, a twenty-first refused and one already there taken")
    func capped() {
        let controller = controller("@a")
        controller.insertReference(model)
        controller.textView.insertText("and @b")
        controller.insertReference(model)
        #expect(controller.references == [model.ref])
        for index in 1 ..< MessageRef.most {
            controller.textView.insertText("@x")
            let other = ComposerReference(ref: MessageRef(kind: .known(.thread), id: "t\(index)", label: "T\(index)"), symbol: .hash)
            #expect(controller.insertReference(other))
        }
        #expect(controller.references.count == MessageRef.most && controller.referencesFull)
        controller.textView.insertText("@x")
        #expect(!controller.insertReference(pricing), "the twenty-first is refused")
        #expect(controller.insertReference(model), "one already referred to is taken: it sends nothing more")
        #expect(controller.references.count == MessageRef.most)
    }

    @Test("a kept draft holds its references and its mentions, and reads back as it was")
    func draftRoundTrip() {
        let controller = controller("Compare @no")
        controller.insertReference(model)
        controller.textView.insertText("with @pr")
        controller.insertReference(pricing)
        let draft = controller.draft
        #expect(draft == "Compare [Northwind Q4 board model](sail-ref:artifact/art_q4?glyph=tablecells) with [pricing.md](sail-ref:file/docs%2Fnorthwind%2Fpricing.md?glyph=doc) ")
        // A line's last space is the Markdown reader's to drop, as it is a kept mention's.
        let again = self.controller(draft)
        #expect(again.references == [model.ref, pricing.ref])
        #expect(again.markdown == controller.markdown.trimmingCharacters(in: .whitespaces))
        #expect(again.draft == draft.trimmingCharacters(in: .whitespaces))
        #expect(ComposerEditing.references(in: again.textView.textStorage).map(\.symbol) == [.sheet, .document])
    }

    @Test("a label's own brackets and backslashes survive the draft, beside a mention and a style")
    func draftMarks() {
        let odd = ComposerReference(ref: MessageRef(kind: .known(.skill), id: "sk_1", label: #"Tax [EU] \ rules"#), symbol: .skill)
        let controller = ComposerController(look: .light)
        controller.textView.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        controller.load(markdown: "**ask** <@p-jon> about @t", name: { $0 == "p-jon" ? "Jon" : nil })
        #expect(controller.insertReference(odd))
        let draft = controller.draft
        #expect(draft.contains("<@p-jon>"))
        let again = ComposerController(look: .light)
        again.load(markdown: draft, name: { $0 == "p-jon" ? "Jon" : nil })
        #expect(again.references == [odd.ref])
        #expect(again.markdown.hasPrefix("**ask** <@p-jon> about Tax "))
        #expect(again.markdown == controller.markdown.trimmingCharacters(in: .whitespaces))
    }

    @Test("a draft kept before references were, and a link of any other kind, read as they always did")
    func olderDrafts() {
        let controller = controller("Plain **words** and [a link](https://example.com)")
        #expect(controller.references == [])
        #expect(controller.markdown == "Plain **words** and [a link](https://example.com)")
        let unknown = self.controller("[x](sail-ref:portal/abc)")
        #expect(unknown.references == [])
    }

    @Test("words typed as a reference's link stay words through a draft; a backslash before a real one is a backslash")
    func typedLinks() {
        let typed = controller("")
        typed.textView.insertText("See [x](sail-ref:skill/abc) now")
        let again = controller(typed.draft)
        #expect(again.references == [])
        #expect(again.markdown == typed.markdown)
        let escaped = [#"\[x](sail-ref:skill/abc)"#, #"\\\[x](sail-ref:skill/abc)"#]
        #expect(escaped.map { ComposerDraft.composed($0, name: { _ in nil }).references.count } == [0, 0], "an odd run of backslashes escapes the [")
        let doubled = ComposerDraft.composed(#"a\\[x](sail-ref:skill/abc)"#, name: { _ in nil })
        #expect(doubled.references.map(\.value.ref) == [MessageRef(kind: .known(.skill), id: "abc", label: "x")], "an even run is backslashes alone")
    }

    @Test("a label's brackets, parentheses and backslashes and a path's slashes, query marks and spaces survive the draft exactly")
    func draftExact() {
        let odd = ComposerReference(ref: MessageRef(kind: .known(.file), id: "docs/a b/c?d=1&e#f.md", label: #"a]b)c\d [e"#), symbol: .document)
        let controller = controller("see @x")
        #expect(controller.insertReference(odd))
        let again = self.controller(controller.draft)
        #expect(again.references == [odd.ref])
        #expect(again.draft == controller.draft.trimmingCharacters(in: .whitespaces))
    }

    @Test("in a code block a reference is its label's words")
    func inCode() {
        let styled = NSMutableAttributedString(attributedString: ComposerStyle.unit(model, attributes: [ComposerStyle.kind: ComposedText.Kind.code.boxed]))
        let composed = ComposerStyle.composed(styled, last: .paragraph)
        #expect(composed.lines.first?.spans.map(\.text) == ["Northwind Q4 board model"])
    }
}
