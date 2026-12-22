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

    /// A click in a kit menu acts at once, whatever stands in it: its box never takes the keys, so what it holds asks for none,
    /// even with a control among it that the keys reach in a window (the account menu's Theme), and takes the first click.
    /// AppKit hands no click to a view that asks its panel for the keys and refuses the first click.
    @Test func aKitMenuHoldingAControlTheKeysReachTakesAClickAndAsksForNoKeys() throws {
        let stage = try PickerStage()
        defer { stage.shut() }
        let floating = Floating(VStack { Text("Theme").focusable(); Text("Account") }, keys: NSView(), look: .light)
        floating.popover.keysLeft = Notification.Name("sail.tests.keys-left.\(UUID().uuidString)")
        floating.open(in: stage.window, anchor: stage.anchor, trigger: stage.anchor.frame, .header, byKeys: false)
        defer { floating.popover.close() }
        floating.popover.panel.displayIfNeeded()
        let held = try #require(floating.popover.box.inside.subviews.first)
        #expect(!held.needsPanelToBecomeKey, "a menu holding a control the keys reach asks its box to take the keys")
        #expect(held.acceptsFirstMouse(for: nil), "a menu's box, never the key window, refuses the first click")
    }
}
