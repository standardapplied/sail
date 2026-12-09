import AppKit
import SailLook

/// A channel's header bar over its threads (``ChannelHeaderMeasure``): the channel's `#` and its
/// name, cut at its end and said whole on hover while it is; at its end New Thread, the screen's one
/// primary action, and before it the members button (``MembersButton``); before those, room kept
/// always for the widest word the connection says (``ChannelConnection``), its word at the room's
/// end and nothing there while live, so the name ends at the same place whatever the connection
/// does. A hairline runs along its foot. Narrow, the name is cut; the count and New Thread stay
/// whole. Placed by arithmetic, mirrored right to left.
@MainActor
public final class ChannelHeader: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    public var connection: ChannelConnection {
        didSet { if connection != oldValue { repaint() } }
    }

    public let members: MembersButton
    public let newThread: SailButton
    package let sign: Tile
    package let title = NSTextField(labelWithString: "")
    package let word = NSTextField(labelWithString: "")
    package let spinner: Spinner
    private let name: String
    private let onNewThread: @MainActor () -> Void

    public init(
        name: String, members: ChannelMembers, connection: ChannelConnection = .live, look: Look, mono: LabelFont, onNewThread: @escaping @MainActor () -> Void
    ) {
        self.name = name
        self.connection = connection
        self.look = look
        self.onNewThread = onNewThread
        self.members = MembersButton(members, look: look, mono: mono)
        newThread = SailButton(ChannelWords.newThread, kind: .primary, size: ChannelHeaderMeasure.control, look: look, target: nil, action: nil)
        sign = Tile(ChannelRow.sign, bare: true, look: look, mono: mono)
        spinner = Spinner(look: look)
        super.init(frame: .zero)
        newThread.target = self
        newThread.action = #selector(pressNewThread(_:))
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.tipWhenCut(name)
        for view: NSView in [sign, title, spinner, word, self.members.button, newThread] {
            addSubview(view)
        }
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
        NSSize(width: NSView.noIntrinsicMetric, height: ChannelHeaderMeasure.height)
    }

    @objc private func pressNewThread(_: Any?) {
        onNewThread()
    }

    private func repaint() {
        title.attributedStringValue = Draw.text(name, .interface(ChannelHeaderMeasure.title), look.text).cut(.byTruncatingTail)
        word.attributedStringValue = Self.said(connection, look: look) ?? NSAttributedString()
        word.isHidden = connection.said == nil
        spinner.isHidden = !connection.working
        spinner.look = look
        sign.look = look
        members.look = look
        newThread.look = look
        needsLayout = true
        needsDisplay = true
    }

    private static func said(_ connection: ChannelConnection, look: Look) -> NSAttributedString? {
        connection.said.map { Draw.text($0, .interface(ChannelHeaderMeasure.word), look.textSecondary) }
    }

    /// The room kept for the connection: its widest word, with the working mark before a word
    /// that has one.
    package static let connectionRoom: Double = ChannelConnection.allCases.compactMap { connection in
        said(connection, look: .light).map { words in
            let label = NSTextField(labelWithAttributedString: words)
            return fitting(label).width + (connection.working ? SpinnerRing.size + ChannelHeaderMeasure.gap : 0)
        }
    }.max() ?? 0

    /// Where its parts stand from the leading edge: the sign, the name's room, the connection's
    /// room, and the two buttons' boxes, each centred in the bar.
    package var arrangement: (sign: NSRect, title: NSRect, room: NSRect, members: NSRect, newThread: NSRect) {
        let width = Double(bounds.width), height = Double(bounds.height)
        func box(_ wide: Double, endingAt end: Double, tall: Double) -> NSRect {
            NSRect(x: end - wide, y: ((height - tall) / 2).rounded(.down), width: wide, height: tall)
        }
        let control = ChannelHeaderMeasure.control.height, gap = ChannelHeaderMeasure.gap
        let made = box(Double(newThread.intrinsicContentSize.width), endingAt: width - ChannelHeaderMeasure.trailing, tall: control)
        let counted = box(Double(members.button.intrinsicContentSize.width), endingAt: Double(made.minX) - gap, tall: control)
        let room = box(Self.connectionRoom, endingAt: Double(counted.minX) - gap, tall: ChannelHeaderMeasure.word.lineHeight)
        let sign = box(ChannelHeaderMeasure.sign, endingAt: ChannelHeaderMeasure.leading + ChannelHeaderMeasure.sign, tall: ChannelHeaderMeasure.sign)
        let start = Double(sign.maxX) + ChannelHeaderMeasure.signGap
        let title = box(max(0, Double(room.minX) - gap - start), endingAt: max(start, Double(room.minX) - gap), tall: Self.fitting(self.title).height)
        return (sign, title, room, counted, made)
    }

    /// The size that shows all of `label`'s words on its line, in whole points.
    private static func fitting(_ label: NSTextField) -> (width: Double, height: Double) {
        let size = label.cell?.cellSize ?? .zero
        return (Double(size.width).rounded(.up), Double(size.height).rounded(.up))
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let parts = arrangement
        sign.frame = reading(parts.sign)
        let named = min(Double(parts.title.width), Self.fitting(title).width)
        title.frame = reading(NSRect(x: Double(parts.title.minX), y: Double(parts.title.minY), width: named, height: Double(parts.title.height)))
        let wide = Self.fitting(word).width, room = parts.room
        word.frame = reading(NSRect(x: Double(room.maxX) - wide, y: Double(room.minY), width: wide, height: Double(room.height)))
        let side = SpinnerRing.size
        spinner.frame = reading(NSRect(x: Double(room.maxX) - wide - ChannelHeaderMeasure.gap - side, y: ((Double(bounds.height) - side) / 2).rounded(.down), width: side, height: side))
        members.button.frame = members.button.frame(forAlignmentRect: reading(parts.members))
        newThread.frame = newThread.frame(forAlignmentRect: reading(parts.newThread))
    }

    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}
