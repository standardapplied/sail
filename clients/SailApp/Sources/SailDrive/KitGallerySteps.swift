import AppKit
import SailControls
import SailKitSheet
import SailLook
import Synchronization
import SwiftUI

/// The kit's SwiftUI sheet in real windows: each page of `KitPages` in a window of its own in each look, shown until it is drawn and
/// committed, and taken as `<page>-<look>.png` when every frame is asked for; then a kit menu opened for real beside a trigger in a
/// window, its first row highlighted as the keys opened it, ↓ moving the highlight, and Escape closing it.
extension Driver {
    func performKitGallery(_ step: Step) async -> (Bool, String)? {
        guard step.kitGallery == true else { return nil }
        guard let fonts = Bundle.main.resourceURL?.appending(path: "Fonts"), let mono = try? LabelFont(directory: fonts), let title = try? TitleFont(directory: fonts) else {
            return (false, "the drive's bundle has no fonts")
        }
        let motion = Motion.shared, was = motion.reduced
        motion.reduced = true
        defer { motion.reduced = was }
        var shown = 0
        for (lookName, look) in [("light", Look.light), ("dark", Look.dark)] {
            for (name, page) in KitPages.pages {
                let sheet = KitPages.framed(page, look: look, mono: MonoFaces(mono), serif: SerifFaces(title))
                guard await showPage(sheet, look: look, as: "\(name)-\(lookName)") else { return (false, "\(name) in \(lookName) was never drawn") }
                shown += 1
            }
        }
        let menu = await realMenu(look: .light)
        guard menu.ok else { return (false, menu.said) }
        let frames = Shot.everyFrame ? "\(shown) pages taken" : "\(shown) pages drawn; \(Self.noFrame.1)"
        return (true, "\(frames); \(menu.said)")
    }

    /// `sheet` in a window of its own, until drawn and committed; taken when every frame is asked for.
    private func showPage(_ sheet: some View, look: Look, as name: String) async -> Bool {
        let host = NSHostingView(rootView: sheet)
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return false }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        window.contentView = host
        window.setFrameTopLeftPoint(NSPoint(x: NSScreen.main?.visibleFrame.minX ?? 0, y: NSScreen.main?.visibleFrame.maxY ?? size.height))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        guard await committed(window) else { return false }
        if Shot.everyFrame { await capture(.window(window.windowNumber), to: out.appending(path: "\(name).png")) }
        return true
    }

    /// The window drawn and its drawing committed to the screen.
    private func committed(_ window: NSWindow) async -> Bool {
        guard await waitUntil(5, { window.isVisible }) else { return false }
        window.displayIfNeeded()
        let done = Mutex(false)
        CATransaction.begin()
        CATransaction.setCompletionBlock { done.withLock { $0 = true } }
        CATransaction.commit()
        return await waitUntil(2) { done.withLock { $0 } }
    }

    /// A kit menu opened by the keys beside a side panel's trigger: its box 4 pt off the trigger's trailing edge (its left right to
    /// left), its first row level with the trigger's top; ↓ moves its highlight to the next enabled row; Escape closes it.
    private func realMenu(look: Look) async -> (ok: Bool, said: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSView()
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        guard await waitUntil(5, { window.isKeyWindow }) else { return (false, "the menu's window never became key") }
        let items: [MenuItem] = [.row(MenuChoice("new", "New thread", shortcut: "⌘N")), .row(MenuChoice("off", "Archive", offBecause: "Only an admin")), .row(MenuChoice("leave", "Leave"))]
        var chosen: String?
        let menu = MenuPresenter(items, look: look, byKeys: true) { chosen = $0 }
        let trigger = CGRect(x: 300, y: 100, width: 20, height: 20)
        menu.open(in: window, anchor: nil, trigger: trigger, .side)
        guard await waitUntil(2, { menu.isOpen }) else { return (false, "the menu never opened") }
        let box = MenuPresenter.local(menu.frame, in: window), rightToLeft = window.contentView?.userInterfaceLayoutDirection == .rightToLeft
        let beside = rightToLeft ? Double(trigger.minX) - MenuMeasure.gap - Double(box.width) : Double(trigger.maxX) + MenuMeasure.gap
        guard abs(Double(box.minX) - beside) < 1, abs(Double(box.minY) - (Double(trigger.minY) - MenuMeasure.padding)) < 1 else {
            return (false, "the menu stands at \(box), not beside its trigger at \(trigger)")
        }
        guard menu.highlighted == "new" else { return (false, "opened by the keys, \(menu.highlighted ?? "no row") is highlighted, not New thread") }
        guard let down = Keys.named("arrowDown", modifiers: []), let escape = Keys.named("escape", modifiers: []) else { return (false, "no keys") }
        send(down)
        guard await waitUntil(2, { menu.highlighted == "leave" }) else { return (false, "↓ left the highlight on \(menu.highlighted ?? "nothing"), not on Leave past the row that is off") }
        send(escape)
        guard await waitUntil(2, { !menu.isOpen }) else { return (false, "Escape did not close the menu") }
        return (chosen == nil, chosen == nil ? "a menu opened beside its trigger, ↓ skipped a row that is off and Escape closed it" : "Escape chose \(chosen ?? "")")
    }
}
