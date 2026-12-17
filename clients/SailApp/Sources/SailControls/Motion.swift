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

    /// `layers` sliding into their places from `distance` points along the line (positive from the trailing side, left to right),
    /// over `Look.Timing.drawer` on the mechanical curve; nothing moves where `motion` is reduced, so they stand there at once.
    package static func slideIn(_ layers: [CALayer], from distance: Double, motion: Motion = .shared) {
        guard !motion.reduced else { return }
        for layer in layers {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = distance
            slide.toValue = 0
            slide.duration = Look.Timing.drawer
            slide.timingFunction = mechanical
            layer.add(slide, forKey: slideKey)
        }
    }

    package static let slideKey = "slide"
}
