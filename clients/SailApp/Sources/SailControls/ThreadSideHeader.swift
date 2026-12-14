import AppKit
import SailAPI
import SailLook

/// The header of the pane beside a thread's conversation, as tall as the thread's: its parts as tabs (``Segments``, Terminal |
/// Files), the one it holds chosen; after them, in quiet words, the template version its thread's computer was made from while a
/// newer one is current (``standing``), what that means said on hover, giving way whole where they do not fit; at its end Close.
/// Where the pane has taken the conversation's place (``inPlace``), Back to the
/// conversation leads before the tabs in Close's stead, its chevron pointing against the line. Close and Back each close the pane
/// (``onClose``); a tab chosen is the header's to pass on (``onChoose``), and stays chosen only once its holder tells it the part. Its controls stand a group's gap in from its edges,
/// centred in the bar; a hairline runs along its foot. Placed by arithmetic, mirrored right to left.
@MainActor
public final class ThreadSideHeader: NSView {
    public var look: Look {
        didSet { repaint() }
    }

    /// The part the pane holds, chosen among the tabs.
    public var part: ThreadPart {
        didSet { tabs.chosen = part }
    }

    /// The pane stands in the conversation's place, not beside it: Back leads, and Close goes.
    public var inPlace: Bool {
        didSet {
            guard inPlace != oldValue else { return }
            back.isHidden = !inPlace
            close.isHidden = inPlace
            needsLayout = true
        }
    }

    /// Where the thread's computer stands beside its channel's template (rule 16): said only while it was made from an older
    /// version than new threads start from; nil, or on that version, nothing.
    public var standing: TemplateStanding? {
        didSet { if standing != oldValue { showStanding() } }
    }

    public var onChoose: @MainActor (ThreadPart) -> Void = { _ in }
    public var onClose: @MainActor () -> Void = {}

    package let tabs: Segments<ThreadPart>
    package let close: SailButton
    package let back: SailButton
    /// The words of ``standing``, after the tabs.
    package let standingWords = NSTextField(labelWithString: "")

    public init(_ parts: [ThreadPart], part: ThreadPart, inPlace: Bool = false, look: Look) {
        self.part = part
        self.inPlace = inPlace
        self.look = look
        tabs = Segments(parts, chosen: part, height: ThreadHeaderMeasure.control.height, look: look, said: \.said)
        close = SailButton(icon: .close, label: ThreadWords.close, kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil)
        back = SailButton(icon: .back, label: ThreadWords.backToConversation, kind: .quiet, size: ThreadHeaderMeasure.control, look: look, target: nil, action: nil)
        super.init(frame: .zero)
        tabs.onChoose = { [weak self] part in
            guard let self else { return }
            onChoose(part)
            tabs.chosen = self.part
        }
        for button in [close, back] {
            button.target = self
            button.action = #selector(closed(_:))
        }
        back.isHidden = !inPlace
        close.isHidden = inPlace
        standingWords.maximumNumberOfLines = 1
        standingWords.isHidden = true
        for view: NSView in [back, tabs, standingWords, close] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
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
        tabs.look = look
        close.look = look
        back.look = look
        showStanding()
        needsDisplay = true
    }

    /// ``standing`` said again in the look: its words, and what they mean on hover; none on the current version.
    private func showStanding() {
        let said = standing?.said
        standingWords.attributedStringValue = Draw.text(said?.words ?? "", .interface(ThreadHeaderMeasure.task), look.textSecondary)
        standingWords.tip = said?.meant
        if said == nil { standingWords.isHidden = true }
        needsLayout = true
    }

    @objc private func closed(_: Any?) {
        onClose()
    }

    /// Where its controls stand from the leading edge, centred in the bar: Back while in place, the tabs after it, the standing's
    /// words a group's gap after them (zero where there are none, or where they do not fit whole before the end, Close and a
    /// group's gap before it while beside), and Close at the end while beside; each button its box without the room round it.
    package var arrangement: (back: NSRect, tabs: NSRect, standing: NSRect, close: NSRect) {
        let width = Double(bounds.width), height = Double(bounds.height), side = ThreadHeaderMeasure.control.height, inset = ThreadHeaderMeasure.sideInset
        func box(_ wide: Double, at x: Double, tall: Double = side) -> NSRect {
            NSRect(x: x, y: ((height - tall) / 2).rounded(.down), width: wide, height: tall)
        }
        let back = inPlace ? box(side, at: inset) : .zero
        let tabs = box(Double(tabs.fittingSize.width), at: inPlace ? inset + side + ThreadHeaderMeasure.controlGap : inset)
        let close = inPlace ? .zero : box(side, at: width - inset - side)
        let end = inPlace ? width - inset : Double(close.minX) - ThreadHeaderMeasure.gap
        let words = standingWords.stringValue.isEmpty ? nil : standingWords.cell?.cellSize
        let start = Double(tabs.maxX) + ThreadHeaderMeasure.gap
        let standing = words.map { size -> NSRect in
            let wide = Double(size.width).rounded(.up)
            return start + wide <= end ? box(wide, at: start, tall: Double(size.height).rounded(.up)) : .zero
        } ?? .zero
        return (back, tabs, standing, close)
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
        tabs.frame = reading(laid.tabs)
        standingWords.isHidden = laid.standing.isEmpty
        if !standingWords.isHidden { standingWords.frame = reading(laid.standing) }
        if inPlace { back.frame = back.frame(forAlignmentRect: reading(laid.back)) } else { close.frame = close.frame(forAlignmentRect: reading(laid.close)) }
    }

    override public func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        NSRect(x: 0, y: Double(bounds.height) - Look.hairline, width: Double(bounds.width), height: Look.hairline).fill()
    }
}

extension TemplateStanding {
    /// What the pane beside a thread's conversation says of its computer made from an older version of its channel's template
    /// (rule 16), "v4 · v5 is current", and what that means, said on hover; nil on the version new threads start from.
    package var said: (words: String, meant: String)? {
        guard case let .behind(own, current) = self else { return nil }
        return ("\(own) · \(current) is current", "This thread’s computer was made from \(own). " + EnvironmentWords.newThreadsStart(current))
    }
}
