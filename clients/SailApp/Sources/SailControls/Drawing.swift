import AppKit
import SailLook

/// Who holds the keys: the one answer every key hint asks, as a hint is on screen only while its key
/// does what it says. A view holds them while it is the first responder of a window that is key; a
/// sheet over the window, or another window, taking key status takes them from it.
@MainActor
public enum KeyHolder {
    /// `window` is key: its first responder holds the keys, and a key equivalent reaches any of its views.
    public static func isKey(_ window: NSWindow?) -> Bool {
        window?.isKeyWindow == true
    }

    /// `view` holds the keys: it is the first responder of its window, which is key.
    public static func holds(_ view: NSView) -> Bool {
        isKey(view.window) && isFirst(view)
    }

    /// The keys are held inside `view`: by it or a view within it, in a window that is key (a file
    /// pane's text, whose Save every view inside the pane reaches).
    public static func isIn(_ view: NSView) -> Bool {
        guard let window = view.window, isKey(window), let holder = of(window.firstResponder) as? NSView else { return false }
        return holder.isDescendant(of: view)
    }

    /// `view` is its window's first responder, key or not: where the window's keys go while it is.
    public static func isFirst(_ view: NSView) -> Bool {
        view.window.map { of($0.firstResponder) === view } ?? false
    }

    /// Who holds the keys through `responder`: a field being edited, not the window's field editor,
    /// which forgets the field once its editing ends.
    public static func of(_ responder: NSResponder?) -> NSResponder? {
        guard let editor = responder as? NSText, editor.isFieldEditor else { return responder }
        return editor.delegate as? NSResponder
    }
}

extension NSText {
    /// `range` chosen, cut to the text it holds now: one kept from before the text got shorter
    /// chooses what is left of it, never past its end, which AppKit raises on.
    public func choose(_ range: NSRange) {
        let count = string.utf16.count
        selectedRange = NSRange(location: min(range.location, count), length: min(range.length, max(count - range.location, 0)))
    }
}

extension NSTextView {
    /// Selected text drawn as the look's: the text's ink on the ink's own tint, never the system's
    /// blue, and on its quiet form where AppKit would draw its grey.
    public func paintSelection(_ look: Look) {
        selectedTextAttributes = [.backgroundColor: NSColor(look.textSelection), .foregroundColor: NSColor(look.text)]
        if textLayoutManager == nil { (layoutManager as? SelectionLayout)?.quiet = NSColor(look.textSelectionQuiet) }
    }
}

/// A TextKit 1 layout that draws a selection without the keys (a view not first responder, a
/// window in the back) on the look's quiet tint: AppKit ignores `selectedTextAttributes` there and
/// fills its own grey, set as the fill before it is asked.
public final class SelectionLayout: NSLayoutManager {
    var quiet: NSColor?

    override public func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        guard let quiet, [NSColor.unemphasizedSelectedContentBackgroundColor, .unemphasizedSelectedTextBackgroundColor].contains(color) else {
            return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
        }
        quiet.setFill()
        super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: quiet)
    }
}

/// A watch on what holds a window's keys (``KeyHolder``): it tells whenever the window becomes or
/// ceases to be key, or its first responder changes (once AppKit has recorded it), watching only
/// the window last given it.
@MainActor
public final class HolderWatch: NSObject {
    private let changed: @MainActor () -> Void
    private weak var window: NSWindow?
    private var responder: NSKeyValueObservation?

    public init(_ changed: @escaping @MainActor () -> Void) {
        self.changed = changed
    }

    /// Watches `window` from now on, and no longer the one before.
    public func watch(_ window: NSWindow?) {
        guard window !== self.window || responder == nil else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            if let old = self.window { NotificationCenter.default.removeObserver(self, name: name, object: old) }
            if let window { NotificationCenter.default.addObserver(self, selector: #selector(told), name: name, object: window) }
        }
        self.window = window
        responder = window?.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.changed() }
        }
    }

    @objc private func told() {
        changed()
    }
}

/// What every control draws the same way: a box in its corners, filled, with a 1 pt edge laid on
/// pixel boundaries, and the focus halo around it.
package enum Draw {
    package static func box(_ box: NSRect, radius: Double, fill: Tint?, edge: Tint?, dash: [CGFloat] = []) {
        if let fill {
            NSColor(fill).setFill()
            NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        }
        if let edge { stroke(box.insetBy(dx: 0.5, dy: 0.5), radius: radius - 0.5, width: 1, ink: edge, dash: dash) }
    }

    /// A check box in `box`: turned over to ink with its check when checked, else outlined.
    package static func checkBox(_ box: NSRect, checked: Bool, radius: Double, look: Look) {
        Draw.box(box, radius: radius, fill: checked ? Tint(look.inverse) : nil, edge: checked ? nil : look.separatorStrong)
        if checked { icon(.check, in: box.insetBy(dx: CheckBoxSize.inset, dy: CheckBoxSize.inset), ink: Tint(look.onInverse)) }
    }

    /// The focus ring outside `box`: the gap, then the 2 pt ring, each following the box's corners.
    package static func halo(_ halo: Halo, around box: NSRect, radius: Double) {
        let gap = Halo.gapWidth / 2
        stroke(box.insetBy(dx: -gap, dy: -gap), radius: radius + gap, width: Halo.gapWidth, ink: halo.gap)
        let out = Halo.gapWidth + Halo.width / 2
        stroke(box.insetBy(dx: -out, dy: -out), radius: radius + out, width: Halo.width, ink: halo.ring)
    }

    /// A field's soft halo outside `box`, 2 pt wide, following its corners.
    package static func fieldHalo(_ ink: Tint, around box: NSRect, radius: Double) {
        let out = FieldPaint.haloWidth / 2
        stroke(box.insetBy(dx: -out, dy: -out), radius: radius + out, width: FieldPaint.haloWidth, ink: ink)
    }

    static func stroke(_ rect: NSRect, radius: Double, width: Double, ink: Tint, dash: [CGFloat] = []) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        path.lineWidth = width
        if !dash.isEmpty { path.setLineDash(dash, count: dash.count, phase: 0) }
        NSColor(ink).setStroke()
        path.stroke()
    }

    /// `text` drawn with its baseline at `baseline` (a flipped view's points from the top).
    static func line(_ text: NSAttributedString, x: Double, baseline: Double) {
        let font = text.length > 0 ? text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
        let scale = Double(NSGraphicsContext.current?.cgContext.ctm.a ?? 1)
        text.draw(at: NSPoint(x: x, y: TextLine.snapped(baseline, scale: max(scale, 1)) - Double(font?.ascender ?? 0)))
    }

    /// `text` set in `font` and `ink`, letter-spaced `tracking` ems.
    package static func text(_ text: String, _ font: NSFont, _ ink: Tint, tracking: Double = 0) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(ink), .kern: tracking * Double(font.pointSize)])
    }

    /// `words` as the one eyebrow, a section's or a field's label: in capitals, in the eyebrow's
    /// face, weight and letter spacing. Every eyebrow is made here, so the three never part.
    package static func eyebrow(_ words: String, mono: LabelFont, ink: Tint) -> NSAttributedString {
        text(words.uppercased(), mono.font(.eyebrow) as NSFont, ink, tracking: TextStyle.eyebrow.tracking)
    }

    /// A disclosure's chevron filling `rect`: down while open, else pointing along the line, mirrored
    /// right to left.
    package static func disclosure(open: Bool, in rect: NSRect, ink: Tint, rightToLeft: Bool) {
        let shown = open ? LineIcon.down : .right
        icon(shown, in: rect, ink: ink, mirrored: rightToLeft && shown.mirrors)
    }

    /// One of the design's line icons filling `rect`, mirrored about its middle when `mirrored`.
    package static func icon(_ icon: LineIcon, in rect: NSRect, ink: Tint, mirrored: Bool) {
        guard mirrored else { return self.icon(icon, in: rect, ink: ink) }
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        context?.translateBy(x: rect.midX * 2, y: 0)
        context?.scaleBy(x: -1, y: 1)
        self.icon(icon, in: rect, ink: ink)
        context?.restoreGState()
    }

    /// One of the design's line icons filling `rect`, its strokes scaled with it as an SVG's are.
    package static func icon(_ icon: LineIcon, in rect: NSRect, ink: Tint) {
        strokes(icon.strokes, in: rect, ink: ink)
    }

    /// Line-icon strokes on the icons' 24-unit grid filling `rect`, scaled with it as an SVG's are.
    /// An arc goes on from the stroke before only where that one ends at its start; otherwise it
    /// starts a line of its own, as an SVG's next path does, never joined to the last by a line.
    package static func strokes(_ drawn: [LineIcon.Stroke], in rect: NSRect, ink: Tint) {
        let scale = Double(rect.width) / LineIcon.side, down = NSGraphicsContext.current?.isFlipped ?? true
        func at(_ point: LineIcon.Point) -> NSPoint {
            NSPoint(x: Double(rect.minX) + point.x * scale, y: down ? Double(rect.minY) + point.y * scale : Double(rect.maxY) - point.y * scale)
        }
        let strokes = NSBezierPath(), fills = NSBezierPath()
        for stroke in drawn {
            switch stroke {
            case let .lines(points, closed):
                strokes.move(to: at(points[0]))
                for point in points.dropFirst() { strokes.line(to: at(point)) }
                if closed { strokes.close() }
            case let .circle(centre, radius):
                strokes.appendOval(in: NSRect(origin: at(LineIcon.Point(centre.x - radius, centre.y - (down ? radius : -radius))), size: NSSize(width: 2 * radius * scale, height: 2 * radius * scale)))
            case let .arc(centre, radius, from, to):
                let start = at(LineIcon.Point(centre.x + radius * cos(from * .pi / 180), centre.y + radius * sin(from * .pi / 180)))
                if strokes.isEmpty || hypot(strokes.currentPoint.x - start.x, strokes.currentPoint.y - start.y) > 0.01 { strokes.move(to: start) }
                strokes.appendArc(withCenter: at(centre), radius: radius * scale, startAngle: down ? from : -from, endAngle: down ? to : -to, clockwise: !down)
            case let .dot(centre, radius):
                fills.appendOval(in: NSRect(origin: at(LineIcon.Point(centre.x - radius, centre.y - (down ? radius : -radius))), size: NSSize(width: 2 * radius * scale, height: 2 * radius * scale)))
            case let .block(origin, side, corner):
                let block = NSBezierPath(roundedRect: NSRect(origin: at(LineIcon.Point(origin.x, origin.y + (down ? 0 : side))), size: NSSize(width: side * scale, height: side * scale)), xRadius: corner * scale, yRadius: corner * scale)
                strokes.append(block)
                fills.append(block)
            }
        }
        NSColor(ink).set()
        strokes.lineWidth = LineIcon.width * scale
        strokes.lineCapStyle = .round
        strokes.lineJoinStyle = .round
        strokes.stroke()
        fills.fill()
    }
}

extension NSAttributedString {
    /// These words cut at `mode` with an ellipsis where they do not fit their one line. An
    /// attributed label draws with its words' own line breaking, whatever the field's
    /// `lineBreakMode`, so a cut is set here; any other paragraph style is kept.
    public func cut(_ mode: NSLineBreakMode) -> NSAttributedString {
        let cut = NSMutableAttributedString(attributedString: self)
        let style = ((length > 0 ? attribute(.paragraphStyle, at: 0, effectiveRange: nil) : nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.lineBreakMode = mode
        cut.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cut.length))
        return cut
    }

    /// These words whole where they are at most `width` wide, else cut with one ellipsis where
    /// `mode` says: in their middle, keeping as much of both ends as fits (a host is known by its
    /// ends), or at their end; nothing where not even the ellipsis fits. Measured, not left to the
    /// line's drawing, so what is drawn is what was fitted.
    package func cut(to width: Double, _ mode: NSLineBreakMode = .byTruncatingMiddle) -> NSAttributedString {
        guard Double(size().width) > width else { return self }
        let characters = Array(string), attributes = length > 0 ? attributes(at: 0, effectiveRange: nil) : [:]
        func keeping(_ kept: Int) -> NSAttributedString {
            let words = mode == .byTruncatingTail
                ? String(characters.prefix(kept)) + "\u{2026}"
                : String(characters.prefix((kept + 1) / 2)) + "\u{2026}" + String(characters.suffix(kept / 2))
            return NSAttributedString(string: words, attributes: attributes)
        }
        var fits = -1, over = characters.count
        while over - fits > 1 {
            let kept = (fits + over) / 2
            if Double(keeping(kept).size().width) <= width { fits = kept } else { over = kept }
        }
        return fits < 0 ? NSAttributedString() : keeping(fits)
    }
}

public extension Look {
    /// The look the appearance names, contrasted while the Mac's Increase Contrast is on.
    static func of(_ appearance: NSAppearance, contrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast) -> Look {
        let look: Look = appearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? .light : .dark
        return contrast ? look.contrasted() : look
    }
}
