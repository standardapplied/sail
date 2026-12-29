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
///
/// One that `claims` is a control's own press (a button inside a row): the touch it follows is claimed (``TouchClaims``) from its
/// landing to its letting go, so the row round it shows no press, and it is told down whatever is claimed.
struct TouchDown: UIGestureRecognizerRepresentable {
    var claims = false
    let touched: @MainActor (Bool) -> Void

    func makeUIGestureRecognizer(context _: Context) -> TouchDownRecognizer {
        let recognizer = TouchDownRecognizer()
        recognizer.claims = claims
        recognizer.touched = touched
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: TouchDownRecognizer, context _: Context) {
        recognizer.claims = claims
        recognizer.touched = touched
    }
}

/// The recognizer under ``TouchDown``: one finger followed (``Following``), told down then up; it never leaves `.possible` but to fail,
/// and so prevents nothing and is prevented by nothing. Down is told on the run loop's next turn: every recognizer under the finger
/// hears the touch land in the same turn, so by the next a control inside the row that answers it itself (``TouchClaim``) has claimed
/// it, and the row is then not pressed.
final class TouchDownRecognizer: UIGestureRecognizer {
    var touched: @MainActor (Bool) -> Void = { _ in }
    var claims = false
    private var following = Following()
    /// Whether the row was last told the finger is down: it is told up exactly once for each down, however the touch ends.
    private var told = false

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        TouchWatch.dress(self)
    }

    /// Taken away with a finger still followed (its row remade under it) and never reset: its claim is given back all the same,
    /// so no touch after it finds one left standing, and its row is told the finger is gone.
    isolated deinit {
        drop()
        tell(false)
    }

    override func canPrevent(_: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by _: UIGestureRecognizer) -> Bool {
        false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        let key = ObjectIdentifier(touch)
        let fingers = event.allTouches?.count ?? touches.count
        guard following.land(key, at: touch.location(in: nil), fingers: fingers, listMoving: TouchWatch.listMoving(under: touch)) else {
            return letGo()
        }
        if claims { TouchClaims.claim(key) }
        DispatchQueue.main.async { [weak self] in
            guard let self, following.followed == key, claims || !TouchClaims.holds(key) else { return }
            tell(true)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with _: UIEvent) {
        for touch in touches where !following.move(ObjectIdentifier(touch), to: touch.location(in: nil)) {
            return letGo()
        }
    }

    override func touchesEnded(_: Set<UITouch>, with _: UIEvent) {
        letGo()
    }

    override func touchesCancelled(_: Set<UITouch>, with _: UIEvent) {
        letGo()
    }

    override func reset() {
        super.reset()
        drop()
        tell(false)
    }

    /// Tells the row the finger is gone, once, and gives the touch up: whatever was followed or not, a row told down is told up.
    private func letGo() {
        drop()
        tell(false)
        state = .failed
    }

    /// Lets go of the touch followed, and gives back its claim where it made one.
    private func drop() {
        if let key = following.drop(), claims { TouchClaims.release(key) }
    }

    /// Tells the row where the finger stands, only when that changed.
    private func tell(_ down: Bool) {
        guard told != down else { return }
        told = down
        touched(down)
    }
}

/// A control inside a row that answers the finger itself (a button of its own, the row's fold): a touch that lands in it is its own,
/// and the row around it shows no press. Like ``TouchDown`` it only watches, holds no touch from anything, and lets the finger go (it
/// fails) as soon as it travels past a tap's reach, a second finger lands, or it lifts, so nothing that might wait on it (the drawer's
/// pan begun on a button) waits past that.
struct TouchClaim: UIGestureRecognizerRepresentable {
    func makeUIGestureRecognizer(context _: Context) -> TouchClaimRecognizer {
        TouchClaimRecognizer()
    }
}

/// The recognizer under ``TouchClaim``: the touch it follows is claimed (``TouchClaims``) from its landing to its letting go, that
/// touch alone.
final class TouchClaimRecognizer: UIGestureRecognizer {
    private var following = Following()

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        TouchWatch.dress(self)
    }

    /// Taken away with a finger still followed and never reset: its claim is given back all the same.
    isolated deinit {
        if let key = following.drop() { TouchClaims.release(key) }
    }

    override func canPrevent(_: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by _: UIGestureRecognizer) -> Bool {
        false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        let key = ObjectIdentifier(touch)
        let fingers = event.allTouches?.count ?? touches.count
        guard following.land(key, at: touch.location(in: nil), fingers: fingers, listMoving: false) else { return giveBack() }
        TouchClaims.claim(key)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with _: UIEvent) {
        for touch in touches where !following.move(ObjectIdentifier(touch), to: touch.location(in: nil)) {
            return giveBack()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with _: UIEvent) {
        lift(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent) {
        lift(touches)
    }

    /// The finger followed lifted or was cancelled among `touches`: its claim, and that one alone, is given back.
    private func lift(_ touches: Set<UITouch>) {
        for touch in touches {
            if let key = following.end(ObjectIdentifier(touch)) { TouchClaims.release(key) }
        }
        state = .failed
    }

    override func reset() {
        super.reset()
        if let key = following.drop() { TouchClaims.release(key) }
    }

    private func giveBack() {
        if let key = following.drop() { TouchClaims.release(key) }
        state = .failed
    }
}

/// What the two watchers share of UIKit: how they are dressed, and whether a touch lands on a list still moving.
@MainActor
enum TouchWatch {
    /// A watcher delays and cancels no touch of the view's.
    static func dress(_ recognizer: UIGestureRecognizer) {
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
    }

    /// Whether a scroll view under the finger is moving: a touch on it stops it, and is no press. Read from the view the touch landed
    /// in, up, as the drawer's pan reads it: SwiftUI may hang a representable's recognizer above the scroll view.
    static func listMoving(under touch: UITouch) -> Bool {
        sequence(first: touch.view, next: { $0?.superview }).contains { view in
            guard let scroll = view as? UIScrollView else { return false }
            return scroll.isDecelerating
        }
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
    /// the row shows no fill. Every kit press but a row's own claims its touch already (``FingerPress``); this is for what is no button
    /// of the kit's: a menu's label, a field.
    func claimsTouch() -> some View {
        gesture(TouchClaim())
    }
}

/// A touch followed, by its identity, and where it landed: whether it is still within a tap's reach of there.
struct TouchDownTrack: Equatable {
    /// How far a finger may travel and still be a tap: past it, a scroll view's or a swipe's pan has begun.
    static let reach = 10.0

    let touch: ObjectIdentifier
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

/// The one finger a watcher follows, from its landing to its letting go: one that lands alone on a still list is followed; a second
/// finger, a travel past a tap's reach, or its lifting lets it go. Each answer that is false (or a touch given back) means the watcher
/// lets the finger go and fails.
struct Following: Equatable {
    private(set) var track: TouchDownTrack?

    /// The touch followed, nil while none is.
    var followed: ObjectIdentifier? {
        track?.touch
    }

    /// Whether the touch that landed is followed; a second finger lets the first go.
    mutating func land(_ touch: ObjectIdentifier, at point: CGPoint, fingers: Int, listMoving: Bool) -> Bool {
        guard track == nil, RowTouch.takes(fingers: fingers, listMoving: listMoving) else {
            track = nil
            return false
        }
        track = TouchDownTrack(touch: touch, from: point)
        return true
    }

    /// Whether the finger followed is still within reach after `touch` moved to `point`; a touch not followed changes nothing.
    mutating func move(_ touch: ObjectIdentifier, to point: CGPoint) -> Bool {
        guard let track, track.touch == touch else { return true }
        guard track.holds(at: point) else {
            self.track = nil
            return false
        }
        return true
    }

    /// The touch followed, given back as `touch` lifts or is cancelled; nil where it was not the one followed.
    mutating func end(_ touch: ObjectIdentifier) -> ObjectIdentifier? {
        guard track?.touch == touch else { return nil }
        return drop()
    }

    /// Lets go of whatever is followed, and says which touch it was.
    mutating func drop() -> ObjectIdentifier? {
        let held = track?.touch
        track = nil
        return held
    }
}
