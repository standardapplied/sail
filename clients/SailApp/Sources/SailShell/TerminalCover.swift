import AppKit
import SailControls
import SailLook
import SailRenderer
import SailSurface
import SailTerminalView
import SailVT

/// The terminal's ground over its screen until the screen first shows (``FirstShow``), and the loader drawn in it: the terminal's
/// own font at its size, in its idle cursor's ink, on its grid where its first lines will be, the dots typed by a block cursor
/// (``TypedDots``). Drawn, never hit, so a click or a key reaches the terminal under it, a fade included. Its loops run only while
/// it is seen in a window on screen and motion is not reduced; they stop as it lifts.
@MainActor
final class TerminalCover: NSView {
    private let first = NSView(), second = LoaderGlyph(), words = LoaderGlyph(), cursor = LoaderGlyph()
    private let dots = (0 ..< TypedDots.count).map { _ in LoaderGlyph() }
    private let motion: Motion
    private(set) var loader = AttachLoader(to: nil)
    /// Whether its lines are put away while its card says the connection failed or is tried again: the ground alone stays.
    private(set) var hushed = false
    /// How many shows it began: a fade's end of an earlier one does nothing.
    private var shows = 0
    /// What it draws with, given by its pane: the terminal's font, its cell, and its palette.
    var drawing: (fonts: TerminalFonts, points: Double, metrics: CellMetrics, palette: Palette)? {
        didSet { paint() }
    }

    init(motion: Motion = .shared) {
        self.motion = motion
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        for view in [first, second] {
            view.wantsLayer = true
            view.alphaValue = 0
            addSubview(view)
        }
        for view in [words] + dots + [cursor] {
            first.addSubview(view)
        }
        TypedDots.watch(self, #selector(retype))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// Whether it covers the screen: from a first attach until the screen shows, when it begins to lift.
    var covers: Bool {
        !isHidden && loader.stage != .gone
    }

    /// A first attach to `place` begun: the ground alone over the screen.
    func cover(_ place: String?) {
        shows += 1
        loader = AttachLoader(to: place)
        hushed = false
        for view in [self, first, second] {
            view.layer?.removeAllAnimations()
        }
        first.alphaValue = 0
        second.alphaValue = 0
        alphaValue = 1
        isHidden = false
        paint()
        retype()
    }

    /// It goes on from `earlier`, a loader that stood in this terminal's place until now (its ticket's wait, ``TerminalWait``):
    /// the lines that one said stand at once, with no second quiet and no second fade in, so a wait said once is not unsaid.
    func carry(on earlier: AttachLoader) {
        guard covers, !hushed else { return }
        while loader.stage < earlier.stage, loader.stage < .slow {
            loader.waited()
        }
        first.alphaValue = loader.stage >= .connecting ? 1 : 0
        second.alphaValue = loader.stage == .slow ? 1 : 0
        retype()
    }

    /// A wait it asked for ended with the screen still covered: the next line fades in, over ``Look/Timing/fade``, linear.
    func waited() {
        guard covers, !hushed else { return }
        loader.waited()
        let line = loader.stage == .connecting ? first : second
        retype()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Look.Timing.fade
            context.timingFunction = Motion.linear
            line.animator().alphaValue = 1
        }
    }

    /// The screen shows: the cover lifts at once while it said nothing, else fades over ``Look/Timing/fade``, linear, the screen
    /// under it already final.
    func lift() {
        guard covers else { return }
        let show = shows
        switch loader.reveal() {
        case .atOnce:
            isHidden = true
            retype()
        case let .fade(seconds):
            NSAnimationContext.runAnimationGroup { context in
                context.duration = seconds
                context.timingFunction = Motion.linear
                animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, show == self.shows else { return }
                    self.isHidden = true
                    self.retype()
                }
            }
        }
    }

    /// The card over it says the connection is tried again or failed: its lines go, the ground stays, until the screen shows.
    func hush() {
        guard covers, !hushed else { return }
        hushed = true
        first.alphaValue = 0
        second.alphaValue = 0
        retype()
    }

    /// Whether its cursor breathes and its dots type now.
    var typing: Bool {
        cursor.layer.map(TypedDots.running) == true
    }

    @objc private func retype() {
        let on = !hushed && (loader.stage == .connecting || loader.stage == .slow)
        TypedDots.run(dots.compactMap(\.layer), cursor: cursor.layer, cell: cell, on: on && !isHidden && TypedDots.mayRun(in: self, motion: motion))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        retype()
    }

    override func viewDidHide() {
        super.viewDidHide()
        retype()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        retype()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        paint()
    }

    /// A cell's width in points.
    private var cell: Double {
        drawing.map { Double($0.metrics.width) / $0.metrics.scale } ?? 0
    }

    /// Its ground, and its lines drawn again in the terminal's font and ink at the cell it has now, each glyph in its cell.
    func paint() {
        guard let drawing else { return }
        let palette = drawing.palette, metrics = drawing.metrics, scale = metrics.scale
        layer?.backgroundColor = NSColor(palette.background).cgColor
        guard !isHidden, let faces = try? drawing.fonts.faces(points: drawing.points, scale: scale) else { return }
        let ink = NSColor(palette.idleCursor ?? palette.foreground).cgColor, font = faces.font(.regular)
        let cell = Double(metrics.width) / scale, row = Double(metrics.height) / scale
        let left = Double(metrics.padding.width) / scale, top = Double(metrics.padding.height) / scale
        func draw(_ text: String) -> CGImage? {
            GlyphImage.draw(text, font: font, ink: ink, width: metrics.width * max(text.count, 1), height: metrics.height, baseline: Double(metrics.baseline), cell: Double(metrics.width))
        }
        let typed = loader.connecting.count
        first.frame = NSRect(x: left, y: top, width: Double(typed + TypedDots.count + 1) * cell, height: row)
        second.frame = NSRect(x: left, y: top + row, width: Double(loader.waiting.count) * cell, height: row)
        words.frame = NSRect(x: 0, y: 0, width: Double(typed) * cell, height: row)
        words.image = draw(loader.connecting)
        second.image = draw(loader.waiting)
        let dot = draw(".")
        for (index, view) in dots.enumerated() {
            view.frame = NSRect(x: Double(typed + index) * cell, y: 0, width: cell, height: row)
            view.image = dot
        }
        cursor.frame = NSRect(x: Double(typed + TypedDots.count) * cell, y: 0, width: cell, height: row)
        cursor.image = Self.block(ink, width: metrics.width, height: metrics.height)
        retype()
    }

    /// A block cursor filling its cell, as the terminal draws its own.
    private static func block(_ ink: CGColor, width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.setFillColor(ink)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// A terminal's loader in the terminal's place before the terminal is made, while its ticket is asked (DESIGN-SYSTEM.md section
/// 3.3, first attach; section 3.6, "Every wait": a terminal, a template's terminal): the terminal's ground, nothing more for
/// ``Look/Timing/skeletonDelay``, then `connecting to <place>` with its typed dots, and from ``Look/Timing/slowSaid`` what it
/// waits on, drawn by the same ``TerminalCover`` in the terminal's font at its standard size. The pane that takes its place
/// goes on from what it said (``TerminalPane/carryCover(on:)``). Drawn, never hit; VoiceOver hears what it connects to.
@MainActor
final class TerminalWait: NSView {
    let cover = TerminalCover()
    private let fonts: TerminalFonts
    private var waits: Task<Void, Never>?
    var look: Look {
        didSet { paint() }
    }

    /// `wait`: how its stages wait, a test's clock.
    init(to place: String, fonts: TerminalFonts, look: Look, wait: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.fonts = fonts
        self.look = look
        super.init(frame: .zero)
        addSubview(cover)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(AttachLoader(to: place).connecting)
        paint()
        cover.cover(place)
        waits = Task { [weak self] in
            while let seconds = self?.cover.loader.nextWait {
                await wait(.seconds(seconds))
                guard let self, !Task.isCancelled, cover.covers else { return }
                cover.waited()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    isolated deinit {
        waits?.cancel()
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// The lines it says now.
    var lines: [String] {
        cover.loader.lines
    }

    /// The cover drawn in the terminal's font at its standard size, at the scale of the window it stands in.
    private func paint() {
        let scale = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        guard let faces = try? fonts.faces(points: FontLadder.standard, scale: scale) else { return }
        cover.drawing = (fonts, FontLadder.standard, faces.metrics, look.palette)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        paint()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        paint()
    }

    override func layout() {
        super.layout()
        if cover.frame != bounds { cover.frame = bounds }
    }

    /// Taken out of its place: its wait ends with it.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { waits?.cancel() }
    }
}

/// A wash of a terminal's own ground over its screen, one solid layer at its tint's strength, so the text under it stays crisp and
/// every colour steps evenly toward the ground; fading in and out over ``Look/Timing/fade``, linear, or at once out of sight. A
/// pane holds two, apart in meaning: its lost wash (reconnecting, ``Look/reconnectDim``), never hit; and its split wash (a split
/// without the focus, ``Look/splitWash``), given its `terminal`, on which a click gives that terminal the keys and goes no further,
/// so the first click on a split only focuses it, a right-click focuses it and opens its menu, and the wheel scrolls it. Where both
/// wash, they lie one on the other. Hidden while it does not wash, so nothing of it is hit then.
@MainActor
final class GroundWash: NSView {
    /// The terminal a click on it focuses; nil: it is never hit.
    weak var terminal: TerminalView?
    /// Whether it washes now, or fades in to.
    private(set) var washing = false
    /// Each fade's own number: a fade out hides it only where no fade in came after.
    private var fades = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        alphaValue = 0
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    /// Its colour: the terminal's ground at its strength.
    func paint(_ tint: Tint) {
        layer?.backgroundColor = NSColor(tint).cgColor
    }

    /// Washing or not, fading over ``Look/Timing/fade`` where `fading`, else at once (its pane out of sight).
    func show(_ shows: Bool, fading: Bool) {
        washing = shows
        fades += 1
        let fade = fades
        guard fading else {
            alphaValue = shows ? 1 : 0
            isHidden = !shows
            return
        }
        if shows { isHidden = false }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Look.Timing.fade
            context.timingFunction = Motion.linear
            animator().alphaValue = shows ? 1 : 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, fade == self.fades, !shows else { return }
                self.isHidden = true
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        terminal == nil ? nil : super.hitTest(point)
    }

    override func mouseDown(with _: NSEvent) {
        guard let terminal else { return }
        window?.makeFirstResponder(terminal)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        terminal?.menu(for: event)
    }

    override func scrollWheel(with event: NSEvent) {
        terminal?.scrollWheel(with: event)
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }
}
