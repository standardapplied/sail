import AppKit
import SailLook

/// A bar standing in for text not yet listed (``SkeletonMeasure``): `well-2` in a mark's corners, shown only after
/// ``Look/Timing/skeletonDelay`` so a fast answer never flashes one, then pulsing every ``Look/Timing/pulse`` on the breathe
/// curve, `row` staggers after the first row's, while it can be seen; held still while motion is reduced.
@MainActor
public final class Skeleton: NSView {
    public var look: Look {
        didSet { needsDisplay = true }
    }

    /// Which row of its skeleton it stands in: its pulse begins ``SkeletonMeasure/delay(_:)`` after the first row's.
    public var row = 0
    private let size: NSSize

    public init(width: Double, height: Double = 10, look: Look) {
        size = NSSize(width: width, height: height)
        self.look = look
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        alphaValue = 0
        setAccessibilityElement(false)
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged), name: Motion.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var intrinsicContentSize: NSSize {
        size
    }

    override public func draw(_: NSRect) {
        NSColor(look.fillWellStrong).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Look.Corner.mark, yRadius: Look.Corner.mark).fill()
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return Motion.pulse(layer, false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Look.Timing.skeletonDelay) { [weak self] in
            MainActor.assumeIsolated { self?.show() }
        }
    }

    override public func viewDidHide() {
        super.viewDidHide()
        keepPulsing()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        keepPulsing()
    }

    private func show() {
        guard window != nil else { return }
        alphaValue = 1
        keepPulsing()
    }

    /// It pulses while it shows and can be seen: in a window, neither it nor what holds it hidden.
    private func keepPulsing() {
        Motion.pulse(layer, window != nil && !isHiddenOrHasHiddenAncestor && alphaValue == 1, begin: SkeletonMeasure.delay(row))
    }

    @objc private func motionChanged() {
        keepPulsing()
    }
}
