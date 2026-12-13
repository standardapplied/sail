import AppKit
import SailLook

/// How a label-and-value row is measured: a side panel's row tall, the gap between its label's
/// column and its value, and the most of the row a label's column takes.
public enum LabelValueMeasure {
    public static let height = Look.Size.rowSide, gap = Look.Space.l, labelMost = 0.4
}

/// One fact on one line (an Environment's repository, its computer's memory, the template's
/// version): the label in the label style's secondary ink, in the column its host gives every row
/// of a group so their values line up, then the value in the text ink; both in mono, left to right,
/// where they name a folder or an address. A value that does not fit is cut, a folder or an
/// address in its middle and words at their end, and said whole on hover; a label too. With no
/// label, the value takes the row. Nothing on it is pressed: what changes it is the host's. Placed
/// by arithmetic, mirrored right to left; VoiceOver reads it as one text, "label, value".
@MainActor
public final class LabelValueRow: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    /// The label's column, the same for every row of a group (``labelColumn(for:mono:width:)``).
    public var labelColumn = 0.0 {
        didSet { needsLayout = true }
    }

    package let label = NSTextField(labelWithString: "")
    package let value = NSTextField(labelWithString: "")
    private let labelWords: String?
    private let valueWords: String
    private let mono: LabelFont?

    /// The row saying `value` after `label`, in `mono` where given.
    public init(label: String?, value: String, mono: LabelFont? = nil, look: Look) {
        labelWords = label
        valueWords = value
        self.mono = mono
        self.look = look
        super.init(frame: .zero)
        for (field, words) in [(self.label, label), (self.value, value)] {
            field.maximumNumberOfLines = 1
            field.tipWhenCut(words)
            field.setAccessibilityElement(false)
            addSubview(field)
        }
        self.label.isHidden = label == nil
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel([label, value].compactMap(\.self).joined(separator: ", "))
        repaint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: LabelValueMeasure.height)
    }

    /// The column every row of a group gives its labels: the widest of `labels` whole, but at most
    /// ``LabelValueMeasure/labelMost`` of `width`.
    public static func labelColumn(for labels: [String], mono: LabelFont? = nil, width: Double) -> Double {
        let widest = labels.map { Double(ceil(NSTextField(labelWithAttributedString: said($0, mono: mono, ink: Look.light.textSecondary)).cell?.cellSize.width ?? 0)) }.max() ?? 0
        return min(widest, (width * LabelValueMeasure.labelMost).rounded(.down))
    }

    private static func said(_ words: String, mono: LabelFont?, ink: Tint) -> NSAttributedString {
        Draw.text(words, mono.map { $0.font(.code) as NSFont } ?? .interface(.label), ink)
    }

    private func repaint() {
        let cut: NSLineBreakMode = mono == nil ? .byTruncatingTail : .byTruncatingMiddle
        label.attributedStringValue = Self.said(labelWords ?? "", mono: mono, ink: look.textSecondary).cut(cut)
        value.attributedStringValue = Self.said(valueWords, mono: mono, ink: look.text).cut(cut)
        needsLayout = true
    }

    /// Where the label and the value stand from the leading edge, each centred on the row.
    package var arrangement: (label: NSRect, value: NSRect) {
        let width = Double(bounds.width), height = Double(bounds.height)
        func line(_ field: NSTextField, x: Double, room: Double) -> NSRect {
            let size = field.cell?.cellSize ?? .zero, tall = Double(ceil(size.height))
            return NSRect(x: x, y: ((height - tall) / 2).rounded(.down), width: max(0, min(Double(ceil(size.width)), room)), height: tall)
        }
        guard labelWords != nil else { return (.zero, line(value, x: 0, room: width)) }
        let column = min(labelColumn, width), start = column + LabelValueMeasure.gap
        return (line(label, x: 0, room: column), line(value, x: start, room: max(0, width - start)))
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let laid = arrangement, width = Double(bounds.width), rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        func reading(_ rect: NSRect) -> NSRect {
            rightToLeft ? NSRect(x: width - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height)) : rect
        }
        label.frame = reading(laid.label)
        value.frame = reading(laid.value)
    }
}
