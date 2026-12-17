import AppKit
import SailLook

/// The one floating box, as a picker, the user menu and the New Session panel are: what it is given
/// inside its padding in the floating box's drawing (``PopBox``); in a borderless child panel that never takes the keys, with `room`
/// around the box for all of the shadow. While it shows, `keys`, a view of its owner's added to the window, holds
/// the window's keys; they go back where they were when it closes: to the anchor when the keys
/// opened it and the anchor takes them, else to what held them (a field being edited, its selection
/// given back), else, when that view has left the window, to `fallback`. A list a field opens as it
/// is typed in leaves the keys with the field. A click outside it (one on the anchor is the
/// anchor's own) or the window giving up the keys tells `onDismiss`, except while it ``stays``.
@MainActor
package final class Popover: NSObject {
    /// Clear room around the box, as far as the floating shadow reaches in either look.
    package static let room = Look.Shadow.floating.reach
    /// Between its edge and what it holds.
    package static let padding = Look.Space.xs

    package let panel: NSPanel
    package let box: PopBox
    private let content: NSView
    private let keys: NSView

    package var look: Look {
        didSet { box.look = look }
    }

    /// Told of a click outside the box, or of the window giving up the keys: the owner closes.
    package var onDismiss: @MainActor () -> Void = {}
    /// What tells it its window gave up the keys: the window's own notice; a test names one of its
    /// own, so another test's window taking the keys closes nothing of its.
    package var keysLeft = NSWindow.didResignKeyNotification
    /// While a sheet of its owner's asks over its window it stays: neither a click nor the window
    /// giving its keys to the sheet tells `onDismiss`.
    package var stays = false
    /// A click outside it that dismisses it goes no further: the kit's menus and popovers (DESIGN-SYSTEM.md section 5, Menu).
    package var swallowsDismissingClick = false
    /// Where the keys go when the view that held them has left the window (a tab closed, a rename
    /// ended): the shown pane's own, or the window.
    package var fallback: @MainActor () -> NSResponder? = { nil }

    private weak var anchor: NSView?
    private weak var window: NSWindow?
    private weak var restore: NSResponder?
    /// The selection of the field being edited when it opened, given back with the keys.
    private var selection: NSRange?
    private var withKeys = false
    private var mouseWatch: Any?
    /// Going away (its owner's fade out under way): it takes no click, and a click elsewhere is not its to dismiss and swallow.
    private var going = false
    private var resignWatch: (any NSObjectProtocol)?

    /// Floats `content` in its box, its keys taken by `keys`.
    package init(_ content: NSView, keys: NSView, look: Look) {
        self.content = content
        self.keys = keys
        self.look = look
        box = PopBox(look: look)
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.becomesKeyOnlyIfNeeded = true
        box.inside.addSubview(content)
        let host = NSView()
        host.wantsLayer = true
        host.addSubview(box)
        panel.contentView = host
    }

    /// Let go while open (its owner gone with it), it leaves nothing behind: no press or key watch, no panel in its window, and its
    /// keys view gone with the keys given back.
    isolated deinit {
        close()
        if let mouseWatch { NSEvent.removeMonitor(mouseWatch) }
        if let resignWatch { NotificationCenter.default.removeObserver(resignWatch) }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// The box's ground, edge and corner, as painted.
    package var ground: (fill: CGColor?, edge: CGColor?, corner: Double) {
        box.ground
    }

    package var isOpen: Bool {
        panel.isVisible
    }

    /// The box on screen.
    package var frame: NSRect {
        NSRect(origin: NSPoint(x: panel.frame.minX + Self.room, y: panel.frame.minY + Self.room), size: box.frame.size)
    }

    /// Shows the box at `frame` on screen over `window`, the keys taken by `keys` unless it is not
    /// `takingKeys`; `anchor` is what opened it, if anything (a click on it is its own; in another
    /// popover's box, this one floats over that), and `withKeys` says the keys did.
    package func open(over window: NSWindow, anchor: NSView?, at frame: NSRect, withKeys: Bool, takingKeys: Bool = true) {
        guard !isOpen else { return }
        self.window = window
        self.anchor = anchor
        self.withKeys = withKeys
        going = false
        panel.ignoresMouseEvents = false
        place(frame)
        (anchor?.window ?? window).addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        if takingKeys { takeKeys(in: window) }
        mouseWatch = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let swallowed = MainActor.assumeIsolated { self?.swallows(event) ?? false }
            return swallowed ? nil : event
        }
        resignWatch = NotificationCenter.default.addObserver(forName: keysLeft, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard self?.stays == false else { return }
                self?.onDismiss()
            }
        }
    }

    private func takeKeys(in window: NSWindow) {
        if keys.superview !== window.contentView { window.contentView?.addSubview(keys) }
        restore = KeyHolder.of(window.firstResponder)
        selection = (window.firstResponder as? NSText).flatMap { $0.isFieldEditor ? $0.selectedRange : nil }
        window.makeFirstResponder(keys)
    }

    /// The box at `frame` on screen; the panel around it holds the shadow's room, cut at the top of
    /// what the screen shows: a panel reaching over the menu bar, or past a full screen's top, is
    /// pushed down by AppKit, the box with it (a box hanging under the strip's + of a window at the
    /// screen's top was, by 22.5 pt).
    package func place(_ frame: NSRect) {
        let around = frame.insetBy(dx: -Self.room, dy: -Self.room), top = min(around.maxY, window?.screen?.visibleFrame.maxY ?? around.maxY)
        panel.setFrame(NSRect(x: around.minX, y: around.minY, width: around.width, height: top - around.minY), display: false)
        let inside = NSRect(x: Self.room, y: Self.room, width: frame.width, height: frame.height)
        box.frame = inside
        content.frame = box.bounds.insetBy(dx: Self.padding, dy: Self.padding)
        // Laid out now, not at the next display: only the panel's first ordering in draws it at once,
        // and a click on a later opening's new rows would find them with no frame.
        box.layoutSubtreeIfNeeded()
    }

    /// Takes the box away, gives the keys back and takes its keys view out of the window.
    package func close() {
        guard isOpen else { return }
        if let mouseWatch { NSEvent.removeMonitor(mouseWatch) }
        if let resignWatch { NotificationCenter.default.removeObserver(resignWatch) }
        mouseWatch = nil
        resignWatch = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        defer { keys.removeFromSuperview() }
        guard let window, window.firstResponder === keys else { return }
        // A window asked to focus a view that refuses the keys takes them itself and says yes,
        // and a field was being edited through the window's field editor, not by itself.
        let button = withKeys && anchor?.window === window && anchor?.acceptsFirstResponder == true ? anchor : nil
        let back = button ?? Self.still(restore, in: window) ?? fallback()
        window.makeFirstResponder(back)
        if button == nil, back === restore, let selection, let editor = (back as? NSTextField)?.currentEditor() {
            editor.choose(selection)
        }
    }

    /// Going away while it still shows, as its owner fades it out: a click from now on goes where it would with the box gone, a
    /// click made at once after a menu's choice included (one was lost to the closing menu, its fade's end still to come).
    package func leaving() {
        going = true
        panel.ignoresMouseEvents = true
    }

    /// Whether `event`, a press anywhere in the app, stops here: one outside the box that dismisses it, when the box swallows its
    /// dismissing click and is not going away already.
    package func swallows(_ event: NSEvent) -> Bool {
        guard !going else { return false }
        return clickedAnywhere(event) && swallowsDismissingClick
    }

    /// A click outside the box dismisses it, on its shadow too; one on the anchor is the anchor's own
    /// (it toggles), and one in a box hung from a control of this one's is that box's.
    @discardableResult package func clickedAnywhere(_ event: NSEvent) -> Bool {
        if stays { return false }
        if event.window === panel, box.frame.contains(event.locationInWindow) { return false }
        if event.window?.parent === panel { return false }
        if let anchor, event.window === anchor.window {
            let at = anchor.convert(event.locationInWindow, from: nil)
            if anchor.bounds.contains(at) { return false }
        }
        onDismiss()
        return true
    }

    /// `responder` when it can still take the keys in `window`: the window itself, or a view shown in it.
    static func still(_ responder: NSResponder?, in window: NSWindow) -> NSResponder? {
        if responder === window { return responder }
        guard let view = responder as? NSView, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return nil }
        return view
    }
}
