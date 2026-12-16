import AppKit
import SailChat
import SailControls
import SailDesign
import SailLook
@testable import SailShell
import Testing

/// A click into the composer reaches its field wherever none of its controls takes it: on the placeholder drawn over the empty
/// field, which is as tall as the field's one line and covers it, and on the card's padding round it. The drive's
/// `c-click-into-its-composer` clicks for real.
@MainActor struct ComposerTests {
    @Test func aClickIntoTheEmptyComposerReachesItsField() throws {
        let composer = ComposerView(ink: ChatInk(look: .light, mono: try LabelFont(directory: LookTests.fonts)))
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        holder.addSubview(composer)
        composer.show(Composer(verb: .send, stop: nil), placeholder: ThreadWords.message("manatee"), answering: false, line: nil)
        composer.frame = NSRect(x: 0, y: 0, width: 600, height: composer.fit(600))
        try #require(composer.field.string.isEmpty && !composer.placeholder.isHidden, "the empty composer shows its placeholder")
        func hit(_ point: NSPoint, in view: NSView) -> NSView? {
            composer.hitTest(holder.convert(point, from: view))
        }
        let places: [(String, NSView, NSPoint)] = [
            ("the field's middle", composer.field, NSPoint(x: composer.field.bounds.midX, y: composer.field.bounds.midY)),
            ("the placeholder", composer.placeholder, NSPoint(x: composer.placeholder.bounds.midX, y: composer.placeholder.bounds.midY)),
            ("the card's padding", composer.box, NSPoint(x: ComposerView.padding / 2, y: composer.box.bounds.midY)),
        ]
        for (name, view, point) in places {
            let reached = hit(point, in: view)
            #expect(reached === composer.field, "a click on \(name) reaches \(String(describing: reached)), not the field")
        }
        let send = hit(NSPoint(x: composer.send.bounds.midX, y: composer.send.bounds.midY), in: composer.send)
        #expect(send?.isDescendant(of: composer.send) == true, "a click on Send reaches \(String(describing: send))")
    }
}
