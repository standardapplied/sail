import QuartzCore
import SailDesign
import SailRenderer
import SailSurface
import SailTerminal
import SailTouchLook
import SailVT
import Synchronization
import UIKit

/// A terminal session's screen on the phone: to `CAMetalLayer` and `CADisplayLink` what the Mac's `TerminalView` is to its layer
/// and its display link, over the same renderer, pacer and link. It draws the screen libghostty-vt keeps, fits the grid to its
/// bounds and tells the session, and scrolls the history under a finger. Output is drawn on the first display refresh after it
/// reached the screen: the display link is resumed by output and paused when a refresh finds nothing to draw. The drawable is
/// asked for on a thread of its own, where its wait blocks nothing, and input goes to the session on a queue of its own, never
/// on the main thread, since a send may wait for a slow host. It draws only while it is in a window of an app in front: iOS
/// ends an app that works its GPU in the background.
///
/// Tapped, it takes the keys: the phone's keyboard types into it under a row of the keys a terminal needs, a keyboard with keys
/// types into it with that row alone at the foot, and its cursor is drawn as where the keys go. A long press selects a word, and
/// the words the finger then moves over; Copy is in the menu it leaves, and a tap lets the selection go. A tap on a link opens
/// it; a pinch steps the font through the ladder.
@MainActor
public final class TerminalView: UIView, UIScrollViewDelegate {
    /// How far the finger's scroll view runs each way from where it rests, in points: further than any flick carries it before
    /// it rests again.
    static let reach = 1_000_000.0
    /// The font size a phone starts at: JetBrains Mono at 13 pt is about 49 columns across a 393 pt screen.
    public static let startingPoints = 13.0

    /// What the session tells its app, on the main thread, in order.
    public var onEvent: @MainActor (SessionEvent) -> Void = { _ in }
    /// A frame was drawn, of the screen as it was read for it: what shows a screen first covered once it is drawn.
    var onDrawn: @MainActor () -> Void = {}
    /// How many frames reached the display.
    public private(set) var framesDrawn = 0
    /// The grid last given to the session.
    public private(set) var grid: GridSize?
    /// How many times the grid changed and was given to the session.
    public private(set) var gridResizes = 0
    /// How many times the layer's drawable size was set: each costs the layer its drawables, and a keyboard moving sets none.
    public private(set) var drawableSizeSets = 0
    /// The finger's scroll: nothing of its own to show, the system's drag and momentum to read.
    public let finger = UIScrollView()
    /// The view was tapped on no selection and no link, and took the keys.
    public var onTap: @MainActor () -> Void = {}
    /// Asks the person whether to paste text that could run in a program that did not ask for pastes; the answer is given once.
    /// Refused unless the screen asks.
    public var confirmPaste: @MainActor (PasteQuestion, _ answer: @escaping @MainActor (Bool) -> Void) -> Void = { _, answer in answer(false) }
    /// The pasteboard Copy writes and Paste reads: the general one, unless a test gives another.
    public var pasteboard = UIPasteboard.general
    /// Opens a web address the person tapped; the system's browser unless a test gives another.
    public var openURL: @MainActor (URL) -> Void = { UIApplication.shared.open($0) }
    /// The font changed by a pinch, to a size of the ladder.
    public var onFontSize: @MainActor (Double) -> Void = { _ in }
    /// The row over the phone's keyboard; with a keyboard with keys, all of it that shows.
    public var row: KeyRow? {
        didSet {
            row?.onKey = { [weak self] in self?.pressed($0) }
            row?.onRelease = { [weak self] in self?.released($0) }
            row?.onPaste = { [weak self] in self?.paste(nil) }
            row?.onHide = { [weak self] in _ = self?.resignFirstResponder() }
        }
    }

    /// Takes no keys any more (its session ended): the keyboard goes, and the cursor is drawn as without them.
    public var inert = false {
        didSet {
            guard inert != oldValue else { return }
            if inert { _ = resignFirstResponder() }
            needFrame()
            takeOwedKeys()
        }
    }

    /// The keyboard is owed (``TerminalHandle/showKeyboard()``): taken as soon as the view stands in a window with a session that
    /// takes keys, once. However the keys come here (a tap of the person's too), nothing is owed any more: a keyboard they then put
    /// down is not raised again uninvited.
    var takesKeysOnceAble = false {
        didSet { takeOwedKeys() }
    }

    private func takeOwedKeys() {
        guard takesKeysOnceAble, window != nil, canBecomeFirstResponder else { return }
        _ = becomeFirstResponder()
    }

    /// Whether the keys go here: the view is the first responder.
    public internal(set) var holdsKeys = false
    /// The keys came here, or left.
    public var onKeys: @MainActor (Bool) -> Void = { _ in }
    /// The font's size in points.
    public private(set) var fontPoints: Double

    let renderer: TerminalRenderer
    let pacer = FramePacer()
    var makeClock: @MainActor (TerminalView) -> any FrameClock = { view in
        DisplayLinkClock(make: { target, selector in
            let link = CADisplayLink(target: target, selector: selector)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            return link
        }) { [weak view] _ in view?.refresh() }
    }
    /// Where the keyboard's top is in this view, its input accessory row with it: where the system last said the keyboard ends up,
    /// while this view has the keys (``keyboardEndTop``). A test replaces it.
    var keyboardTop: @MainActor (TerminalView) -> CGFloat = { $0.keyboardEndTop }
    /// Whether the app is in front: nothing is drawn while it is not.
    var inFront: @MainActor () -> Bool = { UIApplication.shared.applicationState != .background }
    /// The layer's next drawable, asked off the main thread, where its wait of up to a second blocks nothing; on it only for the
    /// frame drawn in a size change's transaction, when no frame or ask is in flight (``drawInTransaction()``). A test withholds.
    /// Sendable, so it is not bound to the main actor.
    var nextDrawable: @Sendable (CAMetalLayer) -> (any CAMetalDrawable)? = { $0.nextDrawable() }

    let input = DispatchQueue(label: "sh.standardapplied.sail.terminal.input", qos: .userInteractive)
    /// Where the keyboard ends up, on the screen, as the system last said when it began to move (its input accessory row is part
    /// of it): told once per move, at the move's start, so the grid is fitted once and not through the move. The system's
    /// `keyboardLayoutGuide` is not used: a guide that moves resizes no subview, so no layout pass ran and the grid stayed under
    /// the keyboard.
    private var keyboardEnd: CGRect?
    /// How much of the view's height the keyboard covers, as the last layout pass found it.
    /// Only a keyboard docked at the screen's foot is avoided well: a floating or undocked one on an iPad is taken as covering
    /// everything below its top. Accepted for now.
    private(set) var covered: CGFloat = 0
    private let fetcher = WorkThread(name: "sh.standardapplied.sail.terminal.drawable")
    var typing = TouchTyping()
    var composition = Composition()
    let repeats = KeyRepeat()
    /// The keys of a keyboard with keys that are down and were sent, by usage, and the one repeating.
    var down: [Int: KeyInput] = [:]
    var repeating: Int?
    weak var textDelegate: (any UITextInputDelegate)?
    private(set) lazy var words = UITextInputStringTokenizer(textInput: self)
    private(set) var link: (any TerminalLink)?
    private let menu = UIEditMenuInteraction(delegate: nil)
    private var anchor: CellPoint?
    private(set) var lastFrame: ScreenFrame?
    private var needsDraw = true
    private var tasks: [Task<Void, Never>] = []
    private var ink: (selection: SelectionInk?, idleCursor: RGB?) = (nil, nil)
    private var gatherer = ScrollGatherer()
    private var rested = TerminalView.reach
    private var resting = false
    private var fetching = false
    private var owed = false
    private var fetched: (any CAMetalDrawable)?
    private var pinched = 1.0
    /// What it does once it has stayed hidden a while: its glyph atlases and drawables let go after ``KeptTerminals/drawingKept``.
    let whileHidden = WhileHidden()
    /// Whether it let its glyph atlases and drawables go, hidden past ``KeptTerminals/drawingKept``; shown, it makes them again.
    private(set) var drawingLetGo = false
    /// The cursor is in its shown half of a blink.
    private(set) var cursorOn = true
    /// Whether the cursor may blink at all; a test whose frames are counted turns it off.
    var cursorBlinks = true
    /// Whether Reduce Motion is on: a cursor that follows it does not blink.
    var reduceMotion: @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }
    /// The clock a scroll and a tap are timed on, in seconds.
    var now: @MainActor () -> Double = { CACurrentMediaTime() }
    private var blink: Timer?
    /// Whether a blink is due: the only thing that would wake this view while nothing changes.
    var isBlinking: Bool {
        blink != nil
    }
    /// How many times the blink's timer woke the main thread.
    private(set) var blinkWakeups = 0
    /// When the history last moved under a finger or its momentum.
    private var scrolledAt = -Double.infinity
    /// Which of the program's bells are felt.
    private var bell = BellRule()
    /// How long after the history moved a tap is still the finger stopping it, and opens no link.
    static let settle = 0.3
    /// Half a blink: the system's insertion point blinks a half second each way.
    static let blinkPeriod = Look.Timing.blink
    /// The period in use: a test holds the timer off with a long one and toggles by hand.
    var blinkPeriod = TerminalView.blinkPeriod
    /// How many drawables came back at a size the layer no longer had, and were asked for again.
    private(set) var drawablesThrownForSize = 0
    /// How many frames were drawn in the transaction of a change of the layer's size, and how long the last one waited for its
    /// buffer to be scheduled, in seconds: the main thread's cost of showing a new size at the moment it changes.
    private(set) var transactionFrames = 0
    private(set) var transactionWait = 0.0
    /// A frame was drawn in a transaction since the last refresh.
    private var drewInTransaction = false
    /// Whether a drawable is being asked for.
    var isAwaitingDrawable: Bool {
        fetching
    }

    public init(fonts: TerminalFonts, points: Double = TerminalView.startingPoints) throws(RenderError) {
        fontPoints = points
        renderer = try TerminalRenderer(fonts: fonts, points: points, scale: Double(UITraitCollection.current.displayScale))
        super.init(frame: .zero)
        isOpaque = true
        // Whatever the layer holds is never scaled to a new size: it stays at the top left, and the part not drawn yet is the ground.
        layer.contentsGravity = .topLeft
        backgroundColor = .look { Tint($0.terminal) }
        finger.delegate = self
        finger.showsVerticalScrollIndicator = false
        finger.showsHorizontalScrollIndicator = false
        finger.scrollsToTop = false
        finger.bounces = false
        finger.contentInsetAdjustmentBehavior = .never
        finger.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        finger.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(pressedLong)))
        finger.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch)))
        addSubview(finger)
        addInteraction(menu)
        for (name, selector) in [
            (UIApplication.didEnterBackgroundNotification, #selector(wentBehind)), (UIApplication.didBecomeActiveNotification, #selector(cameBack)),
            (UIApplication.didReceiveMemoryWarningNotification, #selector(memoryIsShort)),
            (UIResponder.keyboardWillChangeFrameNotification, #selector(keyboardMoves(_:))),
        ] {
            NotificationCenter.default.addObserver(self, selector: selector, name: name, object: nil)
        }
        whileHidden.after(KeptTerminals.drawingKept) { [weak self] in self?.letDrawingGo() }
        NotificationCenter.default.addObserver(self, selector: #selector(motionPreferenceChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: TerminalView, _) in view.setNeedsLayout() }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: TerminalView, _) in
            view.recolour(Look.current(view.traitCollection).palette)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TerminalView is made in code")
    }

    override public class var layerClass: AnyClass {
        CAMetalLayer.self
    }

    /// The keys of a layer's change that show it at a size other than the one drawn for: `bounds` and `position`, which a view
    /// animation (a rotation, the keyboard, a split view) eases from the old values, and `contents`, a new frame faded in from the
    /// last. Opacity, transform and the rest of what is applied to this view's layer animate as they are asked to.
    private static let neverEased: Set<String> = ["bounds", "position", "contents"]

    /// The layer shows a new size when it changes, not eased from the old one, even inside a view animation.
    override public func action(for layer: CALayer, forKey event: String) -> (any CAAction)? {
        layer === self.layer && Self.neverEased.contains(event) ? NSNull() : super.action(for: layer, forKey: event)
    }

    private var metalLayer: CAMetalLayer? {
        layer as? CAMetalLayer
    }

    public var metrics: CellMetrics {
        renderer.metrics
    }

    /// The visible text of the last frame drawn.
    public var visibleText: String {
        lastFrame.map { Screen.text(of: $0.rows) } ?? ""
    }

    /// Whether the last frame drawn showed every glyph it holds.
    public var isDrawnInFull: Bool {
        lastFrame != nil && !needsDraw && renderer.lastFrameComplete
    }

    /// The last frame drawn, offscreen at the view's pixel size, every glyph it holds drawn.
    public func snapshot() throws(RenderError) -> RenderedImage? {
        guard let lastFrame else { return nil }
        return try renderer.image(of: lastFrame, overlay: overlay, size: pixelSize)
    }

    /// Which view holds each link's screen listener, by identity.
    private static var listeners: [ObjectIdentifier: ObjectIdentifier] = [:]

    /// Draws `link`'s screen from now on, in the look's colours, and fits its grid to the view, the link before it let go. A
    /// program's clipboard write (OSC 52) reaches the pasteboard, and its bell is a tap of the phone.
    public func attach(_ link: any TerminalLink) {
        detach()
        self.link = link
        let cell = (width: metrics.width, height: metrics.height)
        input.async { try? link.setCellPixels(width: cell.width, height: cell.height) }
        recolour(Look.current(traitCollection).palette)
        grid = nil
        layoutGrid()
        let wake = Wake { [weak self] in self?.drawNowIfIdle() }
        link.onScreenChange { _ in wake.ring() }
        Self.listeners[ObjectIdentifier(link)] = ObjectIdentifier(self)
        let events = link.events
        tasks.append(Task { [weak self] in
            for await event in events {
                self?.handle(event)
            }
        })
        needFrame()
        takeOwedKeys()
    }

    /// Stops drawing the session; the session itself is the caller's.
    public func detach() {
        _ = resignFirstResponder()
        repeats.end()
        (down, repeating, composition, typing) = ([:], nil, Composition(), TouchTyping())
        // A link keeps one listener, which a view that came after this one may already hold (SwiftUI can make the new view before it
        // dismantles the old): only the view that set it takes it away.
        if let link, Self.listeners[ObjectIdentifier(link)] == ObjectIdentifier(self) {
            Self.listeners[ObjectIdentifier(link)] = nil
            link.onScreenChange(nil)
        }
        tasks.forEach { $0.cancel() }
        tasks = []
        link = nil
        lastFrame = nil
        updateBlink()
    }

    /// Draws the screen in `palette` from the next frame on, its content and scrollback kept.
    public func recolour(_ palette: Palette) {
        ink = (palette.selection, palette.idleCursor)
        guard let link else { return }
        input.async { [weak self] in
            try? link.setPalette(palette)
            Task { @MainActor in self?.needFrame() }
        }
    }

    private func handle(_ event: SessionEvent) {
        switch event {
        case let .screen(.clipboardWrite(text)): pasteboard.string = text
        case .screen(.bell): if bell.rings(at: now(), shown: isShown) { Haptic.play(.bell) }
        default: break
        }
        onEvent(event)
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            pacer.stop()
            return shownChanged()
        }
        pacer.start(makeClock(self))
        setNeedsLayout()
        shownChanged()
        takeOwedKeys()
    }

    override public var isHidden: Bool {
        didSet { if isHidden != oldValue { shownChanged() } }
    }

    /// Shown or hidden (out of a window, hidden, or its app behind): a hidden view draws nothing, blinks nothing and, once it has
    /// stayed so a while, lets its drawing go; shown, it draws its screen as it is.
    private func shownChanged() {
        whileHidden.told(hidden: !isShown)
        takeDrawingBack()
        updateBlink()
        if isShown { needFrame() }
    }

    /// Hidden past ``KeptTerminals/drawingKept``: the atlases and the drawables let go (a drawable size set again costs the layer its
    /// drawables), the screen and its scrollback kept, and a frame owed for when it shows.
    func letDrawingGo() {
        guard !isShown, !drawingLetGo else { return }
        drawingLetGo = true
        renderer.releaseAtlases()
        metalLayer?.drawableSize = CGSize(width: 1, height: 1)
        needsDraw = true
    }

    /// Shown again after its drawing was let go: the layer at its size again; the atlases are made by the next frame.
    private func takeDrawingBack() {
        guard drawingLetGo, isShown else { return }
        drawingLetGo = false
        configureLayer(scale: renderer.faces.scale)
    }

    /// The keyboard is about to move, and says where it will end: the grid is fitted to that in the next layout pass. A keyboard
    /// that only gets a little shorter where it stands (its bar of suggested words going, after a word slid or picked) keeps the
    /// height it had: the bar comes and goes with the words typed, and a grid fitted to each would have the program told a new
    /// size, and redraw, with every one. The rows are given back when the keyboard goes or changes by more than a row of keys.
    @objc private func keyboardMoves(_ note: Notification) {
        let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        if let end, let held = keyboardEnd, end.width == held.width, end.maxY == held.maxY, end.minY > held.minY, end.minY - held.minY < KeyRow.height {
            return
        }
        keyboardEnd = end
        setNeedsLayout()
    }

    /// The keyboard's top in this view, at the view's foot when there is no keyboard or it is another's: one up for a text field
    /// elsewhere (a composer in another tab, while this terminal is kept) covers none of this view's cells.
    private var keyboardEndTop: CGFloat {
        guard isFirstResponder, let keyboardEnd, let window else { return bounds.height }
        return convert(keyboardEnd, from: window.screen.coordinateSpace).minY
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        let scale = Double(traitCollection.displayScale)
        if scale != renderer.faces.scale { setFont(points: fontPoints, scale: scale) }
        let resized = configureLayer(scale: scale)
        covered = window == nil ? 0 : max(0, min(bounds.height, bounds.height - keyboardTop(self)))
        rest()
        layoutGrid(sizeChanging: true)
        if resized { drawInTransaction() }
    }

    /// The font at `points`, stepped to the ladder's range: the cell, the grid and every glyph again.
    public func setFontSize(_ points: Double) {
        let size = min(FontLadder.sizes.last ?? points, max(FontLadder.sizes.first ?? points, points))
        guard size != fontPoints else { return }
        setFont(points: size, scale: renderer.faces.scale)
    }

    private func setFont(points: Double, scale: Double) {
        guard (try? renderer.setFont(points: points, scale: scale)) != nil else { return }
        fontPoints = points
        if let link {
            let cell = (width: metrics.width, height: metrics.height)
            input.async { try? link.setCellPixels(width: cell.width, height: cell.height) }
        }
        layoutGrid()
        needFrame()
    }

    /// A pinch steps the font one size of the ladder each time it has grown or shrunk by a seventh, so a hand's whole pinch moves
    /// it through a few sizes, not a jump.
    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed else { return pinched = 1 }
        pinched *= Double(gesture.scale)
        gesture.scale = 1
        guard pinched > 1.14 || pinched < 1 / 1.14 else { return }
        let size = pinched > 1 ? FontLadder.larger(than: fontPoints) : FontLadder.smaller(than: fontPoints)
        pinched = 1
        guard size != fontPoints else { return }
        setFontSize(size)
        Haptic.play(.step)
        onFontSize(size)
    }

    /// The grid that fits the view as it stands, above the keyboard: the rows under it are the terminal's ground, drawn and never
    /// laid out, so the layer keeps its size while the keyboard comes and goes.
    public var fits: GridSize {
        metrics.sessionGrid(fitting: pixels(height: bounds.height - covered))
    }

    private var pixelSize: PixelSize {
        pixels(height: bounds.height)
    }

    private func pixels(height: CGFloat) -> PixelSize {
        let scale = renderer.faces.scale
        return PixelSize(width: max(1, Int((Double(bounds.width) * scale).rounded())), height: max(1, Int((Double(height) * scale).rounded())))
    }

    /// The layer at the view's pixel size and `scale`, changed only where it differs: a drawable size set again, even to the same
    /// value, costs the layer its drawables.
    @discardableResult
    private func configureLayer(scale: Double) -> Bool {
        guard let metalLayer else { return false }
        if metalLayer.device == nil {
            metalLayer.device = renderer.device
            metalLayer.pixelFormat = .bgra8Unorm
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            metalLayer.framebufferOnly = true
        }
        let size = drawingLetGo ? CGSize(width: 1, height: 1) : CGSize(width: pixelSize.width, height: pixelSize.height)
        guard metalLayer.contentsScale != CGFloat(scale) || metalLayer.drawableSize != size else { return false }
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = size
        drawableSizeSets += 1
        needFrame()
        return true
    }

    /// The screen as it is, drawn at the layer's new size and presented in the transaction that changes its bounds, so the display
    /// never shows the layer at a size with a picture made for another: no pixel is ever scaled. The picture is usually of the old
    /// grid, laid at the top left of the new size: the session reflows the screen on the input queue, and the frame or two that
    /// follow show the new grid. It waits on the main thread for its buffer to be scheduled, so it is drawn only when it cannot also
    /// wait for a drawable: no ask for one is under way and no frame is in flight, which leaves the one on the screen the only
    /// drawable out, and the layer hands another at once; otherwise the frame is owed to the next refresh. At most one is drawn
    /// between two refreshes: a live resize (a divider dragged) changes the size on every pass, and a wait on each would hold the
    /// main thread for the whole drag. A drawable of any other size than the layer's is not presented.
    private func drawInTransaction() {
        guard isShown, !fetching, !drewInTransaction, renderer.isIdle, lastFrame != nil, let link, let metalLayer,
              let frame = try? link.screen.frame()
        else { return }
        let size = metalLayer.drawableSize
        let started = CACurrentMediaTime()
        metalLayer.presentsWithTransaction = true
        let outcome = draw(frame, inTransaction: true) { [nextDrawable] in
            guard let drawable = nextDrawable(metalLayer), CGFloat(drawable.texture.width) == size.width, CGFloat(drawable.texture.height) == size.height
            else { return nil }
            return drawable
        }
        metalLayer.presentsWithTransaction = false
        guard case .drawn = outcome else { return needFrame() }
        drewInTransaction = true
        transactionFrames += 1
        transactionWait = CACurrentMediaTime() - started
    }

    /// `frame` drawn with `next`'s drawable, what the view keeps of a frame drawn noted.
    private func draw(_ frame: ScreenFrame, inTransaction: Bool = false, from next: () -> (any CAMetalDrawable)?) -> DrawOutcome {
        let outcome = renderer.draw(frame, overlay: overlay, from: next, presented: { _, _ in }, completed: { _, _ in }, inTransaction: inTransaction)
        if case .drawn = outcome {
            framesDrawn += 1
            lastFrame = frame
            needsDraw = renderer.lastFrameWantsAnother
            updateBlink()
            onDrawn()
        }
        return outcome
    }

    /// The grid that fits the view, given to the session at once when it changed: the screen reflows now, and the session tells
    /// the host once the size has held, and only if it is not the size the host has. While the view's size is changing (a rotation,
    /// the keyboard moving) the session is told even when the grid is not, so its hold counts from the last change of the view: the
    /// program is told one size, at the end.
    private func layoutGrid(sizeChanging: Bool = false) {
        guard let link, bounds.width > 0, bounds.height > 0 else { return }
        let size = fits
        guard size != grid else {
            if sizeChanging { input.async { try? link.resize(size) } }
            return
        }
        grid = size
        gridResizes += 1
        input.async { [weak self] in
            try? link.resize(size)
            Task { @MainActor in self?.needFrame() }
        }
    }

    var overlay: Overlay {
        Overlay(focused: holdsKeys && !inert, cursorOn: cursorOn, marked: composition.marked, selection: ink.selection, idleCursor: ink.idleCursor)
    }

    /// Where the last frame drawn had the cursor, nil when it was out of view.
    var cursor: CellPoint? {
        lastFrame?.cursor.position
    }

    override public var canBecomeFirstResponder: Bool {
        link != nil && !inert
    }

    override public func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        takesKeysOnceAble = false
        focus(true)
        setNeedsLayout()
        return true
    }

    override public func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        repeats.end()
        focus(false)
        setNeedsLayout()
        return true
    }

    /// The program hears where the keys go when it asked to, and the cursor is drawn so.
    private func focus(_ now: Bool) {
        guard now != holdsKeys else { return }
        holdsKeys = now
        onKeys(now)
        if let link { input.async { link.setFocused(now) } }
        needFrame()
        updateBlink(restart: true)
    }

    override public var inputAccessoryView: UIView? {
        row
    }

    /// A tap: a selection lets go; a link opens; else the view takes the keys, and the screen is told.
    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        self.tap(at: tap.location(in: self))
    }

    func tap(at point: CGPoint) {
        guard link?.screen.hasSelection != true else { return deselect() }
        if linkTapAllowed, let url = linkURL(at: point) { return openURL(url) }
        if !holdsKeys { _ = becomeFirstResponder() }
        onTap()
    }

    /// Whether a tap may open a link: not while the history moves under a finger or its momentum, nor just after, when the tap is
    /// the finger stopping it.
    var linkTapAllowed: Bool {
        !finger.isDragging && !finger.isDecelerating && now() - scrolledAt > Self.settle
    }

    /// A long press selects the word under the finger, then every word to where the finger moves; lifted, it leaves the menu with
    /// Copy.
    @objc private func pressedLong(_ press: UILongPressGestureRecognizer) {
        guard let link, let grid = lastFrame?.size else { return }
        let place = press.location(in: self), cell = cell(at: place, in: grid)
        switch press.state {
        case .began:
            anchor = cell
            Haptic.play(.step)
            _ = link.screen.select(.word(at: cell))
        case .changed:
            _ = anchor.map { link.screen.select(.words(from: $0, to: cell)) }
        case .ended:
            anchor = nil
            menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: place))
        default:
            anchor = nil
        }
        needFrame()
    }

    /// The cell under a point of the view.
    func cell(at point: CGPoint, in grid: GridSize) -> CellPoint {
        let scale = metrics.scale
        return metrics.cell(atX: Double(point.x) * scale, y: Double(point.y) * scale, in: grid)
    }

    /// Lets the selection go, and its menu with it.
    func deselect() {
        link?.screen.clearSelection()
        menu.dismissMenu()
        needFrame()
    }

    // MARK: Drawing

    private var isShown: Bool {
        window != nil && !isHidden && inFront()
    }

    /// Something the view shows changed: draw at the next refresh.
    func needFrame() {
        needsDraw = true
        guard isShown else { return }
        pacer.resume()
    }

    @objc private func wentBehind() {
        pacer.pause()
        shownChanged()
    }

    @objc private func cameBack() {
        shownChanged()
        needFrame()
    }

    @objc private func motionPreferenceChanged() {
        updateBlink()
    }

    /// The system is short of memory: the glyph atlases are let go and made again from what the screen shows next.
    @objc private func memoryIsShort() {
        renderer.releaseAtlases()
        needFrame()
    }

    /// Output reached the screen. A paused link means the view is idle, the typing-echo case: the screen is read now and drawn if
    /// it changed, and only a frame drawn resumes the link, so a key that changed nothing leaves the view idle and its echo is
    /// drawn the moment it arrives, meeting the next display refresh rather than the one after.
    func drawNowIfIdle() {
        guard pacer.isIdle, isShown, refresh() else { return }
        pacer.resume()
    }

    /// Asks for the layer's next drawable on a thread of its own, at the moment a frame needs one (acquire it as late as
    /// possible), unless an ask is under way.
    private func fetchDrawable() {
        guard !fetching, let metalLayer else { return }
        fetching = true
        let fetch = DrawableFetch(view: self, layer: metalLayer, next: nextDrawable)
        fetcher.run {
            fetch.drawable = fetch.next(fetch.layer)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { fetch.view?.arrived(fetch.drawable) }
            }
        }
    }

    /// A drawable of the layer's size draws the owed frame now, reading the screen as it is, and is let go if that frame does not
    /// use it; none, or one of a size the layer no longer has, asks again while the frame is still owed and the view shown.
    /// Told each time a drawable asked for has been dealt with, its frame drawn or not: what a test awaits instead of a clock.
    var onArrival: (@MainActor () -> Void)?

    private func arrived(_ drawable: (any CAMetalDrawable)?) {
        defer { onArrival?() }
        fetching = false
        guard let drawable, let metalLayer,
              drawable.texture.width == Int(metalLayer.drawableSize.width), drawable.texture.height == Int(metalLayer.drawableSize.height)
        else {
            if drawable != nil { drawablesThrownForSize += 1 }
            if owed, isShown { fetchDrawable() }
            return
        }
        owed = false
        fetched = drawable
        defer { fetched = nil }
        if isShown, refresh() { pacer.resume() }
    }

    /// One display refresh: with no drawable just brought, ask for one and draw on its arrival; else read the screen and draw when
    /// it or the view changed, or pause until something does. True when the link is wanted for the next refresh: a frame was
    /// drawn that wants another, or every buffer was still in flight, or the frame could not be encoded (tried again then).
    @discardableResult
    func refresh() -> Bool {
        drewInTransaction = false
        guard let link, isShown, metalLayer != nil else {
            needsDraw = true
            pacer.pause()
            return false
        }
        guard fetched != nil else {
            owed = true
            pacer.pause()
            fetchDrawable()
            return false
        }
        guard let frame = try? link.screen.frame() else {
            pacer.pause()
            return false
        }
        let screenChanged = frame.isChanged(since: lastFrame)
        guard needsDraw || screenChanged else {
            pacer.pause()
            return false
        }
        switch draw(frame, from: { defer { self.fetched = nil }; return self.fetched }) {
        case .drawn:
            return screenChanged || needsDraw
        case .busy, .unavailable:
            renderer.invalidate()
            needsDraw = true
            return true
        }
    }

    // MARK: The cursor's blink

    /// The cursor blinks while the screen says it does (DECSCUSR, mode 12), the view holds the keys and shows, Reduce Motion is
    /// off, and no text is composed: never in a hidden or unfocused view.
    private var shouldBlink: Bool {
        guard cursorBlinks, holdsKeys, !inert, isShown, composition.marked.isEmpty, !reduceMotion(),
              let cursor = lastFrame?.cursor, cursor.blinking, cursor.visible, cursor.position != nil
        else { return false }
        return true
    }

    /// Starts or stops the blink as ``shouldBlink`` says; stopped, the cursor shows. `restart` shows it for a whole period, as a
    /// key typed does, so it never blinks while keys come.
    func updateBlink(restart: Bool = false) {
        guard shouldBlink else {
            blink?.invalidate()
            blink = nil
            showCursor()
            return
        }
        guard restart || blink == nil else { return }
        showCursor()
        scheduleBlink()
    }

    private func showCursor() {
        guard !cursorOn else { return }
        cursorOn = true
        needFrame()
    }

    private func scheduleBlink() {
        blink?.invalidate()
        let timer = Timer(timeInterval: blinkPeriod, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.blinked() }
        }
        timer.tolerance = blinkPeriod / 10
        RunLoop.main.add(timer, forMode: .common)
        blink = timer
    }

    /// Half a blink: the cursor shown or hidden, one frame drawn with no row laid out again. An idle view draws it at once, as a
    /// typed key's echo is, so the display link is not woken for a blink.
    func blinked() {
        blinkWakeups += 1
        blink = nil
        guard shouldBlink else { return updateBlink() }
        cursorOn.toggle()
        needsDraw = true
        drawNowIfIdle()
        scheduleBlink()
    }

    // MARK: Scrolling

    /// The finger's scroll view over the whole view, resting in the middle of its reach.
    private func rest() {
        resting = true
        defer { resting = false }
        finger.frame = bounds
        finger.contentSize = CGSize(width: bounds.width, height: bounds.height + 2 * Self.reach)
        finger.contentOffset.y = Self.reach
        rested = Self.reach
    }

    /// The finger, or the momentum it left, moved: the screen scrolls by the whole lines gathered, as the Mac's wheel does. The
    /// screen decides what a scroll is: the history, a wheel for a program that tracks the mouse, or arrow keys for a full-screen
    /// one that asked for them.
    public func scrollViewDidScroll(_ scroll: UIScrollView) {
        guard !resting, let link else { return }
        scrolledAt = now()
        let moved = Double(scroll.contentOffset.y) - rested
        rested = Double(scroll.contentOffset.y)
        let scale = renderer.faces.scale
        let lines = gatherer.lines(deltaY: -moved, precise: true, lineHeight: Double(metrics.height) / scale)
        guard lines != 0 else { return }
        let touch = scroll.panGestureRecognizer.location(in: self)
        let place = (x: Double(touch.x) * scale - Double(metrics.padding.width), y: Double(touch.y) * scale - Double(metrics.padding.height))
        input.async { [weak self] in
            link.scroll(lines: lines, x: place.x, y: place.y)
            Task { @MainActor in self?.needFrame() }
        }
    }

    public func scrollViewDidEndDecelerating(_: UIScrollView) {
        rest()
    }

    public func scrollViewDidEndDragging(_: UIScrollView, willDecelerate: Bool) {
        if !willDecelerate { rest() }
    }
}

/// One hop to the main thread for any number of screen changes until it lands: a flood of output queues one wake, not one for every
/// chunk read.
private final class Wake: Sendable {
    private let pending = Mutex(false)
    private let land: @MainActor @Sendable () -> Void

    init(_ land: @escaping @MainActor @Sendable () -> Void) {
        self.land = land
    }

    func ring() {
        let first = pending.withLock { pending in
            defer { pending = true }
            return !pending
        }
        guard first else { return }
        DispatchQueue.main.async { [self] in
            pending.withLock { $0 = false }
            MainActor.assumeIsolated { land() }
        }
    }
}

/// One ask for a drawable, carried to the fetching thread and its answer back to the main thread. Apple's pages say `nextDrawable()`
/// may block until a drawable is free, and that it returns nil after one second; so it is not called on the main thread. Unchecked:
/// the ask is touched by one thread at a time, the main thread, that thread, then the main thread.
private final class DrawableFetch: @unchecked Sendable {
    weak var view: TerminalView?
    let layer: CAMetalLayer
    let next: @Sendable (CAMetalLayer) -> (any CAMetalDrawable)?
    var drawable: (any CAMetalDrawable)?

    init(view: TerminalView, layer: CAMetalLayer, next: @escaping @Sendable (CAMetalLayer) -> (any CAMetalDrawable)?) {
        self.view = view
        self.layer = layer
        self.next = next
    }
}
