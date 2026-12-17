import AppKit
import Observation
import SailControls
import SailLook
import SwiftUI

/// The value a segmented control on the drive's stage holds.
@MainActor @Observable
final class SegmentChoice {
    var value = 0
}

/// One segmented control (Light, Dark, System), as the account menu and the Account page show it, at the stage's leading edge.
private struct SegmentStage: View {
    @Bindable var choice: SegmentChoice

    var body: some View {
        SailControls.Kit.Segmented("Theme", [(0, "Light"), (1, "Dark"), (2, "System")], chosen: $choice.value)
            .padding(Look.Space.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .environment(\.look, .light)
    }
}

extension Driver {
    /// The kit's segmented control in a window of its own, driven by real events with keyboard navigation on (the kit run's): Tab
    /// gives it the keys, then the arrow toward its trailing end (→, ← right to left, as the control mirrors them) and back step
    /// its value, holding at the end, and a click on its leading segment chooses it.
    func segmentedKeys() async -> (Bool, String) {
        let titles = ["Light", "Dark", "System"]
        let choice = SegmentChoice()
        let host = NSHostingView(rootView: SegmentStage(choice: choice))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 96), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        guard await waitUntil(5, { window.isKeyWindow }) else { return (false, "the segmented control's window never became key") }
        window.makeFirstResponder(host)
        var said: [String] = []
        let rightToLeft = host.userInterfaceLayoutDirection == .rightToLeft
        let onward = rightToLeft ? "arrowLeft" : "arrowRight", back = rightToLeft ? "arrowRight" : "arrowLeft"
        for (key, wanted) in [("tab", 0), (onward, 1), (onward, 2), (onward, 2), (back, 1)] {
            guard let pressed = Keys.named(key, modifiers: []) else { return (false, "no key named \(key)") }
            if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
            guard await waitUntil(2, { window.isKeyWindow }) else { return (false, said.joined(separator: ", ") + "; the control's window lost the keys") }
            send(pressed)
            let held = await waitUntil(2) { choice.value == wanted }
            said.append("\(key) → \(titles[choice.value])")
            guard held else { return (false, said.joined(separator: ", ") + "; \(titles[wanted]) wanted") }
        }
        host.layoutSubtreeIfNeeded()
        let inset = Look.Space.xl + 12
        let light = NSPoint(x: rightToLeft ? Double(host.bounds.maxX) - inset : Double(host.bounds.minX) + inset, y: Double(host.bounds.midY))
        guard await click(host, at: light), await waitUntil(2, { choice.value == 0 }) else {
            return (false, said.joined(separator: ", ") + "; a click on Light left \(titles[choice.value])")
        }
        return (true, said.joined(separator: ", ") + ", a click on Light → Light")
    }
}
