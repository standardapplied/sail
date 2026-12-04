import AppKit
import SailAPI
import SailControls
import SailLook
import SailWorkbench

/// A chat's state where a tab, the bar or a menu shows it (frame 1b): the one state mark
/// (`StateMark`), in the accent in its ring where the chat needs you, `error` when it failed, grey
/// once ended; working is no mark but the working ink's arc (turning, still while motion is
/// reduced), as every wait. None draws nothing. The mark stands in the middle of the glyph's slot,
/// `side` wide, which the arc fills.
@MainActor
final class StateGlyph: NSView {
    var look: Look {
        didSet { paint() }
    }

    var mark: TabMark = .none {
        didSet { if mark != oldValue { paint() } }
    }

    let side: Double
    let stateMark = StateMark()
    /// Working's ring and its turning quarter, the house spinner's at this size and pace.
    let ring: SpinnerRing

    init(side: Double, look: Look) {
        self.side = side
        self.look = look
        ring = SpinnerRing(size: side, width: Self.stroke(side))
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false
        addSubview(stateMark)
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

    /// The stroke of working's arc: 2 pt at a tab's size and under, 1.5 pt larger.
    static func stroke(_ side: Double) -> Double {
        side <= 9 ? 2 : 1.5
    }

    @objc private func motionChanged() {
        ring.turn(mark == .working)
    }

    private func paint() {
        let paint = Self.paint(mark, look: look), room = paint?.room ?? StateMarkPaint.side, start = ((side - room) / 2).rounded(.down)
        stateMark.paint = paint
        stateMark.frame = NSRect(x: start, y: start, width: room, height: room)
        ring.paint(.working(look))
        ring.place(at: CGPoint(x: side / 2, y: side / 2), hidden: mark != .working)
        ring.turn(mark == .working)
    }

    /// The state mark `mark` is drawn as in `look`: none for working, which is its arc, for an
    /// unseen turn, which is the title's sign, and for no mark.
    static func paint(_ mark: TabMark, look: Look) -> StateMarkPaint? {
        switch mark {
        case .none, .working, .unseenTurn: nil
        case .needsYou: .needsYou(look)
        case .error: .failed(look)
        case .ended: .ended(look)
        }
    }

    /// Needs-you's mark in its ring, still, as an image as wide as the ring and `room` more on its
    /// trailing side, the right one left to right: the strip's count says with it that a tab that
    /// needs the person is out of sight, `room` before its number.
    static func needsYou(room: Double, rightToLeft: Bool, look: Look) -> NSImage {
        let paint = StateMarkPaint.needsYou(look), reach = StateMarkPaint.ringReach
        return MarkImage.drawn(NSSize(width: paint.room + room, height: paint.room)) {
            StateMark.draw(paint, at: NSPoint(x: (rightToLeft ? room : 0) + reach, y: reach))
        }
    }

    /// `mark` still, drawn into the current context in the middle of `box`, in `look`: a menu
    /// item's slot, which has no room for a ring, so needs-you is the mark alone there.
    static func draw(_ mark: TabMark, in box: NSRect, look: Look) {
        if let paint = paint(mark, look: look) {
            return StateMark.draw(StateMarkPaint(ink: paint.ink, hollow: paint.hollow), at: NSPoint(x: (box.midX - StateMarkPaint.side / 2).rounded(.down), y: (box.midY - StateMarkPaint.side / 2).rounded(.down)))
        }
        guard mark == .working, let context = NSGraphicsContext.current?.cgContext else { return }
        let stroke = Self.stroke(Double(box.width)), ink = SpinnerInk.working(look)
        context.setLineWidth(stroke)
        context.addPath(CGPath(ellipseIn: box.insetBy(dx: stroke / 2, dy: stroke / 2), transform: nil))
        context.setStrokeColor(NSColor(ink.track).cgColor)
        context.strokePath()
        context.translateBy(x: box.minX, y: box.minY)
        context.addPath(SpinnerRing.quarter(size: Double(box.width), width: stroke))
        context.setStrokeColor(NSColor(ink.arc).cgColor)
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
