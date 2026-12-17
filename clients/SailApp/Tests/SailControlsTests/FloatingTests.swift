import AppKit
@testable import SailControls
import SailDesign
import SwiftUI
import Testing

/// A kit menu's floating box over a real window, as it goes; one of the controls.
extension ControlsTests {
    /// A kit menu's box closing is going away from the start of its fade out: a click elsewhere then stops at nothing.
    @Test func aKitMenuClosingTakesNoClick() throws {
        let stage = try PickerStage()
        defer { stage.shut() }
        let floating = Floating(Text("Account"), keys: NSView(), look: .light)
        floating.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        floating.open(in: stage.window, anchor: stage.anchor, trigger: stage.anchor.frame, .header, byKeys: false)
        floating.close()
        let outside = try Self.mouse(.leftMouseDown, at: NSPoint(x: 2, y: 2), in: try #require(stage.window.contentView))
        #expect(!floating.popover.swallows(outside), "a click elsewhere stopped at a menu fading out")
        #expect(floating.popover.panel.ignoresMouseEvents, "a menu fading out still takes clicks")
    }
}
