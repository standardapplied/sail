import AppKit
import SailLook

/// A card over what it is about (a terminal), saying where things stand and what to do about it:
/// drawn as a banner is (`BannerPaint`, in a box's corners, its edge, its 16 pt mark), information on
/// the quiet surface and a warning or an error on the neutral well; its words in ink, an error's in
/// the danger colour, a primary
/// action and at most one secondary beside it, the primary answering Return while it shows unless
/// Return belongs to what the card is over. While what it says is under way the app's spinner
/// turns in the mark's place, or, for a wait a terminal says in its own motif, three dots are typed
/// after its words, the mark gone (``TypedDots``). As wide as its words on one line, or its actions' row when wider,
/// and at most 420 pt, padded as a banner; the mark and the words centred together, the actions
/// centred under them, all mirrored right to left; its words a ``SaidText``, selected and copied
/// as text, the command it is given offered to copy. It lies over a terminal, so a change of look
/// only gives its layers new colours (fill, edge, the mark's ink) and never a bitmap: nothing over
/// the panes is painted again while the look switches. Given where it stands
/// (``stand(in:_:_:held:)``), it is in the window only while it shows: AppKit lays out, constrains
/// and displays every view of a window at a change of the appearance, hidden ones too, and a
/// pane's card is hidden nearly always.
@MainActor
public final class Card: NSView {
    public static let width = 420.0

    /// `words(name)`, `name` cut in its middle as little as it takes for the words to keep to
    /// `lines` lines in a card `width` wide, measured by the label the card draws them with; left
    /// whole when the words around it need more on their own, since no cut could win.
    public static func fitting(_ name: String, lines: Int = 2, width: Double = Card.width, in words: (String) -> String) -> String {
        let said = SaidText(look: .light, mono: nil)
        let room = width - Banner.padding - Banner.mark - Banner.gap - Banner.padding
        func height(_ text: String) -> Double {
            said.show(Self.words(text, ink: Look.light.text))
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
    /// Its words' width on one line, measured once for each sentence shown: a change of look
    /// recolours them and moves no line.
    private var unwrapped = 0.0
    private var command: String?
    /// The mark: its layer the ink, masked by the tone's icon, drawn once for each tone shown.
    let mark = NSView()
    private let markShape = CALayer()
    private var markTone: BannerTone?
    /// In the mark's place while what the card says is under way; in the card only then, so it
    /// turns only then.
    package let spinner: Spinner
    /// Typed after the words, over the room the words hold for them, while it says a wait in the terminal's motif.
    private let typed = (0 ..< TypedDots.count).map { _ in LoaderGlyph() }
    private var typing = false
    /// Each typed dot's baseline down from its box's top, as its words laid it out.
    private var dotBaselines: [Double] = []
    private let motion: Motion
    private let primary: SailButton
    private let secondary: SailButton
    /// The width it would take, ``natural``, given in each show: its height follows the width it is
    /// given, so it has no intrinsic width of its own.
    private lazy var preferred = widthAnchor.constraint(equalToConstant: Self.width)
    private var tone = BannerTone.info
    private var primaryHandler: () -> Void = {}
    private var secondaryHandler: () -> Void = {}

    /// Hidden, it only remembers the look: ``show(_:command:tone:working:button:returns:handler:second:secondHandler:)``
    /// paints it in the look it has then.
    public var look: Look {
        didSet { if !isHidden { paint() } }
    }

    /// Where it stands while it shows (``stand(in:_:_:held:)``).
    private weak var host: NSView?
    private var order = NSWindow.OrderingMode.above
    private weak var sibling: NSView?
    private var held: [NSLayoutConstraint] = []

    public init(look: Look, mono: LabelFont? = nil, motion: Motion = .shared) {
        self.look = look
        self.motion = motion
        said = SaidText(look: look, mono: mono)
        primary = SailButton("", kind: .primary, look: look, target: nil, action: nil)
        secondary = SailButton("", kind: .secondary, look: look, target: nil, action: nil)
        spinner = Spinner(look: look)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.cornerRadius = Look.Corner.box
        layer?.borderWidth = 1
        mark.wantsLayer = true
        mark.layer?.mask = markShape
        for view in [mark, said, primary, secondary] {
            addSubview(view)
        }
        primary.target = self
        primary.action = #selector(actPrimary)
        secondary.target = self
        secondary.action = #selector(actSecondary)
        widthAnchor.constraint(lessThanOrEqualToConstant: Self.width).isActive = true
        // Low, under a window's own size: a narrow pane wraps the words, never widens the window.
        preferred.priority = .defaultLow
        preferred.isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        TypedDots.watch(self, #selector(retype))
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

    /// Shows `text` in `tone`, `command` in it offered to copy, the spinner in the mark's place
    /// while it is `working`, or, `typing`, no mark and three dots typed after the words, with
    /// `button` running `handler` when there is something to do, and `second` running
    /// `secondHandler` beside it when there is another; `button` answers Return when `returns`.
    public func show(
        _ text: String, command: String? = nil, tone: BannerTone = .info, working: Bool = false, typing: Bool = false, button: String? = nil,
        returns: Bool = true, handler: @escaping () -> Void = {}, second: String? = nil, secondHandler: @escaping () -> Void = {}
    ) {
        let arriving = isHidden
        defer { if arriving { Motion.come(self, over: Look.Timing.slide, motion: motion) } }
        enter()
        mark.isHidden = working || typing
        self.typing = typing && !working
        for dot in typed where (dot.superview === self) != self.typing {
            if self.typing { addSubview(dot) } else { dot.removeFromSuperview() }
        }
        if !working {
            spinner.removeFromSuperview()
        } else if spinner.superview !== self {
            addSubview(spinner)
        }
        primary.isDefault = returns
        self.text = text
        self.command = command
        self.tone = tone
        paint()
        unwrapped = said.unwrappedWidth
        primaryHandler = handler
        secondaryHandler = secondHandler
        primary.isHidden = button == nil
        primary.title = button ?? ""
        secondary.isHidden = second == nil
        secondary.title = second ?? ""
        setAccessibilityLabel(text)
        isHidden = false
        preferred.constant = natural
        invalidateIntrinsicContentSize()
        needsLayout = true
        retype()
    }

    /// `text` as the card draws it, in `ink`.
    static func words(_ text: String, ink: Tint) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.interface(.label), .foregroundColor: NSColor(ink)])
    }

    /// It goes at once; where it was seen, a still of it fades out in its place over ``Look/Timing/baseOut``
    /// (``Motion/go(_:over:motion:)``).
    public func hide() {
        if !isHidden { Motion.go(self, over: Look.Timing.baseOut, motion: motion) }
        if host != nil { removeFromSuperview() }
        spinner.removeFromSuperview()
        typing = false
        typed.forEach { $0.removeFromSuperview() }
        retype()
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
        isHidden ? [] : offered.map(\.title)
    }

    /// Whether the spinner stands in the mark's place now.
    package var working: Bool {
        !isHidden && spinner.superview === self
    }

    /// Whether dots are typed after its words now, and whether they move (not while motion is reduced, nor out of sight).
    package var typingDots: (shown: Bool, moving: Bool) {
        (!isHidden && typing, typed.contains { $0.layer.map(TypedDots.running) == true })
    }

    /// The dots typing while they may, else standing typed.
    @objc private func retype() {
        TypedDots.run(typed.compactMap(\.layer), cursor: nil, cell: 0, on: typing && TypedDots.mayRun(in: self, motion: motion))
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        retype()
    }

    override public func viewDidHide() {
        super.viewDidHide()
        retype()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        retype()
    }

    private var offered: [SailButton] {
        [primary, secondary].filter { !$0.isHidden }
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
        let paint = bannerPaint
        let words = NSMutableAttributedString(attributedString: Self.words(text, ink: paint.title))
        if typing { words.append(NSAttributedString(string: String(repeating: ".", count: TypedDots.count), attributes: [.font: NSFont.interface(.label), .foregroundColor: NSColor.clear])) }
        said.show(words, command: command)
        inkDots()
        spinner.look = look
        primary.look = look
        secondary.look = look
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

    /// The actions' row's width: the buttons offered and the gap between them.
    private var actionsWidth: Double {
        let widths = offered.map { Double($0.intrinsicContentSize.width) }
        return widths.reduce(0, +) + Double(max(widths.count - 1, 0)) * Look.Space.s
    }

    /// The words' width in a card `width` wide: on one line where it holds them, wrapped across the
    /// room beside the mark where it does not.
    private func wordsWidth(_ width: Double) -> Double {
        min(unwrapped, max(width - 2 * Banner.padding - markRoom, 1))
    }

    /// Where the mark starts, in reading order, so the mark and the words are centred together.
    private func markStart(_ width: Double) -> Double {
        ((width - markRoom - wordsWidth(width)) / 2).rounded(.down)
    }

    /// Its height in a card `width` wide: its words or its mark, whichever ends lower, then its
    /// actions' row.
    private func height(_ width: Double) -> Double {
        let words = Banner.padding + said.height(width: wordsWidth(width))
        let actions = offered.map { Double($0.intrinsicContentSize.height) }.max().map { Look.Space.m + $0 } ?? 0
        return (typing ? words : max(words, Double(markBox.maxY))) + actions + Banner.padding
    }

    /// As wide as its words on one line beside the mark, or its actions' row when wider, at most
    /// ``width``.
    private var natural: Double {
        min(Self.width, 2 * Banner.padding + max(markRoom + unwrapped, actionsWidth))
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(bounds.width > 0 ? Double(bounds.width) : natural))
    }

    override public func setFrameSize(_ newSize: NSSize) {
        let widened = newSize.width != frame.width
        super.setFrameSize(newSize)
        needsLayout = true
        if widened { invalidateIntrinsicContentSize() }
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), words = wordsWidth(width), wordsHeight = said.height(width: words), box = markBox
        said.frame = reading(NSRect(x: markStart(width) + markRoom, y: Banner.padding, width: words, height: wordsHeight))
        mark.frame = box
        markShape.frame = mark.bounds
        let side = SpinnerRing.size
        spinner.frame = NSRect(x: Double(box.midX) - side / 2, y: Double(box.midY) - side / 2, width: side, height: side)
        if typing { placeDots() }
        let top = Double(typing ? said.frame.maxY : max(said.frame.maxY, box.maxY)) + Look.Space.m
        var x = ((width - actionsWidth) / 2).rounded(.down)
        for button in offered {
            let size = button.intrinsicContentSize
            button.frame = button.frame(forAlignmentRect: reading(NSRect(x: x, y: top, width: Double(size.width), height: Double(size.height))))
            x += Double(size.width) + Look.Space.s
        }
    }

    /// The dots over the room its words hold for them, each drawn as the words draw a full stop, in their ink.
    private func placeDots() {
        said.layoutSubtreeIfNeeded()
        let rooms = said.lastBoxes(TypedDots.count)
        for (dot, room) in zip(typed, rooms) {
            dot.frame = NSRect(x: Double(said.frame.minX) + Double(room.box.minX), y: Double(said.frame.minY) + Double(room.box.minY), width: Double(room.box.width), height: Double(room.box.height))
        }
        dotBaselines = rooms.map(\.baseline)
        inkDots()
    }

    /// The dots drawn in the words' ink where they stand: a change of look draws them again and lays nothing out.
    private func inkDots() {
        guard typing else { return }
        let scale = Double(window?.backingScaleFactor ?? 2), ink = NSColor(bannerPaint.title).cgColor
        for (dot, baseline) in zip(typed, dotBaselines) where dot.frame.width > 0 {
            dot.image = GlyphImage.draw(
                ".", font: NSFont.interface(.label), ink: ink, width: Int((Double(dot.frame.width) * scale).rounded(.up)),
                height: Int((Double(dot.frame.height) * scale).rounded(.up)), scale: scale, baseline: baseline, cell: nil
            )
        }
    }

    /// `rect`, given left to right, as it stands in the card's reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override public var wantsUpdateLayer: Bool {
        true
    }

    override public func updateLayer() {}

    /// The room the mark and its gap take before the words: none while dots are typed after them in its place.
    private var markRoom: Double {
        typing ? 0 : Banner.mark + Banner.gap
    }

    /// The mark's box, at the top of the words, leading them.
    var markBox: NSRect {
        reading(NSRect(x: markStart(Double(bounds.width)), y: Banner.padding + 1, width: Banner.mark, height: Banner.mark))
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
        return look.marks(fill: Tint(paint.fill), area: Double(bounds.width * bounds.height)) + (mark.isHidden ? [] : look.marks(line: paint.mark))
    }
}
