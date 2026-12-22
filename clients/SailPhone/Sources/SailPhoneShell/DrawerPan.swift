import SwiftUI
import UIKit

/// The drawer's pan over the whole shell, drawer and page: a UIKit recognizer, so it is decided as a scroll view's own pan is, on the
/// pan's first movement, and the one that takes hold has the touch alone. A vertical scroll's pan does not begin on a sideways
/// movement and this one does not begin on any other, so neither waits on the other and a scroll is never held. It takes no touch
/// that lands in what moves sideways itself (the tab bar, a scroll view that scrolls across), and none at all over a pushed page
/// with the drawer shut. What is the drawer's and where it rests are ``DrawerSlide``'s; this only carries the finger to them.
struct DrawerPan: UIGestureRecognizerRepresentable {
    let model: PhoneShellModel
    let motion: DrawerMotion
    let slide: DrawerSlide
    /// 1 where the drawer opens toward the right, -1 toward the left.
    let sign: Double
    let reduceMotion: Bool

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(pan: self)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.pan = self
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            // The pan takes hold some points from where the finger came down: it is counted from here, so the drawer starts from
            // where it is drawn and does not jump to the finger.
            recognizer.setTranslation(.zero, in: nil)
            context.coordinator.start = motion.progress
            motion.follow(motion.progress)
        case .changed:
            motion.follow(slide.progress(from: context.coordinator.start, across: recognizer.translation(in: nil).x * sign))
        case .ended:
            let speed = recognizer.velocity(in: nil).x * sign
            // A page pushed while the finger held the drawer leaves nothing to open over: it only stays open or shuts.
            let opens = slide.opens(progress: motion.progress, speed: speed) && (model.canOpenDrawer || motion.isOpen)
            rest(open: opens, speed: slide.width > 0 ? speed / slide.width : 0)
        case .cancelled:
            // A pan the system took away puts the drawer back where the pan found it.
            rest(open: motion.isOpen, speed: 0)
        default:
            break
        }
    }

    /// The model says where the drawer rests (it opens for a signed-in person only), and the motion goes there, so the two agree.
    private func rest(open: Bool, speed: Double) {
        model.setDrawer(open: open)
        motion.settle(open: model.isDrawerOpen, speed: speed, animated: !reduceMotion)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var pan: DrawerPan
        /// How far the drawer was out when the pan in hand took hold, which its translation counts from.
        var start = 0.0

        init(pan: DrawerPan) {
            self.pan = pan
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            pan.slide.receives(progress: pan.motion.progress, canOpen: pan.model.canOpenDrawer) && !Self.movesItself(touch.view)
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let recognizer = recognizer as? UIPanGestureRecognizer else { return false }
            let moved = recognizer.translation(in: nil)
            return pan.slide.owns(across: moved.x * pan.sign, down: moved.y, progress: pan.motion.progress, canOpen: pan.model.canOpenDrawer)
        }

        /// Whether `view` is in something a sideways pan already means something to: the tab bar, or a scroll view whose content is
        /// wider than it.
        private static func movesItself(_ view: UIView?) -> Bool {
            guard let view else { return false }
            return sequence(first: view, next: \.superview).contains { view in
                if view is UITabBar { return true }
                guard let scroll = view as? UIScrollView else { return false }
                let inset = scroll.adjustedContentInset
                return scroll.contentSize.width + inset.left + inset.right > scroll.bounds.width + 1
            }
        }
    }
}
