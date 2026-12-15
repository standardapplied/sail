import AppKit
import SailLook

/// A tile (`TilePaint`): its lower-case initial in mono, or its icon, in an outlined well, 20 pt
/// square; the chosen one's in full ink. A bare one is in no well: its icon alone, 15 pt, as the
/// Inbox and Terminals lead their rows, or its initial alone, as a channel's `#` does.
@MainActor
public final class Tile: NSView {
    static let bareIcon = 15.0

    public var look: Look {
        didSet { needsDisplay = true }
    }

    private let name: String
    package let icon: LineIcon?
    package let bare: Bool
    private let mono: LabelFont
    /// The chosen project's: outlined and lettered in full ink.
    package var chosen = false {
        didSet { if chosen != oldValue { needsDisplay = true } }
    }

    public init(_ name: String, icon: LineIcon? = nil, bare: Bool = false, look: Look, mono: LabelFont) {
        self.name = name
        self.icon = icon
        self.bare = bare
        self.look = look
        self.mono = mono
        super.init(frame: NSRect(x: 0, y: 0, width: TilePaint.side, height: TilePaint.side))
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: TilePaint.side, height: TilePaint.side)
    }

    override public func draw(_: NSRect) {
        let paint = TilePaint(look: look, chosen: chosen), points = TilePaint.letter.size
        if bare, let icon {
            let inset = (TilePaint.side - Self.bareIcon) / 2
            return Draw.icon(icon, in: NSRect(x: inset, y: inset, width: Self.bareIcon, height: Self.bareIcon), ink: ink)
        }
        if !bare { Draw.box(bounds, radius: TilePaint.radius, fill: paint.fill, edge: paint.ring) }
        if let icon {
            let inset = (TilePaint.side - TilePaint.icon) / 2
            return Draw.icon(icon, in: NSRect(x: inset, y: inset, width: TilePaint.icon, height: TilePaint.icon), ink: ink)
        }
        let initial = Draw.text(String(name.prefix(1)).lowercased(), mono.font(TilePaint.letter) as NSFont, ink)
        let top = (TilePaint.side - points) / 2
        Draw.line(initial, x: (TilePaint.side - Double(initial.size().width)) / 2, baseline: TextLine.baseline(top: top, points: points, lineHeight: points))
    }

    /// Its icon's or initial's ink: the well's.
    package var ink: Tint {
        TilePaint(look: look, chosen: chosen).ink
    }
}

/// A side panel row's content: what leads it, a place's sign or icon as a bare tile, or nothing
/// before quiet words (kept in from the row's inset by a disclosure's slot, as the lists' own words
/// stand); the name: a place's as ``ChannelRow`` says it, cut at its end with its tooltip whole,
/// semibold while chosen or under the pointer; quiet words in 12 pt tertiary ink; and at its end a
/// note it was given (Not confirmed, a count) or a place's quiet glyph (its agents paused), whole,
/// the name cut first.
@MainActor
public final class SidebarRowCell: NSView {
    /// What stands before the name.
    public enum Lead {
        /// A channel, its `#`, a bare tile.
        case channel(ChannelRow)
        /// A place of the app's own beside the channels (the Inbox, Terminals): its icon, a bare tile, and its name as a channel's
        /// row says it.
        case place(ChannelRow, icon: LineIcon)
        /// Nothing: the row is quiet words.
        case words
    }

    public var look: Look {
        didSet { repaint() }
    }

    package let tile: Tile?
    package let label = NSTextField(labelWithString: "")
    /// The note it was given, at its end.
    package let note: NSTextField?
    /// A place's quiet glyph at its end (``ChannelRow/status``), its word on hover and to VoiceOver.
    package let glyph: StatusGlyphView?

    private let name: String
    private let words: String?
    private let lead: Lead

    /// A row of `name`, `lead` before it; `note` quiet words at its end, and `status` a quiet glyph there.
    public init(_ name: String, lead: Lead, note: String? = nil, status: Status? = nil, look: Look, mono: LabelFont) {
        self.name = name
        words = note
        self.lead = lead
        self.look = look
        switch lead {
        case .channel: tile = Tile(ChannelRow.sign, bare: true, look: look, mono: mono)
        case let .place(_, icon): tile = Tile(name, icon: icon, bare: true, look: look, mono: mono)
        case .words: tile = nil
        }
        self.note = note.map { _ in NSTextField(labelWithString: "") }
        glyph = status.map { StatusGlyphView($0, named: nil, look: look) }
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if case .words = lead {} else { label.tipWhenCut(name) }
        let ends: [NSView] = [self.note, glyph].compactMap { $0 }
        let views: [NSView] = [tile, label].compactMap { $0 } + ends
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        var constraints = [label.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: TilePaint.side)]
        if let tile {
            constraints += [
                tile.leadingAnchor.constraint(equalTo: leadingAnchor), tile.centerYAnchor.constraint(equalTo: centerYAnchor),
                tile.widthAnchor.constraint(equalToConstant: TilePaint.side), tile.heightAnchor.constraint(equalToConstant: TilePaint.side),
                label.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: RowStyle.gap),
            ]
        } else {
            constraints.append(label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RowStyle.disclosure + RowStyle.gap))
        }
        if let glyph {
            constraints += [glyph.widthAnchor.constraint(equalToConstant: StatusGlyph.side), glyph.heightAnchor.constraint(equalToConstant: StatusGlyph.side)]
        }
        if let first = ends.first, let last = ends.last {
            constraints += [first.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: RowStyle.gap), last.trailingAnchor.constraint(equalTo: trailingAnchor)]
            constraints += zip(ends, ends.dropFirst()).map { $1.leadingAnchor.constraint(equalTo: $0.trailingAnchor, constant: RowStyle.gap) }
            constraints += ends.map { $0.centerYAnchor.constraint(equalTo: centerYAnchor) }
        } else {
            constraints.append(label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        repaint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The name at full weight: the row is chosen, or under the pointer.
    private var strong = false

    private func repaint() {
        switch lead {
        case let .channel(row), let .place(row, _):
            label.attributedStringValue = Draw.text(name, .interface(row.style(strong: strong && !row.pending)), row.ink(strong: strong && !row.pending, look: look)).cut(.byTruncatingTail)
        case .words:
            label.attributedStringValue = Draw.text(name, .interface(.small), look.textTertiary).cut(.byTruncatingTail)
        }
        note?.attributedStringValue = words.map { Draw.text($0, .interface(.small), look.textTertiary) } ?? NSAttributedString()
        tile?.look = look
        glyph?.look = look
    }
}

extension SidebarRowCell {
    /// A place's row (``ChannelRow``): its sign, its name, and at its end its quiet glyph (its agents paused) or Not confirmed;
    /// dimmed while pending.
    public static func channel(_ row: ChannelRow, look: Look, mono: LabelFont) -> SidebarRowCell {
        let cell = SidebarRowCell(row.name, lead: .channel(row), note: row.note, status: row.status, look: look, mono: mono)
        cell.alphaValue = row.pending ? Look.dim : 1
        return cell
    }

    /// The sidebar's item for a place, as `id`, VoiceOver hearing its name and its glyph's word; a
    /// pending one cannot be chosen.
    public static func item(id: String, _ row: ChannelRow, look: Look, mono: LabelFont) -> SailList.Item {
        SailList.Item(id: id, name: row.name, voice: row.said, content: channel(row, look: look, mono: mono), inert: row.pending)
    }

    /// A navigation row of the side panel, as `id` (the Inbox, Terminals), a nav row tall: its icon and name as a place's, in full
    /// ink while `row` is unread; `count` (nil or 0: none) said at its end, and to VoiceOver as `counted` says it.
    public static func place(
        id: String, _ row: ChannelRow, icon: LineIcon, count: Int? = nil, counted: (Int) -> String = { "\($0)" }, look: Look, mono: LabelFont
    ) -> SailList.Item {
        let shown = count.flatMap { $0 > 0 ? $0 : nil }
        return SailList.Item(
            id: id, name: row.name, voice: shown.map { "\(row.name), \(counted($0))" } ?? row.name,
            content: SidebarRowCell(row.name, lead: .place(row, icon: icon), note: shown.map { "\($0)" }, look: look, mono: mono), height: ShellMeasure.navRow
        )
    }
}

extension SidebarRowCell: LookedRow {}

extension SidebarRowCell: MarkedRow {
    package func mark(chosen: Bool, strong: Bool, offers _: Bool) {
        tile?.chosen = chosen
        guard strong != self.strong else { return }
        self.strong = strong
        repaint()
    }
}

extension Tile: Marked {
    package var drawnMarks: [Mark] {
        let paint = TilePaint(look: look, chosen: chosen)
        return look.marks(fill: paint.fill, area: TilePaint.side * TilePaint.side) + look.marks(line: ink) + look.marks(line: paint.ring)
    }
}
