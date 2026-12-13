import AppKit
import SailControls
import SailLook

/// The sheet's edge on the window's ground: a 1 pt hairline down its leading edge (the rail's
/// border), round its top leading corner at the sheet's radius and along its top, in the look's
/// `cardEdge`; with none, hidden. Its trailing and bottom edges are the window's own. It is three
/// small views laid along the sheet, two 1 pt lines and a corner, each with its own small layer and
/// taking no clicks, so nothing the sheet's size lies over the terminals: a full-card bitmap was
/// painted again at every change of look, and a full-card shape layer over them was drawn again with
/// every frame they committed (their drawables held back 80 to 100 ms in the floods).
@MainActor
package final class CardEdge {
    package var look: Look {
        didSet { if look != oldValue { paint() } }
    }

    /// The lines (leading, top), then the corner.
    package let parts: [NSView]
    private let lines: [Line]
    private let corner: Arc

    package init(look: Look) {
        self.look = look
        lines = (0 ..< 2).map { _ in Line() }
        corner = Arc()
        parts = lines + [corner]
        paint()
    }

    /// Whether the outline is drawn: not when the look has no edge.
    package var isHidden: Bool {
        parts.allSatisfy(\.isHidden)
    }

    /// Lays the parts over `card`'s leading and top edges in `root`, above the card: the corner is
    /// the card's top leading one, its top right right to left.
    package func place(around card: NSView, in root: NSView) {
        let reach = ShellApp.sheetCorner
        for part in parts {
            part.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(part, positioned: .above, relativeTo: card)
        }
        let (leading, top) = (lines[0], lines[1])
        NSLayoutConstraint.activate([
            leading.leadingAnchor.constraint(equalTo: card.leadingAnchor), leading.widthAnchor.constraint(equalToConstant: Look.hairline),
            leading.topAnchor.constraint(equalTo: card.topAnchor, constant: reach), leading.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            top.topAnchor.constraint(equalTo: card.topAnchor), top.heightAnchor.constraint(equalToConstant: Look.hairline),
            top.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: reach), top.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            corner.widthAnchor.constraint(equalToConstant: reach), corner.heightAnchor.constraint(equalToConstant: reach),
            corner.leadingAnchor.constraint(equalTo: card.leadingAnchor), corner.topAnchor.constraint(equalTo: card.topAnchor),
        ])
    }

    /// The parts in the look's edge; with none, hidden.
    private func paint() {
        let edge = look.cardEdge.map { NSColor($0).cgColor }
        for part in parts {
            part.isHidden = edge == nil
        }
        guard let edge else { return }
        lines.forEach { $0.layer?.backgroundColor = edge }
        corner.shape.strokeColor = edge
    }

    /// A 1 pt line of the outline: its layer's colour, and no bitmap.
    final class Line: NSView {
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        override var wantsUpdateLayer: Bool {
            true
        }

        override func updateLayer() {}

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }
    }

    /// The outline's top leading corner: a quarter circle of the sheet's radius in its own shape
    /// layer, from the leading line to the top one.
    final class Arc: NSView {
        let shape = CAShapeLayer()

        init() {
            super.init(frame: .zero)
            shape.fillColor = nil
            shape.lineWidth = Look.hairline
            shape.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
            layer = shape
            wantsLayer = true
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        /// Whether it is the sheet's top right corner: the view it stands in lays it out right to
        /// left.
        var onTheRight: Bool {
            superview?.userInterfaceLayoutDirection == .rightToLeft
        }

        /// The quarter circle in the layer's own space (y up), from the leading line's top to the
        /// top line's start, its stroke inside the corner's square.
        override func layout() {
            super.layout()
            LayoutPasses.ran(in: self)
            let reach = Double(bounds.width), inner = Look.hairline / 2, radius = reach - inner
            let (start, bend, end): (CGPoint, CGPoint, CGPoint) = onTheRight
                ? (CGPoint(x: 0, y: radius), CGPoint(x: radius, y: radius), CGPoint(x: radius, y: 0))
                : (CGPoint(x: reach, y: radius), CGPoint(x: inner, y: radius), CGPoint(x: inner, y: 0))
            let path = CGMutablePath()
            path.move(to: start)
            path.addArc(tangent1End: bend, tangent2End: end, radius: radius)
            shape.path = path
        }
    }
}

/// The one sheet the sections stand in, under the band beside the rail: its top leading corner
/// rounded at ``ShellApp/sheetCorner`` where it meets them (its top right right to left), its
/// other corners the window's.
@MainActor
package final class SectionSheet: NSView {
    package init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = ShellApp.sheetCorner
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The corner rounded, in the layer's own space (y up): its top left, or its top right where the
    /// view it stands in lays it out right to left.
    var rounded: CACornerMask {
        superview?.userInterfaceLayoutDirection == .rightToLeft ? .layerMaxXMaxYCorner : .layerMinXMaxYCorner
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        if layer?.maskedCorners != rounded { layer?.maskedCorners = rounded }
    }
}
