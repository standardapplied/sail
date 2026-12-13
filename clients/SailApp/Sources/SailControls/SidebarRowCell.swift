import AppKit
import SailLook

/// A project's tile (`TilePaint`): its lower-case initial in mono, or its icon, in an outlined well,
/// 20 pt square; the chosen project's in full ink. A bare one is in no well: its icon alone, 15 pt,
/// as a workspace of this Mac's or This Mac leads its row, or its initial alone, as a channel's
/// `#` does; a quiet one is in the tertiary ink, as a gone one's.
@MainActor
public final class Tile: NSView {
    static let bareIcon = 15.0

    public var look: Look {
        didSet { needsDisplay = true }
    }

    private let name: String
    package let icon: LineIcon?
    package let bare: Bool
    private let quiet: Bool
    private let mono: LabelFont
    /// The chosen project's: outlined and lettered in full ink.
    package var chosen = false {
        didSet { if chosen != oldValue { needsDisplay = true } }
    }

    public init(_ name: String, icon: LineIcon? = nil, bare: Bool = false, quiet: Bool = false, look: Look, mono: LabelFont) {
        self.name = name
        self.icon = icon
        self.bare = bare
        self.quiet = quiet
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

    /// Its icon's or initial's ink: the tertiary while quiet, else the well's.
    package var ink: Tint {
        quiet ? look.textTertiary : TilePaint(look: look, chosen: chosen).ink
    }
}

/// A sidebar row's content, as the left panel draws it, `indent` in from the row's inset (0 for a
/// project, 14 for what is under one): the disclosure's 12 pt slot, its chevron open or shut where
/// the row has one; then what leads it: a project's tile (its icon in place of the initial when it
/// has one), a workspace's state mark, or nothing before quiet words; the
/// name: a project's in medium ink (the secondary ink while what the panel shows is stale, as the
/// design's stale frame draws it), a workspace's in regular ink, cut in its middle with its tooltip
/// whole, a place's as ``ChannelRow`` says, cut at its end with its tooltip whole, each semibold
/// while chosen or under the pointer; quiet words in 12 pt tertiary ink; and at
/// the trailing edge a workspace's state or the template's in words when not ready, or its +, one
/// at a time; a note it was given (Not found, Removing, Not confirmed) or a place's quiet glyph
/// (its agents paused) stays whole, the name cut first, 7 pt before the +. The + is the row's
/// under the pointer, else the chosen row's, and drawn pressed, shown whatever the pointer does,
/// while what it opened is open (``held``).
@MainActor
public final class SidebarRowCell: NSView {
    /// What stands between the disclosure's slot and the name.
    public enum Lead {
        case tile(LineIcon?)
        /// This Mac's workspace's glyph, a bare tile: Home's house, a folder's folder; `quiet`, its
        /// glyph and name in the tertiary ink (its folder gone).
        case glyph(LineIcon, quiet: Bool = false)
        case state(RunState)
        /// A place the person works in: a channel, its `#`, or This Mac, its laptop, each a bare
        /// tile.
        case channel(ChannelRow)
        /// A place of the app's own among the channels, no channel (the Inbox): its icon, a bare
        /// tile, and its name as a channel's row says it.
        case place(ChannelRow, icon: LineIcon)
        /// Nothing: the row is quiet words.
        case words
    }

    public var look: Look {
        didSet { repaint() }
    }

    /// The name in the secondary ink: what the panel shows failed to refresh.
    public var stale = false {
        didSet { if stale != oldValue { repaint() } }
    }

    package let tile: Tile?
    package let square: StateMark?
    package let disclosure: Disclosure?
    package let label = NSTextField(labelWithString: "")
    /// A project's template while not ready, said at its end.
    private let template: RunState?
    /// Quiet words at its end: a workspace's state other than running, or a template's while not
    /// ready, crimson when failed, where its + takes their place while shown; or the note it was
    /// given, a workspace of this Mac's that is not found or being removed, before its +, which is
    /// then in flight.
    package let note: NSTextField?
    /// A place's quiet glyph at its end (``ChannelRow/status``), its word on hover and to VoiceOver.
    package let glyph: StatusGlyphView?
    /// The row's +, shown while the row is under the pointer, never for being chosen.
    package let plus: SailButton?
    /// The + opened what is open now: drawn pressed, and shown.
    package var held = false {
        didSet {
            plus?.held = held
            showPlus()
        }
    }

    /// The + in flight under this word while what it opens is asked, and shown; nil, at rest.
    package var asking: String? {
        didSet {
            plus?.fly(asking)
            showPlus()
        }
    }

    /// The row offers its +: under the pointer.
    private var offers = false
    private let name: String
    private let words: String?
    private var lead: Lead
    private let indent: Double
    private var onPlus: @MainActor () -> Void

    /// A row of `name`, `lead` before it; `disclosure` its chevron, open or shut, nil for none, which
    /// `onDisclose` presses (nil: a press there chooses the row); `plus` the label of its + (nil for
    /// none), which runs `onPlus`; `note` quiet words at its end, before the +, where a workspace's
    /// state says its own, and `template`'s state there in words; `status` a quiet glyph at its end.
    public init(
        _ name: String, lead: Lead = .tile(nil), indent: Double = 0, disclosure open: Bool? = nil, template: RunState? = nil, note: String? = nil, status: Status? = nil,
        plus: String? = nil, look: Look, mono: LabelFont, onDisclose: (@MainActor () -> Void)? = nil, onPlus: @escaping @MainActor () -> Void = {}
    ) {
        self.name = name
        words = note
        self.lead = lead
        self.indent = indent
        self.look = look
        self.onPlus = onPlus
        self.template = template
        switch lead {
        case let .tile(icon): tile = Tile(name, icon: icon, look: look, mono: mono)
        case let .glyph(icon, quiet): tile = Tile(name, icon: icon, bare: true, quiet: quiet, look: look, mono: mono)
        case let .channel(row): tile = Tile(ChannelRow.sign, icon: row.icon, bare: true, look: look, mono: mono)
        case let .place(_, icon): tile = Tile(name, icon: icon, bare: true, look: look, mono: mono)
        case .state, .words: tile = nil
        }
        let stated = if case .state = lead { true } else { false }
        self.note = note != nil || stated || template != nil ? NSTextField(labelWithString: "") : nil
        if case let .state(state) = lead {
            let square = StateMark()
            square.paint(state, look: look)
            self.square = square
        } else {
            square = nil
        }
        disclosure = open.map { Disclosure(open: $0, look: look, onPress: onDisclose) }
        glyph = status.map { StatusGlyphView($0, named: nil, look: look) }
        self.plus = plus.map { SailButton(icon: .plus, label: $0, size: .row, look: look, target: nil, action: nil) }
        super.init(frame: .zero)
        self.plus?.target = self
        self.plus?.action = #selector(pressPlus(_:))
        self.plus?.isHidden = true
        label.lineBreakMode = lead.cutInTheMiddle ? .byTruncatingMiddle : .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if lead.saysWhenCut { label.tipWhenCut(name) }
        let leading: NSView? = tile.map { $0 as NSView } ?? square
        let ends: [NSView] = [self.note, glyph, self.plus].compactMap { $0 }
        let views: [NSView] = [disclosure, leading, label].compactMap { $0 } + ends
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let start = indent + (lead.keepsDisclosureSlot ? RowStyle.disclosure + RowStyle.gap : 0)
        var constraints = [label.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: TilePaint.side)]
        if let disclosure {
            constraints += [
                disclosure.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent), disclosure.widthAnchor.constraint(equalToConstant: RowStyle.disclosure),
                disclosure.topAnchor.constraint(equalTo: topAnchor), disclosure.bottomAnchor.constraint(equalTo: bottomAnchor),
            ]
        }
        if let leading {
            let side = leading === square ? StateMarkPaint.side : TilePaint.side
            constraints += [
                leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: start), leading.centerYAnchor.constraint(equalTo: centerYAnchor),
                leading.widthAnchor.constraint(equalToConstant: side), leading.heightAnchor.constraint(equalToConstant: side),
                label.leadingAnchor.constraint(equalTo: leading.trailingAnchor, constant: RowStyle.gap),
            ]
        } else {
            constraints.append(label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: start))
        }
        if let glyph {
            constraints += [glyph.widthAnchor.constraint(equalToConstant: StatusGlyph.side), glyph.heightAnchor.constraint(equalToConstant: StatusGlyph.side)]
        }
        if words != nil || glyph != nil, let first = ends.first, let last = ends.last {
            constraints += [first.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: RowStyle.gap), last.trailingAnchor.constraint(equalTo: trailingAnchor)]
            constraints += zip(ends, ends.dropFirst()).map { $1.leadingAnchor.constraint(equalTo: $0.trailingAnchor, constant: RowStyle.gap) }
            constraints += ends.map { $0.centerYAnchor.constraint(equalTo: centerYAnchor) }
        } else {
            for end in ends {
                constraints += [
                    end.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: RowStyle.gap), end.trailingAnchor.constraint(equalTo: trailingAnchor),
                    end.centerYAnchor.constraint(equalTo: centerYAnchor),
                ]
            }
        }
        if ends.isEmpty {
            constraints.append(label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        repaint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The room after a workspace's state mark where words follow it, as in one of this Mac's
    /// shells' rows.
    package static let squareGap = Look.Space.xs

    /// The name at full weight: the row is chosen, or under the pointer.
    private var strong = false

    /// A tile's or glyph's row's name's ink: quiet's tertiary, stale's secondary, else the text's.
    private var ink: Tint {
        if case .glyph(_, quiet: true) = lead { return look.textTertiary }
        return stale ? look.textSecondary : look.text
    }

    @objc private func pressPlus(_: Any?) {
        onPlus()
    }

    private func showPlus() {
        let shown = offers || held || asking != nil
        plus?.isHidden = !shown
        note?.isHidden = said == nil || words == nil && plus != nil && shown
    }

    /// The words at its end: a workspace's state other than running, its template's while not
    /// ready, or the note it was given.
    private var said: NSAttributedString? {
        let style = TextStyle.small
        if case let .state(state) = lead { return state.words(style, look: look) }
        return template.flatMap { $0.words(style, look: look) } ?? words.map { Draw.text($0, .interface(style), look.textTertiary) }
    }

    private func repaint() {
        let words: NSAttributedString
        switch lead {
        case .tile, .glyph:
            words = Draw.text(name, .interface(strong ? .labelStrong : .label.weighted(.medium)), ink).cut(.byTruncatingTail)
        case .state:
            words = Draw.text(name, .interface(strong ? .labelStrong : .label), look.text).cut(.byTruncatingMiddle)
        case let .channel(row), let .place(row, _):
            words = Draw.text(name, .interface(row.style(strong: strong && !row.pending)), row.ink(strong: strong && !row.pending, look: look)).cut(.byTruncatingTail)
        case .words:
            words = Draw.text(name, .interface(.small), look.textTertiary).cut(.byTruncatingTail)
        }
        label.attributedStringValue = words
        note?.attributedStringValue = said ?? NSAttributedString()
        showPlus()
        tile?.look = look
        glyph?.look = look
        plus?.look = look
        disclosure?.look = look
        if case let .state(state) = lead { square?.paint(state, look: look) }
    }
}

extension SidebarRowCell.Lead {
    /// A workspace's name yields in its middle, as a host does: its two ends tell workspaces apart.
    var cutInTheMiddle: Bool {
        if case .state = self { true } else { false }
    }

    /// A place never opens, so its row keeps no disclosure slot: its sign stands at the row's inset.
    var keepsDisclosureSlot: Bool {
        switch self {
        case .channel, .place: false
        case .tile, .glyph, .state, .words: true
        }
    }

    /// Its name is said whole on hover while it is cut: a workspace's, and a place's.
    var saysWhenCut: Bool {
        switch self {
        case .state, .channel, .place: true
        case .tile, .glyph, .words: false
        }
    }
}

extension SidebarRowCell {
    /// A place's row (``ChannelRow``): its sign or icon, its name, and at its end its quiet glyph
    /// (its agents paused) or Not confirmed; dimmed while pending.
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

    /// The person's inbox's row, as `id`: its icon and name as a place's, in full ink while `open`
    /// items are open, their count said at its end; nothing there at none.
    public static func inbox(id: String, open: Int, look: Look, mono: LabelFont) -> SailList.Item {
        let row = ChannelRow(name: InboxWords.inbox, unread: open > 0), count = open > 0 ? "\(open)" : nil
        let voice = open > 0 ? "\(row.name), \(InboxWords.open(open))" : row.name
        return SailList.Item(id: id, name: row.name, voice: voice, content: SidebarRowCell(row.name, lead: .place(row, icon: InboxWords.icon), note: count, look: look, mono: mono))
    }
}

extension SidebarRowCell: LookedRow {}

extension SidebarRowCell: RenewedRow {
    /// A workspace's row made over as `new`, the same workspace with the same +, draws it: its state
    /// square and words, or this Mac's workspace's glyph while it is the same, its + in flight as `new`'s and
    /// pressed into `new`'s action; whether it is ``held`` its owner tells the row shown. Any other
    /// row, which holds no control a press stays on, or one drawn otherwise in what it does not take
    /// over (a note, a glyph, a chevron, a template's words, the stale ink), gives way to `new`.
    package func renew(as new: NSView) -> Bool {
        guard let plus, let new = new as? SidebarRowCell, new.plus?.title == plus.title, new.name == name, new.indent == indent,
              new.words == words, new.glyph?.status == glyph?.status, new.disclosure == nil, disclosure == nil, new.template == nil, template == nil, new.stale == stale,
              Self.drawnInPlace(from: lead, to: new.lead)
        else { return false }
        lead = new.lead
        onPlus = new.onPlus
        if asking != new.asking { asking = new.asking }
        repaint()
        return true
    }

    /// Whether a row led by `old` draws `new`'s lead in place: a state mark is repainted; a glyph's
    /// tile, made with the row, only while it shows the same.
    private static func drawnInPlace(from old: Lead, to new: Lead) -> Bool {
        switch (old, new) {
        case (.state, .state): true
        case let (.glyph(was, wasQuiet), .glyph(now, nowQuiet)): was == now && wasQuiet == nowQuiet
        default: false
        }
    }
}

extension SidebarRowCell: MarkedRow {
    package func mark(chosen: Bool, strong: Bool, offers: Bool) {
        tile?.chosen = chosen
        self.offers = offers
        showPlus()
        guard strong != self.strong else { return }
        self.strong = strong
        repaint()
    }
}

/// A sidebar row's disclosure in its 12 pt slot, as the files tree draws its own: an 11 pt chevron in
/// the tertiary ink, down while open, pointing along the line while shut (mirrored right to left). A
/// press on it runs `onPress`, which opens or shuts the row; with none, the press chooses the row as
/// one beside it does.
@MainActor
package final class Disclosure: NSView {
    static let chevron = 11.0

    package var open: Bool {
        didSet { needsDisplay = true }
    }

    var look: Look {
        didSet { needsDisplay = true }
    }

    private let onPress: (@MainActor () -> Void)?

    init(open: Bool, look: Look, onPress: (@MainActor () -> Void)?) {
        self.open = open
        self.look = look
        self.onPress = onPress
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func draw(_: NSRect) {
        let rect = NSRect(x: (Double(bounds.width) - Self.chevron) / 2, y: (Double(bounds.height) - Self.chevron) / 2, width: Self.chevron, height: Self.chevron)
        Draw.disclosure(open: open, in: rect, ink: look.textTertiary, rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
    }

    override package func mouseDown(with event: NSEvent) {
        guard let onPress else { return super.mouseDown(with: event) }
        onPress()
    }
}

extension Tile: Marked {
    package var drawnMarks: [Mark] {
        let paint = TilePaint(look: look, chosen: chosen)
        return look.marks(fill: paint.fill, area: TilePaint.side * TilePaint.side) + look.marks(line: ink) + look.marks(line: paint.ring)
    }
}
