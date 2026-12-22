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
        let across = recognizer.translation(in: nil).x * sign
        switch recognizer.state {
        case .began:
            context.coordinator.start = slide.start(at: motion.progress, across: across)
            motion.follow(motion.progress)
        case .changed:
            motion.follow(slide.progress(from: context.coordinator.start, across: across))
        case .ended, .cancelled:
            let speed = recognizer.state == .ended ? recognizer.velocity(in: nil).x * sign : 0
            let open = slide.opens(progress: motion.progress, speed: speed)
            motion.settle(open: open, speed: speed / slide.width, animated: !reduceMotion)
            model.setDrawer(open: open)
        default:
            break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var pan: DrawerPan
        /// Where the pan in hand maps from (``DrawerSlide/start(at:across:)``).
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
