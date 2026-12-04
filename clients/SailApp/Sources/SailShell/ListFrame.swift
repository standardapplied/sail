import AppKit
import SailControls
import SailLook

/// The list's frame: the surface in a panel's corners with a hairline. It holds a view at `height`, or
/// placed by its own constraints with none. Holding the list, it scrolls it with the quiet
/// scroller: never taller than the rows, it gives way below that to the card's foot, under the
/// column's own priority and so never holding the window. The list it scrolls is cut to the
/// frame's corner inside its hairline, so a first or last row's fill follows the corner and never
/// lies on the hairline: the frame cuts its rows once, by the scroller's layer, and no row rounds
/// itself; a change of look touches nothing of it.
@MainActor
final class ListFrame: NSView {
    /// The height of what it holds (the list's rows, the skeleton's); nil, placed by constraints.
    var height: Double? = 0 {
        didSet {
            invalidateIntrinsicContentSize()
            tallest?.constant = (height ?? 0) + 2 * Look.hairline
            needsLayout = true
        }
    }

    /// Below the column's foot (`WorkspacesView.yields`): the frame shrinks before the column runs
    /// past the card.
    static let givesWay = NSLayoutConstraint.Priority(WorkspacesView.yields.rawValue - 10)

    /// The corner of what the frame holds: the frame's, less its hairline.
    static let inside = Look.Corner.panel - Look.hairline

    let scroll: QuietScrollView?
    private var tallest: NSLayoutConstraint?
    /// Holding a view whose height follows its width alone (the build card, whose lines wrap): that
    /// height at a width, which the frame's own follows by its intrinsic size at each new width,
    /// never by a constraint changed in a layout pass (#502); nil, ``height`` holds.
    private let following: (@MainActor (Double) -> Double)?

    init(look: Look) {
        self.look = look
        scroll = nil
        following = nil
        super.init(frame: .zero)
    }

    init(scrolling list: NSView, look: Look, following: (@MainActor (Double) -> Double)? = nil) {
        self.look = look
        let scroll = QuietScrollView(look: look)
        self.scroll = scroll
        self.following = following
        super.init(frame: .zero)
        scroll.documentView = list
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = Self.inside
        scroll.layer?.masksToBounds = true
        addSubview(scroll)
        if following == nil {
            let tallest = heightAnchor.constraint(lessThanOrEqualToConstant: 2)
            tallest.isActive = true
            self.tallest = tallest
        } else {
            setContentHuggingPriority(.required, for: .vertical)
        }
        setContentCompressionResistancePriority(Self.givesWay, for: .vertical)
    }

    /// The height of what it holds: as it follows the width inside the frame, or as set.
    private var held: Double? {
        following.map { $0(max(Double(bounds.width) - 2 * Look.hairline, 0)) } ?? height
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: held.map { $0 + 2 * Look.hairline } ?? NSView.noIntrinsicMetric)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widened = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widened, following != nil { invalidateIntrinsicContentSize() }
    }

    var look: Look {
        didSet {
            scroll?.look = look
            needsDisplay = true
        }
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        guard let height = held else { return }
        let inside = NSRect(x: Look.hairline, y: Look.hairline, width: Double(bounds.width) - 2 * Look.hairline, height: Double(bounds.height) - 2 * Look.hairline)
        guard let scroll else {
            subviews.first?.frame = NSRect(x: 1, y: 1, width: inside.width, height: height)
            return
        }
        scroll.frame = inside
        scroll.documentView?.frame = NSRect(x: 0, y: 0, width: Double(scroll.contentSize.width), height: height)
    }

    override func draw(_: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Look.Corner.panel - 0.5, yRadius: Look.Corner.panel - 0.5)
        NSColor(Tint(look.surface)).setFill()
        shape.fill()
        NSColor(look.separator).setStroke()
        shape.stroke()
    }
}
