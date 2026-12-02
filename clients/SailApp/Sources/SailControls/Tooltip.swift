import AppKit
import SailLook

/// The card a tooltip shows, drawn as ``TooltipStyle`` says and nowhere else: its words, the key
/// after them in mono, in a frame with room around the card for its shadow; its alignment rect is
/// the card alone, as a control's is its box.
@MainActor
public final class TooltipChip: NSView {
    /// Clear room around the card, as far as its shadow reaches.
    static let room = TooltipStyle.shadows.map { $0.y + $0.blur }.max() ?? 0
    /// The display serif its words are set in, given once by the app as it reads its fonts; the
    /// system's face until then.
    public static var serif: TitleFont?

    public var look: Look {
        didSet { needsDisplay = true }
    }

    var text: String {
        didSet { if text != oldValue { fit() } }
    }

    /// The key is said; off while it does nothing (a disabled button saying why).
    package var showsHint = true {
        didSet { if showsHint != oldValue { fit() } }
    }

    private var key: String?
    private var mono: LabelFont?

    public init(_ text: String, hint: String? = nil, look: Look, mono: LabelFont?) {
        self.text = text
        key = hint
        self.look = look
        self.mono = mono
        super.init(frame: .zero)
        wantsLayer = true
        fit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The key that does what the control does, after the words (List Again ⌘R).
    public func hint(_ text: String, mono: LabelFont) {
        key = text
        self.mono = mono
        fit()
    }

    private func fit() {
        setFrameSize(NSSize(width: Double(chip.width) + 2 * Self.room, height: Double(chip.height) + 2 * Self.room))
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private var wordsFont: NSFont {
        Self.serif.map { $0.font(TooltipStyle.words) as NSFont } ?? .systemFont(ofSize: TooltipStyle.words)
    }

    private var keyFont: NSFont? {
        guard showsHint, key != nil, let mono else { return nil }
        return mono.font(TooltipStyle.key) as NSFont
    }

    private var words: NSAttributedString {
        Draw.text(text, wordsFont, TooltipStyle.ink(look))
    }

    private var keyWords: NSAttributedString? {
        guard let key, let keyFont else { return nil }
        return Draw.text(key, keyFont, TooltipStyle.keyInk(look))
    }

    /// The card alone, without its shadow's room.
    var chip: NSSize {
        let said = words.size(), key = keyWords.map { Double($0.size().width) + TooltipStyle.hintGap } ?? 0
        return NSSize(width: ceil(Double(said.width) + key) + 2 * TooltipStyle.horizontal, height: ceil(Double(said.height)) + 2 * TooltipStyle.vertical)
    }

    /// The baseline that centres `font`'s capitals on `box`'s middle: a line box's middle sits
    /// lower than its capitals', so centring the box would leave the words riding high.
    private static func baseline(_ font: NSFont, in box: NSRect) -> Double {
        Double(box.midY) - Double(font.capHeight) / 2
    }

    override public var intrinsicContentSize: NSSize {
        chip
    }

    override public var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: Self.room, left: Self.room, bottom: Self.room, right: Self.room)
    }

    override public func draw(_: NSRect) {
        let box = bounds.insetBy(dx: Self.room, dy: Self.room), shape = NSBezierPath(roundedRect: box, xRadius: TooltipStyle.radius, yRadius: TooltipStyle.radius)
        NSColor(TooltipStyle.ground(look)).setFill()
        for each in TooltipStyle.shadows {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: each.alpha)
            shadow.shadowOffset = NSSize(width: 0, height: -each.y)
            shadow.shadowBlurRadius = each.blur
            shadow.set()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        Draw.box(box, radius: TooltipStyle.radius, fill: nil, edge: TooltipStyle.edge(look))
        let words = words, width = Double(words.size().width), start = Double(box.minX) + TooltipStyle.horizontal
        words.draw(with: reading(NSRect(x: start, y: Self.baseline(wordsFont, in: box), width: width, height: 0), in: box), options: [])
        guard let keyWords, let keyFont else { return }
        let keyStart = start + width + TooltipStyle.hintGap
        keyWords.draw(with: reading(NSRect(x: keyStart, y: Self.baseline(keyFont, in: box), width: Double(keyWords.size().width), height: 0), in: box), options: [])
    }

    /// `rect` as it stands in `box` in the reading direction: right to left the key leads the words.
    private func reading(_ rect: NSRect, in box: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(box.minX) + Double(box.maxX) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }
}

public extension NSView {
    /// What the app's tooltip says over this view, attached the first time it is set: shown when
    /// the pointer rests on the view, said to VoiceOver as its help; nil, nothing. The one way a
    /// view says something on hover: AppKit's own tooltip is never used.
    var tip: String? {
        get { Tooltip.of(self)?.text }
        set {
            guard newValue != nil || Tooltip.of(self) != nil else { return }
            Tooltip.on(self).text = newValue
        }
    }

    /// ``tip`` for words this view may cut: `words` said whole on hover only while they are cut.
    func tipWhenCut(_ words: String?) {
        tip = words
        tooltip?.onlyWhenCut = true
    }

    /// ``tip`` for a view that says different words over its parts (a message's links): `parts`
    /// gives the words over a point in the view and the box, in the view, of the part they name;
    /// nil, nothing there.
    func tip(parts: @escaping @MainActor (NSPoint) -> (words: String, box: NSRect)?) {
        Tooltip.on(self).parts = parts
    }

    /// This view's tooltip, once ``tip`` was set: whether it shows only while the view's words are
    /// cut, beside the view, the key it names.
    var tooltip: Tooltip? {
        Tooltip.of(self)
    }
}

/// A view's tooltip (``NSView/tip``): the card in a borderless child panel that ignores the pointer
/// and never takes the keys, so it can stand past its window's edge yet never takes a key or a
/// click. It shows once the pointer has rested on the view for the style's delay, by the clock
/// ``clock`` reads, and at once within the style's warm time of the last one going. It goes when
/// the pointer leaves, the view hides or leaves its window, or the app stops being active, all as
/// the view's ``Hover`` tells; at any press, key or scroll; when its window gives up the keys.
/// It never shows while a popover stands over its window, as one a click on the view opened.
@MainActor
public final class Tooltip: NSObject {
    /// The time, in seconds, every tooltip's rest is measured by; a test steps its own.
    package static var clock: @MainActor () -> Double = { CACurrentMediaTime() }
    private static let held = NSMapTable<NSView, Tooltip>.weakToStrongObjects()
    /// The one tooltip resting or up: the pointer is on one control at a time.
    private static weak var active: Tooltip?
    /// The one panel up, held here: its tooltip may go (its row drawn again) while it shows.
    private static var up: NSPanel?
    private static var lastHidden: Double?
    private static var events: Any?
    private static var keysLeft: NSObjectProtocol?

    public let chip = TooltipChip("", look: .light, mono: nil)
    package private(set) weak var anchor: NSView?
    package private(set) var hover: Hover?
    /// Wakes when the rest may have run its time, and at no other moment.
    package private(set) var wake: Timer?
    /// Where it was last placed, on the anchor's screen.
    package private(set) var placed: TooltipPlacement?
    private var panel: NSPanel?
    /// When the rest under way has run its time, by ``clock``.
    private var due: Double?

    /// It shows beside its view rather than under it: a rail item's.
    public var beside = false
    /// It shows only while its view's words are cut: words already shown in full are not said twice.
    public var onlyWhenCut = false
    fileprivate var parts: (@MainActor (NSPoint) -> (words: String, box: NSRect)?)?
    /// The box the pointer is over, in the view: the view's own, or its part's; nil, off it.
    private var over: NSRect?
    private var partWords: String?

    public fileprivate(set) var text: String? {
        didSet {
            anchor?.setAccessibilityHelp(text)
            if (text ?? "").isEmpty { hide(warming: false) } else if isShown { show() }
        }
    }

    /// What it says now: its words, or those of the part under the pointer.
    private var words: String? {
        parts == nil ? text : partWords
    }

    private init(on view: NSView) {
        anchor = view
        super.init()
        hover = Hover(over: view, moves: true) { [weak self] in self?.pointerChanged() }
    }

    fileprivate static func of(_ view: NSView) -> Tooltip? {
        held.object(forKey: view)
    }

    fileprivate static func on(_ view: NSView) -> Tooltip {
        if let tooltip = of(view) { return tooltip }
        let tooltip = Tooltip(on: view)
        held.setObject(tooltip, forKey: view)
        return tooltip
    }

    public var isShown: Bool {
        panel?.isVisible == true
    }

    /// Whether the pointer resting now would show it.
    public var shows: Bool {
        !(words ?? "").isEmpty && (!onlyWhenCut || anchorIsCut)
    }

    private var anchorIsCut: Bool {
        guard let anchor else { return false }
        if let button = anchor as? SailButton { return button.isCut }
        return Double(anchor.intrinsicContentSize.width) > Double(anchor.alignmentRect(forFrame: anchor.frame).width) + 0.5
    }

    /// The pointer came over the view or one of its parts, moved to another part, or left: a move
    /// within the same box changes nothing, so a tooltip put away by a press stays away until the
    /// pointer leaves.
    private func pointerChanged() {
        guard let hover, hover.inside, let anchor else {
            over = nil
            return hide()
        }
        let part = parts.flatMap { parts in hover.point.flatMap(parts) }
        let box = parts == nil ? anchor.bounds : part?.box
        guard box != over else { return }
        hide()
        over = box
        partWords = part?.words
        if box != nil { rest() }
    }

    /// The pointer came to rest on the view: it shows once the rest has run its time.
    private func rest() {
        guard shows else { return }
        Self.take(self)
        if let last = Self.lastHidden, (0 ..< TooltipStyle.warm).contains(Self.clock() - last) { return show() }
        due = Self.clock() + TooltipStyle.delay
        wait(TooltipStyle.delay)
    }

    private func wait(_ seconds: Double) {
        wake?.invalidate()
        wake = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.rested() }
        }
    }

    private func rested() {
        guard let due else { return }
        let left = due - Self.clock()
        guard left <= 0 else { return wait(left) }
        show()
    }

    /// Hides it. The pointer leaving it warms the next tooltip to show at once (`warming`); one put
    /// away by a press, a key, a scroll or its row made over for another does not.
    public func hide(warming: Bool = true) {
        wake?.invalidate()
        wake = nil
        due = nil
        if warming, isShown { Self.lastHidden = Self.clock() }
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            if Self.up === panel { Self.up = nil }
        }
        if Self.active === self { Self.release() }
    }

    /// Whatever tooltip is resting or up is put away: its anchor is being drawn again, and a tooltip
    /// left up would outlive the view it names.
    public static func putAway() {
        active?.hide(warming: false)
        putAwayPanel()
    }

    /// Placed by ``TooltipPlacement`` against the anchor (or the part of it the pointer is over) on
    /// its screen, in the anchor's look; shown at once by a test, whether or not its words are cut.
    package func show() {
        guard !(words ?? "").isEmpty, let anchor, let window = anchor.window, let screen = window.screen, !Self.popoverIsUp(over: window) else { return }
        Self.take(self)
        wake?.invalidate()
        wake = nil
        due = nil
        chip.text = words ?? ""
        chip.look = Look.of(anchor.effectiveAppearance)
        chip.userInterfaceLayoutDirection = anchor.userInterfaceLayoutDirection
        let spot = parts == nil ? anchor.alignmentRect(forFrame: anchor.bounds) : over ?? anchor.bounds
        let at = window.convertToScreen(anchor.convert(spot, to: nil))
        let place = TooltipPlacement(
            chip: chip.chip, anchor: at, window: window.frame, screen: screen.visibleFrame, beside: beside, rightToLeft: anchor.userInterfaceLayoutDirection == .rightToLeft
        )
        placed = place
        let panel = self.panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.contentView = chip
        if Self.up !== panel { Self.putAwayPanel() }
        window.addChildWindow(panel, ordered: .above)
        self.panel = panel
        Self.up = panel
        appear(panel, at: place.frame.insetBy(dx: -TooltipChip.room, dy: -TooltipChip.room))
    }

    /// The key of the chip's fade and rise as it shows.
    package static let appearKey = "appear"

    /// The panel at `frame`, its chip fading in as it rises, or there at once while motion is reduced.
    private func appear(_ panel: NSPanel, at frame: NSRect) {
        panel.setFrame(frame, display: true)
        panel.orderFront(nil)
        chip.layer?.removeAnimation(forKey: Self.appearKey)
        guard !Motion.shared.reduced else { return }
        let fade = CABasicAnimation(keyPath: "opacity"), rise = CABasicAnimation(keyPath: "transform.translation.y")
        fade.fromValue = 0
        fade.toValue = 1
        rise.fromValue = -TooltipStyle.rise
        rise.toValue = 0
        let appear = CAAnimationGroup()
        appear.animations = [fade, rise]
        appear.duration = TooltipStyle.fade
        appear.timingFunction = CAMediaTimingFunction(name: .easeOut)
        chip.layer?.add(appear, forKey: Self.appearKey)
    }

    private static func putAwayPanel() {
        guard let up else { return }
        up.parent?.removeChildWindow(up)
        up.orderOut(nil)
        Self.up = nil
    }

    /// A window of the app's own stands over `window`: a popover or a panel, as a click opened.
    private static func popoverIsUp(over window: NSWindow) -> Bool {
        window.childWindows?.contains { $0.isVisible && !($0.contentView is TooltipChip) } == true
    }

    /// `tooltip` is the one resting or up, any other put away; while one is, a press, a key or a
    /// scroll anywhere in the app, or its window giving up the keys, puts it away.
    private static func take(_ tooltip: Tooltip) {
        if let active, active !== tooltip { active.hide() }
        active = tooltip
        guard events == nil else { return }
        events = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { event in
            MainActor.assumeIsolated { Tooltip.active?.hide(warming: false) }
            return event
        }
        keysLeft = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: nil) { note in
            let window = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let active = Tooltip.active, active.anchor?.window.map(ObjectIdentifier.init) == window else { return }
                active.hide(warming: false)
            }
        }
    }

    private static func release() {
        active = nil
        events.map(NSEvent.removeMonitor)
        keysLeft.map(NotificationCenter.default.removeObserver)
        events = nil
        keysLeft = nil
    }
}
