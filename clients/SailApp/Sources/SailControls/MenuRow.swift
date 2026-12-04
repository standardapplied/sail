import AppKit
import SailLook

/// One row of a menu or a picker: what it leads with (a tile or a picture), its title, in the error
/// ink where it destroys something; at its end a quiet word, its keys in a cap, and an ink check
/// while it is the value in force; a line under the title saying what it does, or why it does
/// nothing, makes it two lines high. Under the pointer or the keys, the same thing in a menu, it
/// sits on the neutral chosen fill, its tile in ink: the accent never marks a row. One that does
/// nothing now is dimmed but for that line; one that cannot be chosen takes no press either.
@MainActor
package final class MenuRow: NSView {
    /// What a row leads with: letters or an icon in a tile, or a picture of its owner's as it is.
    package enum Lead: Equatable {
        case monogram(String), icon(LineIcon)
    }

    package struct Content: Equatable {
        package var title: String
        package var lead: Lead?
        /// A quiet word at its end: a harness's own name for a mode.
        package var detail: String?
        /// Its keys, as said in a cap at its end (⌘,).
        package var key: String?
        /// What it does, on a line under its title.
        package var about: String?
        /// Whether it is the value in force; nil in a menu that has none, which keeps no room for
        /// the check.
        package var current: Bool?
        /// It does nothing now, and is chosen to read why (a kind that does not start).
        package var dimmed = false

        package init(_ title: String, lead: Lead? = nil, detail: String? = nil, key: String? = nil, about: String? = nil, current: Bool? = nil) {
            self.title = title
            self.lead = lead
            self.detail = detail
            self.key = key
            self.about = about
            self.current = current
        }
    }

    package static let height = Look.Size.rowSide, twoLine = Look.Size.rowTwoLine
    /// From its edge to its words and from what its end holds to its other edge (the menu's one
    /// inset, ``MenuMeasure/edge``), between its words and what its end holds, and the check's side.
    package static let leading = MenuMeasure.edge
    static let gap = Look.Space.m, check = 12.0
    /// A two-line row's tile; a one-line row's is the list tile's.
    package static let tile = TilePaint.large
    /// A two-line row's lines: the title's middle, the top of the line under it and its height.
    static let titleMiddle = MenuMeasure.twoLine.titleMiddle, aboutTop = MenuMeasure.twoLine.aboutTop, aboutHeight = TextStyle.small.lineHeight

    package let content: Content
    package var look: Look {
        didSet { needsDisplay = true }
    }

    package var highlighted = false {
        didSet { if highlighted != oldValue { needsDisplay = true } }
    }

    /// A row of a list that stays on its page, not of a menu: the value in force is a place, on
    /// the chosen fill, and the row under the pointer is on the hover fill.
    package var standing = false {
        didSet { if standing != oldValue { needsDisplay = true } }
    }

    package var onChoose: @MainActor () -> Void = {}
    /// Told when a press on it ends, chosen or not.
    package var onRelease: @MainActor () -> Void = {}
    /// The mouse-downs and mouse-ups it took, for the drive to say where a click went.
    package private(set) var downs = 0, ups = 0
    /// Pressed: a mouse-down taken and its mouse-up not yet.
    package private(set) var pressed = false
    private let mono: LabelFont

    package init(_ content: Content, look: Look, mono: LabelFont) {
        self.content = content
        self.look = look
        self.mono = mono
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(content.title)
        setAccessibilityEnabled(true)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    package override var isFlipped: Bool {
        true
    }

    /// Two lines high with a line under its title.
    package var height: Double {
        content.about == nil ? Self.height : Self.twoLine
    }

    package override var fittingSize: NSSize {
        NSSize(width: fittingWidth, height: height)
    }

    /// The width that shows all of its words.
    package var fittingWidth: Double {
        let end = [detail.map { Self.gap + Double($0.size().width) }, cap.map { Self.gap + Self.capWidth($0) }, content.current.map { _ in Self.gap + Self.check }].compactMap { $0 }.reduce(0, +)
        let lines = [Double(title.size().width) + end, about.map { Double($0.size().width) } ?? 0]
        return (lines.max() ?? 0).rounded(.up) + wordsLeading + Self.leading
    }

    /// The box of the tile it leads with, left to right.
    package var leadBox: NSRect? {
        guard content.lead != nil else { return nil }
        let side = content.about == nil ? TilePaint.side : Self.tile
        return NSRect(x: Self.leading, y: (height - side) / 2, width: side, height: side)
    }

    /// Where its words start: after what it leads with.
    package var wordsLeading: Double {
        leadBox.map { Double($0.maxX) + Look.Space.s } ?? Self.leading
    }

    /// The middle of its title's line.
    private var middle: Double {
        content.about == nil ? Double(bounds.height) / 2 : Self.titleMiddle
    }

    /// Its key hint's box where the layout's direction puts it, nil with no key: it ends the row,
    /// or stands before the check of a row that has one.
    package var capBox: NSRect? {
        guard let cap else { return nil }
        let end = Double(bounds.width) - Self.leading - (content.current == nil ? 0 : Self.check + Self.gap) - Self.capWidth(cap)
        return mirrored(NSRect(x: end, y: middle - MenuMeasure.cap / 2, width: Self.capWidth(cap), height: MenuMeasure.cap))
    }

    /// Its tile's paint: in ink while it is the value in force, or highlighted in a menu.
    package var tilePaint: TilePaint {
        TilePaint(look: look, chosen: content.current == true || highlighted && !standing)
    }

    /// How much of their ink its tile, title and end show: dimmed while it does nothing.
    package var strength: Double {
        content.dimmed ? Look.dim : 1
    }

    /// Its fill: in a menu the chosen tile under the pointer or the keys; ``standing``, the chosen
    /// tile on the value in force and the hover fill under the pointer.
    package var fill: Tint? {
        guard standing else { return highlighted ? look.fillChosen : nil }
        return content.current == true ? look.fillChosen : highlighted ? look.fillHover : nil
    }

    /// The check's ink, while it is the value in force.
    package var checkInk: Tint? {
        content.current == true ? look.text : nil
    }

    private var title: NSAttributedString {
        words(content.title, .interface(.label), look.text)
    }

    private var detail: NSAttributedString? {
        content.detail.map { words($0, mono.font(.code) as NSFont, look.textTertiary) }
    }

    private var about: NSAttributedString? {
        content.about.map { words($0, .interface(.small), look.textSecondary) }
    }

    private var cap: NSAttributedString? {
        content.key.map { words($0, mono.font(.key) as NSFont, look.textSecondary) }
    }

    private static func capWidth(_ cap: NSAttributedString) -> Double {
        Double(cap.size().width) + 2 * Look.Space.xs
    }

    /// `text` on one line, cut at its end with an ellipsis, set to the layout's leading edge.
    private func words(_ text: String, _ font: NSFont, _ ink: Tint) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(ink), .paragraphStyle: style])
    }

    /// `rect`, given left to right, where the layout's direction puts it.
    private func mirrored(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    /// `text` in the `width` from `x`, its middle on `middle`.
    private func draw(_ text: NSAttributedString, from x: Double, width: Double, middle: Double) {
        let height = Double(text.size().height)
        text.draw(with: mirrored(NSRect(x: x, y: middle - height / 2, width: max(0, width), height: height)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    package override func draw(_: NSRect) {
        if let fill {
            NSColor(fill).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.control, yRadius: Look.Corner.control).fill()
        }
        let width = Double(bounds.width), middle = self.middle
        if let about { draw(about, from: wordsLeading, width: width - wordsLeading - Self.leading, middle: Self.aboutTop + Self.aboutHeight / 2) }
        var end = width - Self.leading
        if content.current != nil {
            end -= Self.check
            if let checkInk { Draw.icon(.check, in: mirrored(NSRect(x: end, y: middle - Self.check / 2, width: Self.check, height: Self.check)), ink: checkInk) }
            end -= Self.gap
        }
        NSGraphicsContext.current?.cgContext.setAlpha(strength)
        if let cap, let capBox {
            drawCap(cap, in: capBox)
            end -= Self.capWidth(cap) + Self.gap
        }
        if let detail {
            let detailWidth = Double(detail.size().width).rounded(.up)
            end -= detailWidth
            draw(detail, from: end, width: detailWidth, middle: middle)
            end -= Self.gap
        }
        draw(title, from: wordsLeading, width: end - wordsLeading, middle: middle)
        if let lead = content.lead, let box = leadBox { draw(lead, in: mirrored(box)) }
    }

    private func draw(_ lead: Lead, in box: NSRect) {
        let paint = tilePaint
        switch lead {
        case let .monogram(letters):
            Draw.box(box, radius: TilePaint.radius, fill: paint.fill, edge: paint.ring)
            let text = Draw.text(letters, mono.font(TilePaint.letter) as NSFont, paint.ink), size = text.size()
            text.draw(at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2))
        case let .icon(icon):
            Draw.box(box, radius: TilePaint.radius, fill: paint.fill, edge: paint.ring)
            let side = Double(box.width), inset = ((side - side * TilePaint.icon / TilePaint.side) / 2).rounded()
            Draw.icon(icon, in: box.insetBy(dx: inset, dy: inset), ink: paint.ink)
        }
    }

    private func drawCap(_ cap: NSAttributedString, in box: NSRect) {
        NSColor(look.separatorStrong).setStroke()
        let edge = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: Look.Corner.mark, yRadius: Look.Corner.mark)
        edge.lineWidth = 1
        edge.stroke()
        cap.draw(at: NSPoint(x: box.minX + Look.Space.xs, y: box.midY - cap.size().height / 2))
    }

    /// A click chooses it.
    package override func mouseUp(with event: NSEvent) {
        ups += 1
        pressed = false
        defer { onRelease() }
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onChoose()
    }

    package override func mouseDown(with _: NSEvent) {
        downs += 1
        pressed = true
    }

    /// The press is dropped: the menu closed under it.
    package func cancelPress() {
        pressed = false
    }

    package override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    package override func accessibilityPerformPress() -> Bool {
        onChoose()
        return true
    }
}

extension MenuRow: Marked {
    package var drawnMarks: [Mark] {
        look.marks(fill: fill, area: Double(bounds.width * bounds.height))
    }
}
