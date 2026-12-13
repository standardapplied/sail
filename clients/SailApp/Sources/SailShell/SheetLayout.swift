import AppKit
import SailControls
import SailLook

/// How the app's own sheets (Store a Key, New project) lay themselves out, every frame set by
/// arithmetic: words set to the leading edge (or the trailing) in the look's inks, keeping their
/// own direction right to left; a view placed at its own height for a width; and a frame laid out
/// left to right turned about the sheet's middle right to left.
@MainActor
struct SheetLayout {
    let width: Double
    let direction: NSUserInterfaceLayoutDirection
    let look: Look
    let titleFont: TitleFont

    func titled(_ words: String) -> NSAttributedString {
        let title = TextSetting.title(.heading, titleFont), style = paragraph()
        style.minimumLineHeight = title.lineHeight
        style.maximumLineHeight = title.lineHeight
        var attributes = title.attributes(look.text)
        attributes[.paragraphStyle] = style
        return NSAttributedString(string: words, attributes: attributes)
    }

    func text(_ words: String, _ style: NSFont.InterfaceStyle, _ ink: Tint, trailing: Bool = false, wraps: Bool = false) -> NSAttributedString {
        NSAttributedString(string: words, attributes: [
            .font: NSFont.interface(style), .foregroundColor: NSColor(ink), .paragraphStyle: paragraph(trailing: trailing, wraps: wraps),
        ])
    }

    /// Set to the leading edge, or the trailing; a line that does not wrap is cut with an ellipsis.
    func paragraph(trailing: Bool = false, wraps: Bool = true) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = (direction == .rightToLeft) != trailing ? .right : .left
        style.baseWritingDirection = .natural
        style.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        return style
    }

    /// `view` at `x`, `y`, `width` wide, at its own height for that width; where it ends. A field's
    /// frame holds the control room around its box.
    func place(_ view: NSView, x: Double, y: Double, width: Double) -> Double {
        let room = view is SailTextField ? Look.controlRoom : 0
        view.frame = mirrored(NSRect(x: x - room, y: y - room, width: width + 2 * room, height: 10))
        let height = (view as? NSTextField).map { Self.height($0, width) } ?? Double(ceil(view.intrinsicContentSize.height))
        view.frame = mirrored(NSRect(x: x - room, y: y - room, width: width + 2 * room, height: height + 2 * room))
        return y + height
    }

    /// A label's height as its cell draws it at `width`.
    static func height(_ label: NSTextField, _ width: Double) -> Double {
        Double(ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10000)).height ?? 0))
    }

    /// A foot's height: `help` wrapped in the room `buttons` leave at its trailing end, or the buttons' height where it is taller.
    func foot(_ help: NSTextField, buttons: [SailButton]) -> Double {
        let widths = buttons.reduce(0) { $0 + Double($1.intrinsicContentSize.width) } + Double(max(buttons.count - 1, 0)) * SheetMeasure.buttonGap
        let room = max(width - 3 * SheetMeasure.footer - widths, 1)
        return max(Self.height(help, room), Double(buttons.first?.intrinsicContentSize.height ?? 0)) + 2 * SheetMeasure.footer
    }

    /// The foot from `top`, `height` tall: `buttons` from its trailing end, the first there, and `help` in the room they leave.
    func place(foot help: NSTextField, buttons: [SailButton], top: Double, height: Double) {
        let middle = top + (height / 2).rounded()
        var trailing = width - SheetMeasure.footer
        for button in buttons {
            let size = button.intrinsicContentSize
            let box = NSRect(x: trailing - Double(size.width), y: middle - Double(size.height) / 2, width: Double(size.width), height: Double(size.height))
            button.frame = mirrored(box).insetBy(dx: -Look.controlRoom, dy: -Look.controlRoom)
            trailing = Double(box.minX) - SheetMeasure.buttonGap
        }
        let room = max(trailing - 2 * SheetMeasure.footer + SheetMeasure.buttonGap, 1), tall = Self.height(help, room)
        help.frame = mirrored(NSRect(x: SheetMeasure.footer, y: middle - tall / 2, width: room, height: tall))
    }

    /// A sheet's `fields`, `fields` tall, in what of `room` its foot, `foot` tall, leaves them, scrolling past it, and the sheet
    /// made as tall as both: how much of the fields shows.
    func frame(_ sheet: NSPanel, body: NSView, scroll: NSScrollView, ground: SheetGround, fields: Double, foot: Double, room: Double) -> Double {
        let shown = min(fields, max(room - foot, 0))
        body.frame = NSRect(x: 0, y: 0, width: width, height: fields)
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: shown)
        ground.footerTop = shown
        sheet.setContentSize(NSSize(width: width, height: shown + foot))
        ground.frame = NSRect(x: 0, y: 0, width: width, height: shown + foot)
        ground.needsDisplay = true
        return shown
    }

    /// A group's mono eyebrow, set to the leading edge.
    func eyebrow(_ words: String, mono: LabelFont) -> NSAttributedString {
        let eyebrow = NSMutableAttributedString(attributedString: Draw.eyebrow(words, mono: mono, ink: look.textTertiary))
        eyebrow.addAttribute(.paragraphStyle, value: paragraph(wraps: false), range: NSRange(location: 0, length: eyebrow.length))
        return eyebrow
    }

    /// `rect`, laid out left to right, turned about the sheet's middle right to left.
    func mirrored(_ rect: NSRect) -> NSRect {
        guard direction == .rightToLeft else { return rect }
        return NSRect(x: width - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }
}

/// A sheet's ground and the hairline over its footer, where it has one (`footerTop` past 0).
@MainActor
final class SheetGround: NSView {
    var look: Look {
        didSet { needsDisplay = true }
    }

    var footerTop = 0.0

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_: NSRect) {
        NSColor(Tint(look.surfacePop)).setFill()
        bounds.fill()
        guard footerTop > 0 else { return }
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: footerTop, width: Double(bounds.width), height: Look.hairline).fill()
    }
}
