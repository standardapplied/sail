import AppKit
import SailLook

/// One row of a menu or a picker: its title; at its end a quiet word, ⌘ and its key in a cap, and
/// an ink check while it is the value in force; a line under the title saying what it does makes
/// it two lines high. Under the pointer or the keys, the same thing in a menu, it sits on the
/// neutral chosen fill: the accent never marks a row.
@MainActor
package final class MenuRow: NSView {
    package struct Content: Equatable {
        package var title: String
        /// A quiet word at its end: a harness's own name for a mode.
        package var detail: String?
        /// Its key, said after ⌘ in a cap at its end.
        package var key: String?
        /// What it does, on a line under its title.
        package var about: String?
        /// Whether it is the value in force; nil in a menu that has none, which keeps no room for
        /// the check.
        package var current: Bool?

        package init(_ title: String, detail: String? = nil, key: String? = nil, about: String? = nil, current: Bool? = nil) {
            self.title = title
            self.detail = detail
            self.key = key
            self.about = about
            self.current = current
        }
    }

    package static let height = 28.0, twoLine = 52.0
    /// From its edge to its words, between its words and what its end holds, and the check's side.
    static let leading = 10.0, gap = 12.0, check = 12.0
    /// A two-line row's lines: the title's middle, the top of the line under it and its height.
    static let titleMiddle = 17.0, aboutTop = 28.0, aboutHeight = 16.0

    package let content: Content
    package var look: Look {
        didSet { needsDisplay = true }
    }

    package var highlighted = false {
        didSet { if highlighted != oldValue { needsDisplay = true } }
    }

    package var onChoose: @MainActor () -> Void = {}
    /// Told when a press on it ends, chosen or not.
    package var onRelease: @MainActor () -> Void = {}
    /// The mouse-downs and mouse-ups it took, for the drive to say where a click went.
    package private(set) var downs = 0, ups = 0
    /// Pressed: a mouse-down taken and its mouse-up not yet.
    package private(set) var pressed = false
    private let mono: LabelFont
    private var hover: Hover?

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

    /// Tells its owner as the pointer comes `over` it and goes `off` it: a menu whose highlight
    /// follows the pointer wherever it rests. A list the keys lead tracks the pointer itself.
    package func followPointer(over: @escaping @MainActor () -> Void, off: @escaping @MainActor () -> Void) {
        hover = Hover(over: self) { [weak self] in
            self?.hover?.inside == true ? over() : off()
        }
    }

    /// Two lines high with a line under its title.
    package var height: Double {
        content.about == nil ? Self.height : Self.twoLine
    }

    /// The width that shows all of its words.
    package var fittingWidth: Double {
        let end = [detail.map { Self.gap + Double($0.size().width) }, cap.map { Self.gap + Self.capWidth($0) }, content.current.map { _ in Self.gap + Self.check }].compactMap { $0 }.reduce(0, +)
        let lines = [Double(title.size().width) + end, about.map { Double($0.size().width) } ?? 0]
        return (lines.max() ?? 0).rounded(.up) + 2 * Self.leading
    }

    /// The highlight's fill: the chosen tile, under the pointer or the keys.
    package var fill: Tint? {
        highlighted ? look.fillChosen : nil
    }

    /// The check's ink, while it is the value in force.
    package var checkInk: Tint? {
        content.current == true ? look.text : nil
    }

    private var title: NSAttributedString {
        words(content.title, .systemFont(ofSize: Look.Step.callout.points), look.text)
    }

    private var detail: NSAttributedString? {
        content.detail.map { words($0, mono.font(Look.Step.micro.points, .regular) as NSFont, look.textTertiary) }
    }

    private var about: NSAttributedString? {
        content.about.map { words($0, .systemFont(ofSize: Look.Step.footnote.points), look.textSecondary) }
    }

    private var cap: NSAttributedString? {
        content.key.map { words("⌘" + $0, mono.font(Look.Step.caption.points, .regular) as NSFont, look.textSecondary) }
    }

    private static func capWidth(_ cap: NSAttributedString) -> Double {
        Double(cap.size().width) + 8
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
        let width = Double(bounds.width), middle = content.about == nil ? Double(bounds.height) / 2 : Self.titleMiddle
        var end = width - Self.leading
        if content.current != nil {
            end -= Self.check
            if let checkInk { Draw.icon(.check, in: mirrored(NSRect(x: end, y: middle - Self.check / 2, width: Self.check, height: Self.check)), ink: checkInk) }
            end -= Self.gap
        }
        if let cap {
            end -= Self.capWidth(cap)
            drawCap(cap, in: mirrored(NSRect(x: end, y: middle - 8, width: Self.capWidth(cap), height: 16)))
            end -= Self.gap
        }
        if let detail {
            let detailWidth = Double(detail.size().width).rounded(.up)
            end -= detailWidth
            draw(detail, from: end, width: detailWidth, middle: middle)
            end -= Self.gap
        }
        draw(title, from: Self.leading, width: end - Self.leading, middle: middle)
        if let about { draw(about, from: Self.leading, width: width - 2 * Self.leading, middle: Self.aboutTop + Self.aboutHeight / 2) }
    }

    private func drawCap(_ cap: NSAttributedString, in box: NSRect) {
        NSColor(look.separatorStrong).setStroke()
        let edge = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: Look.Corner.mark, yRadius: Look.Corner.mark)
        edge.lineWidth = 1
        edge.stroke()
        cap.draw(at: NSPoint(x: box.minX + 4, y: box.midY - cap.size().height / 2))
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
