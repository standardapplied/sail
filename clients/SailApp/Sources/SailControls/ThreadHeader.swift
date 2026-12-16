import AppKit
import SailAPI
import SailLook

/// A thread's header row over its conversation (``ThreadHeaderMeasure``), the one row that says the thread and carries its controls
/// (DESIGN-SYSTEM.md section 4). It leads with the one state the thread is in (``Status``) as its glyph, its word on hover; the
/// glyph's place is kept where there is none, so the title stands where it always does. Then, where it is given one, its channel
/// (``channel``, `# app`) as a quiet button that goes to the channel's page, cut to a third of the room the title has, and `›`; then its title (the facts', "New thread"
/// while one is written), strong; then, in the small style, secondary, what it is doing in words (``said``): its agent's state, its
/// task's stage and claimant or the word of a write of it under way, and its agent. After the words, a restricted thread's lock,
/// which says on hover who reads the thread. At its trailing end the thread's controls (``controls``: its owner's Files and
/// Terminal, then ⋯, ``ThreadActions``), small and a cluster's gap apart. The title and the words are cut at their end, and said
/// whole on hover, where the row is short, the title last. Placed by arithmetic, mirrored right to left; a hairline runs along its
/// foot.
@MainActor
public final class ThreadHeader: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    /// The state its glyph says; nil, none.
    public var status: Status? {
        get { glyph.status }
        set { glyph.status = newValue }
    }

    /// What the thread is doing, in words; none, nothing said after the title.
    public var said = "" {
        didSet {
            guard said != oldValue else { return }
            repaint()
        }
    }

    /// Its channel as the row says it before the title, `# app`; nil, none. Pressed, ``onChannel``.
    public var channel: String? {
        didSet {
            guard channel != oldValue else { return }
            crumb.title = channel ?? ""
            crumb.isHidden = channel == nil
            between.isHidden = channel == nil
            needsLayout = true
        }
    }

    /// The channel's button pressed: its page shown.
    public var onChannel: @MainActor () -> Void = {}

    /// The thread's controls at the row's end, in order; those hidden take no room.
    public var controls: [SailButton] = [] {
        didSet {
            guard controls.map(ObjectIdentifier.init) != oldValue.map(ObjectIdentifier.init) else { return }
            for button in oldValue where !controls.contains(where: { $0 === button }) && button.superview === self {
                button.removeFromSuperview()
            }
            for button in controls where button.superview !== self {
                button.userInterfaceLayoutDirection = userInterfaceLayoutDirection
                addSubview(button)
            }
            needsLayout = true
        }
    }

    public let facts: ThreadHeaderFacts
    package let glyph: StatusGlyphView
    package let lock: IconMark?
    package let name = NSTextField(labelWithString: "")
    package let words = NSTextField(labelWithString: "")
    package let crumb: SailButton
    private let between = NSTextField(labelWithString: ShellWords.between)

    public init(_ facts: ThreadHeaderFacts, status: Status? = nil, look: Look, mono _: LabelFont) {
        self.facts = facts
        self.look = look
        glyph = StatusGlyphView(status, look: look)
        lock = facts.restricted ? IconMark(.lock, look: look) : nil
        crumb = SailButton("", kind: .quiet, size: .small, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        crumb.target = self
        crumb.action = #selector(channelPressed)
        crumb.isHidden = true
        between.isHidden = true
        between.setAccessibilityElement(false)
        addSubview(crumb)
        addSubview(between)
        lock?.tip = ThreadWords.restricted
        for label in [name, words] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        for view: NSView in [glyph, name, words, lock].compactMap(\.self) {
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
        NSSize(width: NSView.noIntrinsicMetric, height: ThreadHeaderMeasure.height)
    }

    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view in subviews {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    @objc private func channelPressed() {
        onChannel()
    }

    private func repaint() {
        crumb.look = look
        between.attributedStringValue = Draw.text(ShellWords.between, .interface(ThreadHeaderMeasure.words), look.textTertiary)
        name.attributedStringValue = Draw.text(facts.title, .interface(ThreadHeaderMeasure.name), look.text).cut(.byTruncatingTail)
        name.tipWhenCut(facts.title)
        words.attributedStringValue = Draw.text(said, .interface(ThreadHeaderMeasure.words), look.textSecondary).cut(.byTruncatingTail)
        words.tipWhenCut(said)
        words.isHidden = said.isEmpty
        glyph.look = look
        lock?.look = look
        needsLayout = true
        needsDisplay = true
    }

    /// The room the lock takes after the words, its gap before it; none where the thread is not restricted.
    private var lockRoom: Double {
        facts.restricted ? ThreadHeaderMeasure.lockGap + ThreadHeaderMeasure.lock : 0
    }

    /// Where the channel's button, else the title, starts: after the glyph's place, kept whether or not it shows.
    private static let crumbStart = ThreadHeaderMeasure.leading + ThreadHeaderMeasure.glyph + ThreadHeaderMeasure.glyphGap

    private var shownControls: [SailButton] {
        controls.filter { !$0.isHidden }
    }

    /// Where its parts stand from the leading edge, each centred in the row: the glyph, the title, the words a group's gap after it
    /// and the lock after them, each cut to what the controls leave; the controls ending at the row's trailing edge.
    package var arrangement: (glyph: NSRect, crumb: NSRect, between: NSRect, name: NSRect, words: NSRect, lock: NSRect, controls: [NSRect]) {
        let width = Double(bounds.width), height = Double(bounds.height)
        func box(_ wide: Double, at x: Double, tall: Double) -> NSRect {
            NSRect(x: x, y: ((height - tall) / 2).rounded(.down), width: wide, height: tall)
        }
        let side = ThreadHeaderMeasure.control.height, count = Double(shownControls.count)
        let controlsWidth = count * side + max(count - 1, 0) * ThreadHeaderMeasure.controlGap
        let firstControl = width - ThreadHeaderMeasure.trailing - controlsWidth
        let end = (count > 0 ? firstControl - ThreadHeaderMeasure.gap : width - ThreadHeaderMeasure.trailing) - lockRoom
        let named = name.cell?.cellSize ?? .zero, worded = words.cell?.cellSize ?? .zero
        let crumbed = channel == nil ? NSSize.zero : crumb.alignmentRect(forFrame: NSRect(origin: .zero, size: crumb.fittingSize)).size
        let crumbBox = box(min(Double(crumbed.width), max(0, end - Self.crumbStart) / 3), at: Self.crumbStart, tall: Double(crumbed.height))
        let sign = channel == nil ? NSSize.zero : between.cell?.cellSize ?? .zero
        let betweenAt = channel == nil ? Self.crumbStart : min(Double(crumbBox.maxX) + ThreadHeaderMeasure.controlGap, max(end, Self.crumbStart))
        let betweenBox = box(Double(sign.width).rounded(.up), at: betweenAt, tall: Double(sign.height).rounded(.up))
        let nameStart = channel == nil ? Self.crumbStart : min(Double(betweenBox.maxX) + ThreadHeaderMeasure.controlGap, max(end, Self.crumbStart))
        let nameBox = box(min(Double(named.width).rounded(.up), max(0, end - nameStart)), at: nameStart, tall: Double(named.height).rounded(.up))
        let wordsAt = min(Double(nameBox.maxX) + (said.isEmpty ? 0 : ThreadHeaderMeasure.glyphGap), max(end, nameStart))
        let wordsBox = box(said.isEmpty ? 0 : min(Double(worded.width).rounded(.up), max(0, end - wordsAt)), at: wordsAt, tall: Double(worded.height).rounded(.up))
        let locked = box(lockRoom > 0 ? ThreadHeaderMeasure.lock : 0, at: Double(wordsBox.maxX) + ThreadHeaderMeasure.lockGap, tall: ThreadHeaderMeasure.lock)
        let controls = (0 ..< shownControls.count).map { box(side, at: firstControl + Double($0) * (side + ThreadHeaderMeasure.controlGap), tall: side) }
        return (box(ThreadHeaderMeasure.glyph, at: ThreadHeaderMeasure.leading, tall: ThreadHeaderMeasure.glyph), crumbBox, betweenBox, nameBox, wordsBox, locked, controls)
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
        glyph.frame = reading(laid.glyph)
        crumb.frame = crumb.frame(forAlignmentRect: reading(laid.crumb))
        between.frame = reading(laid.between)
        name.frame = reading(laid.name)
        words.frame = reading(laid.words)
        lock?.frame = reading(laid.lock)
        for (button, box) in zip(shownControls, laid.controls) {
            button.frame = button.frame(forAlignmentRect: reading(box))
        }
    }

    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}

/// A thread's task as its header's ⋯ and words say it: its stage and who claimed it, nil while the thread is off the board or
/// its stage is one the app does not know; what the person may do with it (``TaskOffer``), on ⋯'s menu; and the word of a write of it
/// under way.
public struct ThreadTask: Equatable, Sendable {
    public let said: String?
    public let offers: [TaskOffer]
    public let busy: String?

    public init(said: String?, offers: [TaskOffer], busy: String? = nil) {
        self.said = said
        self.offers = offers
        self.busy = busy
    }

    /// What the header line says of it: the write under way's word while one is, else its stage and claimant.
    public var words: String? {
        busy ?? said
    }
}

extension ThreadPart {
    /// Its button's icon in the thread's header: the terminal's, and the folder for Files; none for the conversation, which always shows.
    package var icon: LineIcon? {
        switch self {
        case .conversation: nil
        case .terminal: .terminal
        case .files: .folder
        }
    }

    /// The key that opens or closes its drawer, View ▸ Show Terminal and Show Files: ⌥⌘T and ⌥⌘F; and how it is said.
    package var keys: (key: String, modifiers: NSEvent.ModifierFlags, said: String)? {
        let key: String
        switch self {
        case .conversation: return nil
        case .terminal: key = "t"
        case .files: key = "f"
        }
        return (key, [.option, .command], Shortcut.said(key, option: true, command: true) ?? "")
    }
}
