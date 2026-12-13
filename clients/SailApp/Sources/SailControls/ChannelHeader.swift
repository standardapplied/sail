import AppKit
import SailLook

/// A view of a channel its header switches between: its threads, its board, or its Environment.
public enum ChannelPart: CaseIterable, Equatable, Sendable {
    case threads, board, environment

    /// What VoiceOver calls the switch.
    public static let voice = "Channel views"

    public var said: String {
        switch self {
        case .threads: "Threads"
        case .board: "Board"
        case .environment: "Environment"
        }
    }
}

/// A channel's header bar over its views (``ChannelHeaderMeasure``): the channel's `#` and its
/// name, cut at its end and said whole on hover while it is; after the name, where it is given them,
/// the switch between the channel's views (``Segments``, as a thread's header switches its parts),
/// which keeps its width and follows the name; at its end New Thread, the screen's one
/// primary action, and before it the members button (``MembersButton``); before those, room kept
/// always for the widest word the connection says (``ChannelConnection``), its word at the room's
/// end and nothing there while live, so the name ends at the same place whatever the connection
/// does. A hairline runs along its foot. Narrow, the name is cut; the count, the switch and New
/// Thread stay whole. The bar is laid from its end: New Thread and the members first, then the
/// switch's room, then the name, which keeps at least ``ChannelHeaderMeasure/nameLeast``; the
/// connection's room is given only from what is left (``Fit``), so nothing overlaps at any width.
/// Placed by arithmetic, mirrored right to left.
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
    /// The switch between the channel's views; none where it is given fewer than two.
    package let parts: Segments<ChannelPart>?
    package let sign: Tile
    package let title = NSTextField(labelWithString: "")
    package let word = NSTextField(labelWithString: "")
    package let spinner: Spinner
    private let name: String
    private let onNewThread: @MainActor () -> Void

    /// The bar of channel `name`, switching between `parts` with `chosen` chosen, telling `onPart` of a part chosen.
    public init(
        name: String, members: ChannelMembers, connection: ChannelConnection = .live, parts: [ChannelPart] = [], chosen: ChannelPart = .threads, look: Look, mono: LabelFont,
        onPart: @escaping @MainActor (ChannelPart) -> Void = { _ in }, onNewThread: @escaping @MainActor () -> Void
    ) {
        self.name = name
        self.connection = connection
        self.look = look
        self.onNewThread = onNewThread
        self.members = MembersButton(members, look: look, mono: mono)
        newThread = SailButton(ChannelWords.newThread, kind: .primary, size: ChannelHeaderMeasure.control, look: look, target: nil, action: nil)
        sign = Tile(ChannelRow.sign, bare: true, look: look, mono: mono)
        spinner = Spinner(look: look)
        self.parts = parts.count > 1 ? Segments(parts, chosen: chosen, height: ChannelHeaderMeasure.control.height, voice: ChannelPart.voice, look: look, said: \.said) : nil
        super.init(frame: .zero)
        self.parts?.onChoose = onPart
        newThread.target = self
        newThread.action = #selector(pressNewThread(_:))
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.tipWhenCut(name)
        for view: NSView in [sign, title, self.parts, spinner, word, self.members.button, newThread].compactMap(\.self) {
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

    /// The members' list floats over the bar in a panel of its own: hidden, or out of its window, the bar lets it go.
    override public func viewDidHide() {
        super.viewDidHide()
        members.picker.close()
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { members.picker.close() }
    }

    @objc private func pressNewThread(_: Any?) {
        onNewThread()
    }

    private func repaint() {
        title.attributedStringValue = Draw.text(name, .interface(ChannelHeaderMeasure.title), look.text).cut(.byTruncatingTail)
        word.attributedStringValue = Self.said(connection, look: look) ?? NSAttributedString()
        spinner.look = look
        sign.look = look
        parts?.look = look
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

    /// How the connection is said in the room the bar has for it beside the name's least: in the
    /// room kept for the widest word, the name ending at the same place whatever is said; narrower,
    /// its word alone (the working mark before it where it has one), its working mark alone with
    /// the word said on hover, or nothing beside the name, the word then said on hover over it.
    package enum Fit: Equatable {
        case kept, word, mark, onHover
    }

    /// Where its parts stand from the leading edge: the sign, the name's room, the switch, the
    /// connection's room, the two buttons' boxes, each centred in the bar, and how the connection is
    /// said.
    package var arrangement: (sign: NSRect, title: NSRect, parts: NSRect, room: NSRect, members: NSRect, newThread: NSRect, fit: Fit) {
        let width = Double(bounds.width), height = Double(bounds.height)
        func box(_ wide: Double, endingAt end: Double, tall: Double) -> NSRect {
            NSRect(x: end - wide, y: ((height - tall) / 2).rounded(.down), width: wide, height: tall)
        }
        let control = ChannelHeaderMeasure.control.height, gap = ChannelHeaderMeasure.gap
        let made = box(Double(newThread.intrinsicContentSize.width), endingAt: width - ChannelHeaderMeasure.trailing, tall: control)
        let counted = box(Double(members.button.intrinsicContentSize.width), endingAt: Double(made.minX) - gap, tall: control)
        let sign = box(ChannelHeaderMeasure.sign, endingAt: ChannelHeaderMeasure.leading + ChannelHeaderMeasure.sign, tall: ChannelHeaderMeasure.sign)
        let start = Double(sign.maxX) + ChannelHeaderMeasure.signGap, end = Double(counted.minX) - gap
        let switched = parts.map { Double($0.fittingSize.width) + gap } ?? 0
        let (fit, wide) = Self.fit(connection, spare: end - start - ChannelHeaderMeasure.nameLeast - switched - gap, word: Self.fitting(word).width)
        let room = box(wide, endingAt: end, tall: ChannelHeaderMeasure.word.lineHeight)
        let named = (wide > 0 ? Double(room.minX) - gap : end) - switched
        let title = box(max(0, named - start), endingAt: max(start, named), tall: Self.fitting(self.title).height)
        let after = start + min(Double(title.width), Self.fitting(self.title).width) + gap
        let parts = self.parts.map { box(Double($0.fittingSize.width), endingAt: after + Double($0.fittingSize.width), tall: ChannelHeaderMeasure.control.height) } ?? .zero
        return (sign, title, parts, room, counted, made, fit)
    }

    /// How `connection` is said with `spare` beside the name's least, its word `word` wide, and
    /// the room that takes.
    private static func fit(_ connection: ChannelConnection, spare: Double, word: Double) -> (Fit, Double) {
        let mark = connection.working ? SpinnerRing.size + ChannelHeaderMeasure.gap : 0
        if spare >= connectionRoom { return (.kept, connectionRoom) }
        guard connection.said != nil else { return (.kept, 0) }
        if spare >= word + mark { return (.word, word + mark) }
        if connection.working, spare >= SpinnerRing.size { return (.mark, SpinnerRing.size) }
        return (.onHover, 0)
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
        let laid = arrangement
        sign.frame = reading(laid.sign)
        let named = min(Double(laid.title.width), Self.fitting(title).width)
        title.frame = reading(NSRect(x: Double(laid.title.minX), y: Double(laid.title.minY), width: named, height: Double(laid.title.height)))
        let said = connection.said, worded = said != nil && [.kept, .word].contains(laid.fit)
        let wide = worded ? Self.fitting(word).width : 0, room = laid.room
        word.isHidden = !worded
        word.frame = reading(NSRect(x: Double(room.maxX) - wide, y: Double(room.minY), width: wide, height: Double(room.height)))
        let side = SpinnerRing.size
        spinner.isHidden = !connection.working || laid.fit == .onHover
        spinner.frame = reading(NSRect(x: Double(room.maxX) - wide - (worded ? ChannelHeaderMeasure.gap : 0) - side, y: ((Double(bounds.height) - side) / 2).rounded(.down), width: side, height: side))
        let marked = laid.fit == .mark ? said : nil, hovered = laid.fit == .onHover ? said.map { name + " · " + $0 } : nil
        if spinner.tip != marked { spinner.tip = marked }
        if title.tip != (hovered ?? name) || (title.tooltip?.onlyWhenCut == true) == (hovered != nil) {
            if let hovered { title.tip = hovered } else { title.tipWhenCut(name) }
            title.tooltip?.onlyWhenCut = hovered == nil
        }
        parts?.frame = reading(laid.parts)
        members.button.frame = members.button.frame(forAlignmentRect: reading(laid.members))
        newThread.frame = newThread.frame(forAlignmentRect: reading(laid.newThread))
    }

    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}
