import AppKit
import SailLook

/// A two-line list row's content (`TwoLineRow`, `TwoLineRowMeasure`): the title, semibold while
/// its row is chosen or under the pointer, with its time at the end of its line; under it the detail
/// in the secondary ink, with its state (``ThreadStateLabel``) at the end of that line; before the
/// title the new mark (`StateMarkPaint.new`) in its slot. The time stays whole; the state takes at
/// most half the line, cut at its end beyond it; the title and the detail are cut at their ends to
/// what is left, and while its row's actions show over its end, before them (``CoveredRow``); the
/// title said whole on hover while it is cut. Placed by arithmetic and drawn,
/// mirrored right to left.
@MainActor
public final class TwoLineRowCell: NSView {
    public var look: Look {
        didSet {
            stateLabel.look = look
            needsDisplay = true
        }
    }

    package let row: TwoLineRow
    package let stateLabel: ThreadStateLabel
    private var strong = false

    public init(_ row: TwoLineRow, look: Look) {
        self.row = row
        self.look = look
        stateLabel = ThreadStateLabel(row.state, style: TwoLineRowMeasure.detail, look: look)
        super.init(frame: .zero)
        addSubview(stateLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The list's item showing `row`, as `id`, doing `actions`, which its list lays over the row's
    /// end (``SailList/actionsOver``), the row's words running to its trailing inset.
    public static func item(id: String, _ row: TwoLineRow, look: Look, actions: [SailList.Action] = []) -> SailList.Item {
        SailList.Item(id: id, name: row.title, voice: row.title, content: TwoLineRowCell(row, look: look), actions: actions)
    }

    override public var isFlipped: Bool {
        true
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// Where the words start: past the new mark's slot where the row has or keeps one.
    private var start: Double {
        row.new || row.keepsMarkSlot ? TwoLineRowMeasure.markSlot : 0
    }

    /// The tops of the title's and the detail's lines: the pair centred in the row.
    package var lineTops: (title: Double, detail: Double) {
        let title = TwoLineRowMeasure.title.lineHeight, detail = TwoLineRowMeasure.detail.lineHeight
        let top = ((Double(bounds.height) - title - detail) / 2).rounded(.down)
        return (top, top + title)
    }

    private var titleWords: NSAttributedString {
        Draw.text(row.title, .interface(strong ? TwoLineRowMeasure.title.weighted(.semibold) : TwoLineRowMeasure.title), look.text)
    }

    private var timeWords: NSAttributedString {
        Draw.text(row.time, .interface(TwoLineRowMeasure.time), look.textTertiary)
    }

    /// The state's width: whole, or half the line where it would take more.
    package var stateWidth: Double {
        min(stateLabel.fittingWidth, (Double(bounds.width) - start) / 2)
    }

    /// How far in from its trailing edge its row's actions cover it while they show (``CoveredRow``):
    /// its title and detail end there, cut, the time and the state under them; 0 at rest.
    package var covered = 0.0 {
        didSet {
            guard covered != oldValue else { return }
            needsDisplay = true
            sayWhenCut()
        }
    }

    /// Where the title's line ends, from the leading edge: before its time, or before what its
    /// row's actions cover while they show.
    package var titleEnd: Double {
        Double(bounds.width) - max(Double(timeWords.size().width) + TwoLineRowMeasure.gap, covered)
    }

    /// Where the detail's line ends, from the leading edge: before the state, or before what its
    /// row's actions cover while they show.
    package var detailEnd: Double {
        Double(bounds.width) - max(stateWidth > 0 ? stateWidth + TwoLineRowMeasure.gap : 0, covered)
    }

    /// The title as drawn: whole, or cut at its end where its line ends.
    package var fittedTitle: NSAttributedString {
        titleWords.cut(to: titleEnd - start, .byTruncatingTail)
    }

    /// The detail as drawn: whole, or cut at its end where its line ends.
    package var fittedDetail: NSAttributedString {
        Draw.text(row.detail, .interface(TwoLineRowMeasure.detail), look.textSecondary).cut(to: detailEnd - start, .byTruncatingTail)
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        sayWhenCut()
    }

    /// The title said whole on hover while it is cut, by its width or by its row's actions.
    private func sayWhenCut() {
        tip = fittedTitle.length < titleWords.length ? row.title : nil
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = stateWidth
        stateLabel.frame = reading(NSRect(x: Double(bounds.width) - width, y: lineTops.detail, width: width, height: TwoLineRowMeasure.detail.lineHeight))
    }

    override public func draw(_: NSRect) {
        let tops = lineTops
        if row.new {
            let side = StateMarkPaint.side, box = reading(NSRect(x: 0, y: tops.title + ((TwoLineRowMeasure.title.lineHeight - side) / 2).rounded(.down), width: side, height: side))
            StateMark.draw(.new(look), at: box.origin)
        }
        line(fittedTitle, from: start, top: tops.title, style: TwoLineRowMeasure.title)
        let time = timeWords
        line(time, from: Double(bounds.width) - Double(time.size().width), top: tops.title, style: TwoLineRowMeasure.title)
        line(fittedDetail, from: start, top: tops.detail, style: TwoLineRowMeasure.detail)
    }

    /// `words` drawn from `start` (from the leading edge) on the line `top` down, on the baseline
    /// `style` sets that line's.
    private func line(_ words: NSAttributedString, from start: Double, top: Double, style: NSFont.InterfaceStyle) {
        let x = Double(reading(NSRect(x: start, y: 0, width: Double(words.size().width), height: 0)).minX)
        Draw.line(words, x: x, baseline: Self.baseline(top: top, style))
    }

    /// The baseline of a line of `style` whose top is `top`, as the browser sets it (`TextLine`).
    package static func baseline(top: Double, _ style: NSFont.InterfaceStyle) -> Double {
        let font = NSFont.interface(style), points = style.size
        return TextLine.baseline(top: top, points: points, lineHeight: style.lineHeight, ascent: Double(font.ascender) / points, descent: -Double(font.descender) / points)
    }
}

extension TwoLineRowCell: MarkedRow {
    package func mark(chosen _: Bool, strong: Bool, offers _: Bool) {
        guard strong != self.strong else { return }
        self.strong = strong
        needsDisplay = true
        sayWhenCut()
    }
}

extension TwoLineRowCell: LookedRow {}

extension TwoLineRowCell: CoveredRow {
    /// The time's or the state's width, the wider, with the gap before it: what its row's actions
    /// cover whole where they lie over the row's end.
    package var trailingColumn: Double {
        max(Double(timeWords.size().width), stateWidth) + TwoLineRowMeasure.gap
    }
}
