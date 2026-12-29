import AppKit
import SailLook

/// A wait that owns a whole surface and has no shape to draw (DESIGN-SYSTEM.md section 3.7, "when the mark is the loader"): the
/// app's own launch; a computer, sandbox or template starting, opening or being built. Sail's mark drawing itself
/// (``BrandMark``) at 44, alone and centred in the room it is given, with one `small` `ink-3` line under it saying what is
/// starting. It follows the loading rules (``Loading``): nothing for ``Look/Timing/skeletonDelay``, so a fast start flashes
/// nothing; then the mark and its line, fading in over ``Look/Timing/fade``, linear; from ``Look/Timing/slowSaid`` a second line
/// saying what it waits on, said to VoiceOver once. The mark draws only while it can be seen and holds still, whole, where
/// motion is reduced. Its content takes its place by ``Motion/arrive(_:after:shown:)``. Never for a list, a page or a button,
/// and never two on screen. The SwiftUI kit's is ``Kit/MarkLoader``.
@MainActor
public final class MarkLoader: NSView {
    public var look: Look {
        didSet {
            mark.look = look
            needsDisplay = true
        }
    }

    public let starting: String
    public let waitsOn: String
    let mark: BrandMark
    private let clock = WaitClock()
    /// Where its wait stands; a test stands it at a stage of its own.
    package private(set) var stage = LoadingStage.quiet

    public init(starting: String, waitsOn: String, look: Look) {
        self.starting = starting
        self.waitsOn = waitsOn
        self.look = look
        mark = BrandMark(.drawing(label: nil), look: look)
        super.init(frame: .zero)
        wantsLayer = true
        alphaValue = 0
        addSubview(mark)
        mark.setAccessibilityElement(false)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(starting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// Whether it showed: its wait ran past ``Look/Timing/skeletonDelay``, so its content fades in where it stood.
    public var shown: Bool {
        stage != .quiet
    }

    /// The lines under the mark now: what is starting, and what it waits on once it is slow.
    package var lines: [String] {
        stage == .slow ? [starting, waitsOn] : [starting]
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let side = mark.markSide
        mark.frame = backingAlignedRect(NSRect(x: (Double(bounds.width) - side) / 2, y: (Double(bounds.height) - side) / 2, width: side, height: side), options: .alignAllEdgesNearest)
    }

    override public func draw(_: NSRect) {
        let line = TextStyle<TextFace.Sans>.small.lineHeight
        for (index, words) in lines.enumerated() {
            let drawn = Draw.text(words, .interface(.small), look.textTertiary), size = drawn.size()
            let top = Double(mark.frame.maxY) + Look.Space.l + Double(index) * line
            drawn.draw(at: NSPoint(x: (Double(bounds.width) - Double(size.width)) / 2, y: top + (line - Double(size.height)) / 2))
        }
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return clock.stop() }
        clock.start { [weak self] in self?.stand($0) }
    }

    /// Its wait reached `stage`: the mark and its line fade in as it leaves quiet; its slow line fades in under them, said once.
    package func stand(_ stage: LoadingStage) {
        guard stage != self.stage else { return }
        let was = self.stage
        self.stage = stage
        alphaValue = shown ? 1 : 0
        if was == .quiet, let layer {
            Motion.play(Leg(duration: Look.Timing.fade, fade: Leg.Fade(from: 0, to: 1, curve: .linear)), on: layer)
            needsDisplay = true
        } else {
            Motion.redraw(self, leaving: shown)
        }
        guard stage == .slow else { return setAccessibilityLabel(starting) }
        setAccessibilityLabel("\(starting), \(waitsOn)")
        WaitClock.announce(waitsOn)
    }
}
