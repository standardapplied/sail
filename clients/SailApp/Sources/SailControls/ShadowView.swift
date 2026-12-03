import AppKit
import SailLook

/// One of the two shadows (`Look.Shadow`) cast by a rectangle: set behind a view raised off the
/// page or floating over it, with the same frame, it draws each layer of the look's shadow and
/// takes no clicks.
@MainActor
public final class ShadowView: NSView {
    public let depth: Look.Shadow

    /// A new look gives the layers its shadow where they lie: no layout pass.
    public var look: Look {
        didSet { if look != oldValue { castShadows() } }
    }

    /// The corners of the rectangle that casts it: a rounded card's, so no square corner of shadow
    /// shows past the card's.
    public var radius = 0.0 {
        didSet { if radius != oldValue { needsLayout = true } }
    }

    public init(_ depth: Look.Shadow, look: Look) {
        self.depth = depth
        self.look = look
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The layers as drawn, one per layer of the look's shadow.
    public var cast: [CALayer] {
        layer?.sublayers ?? []
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        castShadows()
    }

    private func castShadows() {
        guard let layer else { return }
        let shadows = depth.layers(look)
        while (layer.sublayers?.count ?? 0) < shadows.count {
            layer.addSublayer(CALayer())
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (shadow, cast) in zip(shadows, cast) {
            cast.frame = layer.bounds
            let box = layer.bounds.insetBy(dx: -shadow.spread, dy: -shadow.spread), corner = min(radius + shadow.spread, Look.Corner.full(Double(min(box.width, box.height))))
            cast.shadowPath = radius > 0 ? CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil) : CGPath(rect: box, transform: nil)
            cast.shadowColor = NSColor(Tint(shadow.color.rgb)).cgColor
            cast.shadowOpacity = Float(shadow.color.alpha)
            cast.shadowRadius = shadow.blur / 2
            cast.shadowOffset = CGSize(width: 0, height: -shadow.y)
        }
        CATransaction.commit()
    }

    override public func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

extension Look.Shadow {
    /// `shape` filled in the colour set, once under each layer of the shadow: what draws itself
    /// with its shadow in one pass, as a tooltip's card does.
    @MainActor
    func fill(_ shape: NSBezierPath, look: Look) {
        for layer in layers(look) {
            NSGraphicsContext.saveGraphicsState()
            let cast = NSShadow()
            cast.shadowColor = NSColor(layer.color)
            cast.shadowOffset = NSSize(width: 0, height: -layer.y)
            cast.shadowBlurRadius = layer.blur
            cast.set()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}
