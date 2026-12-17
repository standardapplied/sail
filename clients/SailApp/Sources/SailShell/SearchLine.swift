import AppKit
import SailAPI
import SailControls
import SailLook

/// The band's search field while it is the jump field (DESIGN-SYSTEM.md section 5, SearchField: "Click or ⌘K: becomes a field"): the
/// same 28 pt box at a control's corner on the `field` ground, its edge the focus's 1 pt with its 2 pt halo outside, the lens where
/// it stood and a field in the words' place, "Search" and the company's name its placeholder. At rest it draws nothing and is no
/// element of its own: the kit's ``Kit/SearchField`` stands over it (``BandPlaces``), which ⌘K and a press turn into this. It
/// never moves the window, standing in the title bar.
@MainActor
package final class SearchLine: NSView {
    /// Its height, a small control's; its least width.
    package static let height = Look.Size.controlSmall, least = 160.0
    /// Its lens's side, and the room each side of the lens.
    static let lens = FieldSize.mark, inset = FieldSize.small.inset

    /// The company it searches, by its name.
    package var company = Company.unnamed.name {
        didSet {
            guard company != oldValue else { return }
            paintField()
        }
    }

    /// Its placeholder: "Search Harbor Works".
    package var words: String {
        ShellWords.search(company)
    }

    package var look: Look {
        didSet {
            paintField()
            needsDisplay = true
        }
    }

    /// The field's words and placeholder in the look's inks.
    private func paintField() {
        field.textColor = NSColor(look.text)
        field.placeholder(words, font: .interface(.label)) { [weak self] in self?.look.textTertiary ?? Look.light.textTertiary }
    }

    /// The jump field, shown while ``editing``.
    package let field = NSTextField()
    /// It became the jump field, or stopped being it: the band shows the kit's search field over it while it is not.
    package var onEditing: @MainActor (Bool) -> Void = { _ in }

    /// It is the jump field: drawn and its field shown.
    package var editing = false {
        didSet {
            guard editing != oldValue else { return }
            field.isHidden = !editing
            needsLayout = true
            needsDisplay = true
            onEditing(editing)
        }
    }

    package init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        clipsToBounds = false
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .interface(.label)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.isHidden = true
        field.setAccessibilityLabel(ShellWords.jump)
        addSubview(field)
        paintField()
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// It is a control in the title bar: a press on it is its own, never the window's to move.
    override package var mouseDownCanMoveWindow: Bool {
        false
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsLayout = true }
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let start = Self.inset + Self.lens + FieldSize.gap, tall = Double(field.intrinsicContentSize.height)
        field.frame = reading(NSRect(x: start, y: ((Double(bounds.height) - tall) / 2).rounded(), width: max(0, Double(bounds.width) - start - Self.inset), height: tall))
    }

    override package func draw(_: NSRect) {
        guard editing else { return }
        let paint = FieldPaint(.small, FieldState(editing: true), look: look)
        if let halo = paint.halo {
            NSColor(halo).setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: -FieldPaint.haloWidth / 2, dy: -FieldPaint.haloWidth / 2), xRadius: Look.Corner.control + FieldPaint.haloWidth / 2, yRadius: Look.Corner.control + FieldPaint.haloWidth / 2)
            ring.lineWidth = FieldPaint.haloWidth
            ring.stroke()
        }
        Draw.box(bounds.insetBy(dx: Look.hairline / 2, dy: Look.hairline / 2), radius: Look.Corner.control, fill: paint.fill, edge: paint.edge)
        let height = Double(bounds.height), lens = Self.lens
        Draw.icon(.search, in: reading(NSRect(x: Self.inset, y: (height - lens) / 2, width: lens, height: lens)), ink: look.textTertiary)
    }

    /// While it is the jump field, only its field takes clicks; at rest, none.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard editing, let hit = super.hitTest(point) else { return nil }
        return hit.isDescendant(of: field) ? hit : self
    }
}
