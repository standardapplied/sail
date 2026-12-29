import AppKit
import SailControls
import SailShell

/// An ordinary button's press, for a step whose behaviour is what the button does and not the click on it: the button's action
/// sent, or a SwiftUI button pressed as VoiceOver presses it, with no mouse event posted to the app's queue. A step still clicks
/// (``click(modifiers:count:on:)``) where the click is what it tests: hit-testing, what holds the keys after, a menu's opening and
/// putting away, a modifier, a double click, a drag.
extension Driver {
    /// `button` pressed once a person could press it (``whyNoPress(_:)``), within `seconds`: its action sent as its click sends it,
    /// through its own `sendAction`, which a ``SailButton`` in flight refuses. Never `performClick`, which runs AppKit's own tracking.
    func press(_ button: NSButton, named name: String, within seconds: Double = 5) async -> (Bool, String) {
        var why: String?
        let ready = await waitUntil(seconds) {
            why = Self.whyNoPress(button)
            return why == nil
        }
        guard ready else { return (false, "\(name) was not pressed: \(why ?? "it could not be")") }
        let sent = button.sendAction(button.action, to: button.target)
        await defaultModeAgain()
        return (sent, sent ? "pressed \(name)" : "\(name) was not pressed: nothing took its action")
    }

    /// ``Step/axClick`` on a button of the main window (``pressedByAxClick(_:)``): pressed as ``press(_:within:)`` presses it, once
    /// it is on and nothing covers the window, within `seconds`.
    func pressButton(_ id: String, within seconds: Double) async -> (Bool, String) {
        var why: String?
        let ready = await waitUntil(seconds) {
            why = Self.whyCovered(shell.window) ?? (element(id)?.isAccessibilityEnabled?() == false ? "it is off" : nil)
            return why == nil
        }
        guard ready else { return (false, "\(id) was not pressed: \(why ?? "it could not be")") }
        let pressed = await press(id, within: seconds)
        await defaultModeAgain()
        return pressed
    }

    /// The controls `axClick` names that are ordinary buttons of the main window: the rail's destinations, the band's Back and
    /// Forward, a thread's parent, a sub-thread's Inspect and Take over, a terminal header's splits and Close. Every other is
    /// clicked: a row's chevron (the click must not reach the row), a menu's trigger (a press would open it as the last event
    /// taken, a key or not, says) and whatever a menu's box holds.
    static func pressedByAxClick(_ id: String) -> Bool {
        let buttons = Destination.allCases.map(ShellIDs.destination) + [
            ShellIDs.back, ShellIDs.forward, HeaderIDs.parent, HeaderIDs.terminalSplitRight, HeaderIDs.terminalSplitDown, HeaderIDs.terminalClose,
        ]
        return buttons.contains(id) || [SpawnIDs.inspect(""), SpawnIDs.takeOver("")].contains { id.hasPrefix($0) }
    }

    /// Why a person could not press `button` now; nil when they could.
    private static func whyNoPress(_ button: NSButton) -> String? {
        guard let window = button.window, window.isVisible else { return "it is in no window shown" }
        if button.isHiddenOrHasHiddenAncestor { return "it is hidden" }
        if !button.isEnabled { return "it is off" }
        if let word = (button as? SailButton)?.busyWord { return "it is busy, \(word)" }
        if let why = whyCovered(window) { return why }
        let middle = clickPoint(NSPoint(x: button.bounds.midX, y: button.bounds.midY), in: button)
        let hit = window.contentView?.superview?.hitTest(middle)
        if hit?.isDescendant(of: button) == true { return nil }
        return "its window hit-tests \(hit.map { "\(type(of: $0))" } ?? "nothing") at its middle"
    }

    /// Why a click in `window` would not reach what is under it; nil when it would.
    private static func whyCovered(_ window: NSWindow) -> String? {
        if window.attachedSheet != nil { return "a sheet covers its window" }
        if MenuPresenter.shown?.isShowing == true { return "a menu shows, which a click there would only put away" }
        return nil
    }

    /// Returns once the run loop is back in its default mode, so what a press queued for the main thread has had its turn, as a
    /// click returns once the app is past it.
    private func defaultModeAgain() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) { done.resume() }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
}
