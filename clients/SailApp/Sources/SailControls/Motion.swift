import AppKit
import SailLook

/// Whether the person asked for less motion (Accessibility ▸ Display ▸ Reduce motion), followed
/// live: spinners and pulses hold still and show their end state while it is on.
@MainActor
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
    package static let mechanical = CAMediaTimingFunction(
        controlPoints: Float(Look.Ease.mechanical.x1), Float(Look.Ease.mechanical.y1), Float(Look.Ease.mechanical.x2), Float(Look.Ease.mechanical.y2)
    )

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
    package var pace = 1.0
    /// Whether a person sees `window`, where a pane moves rather than snapping: on screen and not covered. A test gives its own.
    package var sees: @MainActor (NSWindow?) -> Bool = { $0.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false }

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
        made.timingFunction = curve == .mechanical ? mechanical : CAMediaTimingFunction(name: .linear)
        if holding {
            made.fillMode = .forwards
            made.isRemovedOnCompletion = false
        }
        return made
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
