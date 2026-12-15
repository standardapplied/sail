import AppKit
import SailAPI
import SailChat
@testable import SailControls
import SailKitTestSupport
import SailLook
import SailVT
@testable import SailShell
import Testing

/// Every clickable control the shell draws by hand answers the pointer as the shared controls do:
/// the hover fill under it (a quiet button's, Mast's `--surface-hover`), the pressed fill while
/// held where it has a press of its own.
/// The pointer is put over each through its ``Hover``, as the window server's events reach it.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct HoverTests {
    /// The rail's Configure takes a quiet button's fills: the hover fill under the pointer, the pressed fill from a click's
    /// press, none again once the pointer leaves.
    @Test(arguments: [Look.light, .dark])
    func theRailsButtonsTakeAQuietButtonsFills(_ look: Look) throws {
        let rail = Rail(look: look)
        rail.show(Rail.Facts(company: .unnamed, destinations: Destination.allCases, chosen: nil))
        for button in [rail.configure] {
            #expect(button.paint.fill == nil, "\(button.tip ?? "")")
            Hover.put(over: button, true)
            #expect(button.paint.fill == look.fillHover, "\(button.tip ?? ""): under the pointer it stands on \(String(describing: button.paint.fill))")
            let cell = try #require(button.cell)
            cell.highlight(true, withFrame: button.bounds, in: button)
            #expect(button.paint.fill == look.fillPressed, "\(button.tip ?? ""): a click's press drew \(String(describing: button.paint.fill))")
            cell.highlight(false, withFrame: button.bounds, in: button)
            Hover.put(over: button, false)
            #expect(button.paint.fill == nil, "\(button.tip ?? ""): left, it stands on \(String(describing: button.paint.fill))")
        }
    }

    /// The + saying "Asking" is in flight and does not answer the pointer.
    @Test func aPlusInFlightDoesNotAnswerThePointer() {
        let plus = SailButton(icon: .plus, label: TerminalsWords.newTerminal, kind: .quiet, size: .row, look: .light, target: nil, action: nil)
        plus.fly("Asking")
        Hover.put(over: plus, true)
        #expect(plus.paint.fill == nil && plus.paint.label == Look.light.textSecondary, "the + in flight took \(plus.paint)")
    }

    /// What a thread's messages offer to click answers the pointer: an ask card's choice stands on a row's hover fill (a chosen one
    /// stands on the chosen tile), and an agent's folded work line's words and chevron step up to the secondary ink.
    @Test func aCardsChoicesAndItsLineAnswerThePointer() throws {
        let look = Look.light, ink = ChatInk(look: look, mono: try LabelFont(directory: LookTests.fonts))
        let choice = ChoiceRow(label: "Yes", about: nil, multiple: false, ink: ink)
        #expect(choice.fill == nil)
        Hover.put(over: choice, true)
        #expect(choice.fill == look.fillHover, "a choice under the pointer stands on \(String(describing: choice.fill))")
        choice.show(chosen: true, words: "")
        #expect(choice.fill == look.fillChosen, "a chosen choice under the pointer is not on the chosen tile")
        let line = FoldLine("Worked for 2 min", ink: ink)
        #expect(line.wordsInk == look.textTertiary)
        Hover.put(over: line, true)
        #expect(line.wordsInk == look.textSecondary && line.words.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor(look.textSecondary))
    }

    /// An ask card's choice and an agent's folded work line show their press while it is held and give it up dragged off; they act
    /// only let go over themselves, as a button does.
    @Test func aChoiceAndTheAlwaysLineShowTheirPressAndActOnRelease() throws {
        let look = Look.light, ink = ChatInk(look: look, mono: try LabelFont(directory: LookTests.fonts)), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let choice = ChoiceRow(label: "Blue", about: nil, multiple: false, ink: ink), line = FoldLine("Worked for 2 min", ink: ink)
        var acted = 0
        choice.onChoose = { acted += 1 }
        line.onToggle = { acted += 1 }
        for (view, pressed) in [(choice as NSView, { choice.fill == look.fillPressed }), (line, { line.wordsInk == look.text })] {
            view.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
            window.contentView?.addSubview(view)
            defer { view.removeFromSuperview() }
            acted = 0
            let middle = NSPoint(x: view.bounds.midX, y: view.bounds.midY), off = NSPoint(x: -20, y: view.bounds.midY)
            view.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: middle, in: view))
            #expect(pressed() && acted == 0, "\(type(of: view)) held drew no press, or acted on the press")
            view.mouseDragged(with: try UserMenuTests.mouse(.leftMouseDragged, at: off, in: view))
            #expect(!pressed(), "\(type(of: view)) dragged off kept its press")
            view.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: off, in: view))
            #expect(acted == 0, "\(type(of: view)) let go off it acted")
            view.mouseDown(with: try UserMenuTests.mouse(.leftMouseDown, at: middle, in: view))
            view.mouseUp(with: try UserMenuTests.mouse(.leftMouseUp, at: middle, in: view))
            #expect(!pressed() && acted == 1, "\(type(of: view)) let go over it acted \(acted) times")
        }
    }
}
