import AppKit
import SailControls
import SailLook
@testable import SailShell
import Testing

/// What may lie over a terminal (``OverTerminals``): nothing over two panes keeps the rule in both
/// looks; the two shapes #491's branch put over them (a card-sized edge as one full-card bitmap
/// view, then as one full-card shape layer) each break it; a pane's own card may cover it, but a
/// bitmap given it during a change of look is counted. No window is made.
@MainActor @Suite struct OverTerminalsTests {
    /// A card of two panes side by side, each holding its terminal.
    @MainActor struct Bench {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let card = NSView(frame: NSRect(x: 20, y: 20, width: 855, height: 660))
        let panes = [NSView(frame: NSRect(x: 0, y: 0, width: 427, height: 660)), NSView(frame: NSRect(x: 428, y: 0, width: 427, height: 660))]
        let terminals = [NSView(frame: NSRect(x: 0, y: 0, width: 427, height: 660)), NSView(frame: NSRect(x: 0, y: 0, width: 427, height: 660))]

        init(_: Look) {
            root.wantsLayer = true
            root.addSubview(card)
            for (pane, terminal) in zip(panes, terminals) {
                card.addSubview(pane)
                pane.addSubview(terminal)
            }
            root.layoutSubtreeIfNeeded()
        }

        func misses() -> [String] {
            zip(panes, terminals).flatMap { pane, terminal in OverTerminals.misses(over: terminal, of: pane, in: root) }
        }

        /// Whether each pane's terminal has exactly one miss, `view`'s, covering all of it, saying `why`.
        func missedOnce(by view: String, saying why: String) -> Bool {
            let said = misses()
            return said.count == terminals.count && said.allSatisfy { $0.hasPrefix("\(view) 427x660") && $0.hasSuffix(why) }
        }
    }

    /// The card's edge as #491's branch first drew it: one view the card's size painting a bitmap.
    final class BitmapEdge: NSView {
        override func draw(_: NSRect) {
            NSColor.gray.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()
        }
    }

    /// The card's edge as #491's branch drew it next: one view the card's size whose layer is a shape.
    final class ShapeEdge: NSView {
        let shape = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            shape.fillColor = nil
            shape.path = CGPath(roundedRect: CGRect(origin: .zero, size: frame.size).insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil)
            layer = shape
            wantsLayer = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }
    }

    static let bitmap = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()

    @Test(arguments: [Look.light, .dark])
    func nothingOverThePanesKeepsTheRule(look: Look) {
        let bench = Bench(look)
        #expect(bench.terminals.flatMap { OverTerminals.covers(of: $0, in: bench.root) }.isEmpty)
        #expect(bench.misses() == [], "\(bench.misses())")
    }

    @Test func aBareLayerOnTheCardAboveThePanesBreaksIt() {
        let bench = Bench(.light)
        bench.card.wantsLayer = true
        let shape = CAShapeLayer()
        shape.frame = bench.card.bounds
        bench.card.layer?.addSublayer(shape)
        #expect(bench.missedOnce(by: "a bare CAShapeLayer", saying: "covers more than 1 pt or 10 × 10 pt of it"), "\(bench.misses())")
    }

    @Test(arguments: [Look.light, .dark])
    func aCardSizedBitmapOverThePanesBreaksIt(look: Look) {
        let bench = Bench(look)
        bench.root.addSubview(BitmapEdge(frame: bench.card.frame), positioned: .above, relativeTo: bench.card)
        #expect(bench.missedOnce(by: "BitmapEdge", saying: "covers more than 1 pt or 10 × 10 pt of it"), "\(bench.misses())")
    }

    @Test(arguments: [Look.light, .dark])
    func aCardSizedShapeLayerOverThePanesBreaksIt(look: Look) {
        let bench = Bench(look)
        bench.root.addSubview(ShapeEdge(frame: bench.card.frame), positioned: .above, relativeTo: bench.card)
        #expect(bench.missedOnce(by: "ShapeEdge", saying: "covers more than 1 pt or 10 × 10 pt of it"), "\(bench.misses())")
    }

    @Test func thePanesOwnCardMayCoverItButABitmapGivenItDuringASwitchIsCounted() {
        let bench = Bench(.dark)
        let card = Card(look: .dark)
        card.show("This terminal ended.")
        card.wantsLayer = true
        card.frame = NSRect(x: 40, y: 200, width: 347, height: 120)
        bench.panes[0].addSubview(card)
        #expect(bench.misses() == [])
        let watch = PaintWatch()
        watch.watch(OverTerminals.largeLayers(over: bench.terminals[0], of: bench.panes[0], in: bench.root))
        card.layer?.contents = Self.bitmap
        #expect(watch.paints == 1)
        watch.stop()
    }

    /// The pane's own card is excepted from covering it only because a change of look paints it
    /// nothing: its layers take new colours, and no bitmap, through both looks and back, a waiting
    /// card's spinner too.
    @Test(arguments: [(BannerTone.warning, false), (.info, true)])
    func aChangeOfLookGivesTheCardNewColoursAndNoBitmap(_ tone: BannerTone, _ working: Bool) {
        let bench = Bench(.dark)
        let card = Card(look: .dark)
        card.show("This terminal ended.", tone: tone, working: working, button: "Open a new one")
        card.frame = NSRect(x: 40, y: 200, width: 347, height: 120)
        bench.panes[0].addSubview(card)
        card.layoutSubtreeIfNeeded()
        card.displayIfNeeded()
        #expect(card.working == working)
        let watch = PaintWatch()
        watch.watch(OverTerminals.largeLayers(over: bench.terminals[0], of: bench.panes[0], in: bench.root) + [card.layer].compactMap { $0 } + card.subviews.compactMap(\.layer))
        let dark = card.layer?.backgroundColor
        card.look = .light
        card.displayIfNeeded()
        #expect(card.layer?.backgroundColor != dark && card.layer?.backgroundColor == NSColor(Tint(card.bannerPaint.fill)).cgColor)
        card.look = .dark
        card.displayIfNeeded()
        #expect(watch.paints == 0, "a change of look gave the card's layers \(watch.paints) bitmaps")
        watch.stop()
    }

    @Test func anotherPanesCardIsNoException() {
        let bench = Bench(.dark)
        let card = Card(look: .dark)
        card.show("This terminal ended.")
        card.frame = NSRect(x: -393, y: 200, width: 347, height: 120)
        bench.panes[1].addSubview(card)
        #expect(bench.misses().first?.hasPrefix("Card 347x120") == true, "\(bench.misses())")
    }

    @Test func aSliverOrACornerIsSmallAndNothingMoreIs() {
        #expect(OverTerminals.small(NSRect(x: 0, y: 0, width: 844, height: 1)))
        #expect(OverTerminals.small(NSRect(x: 0, y: 0, width: 1, height: 844)))
        #expect(!OverTerminals.small(NSRect(x: 0, y: 0, width: 844, height: 2)))
        #expect(!OverTerminals.small(NSRect(x: 0, y: 0, width: 2, height: 844)))
        #expect(OverTerminals.small(NSRect(x: 0, y: 0, width: 10, height: 10)))
        #expect(!OverTerminals.small(NSRect(x: 0, y: 0, width: 11, height: 10)))
    }
}
