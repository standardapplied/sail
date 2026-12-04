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

    /// `layer` pulsing between full and dimmed every 1.2 s, `begin` seconds after its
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
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        if begin > 0 { pulse.beginTime = CACurrentMediaTime() + begin }
        layer?.add(pulse, forKey: pulseKey)
    }

    package static let pulseKey = "pulse"
}
