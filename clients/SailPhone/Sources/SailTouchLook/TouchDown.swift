import CoreGraphics
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A finger landing on a row, told the moment it lands and the moment it is let go, so the row answers it as Slack's do: before a
/// scroll view's wait to tell a tap from a scroll (a button in a scroll view shows itself pressed only after it), and let go as soon
/// as the touch has travelled past a tap's reach (it has become a scroll, a swipe or the drawer's pan).
///
/// It only watches. Its recognizer never recognizes: it stays undecided while it follows the finger and fails once it lets go, so it
/// never holds a touch from anything (the row's own tap, a scroll, a swipe action, a context menu, a drag, the drawer's edge pan), and
/// nothing that might wait on it waits past the moment the finger leaves or travels.
struct TouchDown: UIGestureRecognizerRepresentable {
    let touched: @MainActor (Bool) -> Void

    func makeUIGestureRecognizer(context _: Context) -> TouchDownRecognizer {
        let recognizer = TouchDownRecognizer()
        recognizer.touched = touched
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: TouchDownRecognizer, context _: Context) {
        recognizer.touched = touched
    }
}

/// The recognizer under ``TouchDown``: one finger followed from where it landed, told down then up; it never leaves `.possible` but to
/// fail, and so prevents nothing and is prevented by nothing. Down is told on the run loop's next turn: every recognizer under the
/// finger hears the touch land in the same turn, so by the next a control inside the row that answers it itself (``TouchClaim``) has
/// claimed it, and the row is then not pressed.
final class TouchDownRecognizer: UIGestureRecognizer {
    var touched: @MainActor (Bool) -> Void = { _ in }
    private var track: TouchDownTrack?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by _: UIGestureRecognizer) -> Bool {
        false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let fingers = event.allTouches?.count ?? touches.count
        guard track == nil, let touch = touches.first, RowTouch.takes(fingers: fingers, listMoving: listMoving) else { return letGo() }
        let landed = TouchDownTrack(from: touch.location(in: nil))
        track = landed
        let key = ObjectIdentifier(touch)
        DispatchQueue.main.async { [weak self] in
            guard let self, track == landed, !TouchClaims.holds(key) else { return }
            touched(true)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with _: UIEvent) {
        guard let track, let touch = touches.first else { return }
        if !track.holds(at: touch.location(in: nil)) { letGo() }
    }

    override func touchesEnded(_: Set<UITouch>, with _: UIEvent) {
        letGo()
    }

    override func touchesCancelled(_: Set<UITouch>, with _: UIEvent) {
        letGo()
    }

    override func reset() {
        super.reset()
        if track != nil { touched(false) }
        track = nil
    }

    /// Tells the row the finger is gone, once, and gives the touch up.
    private func letGo() {
        if track != nil { touched(false) }
        track = nil
        state = .failed
    }

    /// Whether a scroll view the row stands in is moving under the finger: a touch on it stops it, and is no press.
    private var listMoving: Bool {
        guard let view else { return false }
        return sequence(first: view, next: \.superview).contains { view in
            guard let scroll = view as? UIScrollView else { return false }
            return scroll.isDecelerating
        }
    }
}

/// A control inside a row that answers the finger itself (a button of its own, a row of actions): a touch that lands in it is its own,
/// and the row around it shows no press. Like ``TouchDown`` it only watches, and holds no touch from anything.
struct TouchClaim: UIGestureRecognizerRepresentable {
    func makeUIGestureRecognizer(context _: Context) -> TouchClaimRecognizer {
        TouchClaimRecognizer()
    }
}

/// The recognizer under ``TouchClaim``: it notes each touch that lands in its control for as long as the finger is down, and fails as
/// it lifts.
final class TouchClaimRecognizer: UIGestureRecognizer {
    private var claimed: Set<ObjectIdentifier> = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by _: UIGestureRecognizer) -> Bool {
        false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with _: UIEvent) {
        for touch in touches {
            let key = ObjectIdentifier(touch)
            claimed.insert(key)
            TouchClaims.claim(key)
        }
    }

    override func touchesEnded(_: Set<UITouch>, with _: UIEvent) {
        giveBack()
    }

    override func touchesCancelled(_: Set<UITouch>, with _: UIEvent) {
        giveBack()
    }

    override func reset() {
        super.reset()
        for key in claimed { TouchClaims.release(key) }
        claimed = []
    }

    private func giveBack() {
        for key in claimed { TouchClaims.release(key) }
        claimed = []
        state = .failed
    }
}

/// The touches a control inside a row has claimed, while each is down.
@MainActor
enum TouchClaims {
    private static var held: Set<ObjectIdentifier> = []

    static func claim(_ touch: ObjectIdentifier) {
        held.insert(touch)
    }

    static func release(_ touch: ObjectIdentifier) {
        held.remove(touch)
    }

    static func holds(_ touch: ObjectIdentifier) -> Bool {
        held.contains(touch)
    }
}

public extension View {
    /// Marks this as answering the finger itself inside a pressable row (``RowPress``): a touch that lands here presses this alone, and
    /// the row shows no fill. The card's and the row's buttons claim their touches already.
    func claimsTouch() -> some View {
        gesture(TouchClaim())
    }
}

/// Where a touch landed, and whether it is still within a tap's reach of it.
struct TouchDownTrack: Equatable {
    /// How far a finger may travel and still be a tap: past it, a scroll view's or a swipe's pan has begun.
    static let reach = 10.0

    let from: CGPoint

    func holds(at point: CGPoint) -> Bool {
        hypot(point.x - from.x, point.y - from.y) <= Self.reach
    }
}

/// Which touches press a row: one finger, on a list that is still.
enum RowTouch {
    static func takes(fingers: Int, listMoving: Bool) -> Bool {
        fingers == 1 && !listMoving
    }
}
