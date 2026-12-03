import QuartzCore
import SailRenderer
import SailSurface
import SailTerminal
import SailVT
import Synchronization
import UIKit

/// A terminal session's screen on the phone: to `CAMetalLayer` and `CADisplayLink` what the Mac's
/// `TerminalView` is to its layer and its display link, over the same renderer, pacer and link.
/// It draws the screen libghostty-vt keeps, fits the grid to its bounds and tells the session,
/// and scrolls the history under a finger. It draws only while it is in a window of an app in
/// front: iOS ends an app that works its GPU in the background. What reached the screen while the
/// app was behind is drawn when the app is active again, which is when iOS says it is in front:
/// when it is only about to come forward it is still behind. Tapped, it tells its screen, which
/// gives it the keys: then the phone's keyboard types into it under a row of the keys a terminal
/// needs, a keyboard with keys types into it with that row alone at the foot, and its cursor is
/// drawn as where the keys go. A long press selects a word, and the words the finger then moves
/// over; Copy is in the menu it leaves, and a tap lets the selection go.
@MainActor
public final class TerminalView: UIView, UIScrollViewDelegate {
    /// How far the finger's scroll view runs each way from where it rests, in points: further than
    /// any flick carries it before it rests again.
    static let reach = 1_000_000.0

    /// What the session tells its app, on the main thread, in order.
    public var onEvent: @MainActor (SessionEvent) -> Void = { _ in }
    /// How many frames reached the display.
    public private(set) var framesDrawn = 0
    /// The grid last given to the session.
    public private(set) var grid: GridSize?
    /// The finger's scroll: nothing of its own to show, the system's drag and momentum to read.
    public let finger = UIScrollView()
    /// The view was tapped with nothing selected: its screen decides whether it takes the keys.
    public var onTap: @MainActor () -> Void = {}
    /// Asks the person whether to paste text that could run in a program that did not ask for
    /// pastes; the answer is given once. Refused unless the screen asks.
    public var confirmPaste: @MainActor (PasteQuestion, _ answer: @escaping @MainActor (Bool) -> Void) -> Void = { _, answer in answer(false) }
    /// The pasteboard Copy writes and Paste reads: the general one, unless a test gives another.
    public var pasteboard = UIPasteboard.general
    /// The row over the phone's keyboard; with a keyboard with keys, all of it that shows.
    public var row: KeyRow? {
        didSet {
            row?.onKey = { [weak self] in self?.pressed($0) }
            row?.onRelease = { [weak self] in self?.released($0) }
            row?.onPaste = { [weak self] in self?.paste(nil) }
            row?.onHide = { [weak self] in _ = self?.resignFirstResponder() }
        }
    }

    /// Takes no keys any more (its session ended): the keyboard goes, and the cursor is drawn as
    /// without them.
    public var inert = false {
        didSet {
            guard inert != oldValue else { return }
            if inert { _ = resignFirstResponder() }
            needFrame()
        }
    }

    /// Whether the keys go here: the view is the first responder.
    public private(set) var holdsKeys = false
    /// The keys came here, or left.
    public var onKeys: @MainActor (Bool) -> Void = { _ in }

    let renderer: TerminalRenderer
    let pacer = FramePacer()
    var makeClock: @MainActor (TerminalView) -> any FrameClock = { view in
        DisplayLinkClock(make: CADisplayLink.init(target:selector:)) { [weak view] _ in view?.refresh() }
    }
    /// Whether the app is in front: nothing is drawn while it is not.
    var inFront: @MainActor () -> Bool = { UIApplication.shared.applicationState != .background }

    private let points: Double
    let input = DispatchQueue(label: "sh.standardapplied.sail.terminal.input", qos: .userInteractive)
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
    private var lastFrame: ScreenFrame?
    private var needsDraw = true
    private var tasks: [Task<Void, Never>] = []
    private var ink: (selection: SelectionInk?, idleCursor: RGB?) = (nil, nil)
    private var gatherer = ScrollGatherer()
    private var rested = TerminalView.reach
    private var resting = false

    public init(fonts: TerminalFonts, points: Double = FontLadder.touch) throws(RenderError) {
        self.points = points
        renderer = try TerminalRenderer(fonts: fonts, points: points, scale: Double(UITraitCollection.current.displayScale))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isOpaque = true
        backgroundColor = .ground { $0.palette.background }
        finger.delegate = self
        finger.showsVerticalScrollIndicator = false
        finger.showsHorizontalScrollIndicator = false
        finger.scrollsToTop = false
        finger.bounces = false
        finger.contentInsetAdjustmentBehavior = .never
        finger.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        finger.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(pressedLong)))
        addSubview(finger)
        addInteraction(menu)
        for (name, selector) in [
            (UIApplication.didEnterBackgroundNotification, #selector(wentBehind)), (UIApplication.didBecomeActiveNotification, #selector(cameBack)),
            (UIApplication.didReceiveMemoryWarningNotification, #selector(memoryIsShort)),
        ] {
            NotificationCenter.default.addObserver(self, selector: selector, name: name, object: nil)
        }
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: TerminalView, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TerminalView is made in code")
    }

    override public class var layerClass: AnyClass {
        CAMetalLayer.self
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

    /// Draws `link`'s screen from now on and fits its grid to the view, the link before it let go.
    public func attach(_ link: any TerminalLink) {
        detach()
        self.link = link
        let cell = (width: metrics.width, height: metrics.height)
        input.async { try? link.setCellPixels(width: cell.width, height: cell.height) }
        grid = nil
        layoutGrid()
        let wake = Wake { [weak self] in self?.needFrame() }
        link.onScreenChange { _ in wake.ring() }
        let events = link.events
        tasks.append(Task { [weak self] in
            for await event in events {
                self?.onEvent(event)
            }
        })
        needFrame()
    }

    /// Stops drawing the session; the session itself is the caller's.
    public func detach() {
        _ = resignFirstResponder()
        repeats.end()
        (down, repeating, composition, typing) = ([:], nil, Composition(), TouchTyping())
        link?.onScreenChange(nil)
        tasks.forEach { $0.cancel() }
        tasks = []
        link = nil
        lastFrame = nil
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

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return pacer.stop() }
        pacer.start(makeClock(self))
        setNeedsLayout()
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        let scale = Double(traitCollection.displayScale)
        if scale != renderer.faces.scale, (try? renderer.setFont(points: points, scale: scale)) != nil, let link {
            let cell = (width: metrics.width, height: metrics.height)
            input.async { try? link.setCellPixels(width: cell.width, height: cell.height) }
        }
        configureLayer(scale: scale)
        rest()
        layoutGrid(sizeChanging: true)
    }

    /// The grid that fits the view as it stands.
    public var fits: GridSize {
        metrics.sessionGrid(fitting: pixelSize)
    }

    private var pixelSize: PixelSize {
        let scale = renderer.faces.scale
        return PixelSize(width: max(1, Int((Double(bounds.width) * scale).rounded())), height: max(1, Int((Double(bounds.height) * scale).rounded())))
    }

    /// The layer at the view's pixel size and `scale`, changed only where it differs: a drawable
    /// size set again, even to the same value, costs the layer its drawables.
    private func configureLayer(scale: Double) {
        guard let metalLayer else { return }
        if metalLayer.device == nil {
            metalLayer.device = renderer.device
            metalLayer.pixelFormat = .bgra8Unorm
            metalLayer.framebufferOnly = true
        }
        let size = CGSize(width: pixelSize.width, height: pixelSize.height)
        guard metalLayer.contentsScale != CGFloat(scale) || metalLayer.drawableSize != size else { return }
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = size
        needFrame()
    }

    /// The grid that fits the view, given to the session at once when it changed: the screen
    /// reflows now, and the session tells the host once the size has held. While the view's size
    /// is changing (a rotation, the bars moving) the session is told even when the grid is not, so
    /// its hold counts from the last change of the view: the program is told one size, at the end.
    private func layoutGrid(sizeChanging: Bool = false) {
        guard let link, bounds.width > 0, bounds.height > 0 else { return }
        let size = fits
        guard size != grid else {
            if sizeChanging { input.async { try? link.resize(size) } }
            return
        }
        grid = size
        input.async { [weak self] in
            try? link.resize(size)
            Task { @MainActor in self?.needFrame() }
        }
    }

    private var overlay: Overlay {
        Overlay(focused: holdsKeys && !inert, marked: composition.marked, selection: ink.selection, idleCursor: ink.idleCursor)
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
        focus(true)
        return true
    }

    override public func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        repeats.end()
        focus(false)
        return true
    }

    /// The program hears where the keys go when it asked to, and the cursor is drawn so.
    private func focus(_ now: Bool) {
        guard now != holdsKeys else { return }
        holdsKeys = now
        onKeys(now)
        if let link { input.async { link.setFocused(now) } }
        needFrame()
    }

    override public var inputAccessoryView: UIView? {
        row
    }

    @objc private func tapped() {
        guard link?.screen.hasSelection != true else { return deselect() }
        onTap()
    }

    /// A long press selects the word under the finger, then every word to where the finger moves;
    /// lifted, it leaves the menu with Copy.
    @objc private func pressedLong(_ press: UILongPressGestureRecognizer) {
        guard let link, let grid = lastFrame?.size else { return }
        let place = press.location(in: self), scale = metrics.scale
        let cell = metrics.cell(atX: Double(place.x) * scale, y: Double(place.y) * scale, in: grid)
        switch press.state {
        case .began:
            anchor = cell
            UISelectionFeedbackGenerator().selectionChanged()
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

    /// Lets the selection go, and its menu with it.
    func deselect() {
        link?.screen.clearSelection()
        menu.dismissMenu()
        needFrame()
    }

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
    }

    @objc private func cameBack() {
        needFrame()
    }

    /// The system is short of memory: the glyph atlases are let go and made again from what the
    /// screen shows next.
    @objc private func memoryIsShort() {
        guard (try? renderer.setFont(points: points, scale: renderer.faces.scale)) != nil else { return }
        needFrame()
    }

    /// One display refresh: read the screen and draw when it or the view changed, else pause until
    /// something does. A frame that could not be drawn (every buffer in flight, no drawable) is
    /// tried again at the next refresh, every row laid out again, since the screen's own account
    /// of what changed was spent on it.
    func refresh() {
        guard let link, isShown, let metalLayer, let frame = try? link.screen.frame() else {
            needsDraw = true
            return pacer.pause()
        }
        let screenChanged = frame.isChanged(since: lastFrame)
        guard needsDraw || screenChanged else { return pacer.pause() }
        switch renderer.draw(frame, overlay: overlay, from: { metalLayer.nextDrawable() }, presented: { _, _ in }, completed: { _, _ in }) {
        case .drawn:
            framesDrawn += 1
            lastFrame = frame
            needsDraw = renderer.lastFrameWantsAnother
        case .busy, .unavailable:
            renderer.invalidate()
            needsDraw = true
        }
    }

    /// The finger's scroll view over the whole view, resting in the middle of its reach.
    private func rest() {
        resting = true
        defer { resting = false }
        finger.frame = bounds
        finger.contentSize = CGSize(width: bounds.width, height: bounds.height + 2 * Self.reach)
        finger.contentOffset.y = Self.reach
        rested = Self.reach
    }

    /// The finger, or the momentum it left, moved: the screen scrolls by the whole lines gathered,
    /// as the Mac's wheel does. The screen decides what a scroll is: the history, a wheel for a
    /// program that tracks the mouse, or arrow keys for a full-screen one that asked for them.
    public func scrollViewDidScroll(_ scroll: UIScrollView) {
        guard !resting, let link else { return }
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

/// One hop to the main thread for any number of screen changes until it lands: a flood of output
/// queues one wake, not one for every chunk read.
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
