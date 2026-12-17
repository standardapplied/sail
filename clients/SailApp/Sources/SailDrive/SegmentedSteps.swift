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
    /// gives it the keys, then → and ← step its value, holding at the end, and a click on a segment chooses it.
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
        for (key, wanted) in [("tab", 0), ("arrowRight", 1), ("arrowRight", 2), ("arrowRight", 2), ("arrowLeft", 1)] {
            guard let pressed = Keys.named(key, modifiers: []) else { return (false, "no key named \(key)") }
            if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
            guard await waitUntil(2, { window.isKeyWindow }) else { return (false, said.joined(separator: ", ") + "; the control's window lost the keys") }
            send(pressed)
            let held = await waitUntil(2) { choice.value == wanted }
            said.append("\(key) → \(titles[choice.value])")
            guard held else { return (false, said.joined(separator: ", ") + "; \(titles[wanted]) wanted") }
        }
        host.layoutSubtreeIfNeeded()
        let light = NSPoint(x: Double(host.bounds.minX) + Look.Space.xl + 12, y: Double(host.bounds.midY))
        guard await click(host, at: light), await waitUntil(2, { choice.value == 0 }) else {
            return (false, said.joined(separator: ", ") + "; a click on Light left \(titles[choice.value])")
        }
        return (true, said.joined(separator: ", ") + ", a click on Light → Light")
    }
}
