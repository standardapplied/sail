import AppKit
import SailLook

/// A bar standing in for text not yet listed (``SkeletonMeasure``): `well-2` in a mark's corners, shown only after
/// ``Look/Timing/skeletonDelay`` so a fast answer never flashes one, fading in over ``Look/Timing/fade``, linear, then pulsing
/// every ``Look/Timing/pulse`` on the breathe curve, `row` staggers after the first row's, while it can be seen
/// (``LoopWatch``); held still while motion is reduced. A region of them says what a slow wait waits on with a
/// ``SlowLine`` under them, and gives way to its content by ``Motion/arrive(_:after:shown:)``, as ``Kit/Loader`` does.
@MainActor
public final class Skeleton: NSView {
    public var look: Look {
        didSet { needsDisplay = true }
    }

    /// Which row of its skeleton it stands in: its pulse begins ``SkeletonMeasure/delay(_:)`` after the first row's.
    public var row = 0
    private let size: NSSize
    private let clock = WaitClock()
    private(set) lazy var watch = LoopWatch { [weak self] in self?.keepPulsing() }

    public init(width: Double, height: Double = 10, look: Look) {
        size = NSSize(width: width, height: height)
        self.look = look
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        alphaValue = 0
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var intrinsicContentSize: NSSize {
        size
    }

    /// Whether it showed: its wait ran past ``Look/Timing/skeletonDelay``, so its content fades in where it stood.
    public var shown: Bool {
        alphaValue == 1
    }

    override public func draw(_: NSRect) {
        NSColor(look.fillWellStrong).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.mark, yRadius: Look.Corner.mark).fill()
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch.watch(window)
        guard window != nil else { return clock.stop() }
        clock.start { [weak self] in self?.stand($0) }
    }

    override public func viewDidHide() {
        super.viewDidHide()
        keepPulsing()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        keepPulsing()
    }

    /// Its wait reached `stage`: nothing drawn while quiet, then the bar, fading in the once.
    package func stand(_ stage: LoadingStage) {
        guard (stage != .quiet) != shown else { return }
        alphaValue = stage == .quiet ? 0 : 1
        if shown, let layer { Motion.play(Leg(duration: Look.Timing.fade, fade: Leg.Fade(from: 0, to: 1, curve: .linear)), on: layer) }
        keepPulsing(after: shown ? Look.Timing.fade : 0)
    }

    /// It pulses while it shows and can be seen, from `after` seconds on (its fade in).
    private func keepPulsing(after: Double = 0) {
        Motion.pulse(layer, shown && watch.shows(self), begin: after + SkeletonMeasure.delay(row))
    }
}

/// The one line a slow wait adds under an AppKit skeleton (DESIGN-SYSTEM.md section 3.6, Loading, rule 4): what it waits on in
/// `small` `ink-3`, drawn from ``Look/Timing/slowSaid`` after it came to its window, fading in over ``Look/Timing/fade``, linear,
/// and said to VoiceOver once; its room (``SkeletonMeasure/slowLine``) kept from the start, so nothing under it moves.
@MainActor
public final class SlowLine: NSView {
    public var look: Look {
        didSet { needsDisplay = true }
    }

    public let waitsOn: String
    private let clock = WaitClock()

    public init(_ waitsOn: String, look: Look) {
        self.waitsOn = waitsOn
        self.look = look
        super.init(frame: .zero)
        wantsLayer = true
        alphaValue = 0
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    private var words: NSAttributedString {
        Draw.text(waitsOn, .interface(.small), look.textTertiary)
    }

    override public var intrinsicContentSize: NSSize {
        NSSize(width: Double(ceil(words.size().width)), height: SkeletonMeasure.slowLine)
    }

    /// Whether it says its line now.
    public var said: Bool {
        alphaValue == 1
    }

    override public func draw(_: NSRect) {
        let words = words
        words.draw(at: NSPoint(x: 0, y: (Double(bounds.height) - Double(words.size().height)) / 2))
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return clock.stop() }
        clock.start { [weak self] in self?.stand($0) }
    }

    /// Its wait reached `stage`: its line from `slow` on, said the once.
    package func stand(_ stage: LoadingStage) {
        guard (stage == .slow) != said else { return }
        alphaValue = stage == .slow ? 1 : 0
        guard said, let layer else { return }
        Motion.play(Leg(duration: Look.Timing.fade, fade: Leg.Fade(from: 0, to: 1, curve: .linear)), on: layer)
        WaitClock.announce(waitsOn)
    }
}

/// A wait's stages on the clock from when it starts (``Loading``): quiet at once, the skeleton or the mark from
/// ``Look/Timing/skeletonDelay``, the slow line from ``Look/Timing/slowSaid``; stopped, or started again, it says no more of the
/// wait before.
@MainActor
package final class WaitClock {
    private var wait = 0

    package init() {}

    package func start(_ stand: @escaping @MainActor (LoadingStage) -> Void) {
        wait += 1
        let mine = wait
        stand(.quiet)
        for stage in [LoadingStage.skeleton, .slow] {
            let after = stage == .skeleton ? Look.Timing.skeletonDelay : Look.Timing.slowSaid
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.wait == mine else { return }
                    stand(stage)
                }
            }
        }
    }

    package func stop() {
        wait += 1
    }

    /// VoiceOver told what a slow wait waits on.
    package static func announce(_ waitsOn: String) {
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: waitsOn, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
        )
    }
}

public extension Motion {
    /// `content` taking its loader's place (DESIGN-SYSTEM.md section 3.6, Loading, rule 5; ``Loading/arrival(loaderShown:)``):
    /// where the loader `shown`, the content fades in over `fast` on the mechanical curve as `loader` fades out over `fast`,
    /// linear, in the same place, and is taken away at its fade's end; where it never showed, the loader goes and the content
    /// stands at once.
    static func arrive(_ content: NSView, after loader: NSView?, shown: Bool) {
        guard let seconds = Loading.arrival(loaderShown: shown) else {
            loader?.removeFromSuperview()
            return
        }
        content.wantsLayer = true
        if let layer = content.layer { play(Leg(duration: seconds, fade: Leg.Fade(from: 0, to: 1, curve: .mechanical)), on: layer) }
        guard let loader, let leaving = loader.layer else { return }
        play(Leg(duration: seconds, fade: Leg.Fade(from: 1, to: 0, curve: .linear)), on: leaving, holding: true) { [weak loader] in
            loader?.removeFromSuperview()
            loader?.layer.map(settle)
        }
    }
}
