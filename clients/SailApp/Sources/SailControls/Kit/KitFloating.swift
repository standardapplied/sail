import AppKit
import SailLook
import SwiftUI

/// A kit menu or popover floating over its window (DESIGN-SYSTEM.md section 5, Menu and Popover): the app's one floating box
/// (``Popover``, `raised` under a `line-2` edge at a floating thing's corner with the floating shadow) holding a SwiftUI view, placed
/// by ``MenuPlacement`` against its trigger, coming in over `Look.Timing.menuIn` on the mechanical curve as it grows from 0.97 at the
/// corner nearest its trigger, and going over `Look.Timing.menuOut`, linear; where motion is reduced it only fades. While it shows
/// its keys view holds the window's keys; a click outside it closes it and goes no further.
@MainActor
final class Floating {
    let popover: Popover
    private let host: NSView
    private var closing = false
    var onClose: () -> Void = {}

    init(_ content: some View, keys: NSView, look: Look) {
        let hosting = NSHostingView(rootView: AnyView(content.environment(\.look, look).environment(\.mono, Floating.mono)))
        hosting.sizingOptions = [.intrinsicContentSize]
        host = hosting
        popover = Popover(hosting, keys: keys, look: look)
        popover.swallowsDismissingClick = true
        popover.onDismiss = { [weak self] in self?.close() }
    }

    /// The bundled mono face, once the app has read it.
    static var mono: MonoFaces {
        TooltipChip.mono.map(MonoFaces.init) ?? .system
    }

    var isOpen: Bool {
        popover.isOpen
    }

    /// Its box's size: what it holds and its padding.
    var size: CGSize {
        let fitting = host.fittingSize
        return CGSize(width: Double(fitting.width) + 2 * Popover.padding, height: Double(fitting.height) + 2 * Popover.padding)
    }

    /// Opens it in `window`, against `trigger` (in the window's content, y down) as `kind` rules; `anchor`'s clicks are its own.
    func open(in window: NSWindow, anchor: NSView?, trigger: CGRect, _ kind: MenuPlacement.Trigger, byKeys: Bool) {
        guard let content = window.contentView else { return }
        let height = Double(content.bounds.height)
        let placed = MenuPlacement(size: size, trigger: trigger, kind, window: CGRect(origin: .zero, size: content.bounds.size), rightToLeft: content.userInterfaceLayoutDirection == .rightToLeft)
        let inWindow = NSRect(x: Double(placed.frame.minX), y: height - Double(placed.frame.maxY), width: Double(placed.frame.width), height: Double(placed.frame.height))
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
        let layer = popover.panel.contentView?.layer
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.shared.reduced ? 0 : Look.Timing.menuOut
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            popover.panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                layer?.removeAllAnimations()
                self.popover.close()
                self.popover.panel.alphaValue = 1
                self.closing = false
                self.onClose()
            }
        }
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
