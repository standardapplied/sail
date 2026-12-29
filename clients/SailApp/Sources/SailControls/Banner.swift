import AppKit
import SailLook

/// A banner in the flow above what it is about (`BannerPaint`): a neutral well in a box's corners
/// under its line, a 16 pt mark, a semibold title (regular where the banner is one calm sentence,
/// not `bold`), the two in the danger colour for an error, an optional line under it, and at most one small secondary action at its trailing
/// edge, padded 10, 10, 10 and 12 pt inside its 1 pt edge and mirrored right to left. Its words are
/// a ``SaidText``: selected and copied as text, the command it is given offered to copy. VoiceOver reads it
/// as a group with its words, the action inside it.
@MainActor
public final class Banner: NSView {
    static let padding = Look.Space.m + Look.hairline
    static let mark = 16.0, gap = Look.Space.s

    public var look: Look {
        didSet {
            action?.look = look
            said.look = look
            said.show(words, command: command)
            needsDisplay = true
        }
    }

    public let tone: BannerTone
    public let action: SailButton?
    public let said: SaidText
    private let title: String
    private let line: String?
    private let command: String?
    private let bold: Bool

    public init(
        _ tone: BannerTone, title: String, line: String? = nil, command: String? = nil, bold: Bool = true, action: SailButton? = nil, mono: LabelFont? = nil,
        look: Look
    ) {
        self.tone = tone
        self.command = command
        self.title = title
        self.line = line
        self.bold = bold
        self.action = action
        self.look = look
        said = SaidText(look: look, mono: mono)
        super.init(frame: .zero)
        clipsToBounds = false
        addSubview(said)
        if let action { addSubview(action) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
        setAccessibilityHelp(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// It was just put where a person sees it, in a page that already stood: it fades in over ``Look/Timing/slide``
    /// (``Motion/come(_:over:motion:)``). A banner made with its page is not told so, and stands with it at once.
    public func arrived() {
        Motion.come(self, over: Look.Timing.slide)
    }

    /// It goes from its place, taken out of its superview at once; where it was seen, a still of it fades out over
    /// ``Look/Timing/baseOut`` (``Motion/go(_:over:motion:)``).
    public func leave() {
        Motion.go(self, over: Look.Timing.baseOut)
        removeFromSuperview()
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `rect` as it stands in the banner's reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    var words: NSAttributedString {
        let words = NSMutableAttributedString(attributedString: Self.said(title, .interface(bold ? .labelStrong : .label), BannerPaint(tone, look: look).title, rightToLeft: rightToLeft))
        if let line {
            words.append(Self.said("\n" + line, .interface(.small), look.textSecondary, before: 2, rightToLeft: rightToLeft))
        }
        return words
    }

    /// `text` set as `setting` in `ink`, in lines as tall as its style says, `before` under the
    /// line above.
    static func said(_ text: String, _ setting: TextSetting, _ ink: Tint, before: Double = 0, rightToLeft: Bool) -> NSAttributedString {
        let lines = setting.lines()
        lines.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
        lines.paragraphSpacingBefore = before
        var attributes = setting.attributes(ink)
        attributes[.paragraphStyle] = lines
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// The action's box, at the top of the trailing edge.
    private var actionBox: NSRect? {
        guard let action else { return nil }
        let size = action.intrinsicContentSize
        return NSRect(x: Double(bounds.width) - Self.padding - Double(size.width), y: Self.padding, width: Double(size.width), height: Double(size.height))
    }

    /// The words' rectangle for a banner `width` wide.
    func wordsRect(width: Double) -> NSRect {
        let leading = Self.padding + Self.mark + Self.gap
        let room = max(width - leading - Self.padding - (action.map { Double($0.intrinsicContentSize.width) + Self.gap } ?? 0), 1)
        said.show(words, command: command)
        return NSRect(x: leading, y: Self.padding, width: room, height: said.height(width: room))
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(width: bounds.width > 0 ? Double(bounds.width) : 10000))
    }

    /// Its height `width` wide: its words' lines, or its mark or its action where taller, inside its padding.
    package func height(width: Double) -> Double {
        let content = max(Double(wordsRect(width: width).height), Self.mark + 1, Double(action?.intrinsicContentSize.height ?? 0))
        return Self.padding + content + Self.padding
    }

    override public func setFrameSize(_ newSize: NSSize) {
        let widened = newSize.width != frame.width
        super.setFrameSize(newSize)
        needsLayout = true
        if widened { invalidateIntrinsicContentSize() }
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        said.frame = reading(wordsRect(width: Double(bounds.width)))
        if let action, let box = actionBox { action.frame = action.frame(forAlignmentRect: reading(box)) }
    }

    override public func draw(_: NSRect) {
        let paint = BannerPaint(tone, look: look)
        Draw.box(bounds, radius: Look.Corner.box, fill: Tint(paint.fill), edge: paint.edge)
        Draw.icon(tone.icon, in: reading(NSRect(x: Self.padding, y: Self.padding + 1, width: Self.mark, height: Self.mark)), ink: paint.mark)
    }
}

extension Banner: Marked {
    package var drawnMarks: [Mark] {
        let paint = BannerPaint(tone, look: look)
        return look.marks(fill: Tint(paint.fill), area: Double(bounds.width * bounds.height)) + look.marks(line: paint.mark)
    }
}
