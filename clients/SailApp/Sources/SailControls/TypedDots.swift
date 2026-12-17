import AppKit
import CoreText
import SailLook

/// Three dots typed one after another and cleared, again every pulse, by a cursor that steps along as it types and breathes: the
/// wait a terminal's loader and its reconnecting card say (DESIGN-SYSTEM.md section 3.6, the terminal loader). Every dot is drawn,
/// each only shown while typed, so nothing is laid out again as they type; Core Animation runs them, opacity and a cursor's
/// translation alone, and nothing of the app wakes for them. While motion is reduced the dots stand typed and the cursor still.
public enum TypedDots {
    public static let count = 3

    /// The moments a pulse's typing changes, as fractions of a pulse, and how many dots stand typed from each: one more each
    /// ``Look/Timing/stagger``, all of them until a stagger before the pulse ends, then none.
    public static var steps: [(at: Double, typed: Int)] {
        let typing = (0 ... count).map { (at: Double($0) * Look.Timing.stagger / Look.Timing.pulse, typed: $0) }
        return typing + [(at: (Look.Timing.pulse - Look.Timing.stagger) / Look.Timing.pulse, typed: 0)]
    }

    /// How many dots are typed `seconds` into a pulse (the moments of ``steps`` taken to the millisecond).
    public static func typed(at seconds: Double) -> Int {
        let into = (seconds.truncatingRemainder(dividingBy: Look.Timing.pulse) / Look.Timing.pulse * 1000).rounded() / 1000
        return steps.last { ($0.at * 1000).rounded() / 1000 <= into }?.typed ?? 0
    }

    /// Dot `index` (from 0) shown only while typed, every pulse from `begin` (a layer's time).
    static func dot(_ index: Int, begin: CFTimeInterval) -> CAKeyframeAnimation {
        discrete("opacity", steps.map { $0.typed > index ? 1.0 : 0.0 }, begin: begin)
    }

    /// A cursor standing after the dots typed, `cell` points along for each, every pulse from `begin`.
    static func stepping(_ cell: Double, begin: CFTimeInterval) -> CAKeyframeAnimation {
        discrete("transform.translation.x", steps.map { (Double($0.typed) - Double(count)) * cell }, begin: begin)
    }

    /// Discrete, as Core Animation asks: one more key time than values, each value held until the next time.
    private static func discrete(_ path: String, _ values: [Double], begin: CFTimeInterval) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.keyTimes = (steps.map(\.at) + [1]).map { NSNumber(value: $0) }
        animation.calculationMode = .discrete
        animation.duration = Look.Timing.pulse
        animation.repeatCount = .infinity
        animation.beginTime = begin
        return animation
    }

    /// A cursor breathing from full to ``Look/breath`` and back over a pulse, on the loop's curve.
    @MainActor
    static func breathing(begin: CFTimeInterval) -> CABasicAnimation {
        let breath = CABasicAnimation(keyPath: "opacity")
        breath.fromValue = 1
        breath.toValue = Look.breath
        breath.duration = Look.Timing.pulse / 2
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = Motion.breathe
        breath.beginTime = begin
        return breath
    }


    static let typingKey = "typing", breathKey = "breath"

    /// `dots` typing and `cursor` (none in a card) stepping and breathing after them, together from now; or, `on` false, standing
    /// still: every dot shown and the cursor after the last at full.
    @MainActor
    package static func run(_ dots: [CALayer], cursor: CALayer?, cell: Double, on: Bool) {
        for layer in dots + [cursor].compactMap(\.self) {
            layer.removeAnimation(forKey: typingKey)
            layer.removeAnimation(forKey: breathKey)
        }
        guard on, let first = dots.first else { return }
        let begin = first.convertTime(CACurrentMediaTime(), from: nil)
        for (index, layer) in dots.enumerated() {
            layer.add(dot(index, begin: begin), forKey: typingKey)
        }
        cursor?.add(stepping(cell, begin: begin), forKey: typingKey)
        cursor?.add(breathing(begin: begin), forKey: breathKey)
    }

    /// Whether `layer` types or breathes now.
    package static func running(_ layer: CALayer) -> Bool {
        layer.animation(forKey: typingKey) != nil || layer.animation(forKey: breathKey) != nil
    }
}

/// Characters drawn into an image as a terminal or a line of words draws them: in `font` and `ink`, on a clear ground `width` ×
/// `height` pixels, `scale` pixels a unit of the font's size, their baseline `baseline` units down from the top, antialiased with
/// no smoothing; each centred in a cell `cell` units wide where one is given, as a terminal's grid sets them, else as the font sets
/// them.
public enum GlyphImage {
    public static func draw(
        _ text: String, font: CTFont, ink: CGColor, width: Int, height: Int, scale: Double = 1, baseline: Double, cell: Double?
    ) -> CGImage? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(false)
        context.setShouldSmoothFonts(false)
        context.scaleBy(x: scale, y: scale)
        let y = Double(height) / scale - baseline
        func line(_ part: String) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: part, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
            ]) as CFAttributedString)
        }
        guard let cell else {
            context.textPosition = CGPoint(x: 0, y: y)
            CTLineDraw(line(text), context)
            return context.makeImage()
        }
        for (index, character) in text.enumerated() where !character.isWhitespace {
            let drawn = line(String(character)), advance = CTLineGetTypographicBounds(drawn, nil, nil, nil)
            context.textPosition = CGPoint(x: Double(index) * cell + max(0, (cell - advance) / 2), y: y)
            CTLineDraw(drawn, context)
        }
        return context.makeImage()
    }
}

/// An image drawn on a layer of its own, never hit: a character of a loader, or the cursor after it, which the layer's opacity and
/// translation animate without the image being drawn again.
@MainActor
package final class LoaderGlyph: NSView {
    package var image: CGImage? {
        didSet { needsDisplay = true }
    }

    package init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package var wantsUpdateLayer: Bool {
        true
    }

    override package func updateLayer() {
        layer?.contentsScale = window?.backingScaleFactor ?? layer?.contentsScale ?? 1
        layer?.contents = image
    }

    override package func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

extension TypedDots {
    /// Whether a loop in `view` may run now: motion not reduced, and the view shown in a window that is on screen.
    @MainActor
    package static func mayRun(in view: NSView, motion: Motion) -> Bool {
        guard !motion.reduced, !view.isHiddenOrHasHiddenAncestor, let window = view.window else { return false }
        return window.occlusionState.contains(.visible)
    }

    /// `then` told whenever motion is reduced or not, or a window is shown or covered: what decides ``mayRun(in:motion:)`` again.
    @MainActor
    package static func watch(_ target: AnyObject, _ then: Selector) {
        NotificationCenter.default.addObserver(target, selector: then, name: Motion.changed, object: nil)
        NotificationCenter.default.addObserver(target, selector: then, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }
}
