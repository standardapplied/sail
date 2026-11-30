import AppKit

/// Whether the pointer is over a control, decided once for every control that answers it: AppKit's
/// enter, move and exit over the control while the app is active (a panel that never takes the
/// keys, New Session's and the user menu, answers too), given up when the control is hidden,
/// leaves its window or the app stops being active, and read again from where the pointer is when
/// the control shows, comes into a window, changes look or the app becomes active again, as AppKit
/// tells a view nothing of a pointer that did not move. It is an empty view inside the control, so it hears all of that
/// without the control passing it on, and it tells the control of each change.
@MainActor
package final class Hover: NSView {
    /// The pointer is over the control's area.
    package private(set) var inside = false
    /// Where the pointer is, in the control's own coordinates, while it is over the control.
    package private(set) var point: NSPoint?
    private weak var control: NSView?
    private let area: (@MainActor () -> NSRect)?
    private let moves: Bool
    private let told: @MainActor () -> Void
    /// Where the pointer is in the window, when the control's holder knows better than AppKit (a
    /// list or a panel the drive and the tests place it over); nil, unknown.
    private let pointer: (@MainActor () -> NSPoint?)?
    /// Put there by one that knows where the pointer is (``put(over:_:)``): no reading of AppKit's
    /// pointer overrules it, only AppKit's own events, a hide or leaving the window.
    private var placed = false

    /// Over `control`, or only over the part of it `area` says (a button's box inside its halo's
    /// room), telling it of each change; `moves`, of every move over it too.
    @discardableResult
    package init(over control: NSView, area: (@MainActor () -> NSRect)? = nil, moves: Bool = false, pointer: (@MainActor () -> NSPoint?)? = nil, told: @escaping @MainActor () -> Void) {
        self.control = control
        self.area = area
        self.moves = moves
        self.pointer = pointer
        self.told = told
        super.init(frame: .zero)
        control.addSubview(self)
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect]
        control.addTrackingArea(NSTrackingArea(rect: .zero, options: moves || area != nil ? options.union(.mouseMoved) : options, owner: self))
        NotificationCenter.default.addObserver(self, selector: #selector(appLeft), name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appCame), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    /// The hover inside `control`, if it has one.
    package static func of(_ control: NSView) -> Hover? {
        control.subviews.lazy.compactMap { $0 as? Hover }.first
    }

    /// Where the pointer is in `window`, while the app is active: the one rule for every control.
    package static func pointer(in window: NSWindow?) -> NSPoint? {
        guard let window, NSApplication.shared.isActive else { return nil }
        return pointer(in: window, at: NSEvent.mouseLocation)
    }

    /// `screen`, a point on the screen, in `window`'s own coordinates while `window` is the one on
    /// top there, as `top` (the window server) says; nil under another window: a popover, a menu,
    /// a sheet.
    package static func pointer(in window: NSWindow, at screen: NSPoint, top: (NSPoint) -> Int = { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0) }) -> NSPoint? {
        guard top(screen) == window.windowNumber else { return nil }
        return window.convertPoint(fromScreen: screen)
    }

    /// The view a click at `point` in `window` reaches, hit-tested from the window's frame view: the
    /// title bar's accessories (the tab strip) stand beside the content view, not in it.
    package static func hit(in window: NSWindow, at point: NSPoint) -> NSView? {
        guard let top = window.contentView?.superview ?? window.contentView else { return nil }
        return top.hitTest(top.superview?.convert(point, from: nil) ?? point)
    }

    /// The pointer put over the middle of `control`'s area, or taken off it, by one that cannot move
    /// the real pointer: the drive, a test, a list that knows where the pointer is.
    package static func put(over control: NSView, _ over: Bool) {
        guard let hover = of(control) else { return }
        let area = hover.area?() ?? control.bounds
        hover.placed = over
        hover.set(over ? NSPoint(x: area.midX, y: area.midY) : nil, over: over)
    }

    /// The pointer put at `point` over `control`, in its own coordinates.
    package static func put(over control: NSView, at point: NSPoint) {
        guard let hover = of(control) else { return }
        hover.placed = true
        hover.set(point)
    }

    /// The pointer at `point` over the control (its own coordinates), or off it (nil); over its
    /// area when that contains the point, or when `over` says so.
    private func set(_ point: NSPoint?, over: Bool? = nil) {
        let now = over ?? point.map { (area?() ?? control?.bounds ?? .zero).contains($0) } ?? false
        let changed = now != inside || moves && point != self.point
        inside = now
        self.point = now ? point : nil
        if changed { told() }
    }

    /// Read again from where the pointer is now, unless it was put there: over the control only
    /// where the control is what a click there would reach, as AppKit's own tracking sees only what
    /// is in sight (a row scrolled under the foot, or under a view laid over it, is not).
    private func seed() {
        guard !placed else { return }
        guard let control, let window, !control.isHiddenOrHasHiddenAncestor, let at = pointer.map({ $0() }) ?? Self.pointer(in: window),
              let hit = Self.hit(in: window, at: at), hit === control || hit.isDescendant(of: control)
        else { return set(nil) }
        set(control.convert(at, from: nil))
    }

    override package func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override package func mouseEntered(with event: NSEvent) {
        placed = false
        set(at(event))
    }

    override package func mouseMoved(with event: NSEvent) {
        placed = false
        set(at(event))
    }

    override package func mouseExited(with _: NSEvent) {
        placed = false
        set(nil)
    }

    /// Off the control, wherever it was put.
    private func leave() {
        placed = false
        set(nil)
    }

    private func at(_ event: NSEvent) -> NSPoint? {
        control?.convert(event.locationInWindow, from: nil)
    }

    override package func viewDidHide() {
        super.viewDidHide()
        leave()
    }

    override package func viewDidUnhide() {
        super.viewDidUnhide()
        seed()
    }

    override package func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { leave() }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { seed() }
    }

    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        seed()
    }

    @objc private func appLeft() {
        leave()
    }

    @objc private func appCame() {
        seed()
    }
}
