import Foundation
import SailChat
import SailDesign
import SailTouchLook
import Testing
import UIKit
@testable import SailTouchChat

@MainActor
@Suite("Composer")
struct ComposerTests {
    private func storage(_ text: String, kind: ComposedText.Kind = .paragraph) -> NSMutableAttributedString {
        NSMutableAttributedString(string: text, attributes: [ComposerStyle.kind: kind.boxed])
    }

    private func sample() -> ComposedText {
        ComposedText([
            .init(.paragraph, [.init("Hi "), .init("@Jon Ellis", mention: "p-jon"), .init(", this is "), .init("done", strong: true), .init(" and "), .init("code", code: true)]),
            .init(.bullet, [.init("one"), .init(" two", emphasis: true)]),
            .init(.bullet, "three"),
            .init(.quote, [.init("quoted", struck: true)]),
            .init(.code, "let x = 1"),
            .init(.numbered, ""),
        ])
    }

    @Test("composed text survives the storage and back")
    func roundTrip() {
        let text = sample()
        let styled = ComposerStyle.styled(text)
        #expect(ComposerStyle.composed(styled.text, last: styled.last) == text)
        #expect(styled.last == .numbered)
    }

    @Test("a mention's words are a mention only while they are its own")
    func mentionBreaks() {
        let styled = ComposerStyle.styled(sample()).text as! NSMutableAttributedString
        let at = (styled.string as NSString).range(of: "@Jon Ellis")
        styled.replaceCharacters(in: NSRange(location: NSMaxRange(at), length: 0), with: "x")
        ComposerEditing.normalizeMentions(styled)
        #expect(ComposerEditing.mentions(in: styled).first?.range == at)
        styled.replaceCharacters(in: NSRange(location: at.location + 2, length: 1), with: "Q")
        ComposerEditing.normalizeMentions(styled)
        #expect(ComposerEditing.mentions(in: styled).isEmpty)
    }

    @Test("deleting any of a mention deletes all of it")
    func atomic() {
        let styled = ComposerStyle.styled(sample()).text
        let at = (styled.string as NSString).range(of: "@Jon Ellis")
        #expect(ComposerEditing.widened(NSRange(location: NSMaxRange(at) - 1, length: 1), over: styled) == at)
        #expect(ComposerEditing.widened(NSRange(location: at.location - 1, length: 2), over: styled) == NSRange(location: at.location - 1, length: at.length + 1))
        #expect(ComposerEditing.widened(NSRange(location: 0, length: 2), over: styled) == NSRange(location: 0, length: 2))
        #expect(ComposerEditing.inside(at.location + 3, of: styled) == at)
        #expect(ComposerEditing.inside(at.location, of: styled) == nil)
    }

    @Test("the @ being typed")
    func query() {
        let text = storage("ask @ra")
        #expect(ComposerEditing.query(in: text, caret: 7) == .init(at: 4, typed: "ra"))
        #expect(ComposerEditing.query(in: text, caret: 5) == .init(at: 4, typed: ""))
        #expect(ComposerEditing.query(in: storage("mail a@b"), caret: 8) == nil)
        #expect(ComposerEditing.query(in: storage("@ x"), caret: 3) == nil)
        #expect(ComposerEditing.query(in: storage("line\n@a"), caret: 7)?.at == 5)
    }

    @Test("a picked member is one mention, then a space")
    func insert() {
        let text = storage("ask @ra")
        let query = ComposerEditing.query(in: text, caret: 7)!
        let caret = ComposerEditing.insertMention(id: "p-ravi", name: "Ravi Menon", replacing: query, in: text)
        #expect(text.string == "ask @Ravi Menon ")
        #expect(caret == 16)
        #expect(ComposerEditing.mentions(in: text).map(\.ref.id) == ["p-ravi"])
        #expect(ComposerEditing.mentions(in: text).first?.range == NSRange(location: 4, length: 11))
        #expect(ComposerStyle.composed(text, last: .paragraph).markdown == "ask <@p-ravi> ")
    }

    @Test("marks typed make styles and are taken out")
    func shorthand() {
        let strong = storage("say **hi**")
        let applied = ComposerEditing.shorthand(strong, caret: 10, typed: "*")
        #expect(strong.string == "say hi" && applied?.caret == 6)
        #expect(ComposerStyle.composed(strong, last: .paragraph).lines[0].spans == [.init("say "), .init("hi", strong: true)])
        let code = storage("run `ls`")
        #expect(ComposerEditing.shorthand(code, caret: 8, typed: "`") != nil)
        #expect(ComposerStyle.composed(code, last: .paragraph).lines[0].spans.last == .init("ls", code: true))
        #expect(ComposerEditing.shorthand(storage("2*3*"), caret: 4, typed: "*") == nil)
        let list = storage("- ")
        let block = ComposerEditing.shorthand(list, caret: 2, typed: " ")
        #expect(list.string == "" && block == .init(caret: 0, kind: .bullet))
        let quote = storage("> ")
        #expect(ComposerEditing.shorthand(quote, caret: 2, typed: " ")?.kind == .quote)
        let fence = storage("```")
        #expect(ComposerEditing.shorthand(fence, caret: 3, typed: "`")?.kind == .code)
        #expect(ComposerEditing.shorthand(storage("a - "), caret: 4, typed: " ") == nil)
    }

    @Test("a kept draft shows its mentions again, by their names now")
    func draft() {
        let text = ComposedText(Array(sample().lines.dropLast()))
        let kept = text.markdown
        #expect(kept.contains("<@p-jon>"))
        let back = ComposerDraft.composed(kept) { $0 == "p-jon" ? "Jon Ellis" : nil }.text
        #expect(back.lines[0].spans.contains(.init("@Jon Ellis", mention: "p-jon")))
        #expect(back.markdown == kept)
        let renamed = ComposerDraft.composed(kept) { $0 == "p-jon" ? "Jonathan" : nil }.text
        #expect(renamed.lines[0].spans.contains(.init("@Jonathan", mention: "p-jon")))
    }

    @Test("the field grows with its lines to a cap and keeps one baseline across mixed spans")
    func growth() {
        let controller = ComposerController(look: .dark)
        let view = controller.textView
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        view.layoutIfNeeded()
        controller.measure(animated: false)
        let one = controller.height
        controller.load(markdown: "one\n\ntwo\n\nthree", name: { _ in nil })
        controller.measure(animated: false)
        #expect(controller.height > one + 40)
        controller.load(markdown: (1 ... 30).map { "line \($0)" }.joined(separator: "\n\n"), name: { _ in nil })
        controller.measure(animated: false)
        #expect(view.isScrollEnabled)
        #expect(controller.height < 400)
        // Words in code and in a mention stand on the baseline of the words round them.
        controller.load(markdown: "plain\n\nplain `code` <@p-a> end", name: { $0 == "p-a" ? "Ada" : nil })
        let layout = view.layout
        view.layoutManager.ensureLayout(for: view.textContainer)
        let string = view.textStorage.string as NSString
        func baseline(_ word: String) -> Double {
            let glyph = layout.glyphIndexForCharacter(at: string.range(of: word).location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            return line.minY + layout.location(forGlyphAt: glyph).y - line.minY
        }
        let first = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: 0), effectiveRange: nil)
        let second = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: string.range(of: "code").location), effectiveRange: nil)
        #expect(first.height == second.height)
        let within = { (word: String) -> Double in
            let glyph = layout.glyphIndexForCharacter(at: string.range(of: word).location)
            return layout.location(forGlyphAt: glyph).y
        }
        #expect(abs(within("plain") - within("code")) < 0.51)
        #expect(abs(within("plain") - within("@Ada")) < 0.51)
        _ = baseline
    }

    @Test("a draft loads, sends as Markdown and leaves the field empty")
    func send() {
        let controller = ComposerController(look: .light)
        controller.load(markdown: "Hello <@p-jon>, **done**", name: { $0 == "p-jon" ? "Jon" : nil })
        #expect(controller.hasWords && !controller.isBlank)
        #expect(controller.markdown == "Hello <@p-jon>, **done**")
        controller.clear()
        #expect(!controller.hasWords && controller.isBlank && controller.markdown == "")
    }

    private func controller() -> ComposerController {
        let controller = ComposerController(look: .dark)
        controller.textView.history.groupsByEvent = false
        controller.textView.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        return controller
    }

    @Test("picking a mention is one step of undo, and redo brings it back")
    func undoMention() {
        let controller = controller()
        controller.load(markdown: "ask @ra", name: { _ in nil })
        #expect(controller.query?.typed == "ra")
        controller.insertMention(id: "p-ravi", name: "Ravi Menon")
        #expect(controller.textView.textStorage.string == "ask @Ravi Menon ")
        controller.textView.history.undo()
        #expect(controller.textView.textStorage.string == "ask @ra")
        #expect(ComposerEditing.mentions(in: controller.textView.textStorage).isEmpty)
        controller.textView.history.redo()
        #expect(controller.markdown == "ask <@p-ravi> ")
    }

    @Test("ending a list item is one step of undo")
    func undoListExit() {
        let controller = controller()
        controller.load(markdown: "- one", name: { _ in nil })
        controller.textView.insertText("\n")
        #expect(controller.composed.lines.map(\.kind) == [.bullet, .bullet])
        controller.setKind(.paragraph, atParagraphAt: controller.textView.textStorage.length)
        #expect(controller.composed.lines.map(\.kind) == [.bullet, .paragraph])
        controller.textView.history.undo()
        #expect(controller.composed.lines.map(\.kind) == [.bullet, .bullet])
        controller.textView.history.redo()
        #expect(controller.composed.lines.map(\.kind) == [.bullet, .paragraph])
    }

    @Test("deleting a mention takes it all in one step, and undo puts it back whole")
    func undoMentionDelete() {
        let controller = controller()
        controller.load(markdown: "hi <@p-jon> there", name: { $0 == "p-jon" ? "Jon" : nil })
        let storage = controller.textView.textStorage
        let at = (storage.string as NSString).range(of: "@Jon")
        let allowed = controller.textView(controller.textView, shouldChangeTextIn: NSRange(location: NSMaxRange(at) - 1, length: 1), replacementText: "")
        #expect(!allowed && storage.string == "hi  there")
        controller.textView.history.undo()
        #expect(controller.markdown == "hi <@p-jon> there")
    }

    @Test("a mark typed that made a style is undone as the marks that were typed")
    func undoShorthand() {
        let controller = controller()
        controller.load(markdown: "say \\*\\*hi\\*", name: { _ in nil })
        #expect(controller.textView.textStorage.string == "say **hi*")
        let view = controller.textView
        // What the text view does for a typed character: asks, edits, tells.
        let at = NSRange(location: 9, length: 0)
        #expect(controller.textView(view, shouldChangeTextIn: at, replacementText: "*"))
        view.textStorage.replaceCharacters(in: at, with: NSAttributedString(string: "*", attributes: view.typingAttributes))
        view.selectedRange = NSRange(location: 10, length: 0)
        controller.textViewDidChange(view)
        #expect(controller.composed.lines[0].spans == [.init("say "), .init("hi", strong: true)])
        view.history.undo()
        #expect(view.textStorage.string == "say **hi**" || view.textStorage.string == "say **hi*")
        #expect(controller.composed.lines[0].spans.allSatisfy { !$0.strong })
    }

    @Test("undo does not outlive a send or a change of thread: the words of a field that is gone are not put back")
    func undoDoesNotSurviveReplacement() {
        let controller = controller()
        controller.load(markdown: "ask @ra", name: { _ in nil })
        controller.insertMention(id: "p-ravi", name: "Ravi Menon")
        #expect(controller.textView.history.canUndo)
        controller.clear()
        #expect(!controller.textView.history.canUndo && !controller.textView.history.canRedo)
        controller.textView.history.undo()
        #expect(controller.textView.textStorage.string.isEmpty)
        controller.load(markdown: "another thread", name: { _ in nil })
        controller.textView.history.undo()
        #expect(controller.textView.textStorage.string == "another thread")
    }

    @Test("one line is a capsule a bar tall with the words centred; more is a box, up to six lines, then it scrolls")
    func boxMeasures() {
        let metrics = ComposerMetrics(lineHeight: 24, oneLine: 44)
        #expect(metrics.inset == 10)
        #expect(metrics.fit(24) == (44, false))
        #expect(metrics.fit(0) == (44, false))
        #expect(metrics.fit(48) == (68, false))
        let sixLines: Double = 144, tallest: Double = 164, nineLines: Double = 216
        #expect(metrics.fit(sixLines) == (tallest, false))
        #expect(metrics.fit(nineLines) == (tallest, true))
        #expect(metrics.corner(at: 44) == 22)
        #expect(metrics.corner(at: 68) == Look.Corner.chatBox)
        // The line outgrows the bar at an accessibility size: no room is taken from it, and the bar is the box's least.
        let large = ComposerMetrics(lineHeight: 60, oneLine: 44)
        #expect(large.inset == 0)
        #expect(large.fit(60) == (60, false))
        let scaled = ComposerMetrics(lineHeight: 60, oneLine: 90)
        #expect(scaled.inset == 15)
        #expect(scaled.corner(at: 90) == 45)
    }

    @Test("a box is one line tall at rest, six at most, and its words are centred")
    func boxHeights() {
        let controller = controller()
        controller.textView.layoutIfNeeded()
        controller.measure(animated: false)
        #expect(controller.height == Look.Size.bar)
        controller.load(markdown: (1 ... 30).map { "line \($0)" }.joined(separator: "\n\n"), name: { _ in nil })
        controller.measure(animated: false)
        #expect(controller.height == controller.metrics.tallestHeight)
        controller.setOneLine(88)
        controller.clear()
        controller.measure(animated: false)
        #expect(controller.height == 88)
    }

    @Test("Send is on only for words that may be posted and are not too long")
    func sendState() {
        let facts = ComposerFacts(placeholder: "Message")
        #expect(facts.canSend(hasWords: true, tooLong: false))
        #expect(!facts.canSend(hasWords: false, tooLong: false))
        #expect(!facts.canSend(hasWords: true, tooLong: true))
        var closed = facts
        closed.canPost = false
        #expect(!closed.canSend(hasWords: true, tooLong: false))
        #expect(facts.label == "Message")
    }

    @Test("a screen making its composer's view again makes no composer")
    func oneControllerPerView() {
        let before = ComposerController.made
        for _ in 0 ..< 5 {
            _ = ComposerView(thread: "t", facts: ComposerFacts(placeholder: "Message"), send: { _ in })
        }
        #expect(ComposerController.made == before)
        let holder = ComposerHolder()
        _ = holder.controller
        _ = holder.controller
        #expect(ComposerController.made == before + 1)
    }

    @Test("a composer owed the keyboard takes it as it is put in a window, once")
    func keysOnceShown() {
        let controller = controller()
        controller.focusOnceShown()
        #expect(!controller.textView.isFirstResponder)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        window.addSubview(controller.textView)
        #expect(controller.textView.isFirstResponder && !controller.textView.takesKeysOnceShown)
        controller.unfocus()
        controller.textView.removeFromSuperview()
        window.addSubview(controller.textView)
        #expect(!controller.textView.isFirstResponder)
        controller.textView.removeFromSuperview()
    }

    @Test("words an input method is composing beside a mention leave the mention alone")
    func markedTextBesideAMention() {
        let controller = controller()
        controller.load(markdown: "hi <@p-jon>", name: { $0 == "p-jon" ? "Jon" : nil })
        let view = controller.textView
        view.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
        controller.textViewDidChange(view)
        #expect(ComposerEditing.mentions(in: view.textStorage).map(\.ref.id) == ["p-jon"])
        #expect(view.markedTextRange != nil)
    }
}
