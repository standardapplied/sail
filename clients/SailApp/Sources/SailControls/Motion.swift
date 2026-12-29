import AppKit
import Observation
import SailLook

/// Whether the person asked for less motion (Accessibility ▸ Display ▸ Reduce motion), followed
/// live: spinners and pulses hold still and show their end state while it is on. The one place either kit reads it
/// (DESIGN-SYSTEM.md section 3.7, "snappiness"): an AppKit control hears ``changed``, and a SwiftUI view that reads ``reduced``
/// (through ``KitMotion``) is drawn again as it changes.
@MainActor
@Observable
public final class Motion {
    public static let shared = Motion()
    /// Posted when `reduced` changes; an animated control starts or stops on it.
    public static let changed = Notification.Name("SailControls.Motion.changed")

    public var reduced: Bool {
        didSet {
            if reduced != oldValue { NotificationCenter.default.post(name: Self.changed, object: self) }
        }
    }

    /// A setting of its own, which only its holder changes: what a view under test follows, so
    /// that no test changes the one every other view in its process follows.
    package init(reduced: Bool) {
        self.reduced = reduced
    }

    private convenience init() {
        self.init(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Motion.shared.reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        }
    }

    /// `layer` pulsing between full and dimmed every 1.2 s on the breathe curve, `begin` seconds after its
    /// fellows, or still at full while motion is reduced or `on` is false.
    package static func pulse(_ layer: CALayer?, _ on: Bool, begin: Double = 0) {
        guard on, !shared.reduced else {
            layer?.removeAnimation(forKey: pulseKey)
            return
        }
        guard layer?.animation(forKey: pulseKey) == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = Look.dim
        pulse.duration = Look.Timing.pulse / 2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = breathe
        if begin > 0 { pulse.beginTime = CACurrentMediaTime() + begin }
        layer?.add(pulse, forKey: pulseKey)
    }

    package static let pulseKey = "pulse"

    /// The curve of a loop (``Look/Ease/breathe``): a skeleton's pulse.
    package static let breathe = CAMediaTimingFunction(
        controlPoints: Float(Look.Ease.breathe.x1), Float(Look.Ease.breathe.y1), Float(Look.Ease.breathe.x2), Float(Look.Ease.breathe.y2)
    )

    /// The one curve everything that moves into place takes (``Look/Ease/mechanical``).
    package static let mechanical = curve(Look.Ease.mechanical)

    /// The curve of an opacity leaving, and of a spinner's turn.
    package static let linear = CAMediaTimingFunction(name: .linear)

    /// The curve of each step of the mark drawing itself (``BrandCycle/ease``).
    package static let draw = curve(BrandCycle.ease)

    private static func curve(_ ease: (x1: Double, y1: Double, x2: Double, y2: Double)) -> CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: Float(ease.x1), Float(ease.y1), Float(ease.x2), Float(ease.y2))
    }

    /// A leg's curve as Core Animation takes it.
    package static func timing(_ curve: Leg.Curve) -> CAMediaTimingFunction {
        curve == .mechanical ? mechanical : linear
    }

    /// `view` fading to `strength` over `seconds`, linear as what leaves is unless `curve` says it comes (mechanical); `then` as
    /// the fade ends. A fade moves nothing, so it plays the same with motion reduced.
    package static func fade(_ view: NSView, to strength: Double, over seconds: Double, curve: Leg.Curve = .linear, then: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            context.timingFunction = timing(curve)
            view.animator().alphaValue = strength
        } completionHandler: {
            MainActor.assumeIsolated { then?() }
        }
    }

    /// `view`, which draws itself, drawn again as its pointer state changed: at once where the fill came (`leaving` false: a
    /// hover in, a press), and over ``Look/Timing/fade``, linear, where it left (a hover out, a press let go), from what it
    /// showed to what it draws now, the compositor's work; a fill that comes mid-fade takes the fade off.
    package static func redraw(_ view: NSView, leaving: Bool) {
        if leaving, view.window != nil, let layer = view.layer {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Look.Timing.fade
            fade.timingFunction = linear
            layer.add(fade, forKey: leaveKey)
        } else {
            view.layer?.removeAnimation(forKey: leaveKey)
        }
        view.needsDisplay = true
    }

    /// The key of a view's fill leaving: a layer keeps a transition under Core Animation's own key, whatever it is added under.
    package static let leaveKey = kCATransition

    /// `layers` sliding into their places as a drawer does (``Look/Pane/drawer``), from its trailing side, `distance` along the
    /// line (positive from the trailing side, left to right): 16 pt and a fade in over `Look.Timing.drawer` on the mechanical curve;
    /// where `motion` is reduced, the fade alone, over the same time.
    package static func slideIn(_ layers: [CALayer], from distance: Double, motion: Motion = .shared) {
        let leg = Leg.of(.drawer, .pane, entering: true, toward: distance < 0 ? -1 : 1, width: 0, reduced: motion.reduced)
        for layer in layers {
            play(leg, on: layer, motion: motion)
        }
    }

    package static let slideKey = "slide", fadeKey = "fade"

    /// How much slower than its tokens every motion plays: 1, except where the drive slows them to take frames across one.
    @ObservationIgnored package var pace = 1.0
    /// Whether a person sees `window`, where a pane moves rather than snapping: on screen and not covered. A test gives its own.
    @ObservationIgnored package var sees: @MainActor (NSWindow?) -> Bool = { $0.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false }

    /// `leg` on `layer`, from where it stands now: a motion already under way on it (a second press mid-motion) is taken off and
    /// the new one starts from the place and the strength it had reached, a glide beside a pane adding where it stood to its own
    /// start (`carry`), so nothing jumps. `holding` keeps its end until ``settle(_:)`` (a pane leaving, hidden once it ends);
    /// `then` runs as it ends, at once where there is no leg.
    package static func play(
        _ leg: Leg?, on layer: CALayer, carry: Bool = false, holding: Bool = false, motion: Motion = .shared, then: (@MainActor () -> Void)? = nil
    ) {
        let shown = layer.presentation(), axis = leg?.travel?.axis ?? .x
        let stood = layer.animation(forKey: slideKey) == nil ? nil : shown?.value(forKeyPath: Leg.Travel.keyPath(axis)) as? Double
        let strength = layer.animation(forKey: fadeKey) == nil ? nil : shown.map { Double($0.opacity) }
        // A glide beside a pane moves a block only: a fade under way on it (a drawer coming in) is left to end as it began.
        if !carry || leg?.travel != nil { layer.removeAnimation(forKey: slideKey) }
        if !carry || leg?.fade != nil { layer.removeAnimation(forKey: fadeKey) }
        guard let leg else {
            then?()
            return
        }
        busy(for: leg.duration * motion.pace)
        CATransaction.begin()
        CATransaction.setCompletionBlock(then.map { then in { MainActor.assumeIsolated { then() } } })
        if let travel = leg.travel {
            let from = carry ? travel.from + (stood ?? 0) : stood ?? travel.from
            layer.add(animation(Leg.Travel.keyPath(travel.axis), from: from, to: travel.to, leg: leg, curve: .mechanical, holding: holding, motion: motion), forKey: slideKey)
        }
        if let fade = leg.fade {
            layer.add(animation("opacity", from: strength ?? fade.from, to: fade.to, leg: leg, curve: fade.curve, holding: holding, motion: motion), forKey: fadeKey)
        }
        CATransaction.commit()
    }

    /// When the last motion begun comes to rest, on the media clock: what the drive waits for before it reads a frame.
    package private(set) static var restsAt = 0.0

    /// Whether every motion begun has come to rest.
    package static var resting: Bool {
        CACurrentMediaTime() >= restsAt
    }

    /// A motion of `seconds` begins now, wherever it is drawn.
    package static func busy(for seconds: Double) {
        restsAt = max(restsAt, CACurrentMediaTime() + seconds)
    }

    /// `layer` at rest: what ``play(_:on:carry:holding:motion:then:)`` put on it taken off.
    package static func settle(_ layer: CALayer) {
        layer.removeAnimation(forKey: slideKey)
        layer.removeAnimation(forKey: fadeKey)
    }

    private static func animation(_ keyPath: String, from: Double, to: Double, leg: Leg, curve: Leg.Curve, holding: Bool, motion: Motion) -> CABasicAnimation {
        let made = CABasicAnimation(keyPath: keyPath)
        made.fromValue = from
        made.toValue = to
        made.duration = leg.duration * motion.pace
        made.timingFunction = timing(curve)
        if holding {
            made.fillMode = .forwards
            made.isRemovedOnCompletion = false
        }
        return made
    }

    // MARK: Coming and going

    /// `view` just put where a person sees it (a card arriving, a banner said): it fades in over `seconds` on the mechanical
    /// curve, its opacity alone, the compositor's work. At once where its window is not seen.
    package static func come(_ view: NSView, over seconds: Double, motion: Motion = .shared) {
        guard motion.sees(view.window) else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        play(Leg(duration: seconds, fade: Leg.Fade(from: 0, to: 1, curve: .mechanical)), on: layer, motion: motion)
    }

    /// `view` is about to go from where a person sees it (hidden, or taken out of its superview): a still picture of it as it
    /// stands is left in its place, over all its fellows (what takes its place shows under it at once, so the two cross-fade),
    /// fading out over `seconds`, linear, and then gone. The view itself goes at
    /// once as it always did, so nothing that reads it, presses it or lays out around it waits on the motion. Nothing where its
    /// window is not seen. Returns the picture left, for a test.
    @discardableResult
    package static func go(_ view: NSView, over seconds: Double, motion: Motion = .shared) -> NSView? {
        guard motion.sees(view.window), !view.isHiddenOrHasHiddenAncestor, let host = view.superview, let picture = picture(of: view) else { return nil }
        let ghost = Ghost(picture)
        ghost.frame = view.frame
        host.addSubview(ghost, positioned: .above, relativeTo: nil)
        guard let layer = ghost.layer else {
            ghost.removeFromSuperview()
            return nil
        }
        play(Leg(duration: seconds, fade: Leg.Fade(from: 1, to: 0, curve: .linear)), on: layer, holding: true, motion: motion) { [weak ghost] in
            ghost?.removeFromSuperview()
        }
        return ghost
    }

    /// `view` as it is drawn now, its layers rendered at its window's scale, upright (a layer whose rows count from the top, by
    /// its own view or the views it stands in, renders upside down and is turned over); nil where it has no layer or no size.
    package static func picture(of view: NSView) -> CGImage? {
        let scale = Double(view.window?.backingScaleFactor ?? 1)
        let wide = Int((Double(view.bounds.width) * scale).rounded(.up)), high = Int((Double(view.bounds.height) * scale).rounded(.up))
        guard wide > 0, high > 0, let layer = view.layer, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        if layer.contentsAreFlipped() {
            context.translateBy(x: 0, y: CGFloat(high))
            context.scaleBy(x: 1, y: -1)
        }
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        return context.makeImage()
    }

    /// A still picture of a view that went, drawn in its place while it fades: never hit, and nothing to VoiceOver.
    private final class Ghost: NSView {
        private let picture: CGImage

        init(_ picture: CGImage) {
            self.picture = picture
            super.init(frame: .zero)
            wantsLayer = true
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        override func draw(_: NSRect) {
            NSGraphicsContext.current?.cgContext.draw(picture, in: bounds)
        }
    }

    // MARK: Leaving

    /// The views leaving now, each by the turn of its leaving and its leg: one shown again in the meantime is no longer here.
    private static var leaving: [ObjectIdentifier: (turn: Int, leg: Leg)] = [:]
    private static var turn = 0

    /// `view` shown, or hidden: hidden with `leg` (a pane put away by the person), it stays drawn, lifted over its neighbours so
    /// they have their room from the first frame, and is hidden as the leg ends; with none, at once. Shown mid-leaving, it turns
    /// back from where it stands, over its leg's time. Every write of a leaving pane's ``NSView/isHidden`` goes through here, so a
    /// pane shown again mid-leaving stays shown.
    package static func show(_ view: NSView, _ shown: Bool, leaving leg: Leg? = nil) {
        let id = ObjectIdentifier(view)
        guard !shown else {
            if let left = leaving.removeValue(forKey: id), let layer = view.layer {
                layer.zPosition = 0
                let back = Leg(
                    duration: left.leg.duration, travel: left.leg.travel.map { Leg.Travel(axis: $0.axis, from: $0.to, to: 0) },
                    fade: left.leg.fade.map { _ in Leg.Fade(from: 0, to: 1, curve: .mechanical) }
                )
                play(back, on: layer)
            }
            if view.isHidden { view.isHidden = false }
            return
        }
        guard leaving[id] == nil else { return }
        if leg != nil { view.wantsLayer = true }
        guard let leg, !view.isHidden, let layer = view.layer else {
            view.isHidden = true
            return
        }
        turn += 1
        let mine = turn
        leaving[id] = (mine, leg)
        layer.zPosition = lifted
        play(leg, on: layer, holding: true) { [weak view] in
            guard leaving[id]?.turn == mine else { return }
            leaving[id] = nil
            guard let view else { return }
            view.isHidden = true
            view.layer?.zPosition = 0
            view.layer.map(settle)
        }
    }

    /// Whether `view` is leaving now: hidden as far as its holder knows, still drawn for its leg.
    package static func isLeaving(_ view: NSView) -> Bool {
        leaving[ObjectIdentifier(view)] != nil
    }

    /// How far along the mechanical curve (``Look/Ease/mechanical``) a motion is `fraction` of the way through its time: 0 to 1.
    package static func progress(_ fraction: Double) -> Double {
        guard fraction > 0 else { return 0 }
        guard fraction < 1 else { return 1 }
        let t = fraction, (x1, y1, x2, y2) = Look.Ease.mechanical
        func bezier(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
            3 * (1 - s) * (1 - s) * s * p1 + 3 * (1 - s) * s * s * p2 + s * s * s
        }
        var low = 0.0, high = 1.0
        for _ in 0 ..< 40 {
            let mid = (low + high) / 2
            if bezier(mid, x1, x2) < t { low = mid } else { high = mid }
        }
        return bezier((low + high) / 2, y1, y2)
    }

    /// How far over its neighbours a leaving pane is drawn.
    package static let lifted: CGFloat = 10
}

/// What a loop's view watches to run only while it can be seen and motion is not reduced (DESIGN-SYSTEM.md section 3.6,
/// Performance): told as its window is covered whole or uncovered and as ``Motion/reduced`` changes; its view tells it each
/// window it moves to. A window is taken as seen until it says it is covered.
@MainActor
package final class LoopWatch {
    private let changed: @MainActor () -> Void
    /// Its window said it is covered whole.
    package private(set) var covered = false
    private var occlusion: (any NSObjectProtocol)?
    private var motion: (any NSObjectProtocol)?

    package init(_ changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        motion = NotificationCenter.default.addObserver(forName: Motion.changed, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
    }

    isolated deinit {
        [occlusion, motion].compactMap(\.self).forEach(NotificationCenter.default.removeObserver)
    }

    /// The view moved to `window`, or out of one.
    package func watch(_ window: NSWindow?) {
        occlusion.map(NotificationCenter.default.removeObserver)
        occlusion = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: nil) { [weak self, weak window] _ in
                MainActor.assumeIsolated { self?.occluded(window?.occlusionState.contains(.visible) == false) }
            }
        }
        occluded(false)
    }

    /// Its window is `covered` whole now, or seen again: what the window's own notice says.
    package func occluded(_ covered: Bool) {
        self.covered = covered
        changed()
    }

    /// Whether a loop in `view` runs: in a window not covered whole, neither it nor what holds it hidden.
    package func shows(_ view: NSView) -> Bool {
        view.window != nil && !view.isHiddenOrHasHiddenAncestor && !covered
    }
}

/// One block's part in a pane's motion (DESIGN-SYSTEM.md section 3.6), decided before it plays: how long, how far it travels on the
/// mechanical curve, and its fade; nil where it stands at its place at once.
package struct Leg: Equatable {
    package enum Curve: Equatable {
        case mechanical, linear
    }

    package struct Travel: Equatable {
        package enum Axis: Equatable {
            case x, y
        }

        package var axis = Axis.x
        package var from: Double
        package var to: Double

        static func keyPath(_ axis: Axis) -> String {
            axis == .x ? "transform.translation.x" : "transform.translation.y"
        }
    }

    package struct Fade: Equatable {
        package var from: Double
        package var to: Double
        package var curve: Curve
    }

    package var duration: Double
    package var travel: Travel?
    package var fade: Fade?

    /// What moves: the pane coming or going, or a block beside it gliding from where it stood (a column, the main surface's body).
    package enum Role: Equatable {
        case pane, beside
    }

    /// The leg of `pane` for a block in `role`, `entering` or leaving: a pane travels its own `width` (or its fixed travel) from
    /// the side `toward` names (+1 trailing in left-to-right terms, −1 leading), fading where it fades; a block beside it travels
    /// `width` (where it stood, less where it stands) back to its place, never fading. Coming, the fade is mechanical; leaving, it
    /// is linear while any travel stays mechanical. Where motion is `reduced` every travel is dropped and every fade kept at the
    /// same time: a pane that does not fade fades in its slide's place, and a block beside stands at once (nil).
    package static func of(_ pane: Look.Pane, _ role: Role, entering: Bool, toward: Double = 1, width: Double, reduced: Bool) -> Leg? {
        let duration = entering ? pane.enter : pane.exit
        let fades = role == .pane && (reduced || (entering ? pane.fadesIn : pane.fadesOut))
        let fade = fades ? (entering ? Fade(from: 0, to: 1, curve: .mechanical) : Fade(from: 1, to: 0, curve: .linear)) : nil
        var travel: Travel?
        if !reduced {
            switch role {
            case .beside: travel = width == 0 ? nil : Travel(from: width, to: 0)
            case .pane:
                let distance = toward * ((entering ? pane.travelIn : pane.travelOut) ?? width)
                travel = distance == 0 ? nil : entering ? Travel(from: distance, to: 0) : Travel(from: 0, to: distance)
            }
        }
        guard travel != nil || fade != nil else { return nil }
        return Leg(duration: duration, travel: travel, fade: fade)
    }
}
