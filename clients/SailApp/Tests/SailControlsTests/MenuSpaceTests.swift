import AppKit
@testable import SailControls
import SwiftUI
import Testing

/// Where a kit menu reads its trigger and puts its box: the window's content in points with y down, whether the content view is
/// flipped (a SwiftUI shell's hosting view) or not (a plain view), so a menu opened from the shell hangs beside its row and not
/// mirrored about the window's middle. No window is ordered in.
@MainActor
@Suite struct MenuSpaceTests {
    final class Flipped: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    @Test(arguments: [false, true])
    func aRectIsYDownInFlippedAndPlainContentAlike(_ flipped: Bool) {
        let content: NSView = flipped ? Flipped(frame: NSRect(x: 0, y: 0, width: 1024, height: 646)) : NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 646))
        let row = NSView(frame: flipped ? NSRect(x: 252, y: 138, width: 20, height: 20) : NSRect(x: 252, y: 646 - 138 - 20, width: 20, height: 20))
        content.addSubview(row)
        let down = MenuPresenter.downward(row.convert(row.bounds, to: content), in: content)
        #expect(down == CGRect(x: 252, y: 138, width: 20, height: 20), "flipped \(flipped): the trigger read at \(down)")
        #expect(MenuPresenter.downward(down, in: content) == row.frame, "turned back, it is where the content draws it")
    }

    /// A floating box follows the app's look while it is open: a theme chosen with it up (the account menu's own switch) repaints
    /// its box and what it holds at once, and the same look again changes nothing.
    @Test func aFloatingBoxFollowsTheAppsLook() {
        let floating = Floating(Text("Account"), keys: NSView(), look: .light)
        floating.follow(.dark)
        #expect(floating.popover.look == .dark)
        floating.follow(.dark)
        #expect(floating.popover.look == .dark)
    }
}
