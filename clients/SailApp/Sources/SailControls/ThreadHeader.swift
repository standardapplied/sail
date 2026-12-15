import AppKit
import SailAPI
import SailLook

/// A thread's header line over its conversation (``ThreadHeaderMeasure``): its title is the band's place line's, and its controls
/// the band's (``ThreadActions``), so it is one quiet row of what the thread is doing. It leads with the one state the thread is in
/// (``Status``) as its glyph, its word on hover; the glyph's place is kept where there is none, so the words stand where they always
/// do. Then, in the small style, secondary, what it is doing in words (``said``): its agent's state, its task's stage and claimant or
/// the word of a write of it under way, and its agent; a new thread being written says its facts' title, "New thread", until it is
/// told otherwise. After the words, a restricted thread's lock, which says on hover who reads the thread. The words are cut at their
/// end, and said whole on hover, where the row is short. Placed by arithmetic, mirrored right to left; a hairline runs along its foot.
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

    /// What the thread is doing, in words.
    public var said: String {
        didSet {
            guard said != oldValue else { return }
            repaint()
        }
    }

    public let facts: ThreadHeaderFacts
    package let glyph: StatusGlyphView
    package let lock: IconMark?
    package let words = NSTextField(labelWithString: "")

    public init(_ facts: ThreadHeaderFacts, status: Status? = nil, look: Look, mono _: LabelFont) {
        self.facts = facts
        self.look = look
        said = facts.title
        glyph = StatusGlyphView(status, look: look)
        lock = facts.restricted ? IconMark(.lock, look: look) : nil
        super.init(frame: .zero)
        lock?.tip = ThreadWords.restricted
        words.lineBreakMode = .byTruncatingTail
        words.maximumNumberOfLines = 1
        for view: NSView in [glyph, words, lock].compactMap(\.self) {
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

    private func repaint() {
        words.attributedStringValue = Draw.text(said, .interface(ThreadHeaderMeasure.words), look.textSecondary).cut(.byTruncatingTail)
        words.tipWhenCut(said)
        glyph.look = look
        lock?.look = look
        needsLayout = true
        needsDisplay = true
    }

    /// The room the lock takes after the words, its gap before it; none where the thread is not restricted.
    private var lockRoom: Double {
        facts.restricted ? ThreadHeaderMeasure.lockGap + ThreadHeaderMeasure.lock : 0
    }

    /// Where the words start: after the glyph's place, kept whether or not it shows.
    private static let wordsStart = ThreadHeaderMeasure.leading + ThreadHeaderMeasure.glyph + ThreadHeaderMeasure.glyphGap

    /// Where its parts stand from the leading edge, each centred in the row: the glyph, the words (cut to what the lock leaves
    /// before the trailing edge) and the lock after them.
    package var arrangement: (glyph: NSRect, words: NSRect, lock: NSRect) {
        let width = Double(bounds.width), height = Double(bounds.height)
        func box(_ wide: Double, at x: Double, tall: Double) -> NSRect {
            NSRect(x: x, y: ((height - tall) / 2).rounded(.down), width: wide, height: tall)
        }
        let size = words.cell?.cellSize ?? .zero
        let end = width - ThreadHeaderMeasure.trailing - lockRoom
        let worded = box(min(Double(size.width).rounded(.up), max(0, end - Self.wordsStart)), at: Self.wordsStart, tall: Double(size.height).rounded(.up))
        let locked = box(lockRoom > 0 ? ThreadHeaderMeasure.lock : 0, at: Double(worded.maxX) + ThreadHeaderMeasure.lockGap, tall: ThreadHeaderMeasure.lock)
        return (box(ThreadHeaderMeasure.glyph, at: ThreadHeaderMeasure.leading, tall: ThreadHeaderMeasure.glyph), worded, locked)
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
        words.frame = reading(laid.words)
        lock?.frame = reading(laid.lock)
    }

    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}

/// A thread's task as the band's ⋯ and the header line say it: its stage and who claimed it, nil while the thread is off the board or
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
    /// Its button's icon in the band: the terminal's, and the folder for Files; none for the conversation, which always shows.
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
