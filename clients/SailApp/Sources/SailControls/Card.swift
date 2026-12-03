import AppKit
import SailLook

/// A card over what it is about (a terminal), saying where things stand and what to do about it:
/// drawn as a banner is (`BannerPaint`, in a panel's corners, its edge, its 16 pt mark), information on
/// the quiet surface and a warning or an error in its tone; its words in callout ink, a primary
/// action and at most one secondary beside it, the primary answering Return while it shows unless
/// Return belongs to what the card is over. At most 420 pt wide, padded as a banner, its mark
/// mirrored right to left; its words a ``SaidText``, selected and copied as text, the command it is
/// given offered to copy. It lies over a terminal, so a change of look only gives its layers new
/// colours (fill, edge, the mark's ink) and never a bitmap: nothing over the panes is painted
/// again while the look switches. Given where it stands (``stand(in:_:_:held:)``), it is in the
/// window only while it shows: AppKit lays out, constrains and displays every view of a window at
/// a change of the appearance, hidden ones too, and a pane's card is hidden nearly always.
@MainActor
public final class Card: NSView {
    public static let width = 420.0

    /// `words(name)`, `name` cut in its middle as little as it takes for the words to keep to
    /// `lines` lines in a card `width` wide, measured by the label the card draws them with; left
    /// whole when the words around it need more on their own, since no cut could win.
    public static func fitting(_ name: String, lines: Int = 2, width: Double = Card.width, in words: (String) -> String) -> String {
        let said = SaidText(look: .light, mono: nil)
        let room = width - Banner.padding.leading - Banner.mark - Banner.gap - Banner.padding.trailing
        func height(_ text: String) -> Double {
            said.show(Self.words(text, look: .light))
            return said.height(width: room)
        }
        let most = height(Array(repeating: "X", count: lines).joined(separator: "\n")) + 0.5
        guard height(words(name)) > most else { return words(name) }
        var kept = Array(name)
        while kept.count > 2 {
            kept.remove(at: kept.count / 2)
            let half = kept.count / 2
            let said = words(String(kept[..<half]) + "…" + String(kept[half...]))
            if height(said) <= most { return said }
        }
        return words(name)
    }

    public let said: SaidText
    private var text = ""
    private var command: String?
    /// The mark: its layer the ink, masked by the tone's icon, drawn once for each tone shown.
    private let mark = NSView()
    private let markShape = CALayer()
    private var markTone: BannerTone?
    private let primary: SailButton
    private let secondary: SailButton
    /// The actions' row, taking no room when the card offers none.
    private let actions: NSStackView
    private var tone = BannerTone.info
    private var primaryHandler: () -> Void = {}
    private var secondaryHandler: () -> Void = {}

    /// Hidden, it only remembers the look: ``show(_:command:tone:button:returns:handler:second:secondHandler:)``
    /// paints it in the look it has then.
    public var look: Look {
        didSet { if !isHidden { paint() } }
    }

    /// Where it stands while it shows (``stand(in:_:_:held:)``).
    private weak var host: NSView?
    private var order = NSWindow.OrderingMode.above
    private weak var sibling: NSView?
    private var held: [NSLayoutConstraint] = []

    public init(look: Look, mono: LabelFont? = nil) {
        self.look = look
        said = SaidText(look: look, mono: mono)
        primary = SailButton("", kind: .primary, look: look, target: nil, action: nil)
        secondary = SailButton("", kind: .secondary, look: look, target: nil, action: nil)
        actions = NSStackView(views: [primary, secondary])
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.cornerRadius = Look.Corner.panel
        layer?.borderWidth = 1
        mark.wantsLayer = true
        mark.layer?.mask = markShape
        addSubview(mark)
        primary.target = self
        primary.action = #selector(actPrimary)
        secondary.target = self
        secondary.action = #selector(actSecondary)
        actions.spacing = Look.Space.s
        actions.detachesHiddenViews = true
        let stack = NSStackView(views: [said, actions])
        stack.detachesHiddenViews = true
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Look.Space.m
        let pad = Banner.padding
        stack.edgeInsets = NSEdgeInsets(top: pad.top, left: pad.leading + Banner.mark + Banner.gap, bottom: pad.bottom, right: pad.trailing)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(lessThanOrEqualToConstant: Self.width),
            said.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(pad.leading + Banner.mark + Banner.gap + pad.trailing)),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        paint()
        hide()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// Stands in `host` while it shows, `order` its `sibling` among the host's views and held by
    /// `constraints`, and is out of it while hidden, so the views that stay are ordered around
    /// `sibling`, never around the card.
    public func stand(in host: NSView, _ order: NSWindow.OrderingMode, _ sibling: NSView, held constraints: [NSLayoutConstraint]) {
        translatesAutoresizingMaskIntoConstraints = false
        self.host = host
        self.order = order
        self.sibling = sibling
        held = constraints
        if !isHidden { enter() }
    }

    private func enter() {
        guard let host, superview !== host else { return }
        host.addSubview(self, positioned: order, relativeTo: sibling)
        NSLayoutConstraint.activate(held)
    }

    /// Shows `text` in `tone`, `command` in it offered to copy, with `button` running `handler` when
    /// there is something to do, and `second` running `secondHandler` beside it when there is
    /// another; `button` answers Return when `returns`.
    public func show(
        _ text: String, command: String? = nil, tone: BannerTone = .info, button: String? = nil, returns: Bool = true, handler: @escaping () -> Void = {},
        second: String? = nil, secondHandler: @escaping () -> Void = {}
    ) {
        enter()
        primary.isDefault = returns
        self.text = text
        self.command = command
        self.tone = tone
        paint()
        primaryHandler = handler
        secondaryHandler = secondHandler
        primary.isHidden = button == nil
        primary.title = button ?? ""
        secondary.isHidden = second == nil
        secondary.title = second ?? ""
        actions.isHidden = button == nil && second == nil
        setAccessibilityLabel(text)
        isHidden = false
        // Laid out now, its buttons framed in the turn it shows, not at the next display.
        (superview ?? self).layoutSubtreeIfNeeded()
    }

    /// `text` as the card draws it, in callout ink.
    static func words(_ text: String, look: Look) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.interface(.label), .foregroundColor: NSColor(look.text)])
    }

    public func hide() {
        if host != nil { removeFromSuperview() }
        isHidden = true
        primary.isHidden = true
        secondary.isHidden = true
    }

    /// What the card says now, nil when hidden.
    public var shown: String? {
        isHidden ? nil : text
    }

    /// Whether its primary answers Return now.
    public var returns: Bool {
        !isHidden && primary.isDefault
    }

    /// The actions it offers now, the primary first; none while hidden.
    public var offers: [String] {
        isHidden ? [] : [primary, secondary].filter { !$0.isHidden }.map(\.title)
    }

    /// Presses the action titled `title` it offers, as a click does; false when it offers none so
    /// titled.
    public func press(_ title: String) -> Bool {
        guard offers.contains(title) else { return false }
        if primary.title == title { primaryHandler() } else { secondaryHandler() }
        return true
    }

    /// Its colours for the look and tone: the layers' alone, no bitmap; the mark's icon drawn only
    /// when the tone changes, never at a change of look.
    private func paint() {
        said.look = look
        said.show(Self.words(text, look: look), command: command)
        primary.look = look
        secondary.look = look
        let paint = bannerPaint
        layer?.backgroundColor = NSColor(Tint(paint.fill)).cgColor
        layer?.borderColor = NSColor(paint.edge).cgColor
        mark.layer?.backgroundColor = NSColor(paint.mark).cgColor
        guard markTone != tone else { return }
        markTone = tone
        let scale = window?.backingScaleFactor ?? 2
        markShape.contents = MarkImage.bitmap(tone.icon, side: Banner.mark, ink: paint.mark, scale: scale)
        markShape.contentsScale = scale
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        markTone = nil
        paint()
    }

    package var markContents: Any? {
        markShape.contents
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        mark.frame = markBox
        markShape.frame = mark.bounds
    }

    override public var wantsUpdateLayer: Bool {
        true
    }

    override public func updateLayer() {}

    /// The mark's box, at the top of the leading edge.
    var markBox: NSRect {
        let box = NSRect(x: Banner.padding.leading, y: Banner.padding.top + 1, width: Banner.mark, height: Banner.mark)
        guard userInterfaceLayoutDirection == .rightToLeft else { return box }
        return NSRect(x: Double(bounds.width) - Double(box.maxX), y: Double(box.minY), width: Double(box.width), height: Double(box.height))
    }

    /// Information quiet on the paper; a warning or an error in its tone.
    package var bannerPaint: BannerPaint {
        tone == .info ? BannerPaint(quiet: look) : BannerPaint(tone, look: look)
    }

    @objc private func actPrimary() {
        primaryHandler()
    }

    @objc private func actSecondary() {
        secondaryHandler()
    }
}

extension Card: Marked {
    package var drawnMarks: [Mark] {
        let paint = bannerPaint
        return look.marks(fill: Tint(paint.fill), area: Double(bounds.width * bounds.height)) + look.marks(line: paint.mark)
    }
}
