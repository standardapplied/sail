import AppKit
import SailAPI
import SailLook

/// The app's button, in six kinds and three sizes (`ButtonPaint`, `ButtonSize`), drawn whole by
/// itself so neither the system accent nor a bezel reaches it. Its frame keeps `Look.controlRoom`
/// around the box for the focus halo (the alignment rect is the box), so nothing of its own clips
/// the halo. Hover comes from ``Hover`` over the box, pressed from the cell's highlight (each fill there at once and leaving
/// over ``Look/Timing/fade``, ``Motion/redraw(_:leaving:)``), focus
/// from being first responder, which a button only becomes with keyboard navigation on, as on
/// macOS. In flight it shows a spinner and its "-ing" word, keeps at least its width, and ignores
/// presses. Return answers it only when it is `isDefault`.
@MainActor
public final class SailButton: NSButton {
    public var look: Look {
        didSet { repaint() }
    }

    /// Why it is off, said by its tooltip on hover and to VoiceOver, so a disabled button is never
    /// mute; an icon-only button says it in place of its label, without its shortcut. Nil: as before,
    /// an icon-only button's tooltip saying its label.
    public var why: String? {
        didSet {
            guard why != oldValue else { return }
            tip = why ?? (iconOnly ? title : nil)
            retell()
        }
    }

    /// Its kind; a row's first action turns primary while the row is chosen.
    public var kind: ButtonKind {
        didSet { if kind != oldValue { repaint() } }
    }
    public let size: ButtonSize
    public private(set) var busyWord: String?
    /// Its icon; a copy control shows ``LineIcon/check`` a moment once it has copied.
    package var icon: LineIcon? {
        didSet { if icon != oldValue { repaint() } }
    }
    private let iconOnly: Bool
    private let popUp: Bool
    /// The widest it grows, its label cut at its end to fit; nil, as wide as its label.
    public var widest: Double? {
        didSet { if widest != oldValue { needsDisplay = true } }
    }
    private var showsShortcut = false
    private var mono: LabelFont?
    private var hover: Hover?
    var hovered: Bool {
        hover?.inside == true
    }
    private(set) var focused = false
    private var heldWidth = 0.0
    let spinner = SpinnerRing()

    /// A labelled button, with a leading line icon when `icon` names one; a pop-up of choices
    /// (`popUp`) shows a chevron after its label.
    public init(_ title: String, kind: ButtonKind, size: ButtonSize = .regular, icon: LineIcon? = nil, popUp: Bool = false, look: Look, target: AnyObject?, action: Selector?) {
        self.look = look
        self.kind = kind
        self.size = size
        self.icon = icon
        self.popUp = popUp
        iconOnly = false
        super.init(frame: .zero)
        prepare(title, target: target, action: action)
    }

    /// A square button showing only `icon`; `label` is what VoiceOver reads and the tooltip says.
    public init(icon: LineIcon, label: String, kind: ButtonKind = .quiet, size: ButtonSize = .regular, look: Look, target: AnyObject?, action: Selector?) {
        self.look = look
        self.kind = kind
        self.size = size
        self.icon = icon
        popUp = false
        iconOnly = true
        super.init(frame: .zero)
        prepare(label, target: target, action: action)
        tip = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private func prepare(_ title: String, target: AnyObject?, action: Selector?) {
        super.title = ""
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        focusRingType = .none
        wantsLayer = true
        clipsToBounds = false
        layer?.addSublayer(spinner.layer)
        spinner.place(at: .zero, hidden: true)
        hover = Hover(over: self, area: { [weak self] in self?.box ?? .zero }) { [weak self] in
            guard let self else { return }
            Motion.redraw(self, leaving: !hovered)
        }
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged), name: Motion.changed, object: nil)
        repaint()
    }

    /// The key that presses it, made its key equivalent and shown after the label in mono (Create ⏎,
    /// New Workspace ⌘N): what it says is read from the key equivalent, so the two always agree.
    public func shortcut(_ key: String, modifiers: NSEvent.ModifierFlags = [], mono: LabelFont) {
        keyEquivalent = key
        keyEquivalentModifierMask = modifiers
        showsShortcut = true
        self.mono = mono
        if let words = shortcutWords { tooltip?.hint(words, mono: mono) }
        invalidateIntrinsicContentSize()
        retell()
    }

    /// The key of the menu item it does the work of (Files' ⌃⌘S), named in its tooltip while that
    /// key works: the menu takes the key, not the button. Nil names none, where the key does other
    /// work for now.
    public func says(menuKey words: String?, mono: LabelFont) {
        menuKey = words
        self.mono = mono
        if let words { tooltip?.hint(words, mono: mono) }
        invalidateIntrinsicContentSize()
        retell()
    }

    /// The key shown by ``says(menuKey:mono:)``.
    private var menuKey: String?

    /// The key that presses it shown after the label, where the key reaches it through `holder`,
    /// not its key equivalent (Create ⏎, pressed by Return in the name field it sits beside; Start ⏎,
    /// by Return in the New Session panel's keys): named only while `holder` holds the keys, asked
    /// again whenever what holds that view's window's keys changes.
    public func hint(_ key: String, through holder: NSView, mono: LabelFont) {
        hintKey = key
        keysThrough = holder
        self.mono = mono
        if let words = shortcutWords { tooltip?.hint(words, mono: mono) }
        watchKeys()
        invalidateIntrinsicContentSize()
        retell()
    }

    /// The one watch on what holds the keys that decide what it draws: those of its hint's holder's
    /// window, else its own window's.
    private lazy var keysWatch = HolderWatch { [weak self] in self?.keysChanged() }

    /// How many times what holds those keys changed while it watched.
    private(set) var keyChanges = 0

    private func keysChanged() {
        keyChanges += 1
        retell()
    }

    /// Watches the window whose keys decide what it draws, only while it is in a window itself.
    private func watchKeys() {
        keysWatch.watch(window.flatMap { keysThrough?.window ?? $0 })
    }

    /// The key shown by ``hint(_:through:mono:)``, and what its key reaches it through.
    private var hintKey: String?
    private weak var keysThrough: NSView?

    /// Its key does what it says now, so it is named, after the label and in the tooltip: it is
    /// enabled, not in flight, and what the key reaches it through holds the keys (``KeyHolder``):
    /// `hint`'s holder, else its window, whose key equivalents reach it. Asked as it is drawn: a
    /// field takes the keys through its window's field editor in steps, the last of them after
    /// the window says its first responder changed.
    package var namesKey: Bool {
        guard isEnabled, busyWord == nil, shortcutWords != nil else { return false }
        guard hintKey != nil else { return KeyHolder.isKey(window) }
        return keysThrough.map { KeyHolder.holds($0) } ?? false
    }

    /// Anything its key working depends on changed: it is drawn again, and its tooltip told whether
    /// it says the key.
    private func retell() {
        tooltip?.showsHint = namesKey
        needsDisplay = true
    }

    /// The shortcut's words, from the key equivalent or the hint; nil when it shows none.
    var shortcutWords: String? {
        if let hintKey { return Shortcut.said(hintKey) }
        if let menuKey { return menuKey }
        guard showsShortcut, !keyEquivalent.isEmpty else { return nil }
        let held = keyEquivalentModifierMask
        return Shortcut.said(keyEquivalent, control: held.contains(.control), option: held.contains(.option), shift: held.contains(.shift), command: held.contains(.command))
    }

    /// Its words, kept from `NSButton`, which draws none of them: given a title, AppKit measures
    /// it in every layout pass of the button.
    private var words = ""

    override public var title: String {
        get { words }
        set {
            words = newValue
            guard busyWord == nil else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
            setAccessibilityLabel(title)
            NSAccessibility.post(element: self, notification: .titleChanged)
            if iconOnly, why == nil, tooltip != nil { tip = title }
        }
    }

    override public var keyEquivalent: String {
        didSet {
            guard keyEquivalent != oldValue else { return }
            invalidateIntrinsicContentSize()
            retell()
        }
    }

    /// Return presses it: a sheet's or a banner's primary, or a destructive sheet's Cancel. There is
    /// never a window-wide default. One not primary is drawn focused, its halo on, as the kit draws
    /// it, Full Keyboard Access on or not: the halo shows which button Return presses.
    public var isDefault = false {
        didSet {
            keyEquivalent = isDefault ? "\r" : ""
            needsDisplay = true
        }
    }

    /// In flight under `word` (Opening, Starting, Creating), or, given nil, back to its title.
    public func fly(_ word: String?) {
        if busyWord == nil { heldWidth = intrinsicContentSize.width }
        if (busyWord == nil) != (word == nil) { spinner.begin(word != nil) }
        busyWord = word
        setAccessibilityLabel(word.map { "\($0), busy" } ?? title)
        NSAccessibility.post(element: self, notification: .titleChanged)
        spinner.turn(word != nil)
        invalidateIntrinsicContentSize()
        needsLayout = true
        retell()
    }

    /// Drawn focused, its halo on, while Return reaches it through a view that holds the window's
    /// keys for it: the New Session panel's Start once a key is stored, in a box floating over the
    /// window, which never takes the keys itself.
    public var holdsKeys = false {
        didSet { needsDisplay = true }
    }

    /// Drawn pressed while what it opened stays open: a row's + while its popover shows.
    package var held = false {
        didSet { if held != oldValue { needsDisplay = true } }
    }

    var drawnState: ButtonState {
        ButtonState(enabled: isEnabled, hovered: hovered, pressed: isHighlighted || held, focused: holdsKeys || (focused || (isDefault && kind != .primary)) && window?.isKeyWindow == true, busy: busyWord != nil)
    }

    var paint: ButtonPaint {
        ButtonPaint(kind, drawnState, look: look)
    }

    var box: NSRect {
        let room = Look.controlRoom
        return NSRect(x: room, y: room, width: max(bounds.width - 2 * room, 0), height: max(bounds.height - 2 * room, 0))
    }

    override public var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: Look.controlRoom, left: Look.controlRoom, bottom: Look.controlRoom, right: Look.controlRoom)
    }

    var labelFont: NSFont {
        .interface(size.label)
    }

    private var label: NSAttributedString {
        let whole = wholeLabel, over = width(of: whole) - (widest ?? .infinity)
        guard over > 0 else { return whole }
        let font = labelFont, room = Double(ceil(sizes.size(of: whole).width)) - over
        if let cut, cut.whole == whole.string, cut.font == font, cut.room == room { return Draw.text(cut.words, font, paint.label) }
        let words = whole.cut(to: room, .byTruncatingTail)
        cut = (whole.string, font, room, words.string)
        return words
    }

    /// Its label as last cut to fit ``widest``, by what the cut comes of: its words whole, their
    /// font and their room. Cutting measures, and a new colour cuts nothing.
    private var cut: (whole: String, font: NSFont, room: Double, words: String)?

    /// The sizes of the words it draws, each measured once (``WordSizes``).
    private var sizes = WordSizes()

    private var wholeLabel: NSAttributedString {
        Draw.text(busyWord ?? title, labelFont, paint.label)
    }

    /// Whether its label is cut at its end to fit ``widest``.
    public var isCut: Bool {
        width(of: wholeLabel) > widest ?? .infinity
    }

    private func width(of label: NSAttributedString) -> Double {
        let hint: Double? = hintText.map { Double(ceil(sizes.size(of: $0).width)) } ?? (popUp ? ButtonSize.chevron : nil)
        return size.width(label: Double(ceil(sizes.size(of: label).width)), mark: busyWord != nil || icon != nil, hint: hint)
    }

    /// The key that presses it, after the label: while it has one its room is kept whether or not it
    /// is named now (``namesKey``), so the button keeps its width and its neighbours their place;
    /// with none (its key equivalent taken away) it keeps no room and its label is centred.
    private var hintText: NSAttributedString? {
        guard busyWord == nil, !iconOnly, let words = shortcutWords, let mono else { return nil }
        return Draw.text(words, mono.font(.key) as NSFont, Tint(paint.label.rgb, alpha: paint.label.alpha * ButtonSize.hintOpacity))
    }

    override public var intrinsicContentSize: NSSize {
        guard !iconOnly else { return NSSize(width: size.height, height: size.height) }
        return NSSize(width: max(width(of: label), busyWord == nil ? 0 : heldWidth), height: size.height)
    }

    /// Where the leading mark (icon or spinner), the label and the hint sit in the box, centred
    /// together, in reading order: mirrored right to left; a pop-up given more width than its words
    /// take (one spanning a column) has them from its leading padding and its chevron at its
    /// trailing padding, as a field reads. An icon-only button's icon is centred on the box exactly,
    /// as the design's grid centres it.
    package func arrangement() -> (mark: NSRect?, label: NSRect, hint: NSRect?) {
        let box = self.box
        guard !iconOnly else { return (box.insetBy(dx: (box.width - ButtonSize.icon) / 2, dy: (box.height - ButtonSize.icon) / 2), .zero, nil) }
        let label = label, labelSize = sizes.size(of: label)
        let marked = busyWord != nil || icon != nil, hintSize = hintText.map { sizes.size(of: $0) } ?? (popUp ? NSSize(width: ButtonSize.chevron, height: ButtonSize.chevron) : nil)
        let mark: Double = marked ? ButtonSize.mark + ButtonSize.markGap : 0
        let hinted: Double = hintSize.map { ButtonSize.hintGap + Double($0.width) } ?? 0
        let total = mark + Double(labelSize.width) + hinted, inset = size.padding + Look.hairline
        let spans = popUp && Double(box.width) > width(of: label) + 0.5
        var x = (spans ? Double(box.minX) + inset : Double(box.midX) - total / 2).rounded()
        func next(_ width: Double, _ height: Double, gap: Double) -> NSRect {
            defer { x += width + gap }
            return NSRect(x: x, y: (Double(box.midY) - height / 2).rounded(), width: width, height: height)
        }
        let markRect = marked ? next(ButtonSize.mark, ButtonSize.mark, gap: ButtonSize.markGap) : nil
        let labelRect = next(Double(labelSize.width), Double(labelSize.height), gap: ButtonSize.hintGap)
        if spans, let hintSize { x = (Double(box.maxX) - inset - Double(hintSize.width)).rounded() }
        let hintRect = hintSize.map { next(Double($0.width), Double($0.height), gap: 0) }
        guard userInterfaceLayoutDirection == .rightToLeft else { return (markRect, labelRect, hintRect) }
        func mirrored(_ rect: NSRect) -> NSRect {
            NSRect(x: box.minX + box.maxX - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
        }
        return (markRect.map(mirrored), mirrored(labelRect), hintRect.map(mirrored))
    }

    override public func draw(_: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let paint = self.paint, (mark, labelRect, hintRect) = arrangement()
        context.saveGState()
        context.setAlpha(paint.opacity)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if let halo = paint.halo { Draw.halo(halo, around: box, radius: size.radius) }
        Draw.box(box, radius: size.radius, fill: paint.fill, edge: paint.edge)
        if busyWord == nil, let mark, let icon { Draw.icon(icon, in: mark, ink: paint.label, mirrored: icon.mirrors && userInterfaceLayoutDirection == .rightToLeft) }
        if !iconOnly { label.draw(in: labelRect) }
        if let hintRect, popUp, busyWord == nil { Draw.icon(.down, in: hintRect, ink: paint.label) }
        if let hintRect, let hintText, namesKey {
            let points = TextStyle.key.size, top = Double(box.minY) + (Double(box.height) - TextLine.height(points: points)) / 2
            Draw.line(hintText, x: Double(hintRect.minX), baseline: TextLine.baseline(top: top, points: points))
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchKeys()
        retell()
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        guard busyWord != nil, let mark = arrangement().mark else { return spinner.place(at: .zero, hidden: true) }
        spinner.place(at: CGPoint(x: mark.midX, y: mark.midY), hidden: false)
    }

    private func repaint() {
        spinner.paint(paint.spinner, opacity: paint.opacity)
        needsDisplay = true
    }

    override public var isEnabled: Bool {
        didSet {
            repaint()
            retell()
        }
    }

    override public var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return needsDisplay = true }
            Motion.redraw(self, leaving: !isHighlighted)
        }
    }

    /// In flight, a press does nothing: a click, Space, Return or VoiceOver's press.
    /// Every press (a click, Space, Return) puts the tooltip away as it acts, ⋯ before its menu.
    override public func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        tooltip?.hide(warming: false)
        return busyWord == nil && super.sendAction(action, to: target)
    }

    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, box.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    /// In a panel floating over the window, which never takes the keys (the New Session panel),
    /// the first click acts, as the user menu's rows do.
    override public func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        window is NSPanel
    }

    override public var acceptsFirstResponder: Bool {
        isEnabled && NSApplication.shared.isFullKeyboardAccessEnabled
    }

    override public var canBecomeKeyView: Bool {
        acceptsFirstResponder
    }

    override public func becomeFirstResponder() -> Bool {
        focused = super.becomeFirstResponder()
        needsDisplay = true
        return focused
    }

    override public func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { focused = false }
        needsDisplay = true
        return resigned
    }

    @objc private func motionChanged() {
        spinner.turn(busyWord != nil)
    }
}

extension SailButton: Marked {
    package var drawnMarks: [Mark] {
        let paint = paint
        let area = Double(box.width * box.height)
        if !isEnabled, kind.filled { return [.offPrimary] }
        return look.marks(fill: paint.fill, area: area) + look.marks(line: paint.edge) + look.marks(line: paint.label) + look.marks(focus: paint.halo != nil)
    }
}

/// The sizes of the words a button draws, each measured once: a size comes of the words and their
/// font, never of their colour, so a change of look, which AppKit answers with a layout pass and a
/// display of every view, measures nothing. It holds the few a button draws with (its label whole
/// and cut, its key, in the weights its states take) and starts again past them.
struct WordSizes {
    private struct Words: Hashable {
        let said: String
        let font: NSFont?
        let tracking: Double
    }

    private static let most = 8
    /// How many times any button measured words.
    @MainActor private(set) static var measured = 0
    private var sizes: [Words: NSSize] = [:]

    @MainActor
    mutating func size(of text: NSAttributedString) -> NSSize {
        guard text.length > 0 else { return .zero }
        let attributes = text.attributes(at: 0, effectiveRange: nil)
        let words = Words(said: text.string, font: attributes[.font] as? NSFont, tracking: attributes[.kern] as? Double ?? 0)
        if let size = sizes[words] { return size }
        if sizes.count >= Self.most { sizes.removeAll(keepingCapacity: true) }
        Self.measured += 1
        let size = text.size()
        sizes[words] = size
        return size
    }
}
