import AppKit
import Observation
import SailLook
import SwiftUI

/// A kit menu or popover floating over its window (DESIGN-SYSTEM.md section 5, Menu and Popover): the app's one floating box
/// (``Popover``, `raised` under a `line-2` edge at a floating thing's corner with the floating shadow) holding a SwiftUI view, placed
/// by ``MenuPlacement`` against its trigger, coming in over `Look.Timing.menuIn` on the mechanical curve as it grows from 0.97 at the
/// corner nearest its trigger, and going over `Look.Timing.menuOut`, linear; where motion is reduced it only fades. While it shows
/// its keys view holds the window's keys, and its box takes none: a click in it acts at once; a click outside it closes it and goes
/// no further.
@MainActor
final class Floating {
    let popover: Popover
    private let host: NSView
    private let painted: Painted
    private var closing = false
    /// The app's appearance watched while it lives: a theme chosen with it open (in the account menu's own switch, or the Mac's)
    /// repaints it in the new look at once.
    private var watching: NSKeyValueObservation?
    var onClose: () -> Void = {}
    /// Told as it starts going (its fade out begun), before ``onClose`` at the fade's end.
    var onGoing: () -> Void = {}

    /// The look its content reads, observed.
    @Observable
    @MainActor
    final class Painted {
        var look: Look

        init(_ look: Look) {
            self.look = look
        }
    }

    /// What it holds, in a box that never takes the keys (its keys view holds them in its window): it asks the box for none,
    /// whatever stands in it, and takes the first click. A control the keys reach in a window (the account menu's Theme) had it
    /// ask for them, and AppKit then handed no click to a row: a click on a panel that takes the keys only if needed, on a view
    /// that needs them, goes to making the panel key unless the view takes the first click, which a row's tap does not.
    private final class Held: NSHostingView<AnyView> {
        override var needsPanelToBecomeKey: Bool {
            false
        }

        override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
            true
        }
    }

    /// `content` in the look `painted` holds now.
    private struct Looked<Content: View>: View {
        let content: Content
        let painted: Painted

        var body: some View {
            content.environment(\.look, painted.look).environment(\.mono, Floating.mono)
        }
    }

    init(_ content: some View, keys: NSView, look: Look) {
        let painted = Painted(look)
        let hosting = Held(rootView: AnyView(Looked(content: content, painted: painted)))
        hosting.sizingOptions = [.intrinsicContentSize]
        host = hosting
        self.painted = painted
        popover = Popover(hosting, keys: keys, look: look)
        popover.swallowsDismissingClick = true
        popover.onDismiss = { [weak self] in self?.close() }
        watching = NSApp.observe(\.effectiveAppearance) { [weak self] app, _ in
            MainActor.assumeIsolated { self?.follow(Look.of(app.effectiveAppearance)) }
        }
    }

    /// Repainted in `look`, its box and what it holds.
    func follow(_ look: Look) {
        guard look != painted.look else { return }
        painted.look = look
        popover.look = look
    }

    /// The bundled mono face, once the app has read it.
    static var mono: MonoFaces {
        TooltipChip.mono.map(MonoFaces.init) ?? .system
    }

    var isOpen: Bool {
        popover.isOpen
    }

    /// Shown and not going: its fade out not begun.
    var isShowing: Bool {
        isOpen && !closing
    }

    /// Its box's size: what it holds and its padding.
    var size: CGSize {
        let fitting = host.fittingSize
        return CGSize(width: Double(fitting.width) + 2 * Popover.padding, height: Double(fitting.height) + 2 * Popover.padding)
    }

    /// Opens it in `window`, against `trigger` (in the window's content, y down) as `kind` rules; `anchor`'s clicks are its own.
    func open(in window: NSWindow, anchor: NSView?, trigger: CGRect, _ kind: MenuPlacement.Trigger, byKeys: Bool) {
        guard let content = window.contentView else { return }
        let placed = MenuPlacement(size: size, trigger: trigger, kind, window: CGRect(origin: .zero, size: content.bounds.size), rightToLeft: content.userInterfaceLayoutDirection == .rightToLeft)
        let inWindow = MenuPresenter.downward(placed.frame, in: content)
        popover.open(over: window, anchor: anchor, at: window.convertToScreen(content.convert(inWindow, to: nil)), withKeys: byKeys)
        appear(from: placed.corner)
    }

    /// The box on screen, for a submenu placed beside it.
    var frame: NSRect {
        popover.frame
    }

    func close() {
        guard isOpen, !closing else { return }
        closing = true
        popover.leaving()
        onGoing()
        let duration = Look.Timing.menuOut
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            popover.panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.gone() }
        }
        // AppKit's completion has come a second and more late with the main thread busy (the drive saw a box still going then);
        // the box is gone at its fade's end however late that word is.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + Look.Timing.menuOut) { [weak self] in
            MainActor.assumeIsolated { self?.gone() }
        }
    }

    /// Its fade out over, the first time it is told: the box taken away, its alpha put back for nothing, and ``onClose`` told.
    private func gone() {
        guard closing else { return }
        popover.panel.contentView?.layer?.removeAllAnimations()
        popover.close()
        popover.panel.alphaValue = 1
        closing = false
        onClose()
    }

    private func appear(from corner: MenuPlacement.Corner) {
        guard let layer = popover.panel.contentView?.layer else { return }
        let box = popover.box.frame
        let point = CGPoint(
            x: corner == .topLeft || corner == .bottomLeft ? box.minX : box.maxX, y: corner == .topLeft || corner == .topRight ? box.maxY : box.minY
        )
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [fade]
        if !Motion.shared.reduced {
            let grow = CABasicAnimation(keyPath: "transform")
            var from = CATransform3DMakeTranslation(point.x, point.y, 0)
            from = CATransform3DScale(from, Look.Ease.menuScale, Look.Ease.menuScale, 1)
            from = CATransform3DTranslate(from, -point.x, -point.y, 0)
            grow.fromValue = from
            grow.toValue = CATransform3DIdentity
            group.animations?.append(grow)
        }
        group.duration = Look.Timing.menuIn
        group.timingFunction = Motion.mechanical
        layer.add(group, forKey: "appear")
    }
}

/// The view that holds a floating menu's keys in its window and hands each to its menu: the arrows, Home and End, Return and
/// Space, Escape, Delete and what is typed.
final class MenuKeysView: NSView {
    var press: (MenuKeys.Key) -> Void = { _ in }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        guard let key = Self.key(event) else { return super.keyDown(with: event) }
        press(key)
    }

    static func key(_ event: NSEvent) -> MenuKeys.Key? {
        let rightToLeft = NSApp.userInterfaceLayoutDirection == .rightToLeft
        switch Int(event.keyCode) {
        case 126: return .up
        case 125: return .down
        case 115: return .home
        case 119: return .end
        case 36, 76, 49: return .choose
        case 53: return .escape
        case 51: return .delete
        case 124: return rightToLeft ? .backward : .forward
        case 123: return rightToLeft ? .forward : .backward
        default:
            guard event.modifierFlags.intersection([.command, .control]).isEmpty, let letter = event.characters?.first, letter.isLetter || letter.isNumber else { return nil }
            return .typed(letter)
        }
    }
}
