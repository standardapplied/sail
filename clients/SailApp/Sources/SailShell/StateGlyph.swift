import AppKit
import SailAPI
import SailControls
import SailLook
import SailWorkbench

/// A chat's one state glyph (frame 1b), the same in the strip, the header, the strip's fade and the
/// menus: needs you a red dot in its halo, working the teal arc (turning, still while motion is
/// reduced), an unseen turn a green dot, error a red ring, ended a grey square; none draws nothing.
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
    private let arc = CAShapeLayer()

    init(side: Double, look: Look) {
        self.side = side
        self.look = look
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false
        for part in [halo, shape, arc] {
            part.frame = bounds
            layer?.addSublayer(part)
        }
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
    var stroke: Double {
        side <= 9 ? 2 : 1.5
    }

    var isTurning: Bool {
        arc.animation(forKey: Self.turnKey) != nil
    }

    @objc private func motionChanged() {
        paint()
    }

    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let box = CGRect(x: 0, y: 0, width: side, height: side)
        let ring = CGPath(ellipseIn: box.insetBy(dx: stroke / 2, dy: stroke / 2), transform: nil)
        let paint = Self.paint(mark, look: look)
        shape.path = mark == .ended ? CGPath(roundedRect: box, cornerWidth: 2, cornerHeight: 2, transform: nil) : mark == .none ? nil : mark == .error || mark == .working ? ring : CGPath(ellipseIn: box, transform: nil)
        shape.fillColor = paint.fill.map { NSColor($0).cgColor }
        shape.strokeColor = paint.ring.map { NSColor($0).cgColor }
        shape.lineWidth = stroke
        let reach = side <= 9 ? 2.0 : 3.0
        halo.path = mark == .needsYou ? CGPath(ellipseIn: box.insetBy(dx: -reach, dy: -reach), transform: nil) : nil
        halo.fillColor = NSColor(Tint(look.error, alpha: 0.22)).cgColor
        let quarter = CGMutablePath()
        quarter.addArc(center: CGPoint(x: side / 2, y: side / 2), radius: (side - stroke) / 2, startAngle: .pi / 4, endAngle: 3 * .pi / 4, clockwise: false)
        arc.path = mark == .working ? quarter : nil
        arc.fillColor = nil
        arc.strokeColor = NSColor(Tint(look.info)).cgColor
        arc.lineWidth = stroke
        arc.lineCap = .butt
        arc.isGeometryFlipped = false
        arc.isGeometryFlipped = arc.contentsAreFlipped()
        CATransaction.commit()
        turn(mark == .working)
    }

    private func turn(_ on: Bool) {
        guard on, !Motion.shared.reduced else { return arc.removeAnimation(forKey: Self.turnKey) }
        guard !isTurning else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = 0.9
        turn.repeatCount = .infinity
        arc.add(turn, forKey: Self.turnKey)
    }

    static let turnKey = "turn"

    /// What `mark` draws in `look`: its fill and its ring.
    static func paint(_ mark: TabMark, look: Look) -> (fill: Tint?, ring: Tint?) {
        switch mark {
        case .none: (nil, nil)
        case .needsYou: (Tint(look.error), nil)
        case .working: (nil, Tint(look.info, alpha: 0.3))
        case .unseenTurn: (Tint(look.success), nil)
        case .error: (nil, Tint(look.error))
        case .ended: (look.separatorStrong, nil)
        }
    }

    /// `mark` as a still image `side` points square, drawn in `look`, for a menu item's slot.
    static func image(_ mark: TabMark, side: Double, look: Look) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { box in
            let paint = paint(mark, look: look)
            let stroke = side <= 9 ? 2.0 : 1.5
            let path = mark == .ended ? NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2) : NSBezierPath(ovalIn: paint.ring == nil ? box : box.insetBy(dx: stroke / 2, dy: stroke / 2))
            if let fill = paint.fill {
                NSColor(fill).setFill()
                path.fill()
            }
            if let ring = paint.ring {
                NSColor(ring).setStroke()
                path.lineWidth = stroke
                path.stroke()
            }
            if mark == .working {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: NSPoint(x: side / 2, y: side / 2), radius: (side - stroke) / 2, startAngle: 45, endAngle: 135)
                arc.lineWidth = stroke
                NSColor(Tint(look.info)).setStroke()
                arc.stroke()
            }
            return true
        }
    }
}

/// The mark a chat's state shows in its header, where the person is looking: its turn's end as
/// an unseen turn's green, since the header is the chat shown.
enum ChatStateMark {
    static func mark(_ state: ChatState?) -> TabMark {
        switch state {
        case .needsYou?: .needsYou
        case .working?: .working
        case .yourTurn?: .unseenTurn
        case .error?: .error
        case .ended?: .ended
        case .idle?, nil: .none
        }
    }
}
