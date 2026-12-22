import Observation
import QuartzCore

/// How far the drawer of a compact width is out, from 0, shut, to 1, open, as drawn on this frame: what a finger holds it at, or
/// where its settle stands. The settle is stepped here, frame by frame, rather than handed to SwiftUI, so a finger that takes the
/// drawer mid-way picks it up where it is drawn. Only the views that move read ``progress``; the page under them is not drawn again.
@MainActor @Observable
final class DrawerMotion {
    private(set) var progress = 0.0
    /// Where the drawer is at rest or going: open or shut.
    @ObservationIgnored private(set) var isOpen = false
    @ObservationIgnored private var settle: DrawerSettle?
    @ObservationIgnored private var began = 0.0
    @ObservationIgnored private var link: CADisplayLink?

    /// A finger holds the drawer at `progress`: a settle under way stops where it is.
    func follow(_ progress: Double) {
        stop()
        self.progress = progress
    }

    /// Brings the drawer to rest open or shut from where it is drawn, moving at `speed` drawer widths a second toward opening;
    /// not `animated`, it is there at once.
    func settle(open: Bool, speed: Double, animated: Bool) {
        isOpen = open
        stop()
        let settle = DrawerSettle(from: progress, speed: speed, to: open ? 1 : 0)
        guard animated, !settle.at(0).done else {
            progress = settle.to
            return
        }
        self.settle = settle
        began = CACurrentMediaTime()
        let link = CADisplayLink(target: Tick { [weak self] in self?.step($0) }, selector: #selector(Tick.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Whether the drawer is at rest at the end it is going to: no finger on it and no settle under way. At rest its progress is
    /// exactly 0 or 1.
    var isResting: Bool {
        link == nil && progress == (isOpen ? 1 : 0)
    }

    private func step(_ link: CADisplayLink) {
        advance(to: link.targetTimestamp - began)
    }

    /// Steps the settle under way to `elapsed` seconds in; come to rest, it is at its end exactly and the display link is let go.
    func advance(to elapsed: Double) {
        guard let settle else { return }
        let now = settle.at(elapsed)
        progress = now.progress
        if now.done { stop() }
    }

    private func stop() {
        link?.invalidate()
        link = nil
        settle = nil
    }

    /// A motion let go mid-settle takes its display link with it, which the run loop would otherwise keep firing.
    isolated deinit {
        link?.invalidate()
    }
}

/// The display link's target, which it holds strongly: it holds the motion weakly, so a motion let go is not kept by its link.
@MainActor
private final class Tick: NSObject {
    let step: @MainActor (CADisplayLink) -> Void

    init(_ step: @escaping @MainActor (CADisplayLink) -> Void) {
        self.step = step
    }

    @objc func tick(_ link: CADisplayLink) {
        step(link)
    }
}
