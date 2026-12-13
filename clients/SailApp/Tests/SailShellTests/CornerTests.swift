import AppKit
import Foundation
@testable import SailControls
import SailLook
@testable import SailShell
import SailWorkbench
import Testing

/// Every rounded corner is a step of the look's one family (`Look.Corner`), by what it rounds: every
/// box a panel's, the conversation's too, what is pressed or chosen a control's, a mark inside a
/// line of text a mark's. `ci/rules corners` holds the sources to the family.
@MainActor @Suite struct CornerTests {
    static let long = "/Users/uday/Desktop/Screenshot 2026-12-01 at 1.22.56 PM.png and what it shows, the path on the Mac the chat cannot open, said again so it wraps"

    static func ink(_ look: Look) throws -> ChatInk {
        ChatInk(look: look, mono: try LabelFont(directory: LookTests.fonts))
    }

    static func bubble(_ words: String, look: Look) throws -> SaidCard {
        let row = SaidCard(ink: try ink(look))
        row.say(words)
        row.frame.size = NSSize(width: 600, height: row.fit(600))
        return row
    }

    static func corner(_ view: NSView) -> Double? {
        view.layer.map { Double($0.cornerRadius) }
    }

    /// The corner `view` draws, in points: how far along the diagonal from its shape's top leading
    /// corner the ink starts, which an arc of radius r passes at r x (1 - 1/sqrt 2) on each axis.
    static func drawnCorner(_ view: NSView) throws -> Double {
        let scale = 8.0, bitmap = try ChatPaneTests.drawn(view, scale: scale)
        let inked = { (x: Int, y: Int) in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.02 }
        let left = try #require((0 ..< bitmap.pixelsWide).first { inked($0, bitmap.pixelsHigh / 2) })
        let top = try #require((0 ..< bitmap.pixelsHigh).first { inked(bitmap.pixelsWide / 2, $0) })
        let reach = try #require((0 ..< min(bitmap.pixelsWide, bitmap.pixelsHigh) / 2).first { inked(left + $0, top + $0) })
        return Double(reach) / ((1 - 0.5.squareRoot()) * scale)
    }

    /// A person's message, short or wrapped, rounds as the chat box does: a box's corner.
    @Test func aPersonsMessageRoundsAsTheChatBoxDoes() throws {
        let composer = ComposerView(ink: try Self.ink(.light))
        composer.frame.size = NSSize(width: 700, height: 300)
        _ = composer.fit(700)
        #expect(Self.corner(composer.box) == Look.Corner.panel)
        let short = try Self.bubble("hi", look: .light), long = try Self.bubble(Self.long, look: .light)
        #expect(long.box.frame.height > short.box.frame.height + 10, "the long message is \(long.box.frame.height) pt, \"hi\" \(short.box.frame.height): it did not wrap")
        #expect([short, long].map { Self.corner($0.box) } == [Look.Corner.panel, Look.Corner.panel])
    }

    /// The chat box's foot buttons sit its edge inside its corner and keep a control's corner, as
    /// every button does: Send, 8 pt into a 10 pt box, rounds at 6.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theChatBoxsButtonsKeepAControlsCorner(_ direction: NSUserInterfaceLayoutDirection) throws {
        let composer = ComposerView(ink: try Self.ink(.light))
        composer.userInterfaceLayoutDirection = direction
        composer.frame.size = NSSize(width: 700, height: 300)
        _ = composer.fit(700)
        let box = composer.box.bounds, send = composer.send.alignmentRect(forFrame: composer.send.frame)
        let side = direction == .leftToRight ? box.maxX - send.maxX : send.minX - box.minX
        #expect(Double(side) == ComposerView.edge && Double(box.maxY - send.maxY) == ComposerView.edge, "Send's box \(send) is not \(ComposerView.edge) pt inside the corner of \(box)")
        for button in [composer.send, composer.stop, composer.mode.button] {
            #expect(button.size.radius == Look.Corner.control, "a foot button rounds at \(button.size.radius)")
        }
    }

    /// A chat card, a code block, a detail box, the card over a pane and the picker's list are
    /// boxes in or over a page, a box in a box too; a choice in a card keeps a control's corner
    /// there. A chat card's ring, needing you, is drawn round its box: the box's corner and its reach.
    @Test func eachBoxTakesItsStepWhereverItSits() throws {
        let ink = try Self.ink(.light), card = FailedCard(ink: ink, host: nil)
        #expect(Self.corner(card) == Look.Corner.panel)
        let ring = try #require(card.layer?.sublayers?.first { $0.borderWidth == StateMarkPaint.ringReach }, "the card has no ring")
        #expect(Double(ring.cornerRadius) == Look.Corner.panel + StateMarkPaint.ringReach && Double(ring.cornerRadius) == 13)
        #expect(Self.corner(CodeBlock(language: "swift", text: "let a = 1", ink: ink)) == Look.Corner.panel)
        #expect(Self.corner(DetailBox("ls -la", ink: ink)) == Look.Corner.panel)
        #expect(Self.corner(Card(look: .light)) == Look.Corner.panel)
        #expect(Picker(look: .light, mono: ink.mono).popover.ground.corner == Look.Corner.panel)
        #expect(Self.corner(ChoiceRow(label: "One", about: nil, multiple: false, ink: ink)) == Look.Corner.control)
    }

    /// A banner draws a panel's corner and the one floating box has it, in both looks.
    @Test(arguments: [Look.light, .dark])
    func aBannerAndThePopoverAreDrawnAsPanels(_ look: Look) throws {
        let banner = Banner(.error, title: "Sail could not reach dock.", line: "It is stopped.", look: look)
        banner.frame.size = NSSize(width: 480, height: 64)
        let drawn = try Self.drawnCorner(banner)
        #expect(abs(drawn - Look.Corner.panel) < 1, "a banner draws a \(drawn) pt corner, a panel's is \(Look.Corner.panel)")
        let box = Popover(NSView(), keys: NSView(), look: look).ground
        #expect(box.corner == Look.Corner.panel && box.fill == NSColor(Tint(look.surfacePop)).cgColor && box.edge == NSColor(look.separatorStrong).cgColor, "the popover's box is \(box)")
    }

    /// A tab's 16 pt close button washes in a control's corner, as the strip's own 24 pt buttons do.
    @Test func aTabsCloseButtonAndTheStripsButtonsAreControls() throws {
        let strip = TabStrip(look: .light)
        #expect(Self.corner(TabButton(id: TabID(1), look: .light).close) == Look.Corner.control)
        #expect([strip.add, strip.count].map(Self.corner) == [Look.Corner.control, Look.Corner.control])
    }
}
