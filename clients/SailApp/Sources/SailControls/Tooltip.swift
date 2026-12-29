import AppKit
import SailLook

/// The card a tooltip shows, drawn as ``TooltipStyle`` says and nowhere else: its words, the key
/// after them in mono, in a frame with room around the card for its shadow; its alignment rect is
/// the card alone, as a control's is its box.
@MainActor
public final class TooltipChip: NSView {
    /// Clear room around the card, as far as the deeper look's shadow reaches.
    static let room = Look.Shadow.raised.reach
    /// The mono face a key is set in where its tooltip names none (a SwiftUI view's, ``SwiftUICore/View/tip(_:key:beside:)``),
    /// given once by the app as it reads its fonts.
    public static var mono: LabelFont?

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

    private var key: String? {
        didSet { if key != oldValue { fit() } }
    }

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

    /// Says `text`, and `key` in `mono` while `showsHint`: the app's one card, told by the tooltip
    /// it shows for.
    func tell(_ text: String, key: String?, mono: LabelFont?, showsHint: Bool) {
        self.mono = mono
        self.key = key
        self.showsHint = showsHint
        self.text = text
    }

    /// The room the card may take: the inside of the window it shows over, and never wider than the style's widest. Words of many
    /// lines, or wider than it leaves them, wrap within it from the card's top, cut past its height; words of one line that fit
    /// stand on one line, as ever.
    var within = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude) {
        didSet { if within != oldValue { fit() } }
    }

    private func fit() {
        let chip = chip
        setFrameSize(NSSize(width: Double(chip.width) + 2 * Self.room, height: Double(chip.height) + 2 * Self.room))
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// Its words' face: the interface's, as all compact chrome's, never the titles' serif.
    nonisolated package static var wordsFont: NSFont {
        .interface(TooltipStyle.words)
    }

    private var keyFont: NSFont? {
        guard showsHint, key != nil, let mono = mono ?? Self.mono else { return nil }
        return mono.font(TooltipStyle.key) as NSFont
    }

    private var words: NSAttributedString {
        Draw.text(text, Self.wordsFont, TooltipStyle.ink(look))
    }

    private var keyWords: NSAttributedString? {
        guard let key, let keyFont else { return nil }
        return Draw.text(key, keyFont, TooltipStyle.keyInk(look))
    }

    private var keyRoom: Double {
        keyWords.map { Double($0.size().width) + TooltipStyle.hintGap } ?? 0
    }

    /// The words' box as they wrap within ``within``; nil while they stand on one line.
    private var wrapped: NSSize? {
        let words = words, room = Double(within.width) - 2 * TooltipStyle.horizontal - keyRoom
        guard text.contains(where: \.isNewline) || Double(words.size().width) > room else { return nil }
        return words.boundingRect(with: NSSize(width: max(1, room), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).size
    }

    /// The card alone, without its shadow's room.
    var chip: NSSize {
        let said = wrapped ?? words.size()
        let tall = max(TooltipStyle.height, ceil(Double(said.height)) + 2 * TooltipStyle.vertical)
        return NSSize(width: ceil(Double(said.width) + keyRoom) + 2 * TooltipStyle.horizontal, height: min(tall, Double(within.height)))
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
        Look.Shadow.raised.fill(shape, look: look)
        Self.unquantized()
        let words = words, said = wrapped, start = Double(box.minX) + TooltipStyle.horizontal
        let width = said.map { ceil(Double($0.width)) } ?? Double(words.size().width)
        if said == nil {
            words.draw(with: reading(NSRect(x: start, y: Self.baseline(Self.wordsFont, in: box), width: width, height: 0), in: box), options: [])
        } else {
            let lines = NSRect(x: start, y: Double(box.minY) + TooltipStyle.vertical, width: width, height: Double(box.height) - 2 * TooltipStyle.vertical)
            words.draw(with: reading(lines, in: box), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        guard let keyWords, let keyFont else { return }
        let keyStart = start + width + TooltipStyle.hintGap
        keyWords.draw(with: reading(NSRect(x: keyStart, y: Self.baseline(keyFont, in: box), width: Double(keyWords.size().width), height: 0), in: box), options: [])
    }

    /// Text drawn at the fractional baseline that centres its capitals on the card, as the face draws them: the interface's face
    /// is otherwise placed on whole points, which leaves its capitals up to half a point low, and its light words on the dark card
    /// of the light look are otherwise thickened by font smoothing, which raises their tops half a pixel.
    private static func unquantized() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setAllowsFontSubpixelQuantization(false)
        context.setShouldSubpixelQuantizeFonts(false)
        context.setShouldSubpixelPositionFonts(true)
        context.setShouldSmoothFonts(false)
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

/// A view's tooltip (``NSView/tip``), held by its view and gone with it: its words, its key and
/// when it shows. What it says stands on the app's one card, in the app's one borderless child
/// panel that ignores the pointer and never takes the keys, so it can stand past its window's edge
/// yet never takes a key or a click: one tooltip is up at a time. It shows once the pointer has
/// rested on the view for the style's delay, by the clock ``clock`` reads, and at once within the
/// style's warm time of the last one going. It goes when the pointer leaves, the view hides or
/// leaves its window, or the app stops being active, all as the view's ``Hover`` tells; at any
/// press, key or scroll; when its window gives up the keys. It never shows while a popover stands
/// over its window, as one a click on the view opened.
@MainActor
public final class Tooltip: NSObject {
    /// The time, in seconds, every tooltip's rest is measured by; a test steps its own.
    package static var clock: @MainActor () -> Double = { CACurrentMediaTime() }
    private static var held = 0
    /// The one tooltip resting or up: the pointer is on one control at a time.
    private static weak var active: Tooltip?
    private static let card = TooltipChip("", look: .light, mono: nil)
    /// The card's panel, made at the first show; it stays up while its tooltip goes (its row drawn
    /// again) until ``putAway()``.
    private static var panel: NSPanel?
    private static var lastHidden: Double?
    private static var events: Any?
    private static var keysLeft: NSObjectProtocol?

    package private(set) weak var anchor: NSView?
    package private(set) var hover: Hover?
    /// Wakes when the rest may have run its time, and at no other moment.
    package private(set) var wake: Timer?
    /// Where it was last placed, on the anchor's screen.
    package private(set) var placed: TooltipPlacement?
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
    fileprivate var key: String? {
        didSet { if key != oldValue { retold() } }
    }

    private var mono: LabelFont?

    /// The key is said; off while it does nothing (a disabled button saying why).
    package var showsHint = true {
        didSet { if showsHint != oldValue { retold() } }
    }

    /// Set to the words it already says, nothing happens: a tab's title told again as its agent
    /// works leaves the card standing still under a resting pointer.
    public fileprivate(set) var text: String? {
        didSet {
            guard text != oldValue else { return }
            anchor?.setAccessibilityHelp(text)
            if (text ?? "").isEmpty { hide(warming: false) } else { retold() }
        }
    }

    /// What it says now: its words, or those of the part under the pointer.
    private var words: String? {
        parts == nil ? text : partWords
    }

    /// The app's one card, saying what this tooltip says: what it shows, or would.
    package var chip: TooltipChip {
        Self.card.tell(words ?? "", key: key, mono: mono, showsHint: showsHint)
        return Self.card
    }

    private init(on view: NSView, tracked: Bool) {
        anchor = view
        super.init()
        hover = Hover(over: view, moves: true, tracked: tracked) { [weak self] in self?.pointerChanged() }
    }

    fileprivate static func of(_ view: NSView) -> Tooltip? {
        objc_getAssociatedObject(view, &held) as? Tooltip
    }

    fileprivate static func on(_ view: NSView, tracked: Bool = true) -> Tooltip {
        if let tooltip = of(view) { return tooltip }
        let tooltip = Tooltip(on: view, tracked: tracked)
        objc_setAssociatedObject(view, &held, tooltip, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return tooltip
    }

    public var isShown: Bool {
        Self.active === self && Self.panel?.isVisible == true
    }

    /// Whether the pointer resting now would show it.
    public var shows: Bool {
        !(words ?? "").isEmpty && (!onlyWhenCut || anchorIsCut)
    }

    /// The key that does what the control does, after the words (List Again ⌘R).
    public func hint(_ words: String, mono: LabelFont) {
        self.mono = mono
        key = words
    }

    /// What it says changed: shown, it says so where it stands, placed again for its new size.
    private func retold() {
        if isShown { show() }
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
        if Self.warm { return show() }
        due = Self.clock() + Look.Timing.tooltipDelay
        wait(Look.Timing.tooltipDelay)
    }

    /// Within the warm time of the last one going: the next shows at once, standing in its place.
    private static var warm: Bool {
        lastHidden.map { (0 ..< Look.Timing.tooltipWarm).contains(clock() - $0) } == true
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

    /// Hides it, its card fading out over ``Look/Timing/tooltipOut``. The pointer leaving it warms the next tooltip to show at
    /// once (`warming`); one put away by a press, a key, a scroll or its row made over for another does not.
    public func hide(warming: Bool = true) {
        wake?.invalidate()
        wake = nil
        due = nil
        if isShown {
            if warming { Self.lastHidden = Self.clock() }
            Self.putAwayPanel(fading: true)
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
    /// the screen the anchor stands on, in the anchor's look; shown at once by a test, whether or
    /// not its words are cut. It fades in only where no tooltip was up and none just went: shown
    /// already, it stands in place; the next in a sweep along a row takes the last one's place.
    package func show() {
        guard !(words ?? "").isEmpty, let anchor, let window = anchor.window, !Self.popoverIsUp(over: window) else { return }
        let spot = parts == nil ? anchor.alignmentRect(forFrame: anchor.bounds) : over ?? anchor.bounds
        let at = window.convertToScreen(anchor.convert(spot, to: nil))
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: at.midX, y: at.midY)) }) ?? window.screen else { return }
        Self.take(self)
        let fades = Self.panel?.isVisible != true && !Self.warm
        wake?.invalidate()
        wake = nil
        due = nil
        let room = window.frame.intersection(screen.visibleFrame).insetBy(dx: TooltipPlacement.windowInset, dy: TooltipPlacement.windowInset).size
        Self.card.within = NSSize(width: min(Double(room.width), TooltipStyle.widest), height: Double(room.height))
        let card = chip
        card.look = Look.of(anchor.effectiveAppearance)
        card.userInterfaceLayoutDirection = anchor.userInterfaceLayoutDirection
        let place = TooltipPlacement(
            chip: card.chip, anchor: at, window: window.frame, screen: screen.visibleFrame, beside: beside, rightToLeft: anchor.userInterfaceLayoutDirection == .rightToLeft
        )
        placed = place
        let panel = Self.panel ?? Self.madePanel()
        Self.stay()
        panel.setFrame(place.frame.insetBy(dx: -TooltipChip.room, dy: -TooltipChip.room), display: true)
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        if fades { appear(card, from: place.side) }
    }

    /// The key of the chip's fade and rise as it shows.
    package static let appearKey = "appear"

    /// `chip` fading in as it travels away from its control on `side`, or fading in alone while motion is reduced.
    private func appear(_ chip: TooltipChip, from side: TooltipPlacement.Side) {
        chip.layer?.removeAnimation(forKey: Self.appearKey)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let appear = CAAnimationGroup()
        appear.animations = [fade]
        if !Motion.shared.reduced {
            let vertical = side == .below || side == .above, travel = CABasicAnimation(keyPath: vertical ? "transform.translation.y" : "transform.translation.x")
            travel.fromValue = side == .below || side == .left ? TooltipStyle.rise : -TooltipStyle.rise
            travel.toValue = 0
            appear.animations?.append(travel)
        }
        appear.duration = Look.Timing.tooltipIn
        appear.timingFunction = Motion.mechanical
        chip.layer?.add(appear, forKey: Self.appearKey)
    }

    /// The app's one panel, holding the one card; only ``Hover`` hides it as the app goes inactive.
    private static func madePanel() -> NSPanel {
        let made = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        made.isOpaque = false
        made.backgroundColor = .clear
        made.hasShadow = false
        made.ignoresMouseEvents = true
        made.hidesOnDeactivate = false
        made.contentView = card
        panel = made
        return made
    }

    /// The card's fade out, and which one is under way: a card shown again, or put away at once, ends it.
    package static let leaveKey = "leave"
    private static var going = 0

    /// The panel taken away: at once, or `fading`, as its card's fade out ends (``Look/Timing/tooltipOut``, linear), unless the
    /// card was shown again by then.
    private static func putAwayPanel(fading: Bool = false) {
        guard let panel else { return }
        stay()
        guard fading, panel.isVisible, let layer = card.layer else {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            return
        }
        let mine = going, fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = Look.Timing.tooltipOut
        fade.timingFunction = Motion.linear
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                if going == mine { putAwayPanel() }
            }
        }
        layer.removeAnimation(forKey: appearKey)
        layer.add(fade, forKey: leaveKey)
        CATransaction.commit()
    }

    /// Any fade out of the card ended where it stands: the card is whole again, and that fade's end takes nothing away.
    private static func stay() {
        going += 1
        card.layer?.removeAnimation(forKey: leaveKey)
    }

    /// A window of the app's own stands over `window`: a popover or a panel, as a click opened.
    private static func popoverIsUp(over window: NSWindow) -> Bool {
        window.childWindows?.contains { $0.isVisible && $0 !== panel } == true
    }

    /// `tooltip` is the one resting or up, any other put away, as is a card left up by a tooltip
    /// gone with its view; while one is, a press, a key or a scroll anywhere in the app, or its
    /// window giving up the keys, puts it away.
    private static func take(_ tooltip: Tooltip) {
        if let active, active !== tooltip { active.hide() }
        if active == nil { putAwayPanel() }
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

/// What a SwiftUI view's tooltip stands on (``SwiftUICore/View/tip(_:key:beside:)``): a view as large as the SwiftUI view, behind
/// it, that no click reaches, holding the app's tooltip as any view's ``NSView/tip`` does. AppKit's tracking cannot see through
/// the hosting view to it, so the pointer is told it by SwiftUI's hover over the view (``tell(_:key:beside:over:)``), and by nothing
/// else; while the drive runs the app (``Hover/driven``), only by the drive.
@MainActor
package final class TipAnchor: NSView {
    override package func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// Says `words`, and `key` after them, beside the view rather than under it where `beside`; the pointer `over` the view or not,
    /// as SwiftUI's hover says.
    package func tell(_ words: String?, key: String?, beside: Bool, over: Bool) {
        guard words != nil || Tooltip.of(self) != nil else { return }
        let tooltip = Tooltip.on(self, tracked: false)
        tooltip.beside = beside
        tooltip.key = key
        tooltip.text = words
        if Hover.driven == nil { tooltip.hover?.put(over) }
    }
}
