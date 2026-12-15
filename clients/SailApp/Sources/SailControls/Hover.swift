import AppKit

/// Whether the pointer is over a control, decided once for every control that answers it: AppKit's
/// enter, move and exit over the control while the app is active (a panel that never takes the
/// keys, New Session's and the user menu, answers too), given up when the control is hidden,
/// leaves its window or the app stops being active, and read again from where the pointer is when
/// the control shows, comes into a window, changes look, the app becomes active again or what
/// holds it moves it under a still pointer (``read(under:at:)``), as AppKit tells a view nothing of
/// a pointer that did not move. Over the control means where a click there would reach it, by
/// AppKit's events and by every reading alike: a tracking area is only geometry, so a control
/// under a view laid over it (Jump to Latest, the / list) is not under the pointer there. It is an
/// empty view inside the control, so it hears all of that without the control passing it on, and
/// it tells the control of each change.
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
    /// Where the pointer is in a window in place of the machine's own pointer, set by one that drives
    /// the app and cannot move that pointer (the drive), so a pointer resting on the Mac's screen
    /// lights nothing it did not put there: while set, no control reads the machine's pointer and
    /// AppKit's own enter, move and exit change no hover. nil, as outside the drive: the real pointer.
    package static var driven: (@MainActor (NSWindow) -> NSPoint?)?

    /// Over `control`, or only over the part of it `area` says (a button's box inside its halo's
    /// room), telling it of each change; `moves`, of every move over it too. Not `tracked`, AppKit's
    /// enter, move and exit are not asked for: only one that knows where the pointer is moves it
    /// (``put(_:)``), as SwiftUI's hover does a view hosted under a SwiftUI control, which a click
    /// there never reaches.
    @discardableResult
    package init(
        over control: NSView, area: (@MainActor () -> NSRect)? = nil, moves: Bool = false, tracked: Bool = true, pointer: (@MainActor () -> NSPoint?)? = nil,
        told: @escaping @MainActor () -> Void
    ) {
        self.control = control
        self.area = area
        self.moves = moves
        self.pointer = pointer
        self.told = told
        super.init(frame: .zero)
        control.addSubview(self)
        if tracked {
            control.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self))
        }
        NotificationCenter.default.addObserver(self, selector: #selector(appLeft), name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appCame), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    /// The control's own hover, the first made inside it, if it has one.
    package static func of(_ control: NSView) -> Hover? {
        control.subviews.lazy.compactMap { $0 as? Hover }.first
    }

    /// Where the pointer is in `window`, while the app is active: the one rule for every control;
    /// where `placed` says, when the one holding the control knows better (a test, the drive);
    /// where ``driven`` says, while the drive runs the app.
    /// Given `control`, nil where the pointer is off it, without asking the window server, which
    /// costs about 28 µs a control (200 controls coming back to the app or changing look: 5.5 ms,
    /// and their hit tests 2.6 ms more, measured), so a window asks about once.
    package static func pointer(in window: NSWindow?, over control: NSView? = nil, placed: (@MainActor () -> NSPoint?)? = nil) -> NSPoint? {
        if let placed { return placed() }
        if let driven { return window.flatMap { driven($0) } }
        guard let window, NSApplication.shared.isActive else { return nil }
        let screen = NSEvent.mouseLocation
        if let control, !control.bounds.contains(control.convert(window.convertPoint(fromScreen: screen), from: nil)) { return nil }
        return pointer(in: window, at: screen)
    }

    /// `screen`, a point on the screen, in `window`'s own coordinates while `window` is the one on
    /// top there, as `top` (the window server) says; nil under another window: a popover, a menu,
    /// a sheet; nil too while a sheet is attached to `window`, which then takes no click.
    package static func pointer(in window: NSWindow, at screen: NSPoint, top: (NSPoint) -> Int = { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0) }) -> NSPoint? {
        guard window.attachedSheet == nil, top(screen) == window.windowNumber else { return nil }
        return window.convertPoint(fromScreen: screen)
    }

    /// The view a click at `point` in `window` reaches, hit-tested from the window's frame view: the
    /// title bar's accessories (the window's band) stand beside the content view, not in it.
    package static func hit(in window: NSWindow, at point: NSPoint) -> NSView? {
        guard let top = window.contentView?.superview ?? window.contentView else { return nil }
        return top.hitTest(top.superview?.convert(point, from: nil) ?? point)
    }

    /// The pointer put over the middle of `control`'s area, or taken off it, by one that cannot move
    /// the real pointer: the drive, a test, a list that knows where the pointer is.
    package static func put(over control: NSView, _ over: Bool) {
        of(control)?.put(over)
    }

    /// The pointer put over the middle of its control's area, or taken off it: as ``put(over:_:)``,
    /// for a hover that is not its control's first (a tooltip's).
    package func put(_ over: Bool) {
        let area = area?() ?? control?.bounds ?? .zero
        placed = over
        set(over ? NSPoint(x: area.midX, y: area.midY) : nil, over: over)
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

    /// Every control under `view` read again against one reading of the pointer, `at` in the
    /// window (nil, not in it), and one hit test: what holds them moved them under a still pointer.
    package static func read(under view: NSView, at: NSPoint?) {
        guard let window = view.window else { return }
        let hit = at.flatMap { Self.hit(in: window, at: $0) }
        func walk(_ view: NSView) {
            for each in view.subviews {
                if let hover = each as? Hover, !hover.placed { hover.set(at.flatMap { hover.reached($0, hit: hit) }) }
                walk(each)
            }
        }
        walk(view)
    }

    /// `at`, a point in the window, in the control's own coordinates where the control is what a
    /// click there reaches, `hit`; nil elsewhere: a row scrolled under the foot, under a view laid
    /// over it, in a window with a sheet attached, which AppKit still tells of the pointer.
    private func reached(_ at: NSPoint, hit: NSView?) -> NSPoint? {
        guard let control, control.window?.attachedSheet == nil, !control.isHiddenOrHasHiddenAncestor, let hit, hit === control || hit.isDescendant(of: control) else { return nil }
        return control.convert(at, from: nil)
    }

    /// Where the pointer is now over the control, as ``reached(_:hit:)`` says; nil off it.
    private func reading() -> NSPoint? {
        guard let control, let window, let at = Self.pointer(in: window, over: control, placed: pointer),
              control.bounds.contains(control.convert(at, from: nil))
        else { return nil }
        return reached(at, hit: Self.hit(in: window, at: at))
    }

    /// Read again from where the pointer is now, unless it was put there.
    private func seed() {
        guard !placed else { return }
        set(reading())
    }

    override package func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override package func mouseEntered(with event: NSEvent) {
        guard Self.driven == nil else { return }
        placed = false
        set(inSight(event))
    }

    override package func mouseMoved(with event: NSEvent) {
        guard Self.driven == nil else { return }
        placed = false
        set(inSight(event))
    }

    override package func mouseExited(with _: NSEvent) {
        guard Self.driven == nil else { return }
        placed = false
        set(nil)
    }

    /// Off the control, wherever it was put.
    private func leave() {
        placed = false
        set(nil)
    }

    private func inSight(_ event: NSEvent) -> NSPoint? {
        window.flatMap { reached(event.locationInWindow, hit: Self.hit(in: $0, at: event.locationInWindow)) }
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

    /// Coming back only lights: leaving put every control out, and AppKit's own enter may come
    /// first while the window server still names the other app's window on top.
    @objc private func appCame() {
        guard !placed, let point = reading() else { return }
        set(point)
    }
}
