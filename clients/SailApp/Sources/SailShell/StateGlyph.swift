import AppKit
import SailAPI
import SailControls
import SailLook
import SailWorkbench

/// A chat's one state glyph (frame 1b), the same in the strip, the header, the strip's fade and the
/// menus: needs you a red dot in its halo, working the working ink's arc (turning, still while
/// motion is reduced), an unseen turn a green dot, error a red ring, ended a grey square; none
/// draws nothing.
@MainActor
final class StateGlyph: NSView {
    var look: Look {
        didSet { paint() }
    }

    var mark: TabMark = .none {
        didSet { if mark != oldValue { paint() } }
    }

    let side: Double
    private let shape = CAShapeLayer()
    private let halo = CAShapeLayer()
    /// Working's ring and its turning quarter, the house spinner's at this size, at 1b's pace.
    let ring: SpinnerRing

    init(side: Double, look: Look) {
        self.side = side
        self.look = look
        ring = SpinnerRing(size: side, width: Self.stroke(side), period: 0.9)
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false
        for part in [halo, shape] {
            part.frame = bounds
            layer?.addSublayer(part)
        }
        layer?.addSublayer(ring.layer)
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged), name: Motion.changed, object: nil)
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: side, height: side)
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// The stroke of a ring or an arc: 2 pt at a tab's size and under, 1.5 pt larger.
    static func stroke(_ side: Double) -> Double {
        side <= 9 ? 2 : 1.5
    }

    @objc private func motionChanged() {
        ring.turn(mark == .working)
    }

    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let box = CGRect(x: 0, y: 0, width: side, height: side), paint = Self.paint(mark, look: look)
        shape.path = mark == .working ? nil : Self.shape(mark, in: box)
        shape.fillColor = paint.fill.map { NSColor($0).cgColor }
        shape.strokeColor = paint.ring.map { NSColor($0).cgColor }
        shape.lineWidth = Self.stroke(side)
        let reach = Self.reach(side)
        halo.path = mark == .needsYou ? CGPath(ellipseIn: box.insetBy(dx: -reach, dy: -reach), transform: nil) : nil
        halo.fillColor = NSColor(Self.halo(look)).cgColor
        CATransaction.commit()
        ring.paint(.working(look))
        ring.place(at: CGPoint(x: side / 2, y: side / 2), hidden: mark != .working)
        ring.turn(mark == .working)
    }

    /// What `mark` draws in `look`: its fill and its ring.
    static func paint(_ mark: TabMark, look: Look) -> (fill: Tint?, ring: Tint?) {
        switch mark {
        case .none: (nil, nil)
        case .needsYou: (Tint(look.error), nil)
        case .working: (nil, SpinnerInk.working(look).track)
        case .unseenTurn: (Tint(look.success), nil)
        case .error: (nil, Tint(look.error))
        case .ended: (look.separatorStrong, nil)
        }
    }

    /// `mark`'s still shape in `box`: a dot, a ring (error, and working's track), a square.
    static func shape(_ mark: TabMark, in box: CGRect) -> CGPath? {
        let stroke = Self.stroke(Double(box.width))
        switch mark {
        case .none: return nil
        case .ended: return CGPath(roundedRect: box, cornerWidth: Look.Corner.stateMark, cornerHeight: Look.Corner.stateMark, transform: nil)
        case .error, .working: return CGPath(ellipseIn: box.insetBy(dx: stroke / 2, dy: stroke / 2), transform: nil)
        case .needsYou, .unseenTurn: return CGPath(ellipseIn: box, transform: nil)
        }
    }

    /// The side of the mark in a menu item's slot.
    static let menuSide = 8.0

    /// How far needs-you's halo reaches past a mark `side` wide.
    static func reach(_ side: Double) -> Double {
        side <= 9 ? 2 : 3
    }

    static func halo(_ look: Look) -> Tint {
        Tint(look.error, alpha: 0.22)
    }

    /// Needs-you's dot `side` wide in its halo, still, as an image as wide as the halo and `room`
    /// more on its trailing side, the right one left to right: the strip's count says with it that
    /// a tab that needs the person is out of sight, `room` before its number.
    static func needsYou(side: Double, room: Double, rightToLeft: Bool, look: Look) -> NSImage {
        let reach = Self.reach(side), whole = side + 2 * reach, start = rightToLeft ? room : 0
        return MarkImage.drawn(NSSize(width: whole + room, height: whole)) {
            NSColor(halo(look)).setFill()
            NSBezierPath(ovalIn: NSRect(x: start, y: 0, width: whole, height: whole)).fill()
            draw(.needsYou, in: NSRect(x: start + reach, y: reach, width: side, height: side), look: look)
        }
    }

    /// `mark` still, drawn into the current context in `box`, in `look`: a menu item's slot.
    static func draw(_ mark: TabMark, in box: NSRect, look: Look) {
        guard let context = NSGraphicsContext.current?.cgContext, let path = shape(mark, in: box) else { return }
        let paint = Self.paint(mark, look: look), stroke = Self.stroke(Double(box.width))
        context.setLineWidth(stroke)
        context.addPath(path)
        if let fill = paint.fill {
            context.setFillColor(NSColor(fill).cgColor)
            context.fillPath()
        } else if let ring = paint.ring {
            context.setStrokeColor(NSColor(ring).cgColor)
            context.strokePath()
        }
        guard mark == .working else { return }
        context.translateBy(x: box.minX, y: box.minY)
        context.addPath(SpinnerRing.quarter(size: Double(box.width), width: stroke))
        context.setStrokeColor(NSColor(SpinnerInk.working(look).arc).cgColor)
        context.strokePath()
        context.translateBy(x: -box.minX, y: -box.minY)
    }
}

/// The mark a chat's state shows in its header, where the person is looking: none while the chat
/// waits on them, idle or its turn ended, which they see.
enum ChatStateMark {
    static func mark(_ state: ChatState?) -> TabMark {
        switch state {
        case .needsYou?: .needsYou
        case .working?: .working
        case .error?: .error
        case .ended?: .ended
        case .yourTurn?, .idle?, nil: .none
        }
    }
}
