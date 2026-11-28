import AppKit
import Foundation
import SailKitTestSupport
import SailControls
import SailDesign
import SailLook
import Testing

/// The words a card, a sheet and an empty state show take no click, so none is selectable, which
/// is what AppKit asks before a click starts a selection: a selectable label clicked
/// becomes the first responder, takes the keys from what it lies over and hands its words to the
/// field editor, drawn in the field's own font and colour, without their ink or line height.
@MainActor @Suite(.timeLimit(.minutes(1))) struct InertWordsTests {
    init() {
        ExitWatch.install()
    }

    @Test func noSharedWordsTakeAClick() throws {
        let look = Look.light, titleFont = try TitleFont(directory: LookTests.fonts)
        let card = Card(look: look)
        card.show("harbor is still running.", tone: .warning)
        let sheet = Sheet(title: "Delete dock?", body: "Its files go with it.", confirm: "Delete", kind: .destructive, look: look, titleFont: titleFont)
        let empty = EmptyState(icon: .box, title: "No workspaces in harbor yet", body: "A workspace is your own copy of harbor.", actions: [], look: look, titleFont: titleFont, mono: try LabelFont(directory: LookTests.fonts))
        let shown: [(String, NSView)] = [("card", card), ("sheet", try #require(sheet.window.contentView)), ("empty state", empty)]
        let taking = shown.flatMap { name, view in Self.words(in: view).filter(\.isSelectable).map { "\(name): “\($0.stringValue)”" } }
        #expect(shown.allSatisfy { !Self.words(in: $1).isEmpty } && taking.isEmpty, "these take a click: \(taking)")
    }

    /// A real click, through the window's own event path, on words `Words.wrapping` made: inert
    /// ones take no editor, no keys and keep their ink and line height; copyable ones are selected
    /// and the field editor draws them in their own ink and line height.
    @Test func aClickLeavesWordsAsTheyAre() throws {
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        let ground = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200)), keys = NSView(frame: .zero)
        window.contentView = ground
        ground.addSubview(keys)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 17
        style.maximumLineHeight = 17
        let said = NSAttributedString(string: "Runs everything without asking.", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.systemOrange, .paragraphStyle: style])
        let inert = Words.wrapping(), copyable = Words.wrapping(copyable: true)
        for (label, y) in [(inert, 20.0), (copyable, 100.0)] {
            label.attributedStringValue = said
            label.frame = NSRect(x: 20, y: y, width: 300, height: 40)
            ground.addSubview(label)
        }
        window.orderFront(nil)
        window.makeFirstResponder(keys)
        #expect(try Self.click(inert), "the click reached no words")
        #expect(inert.currentEditor() == nil && window.firstResponder === keys && inert.attributedStringValue.isEqual(to: said), "inert words took the click: \(String(describing: window.firstResponder))")
        #expect(try Self.click(copyable), "the click reached no words")
        let editor = try #require(copyable.currentEditor() as? NSTextView, "copyable words took no selection")
        let drawn = try #require(editor.textStorage.flatMap { $0.length > 0 ? $0.attributes(at: 0, effectiveRange: nil) : nil })
        let ink = drawn[.foregroundColor] as? NSColor, line = drawn[.paragraphStyle] as? NSParagraphStyle
        #expect(ink == NSColor.systemOrange && line?.minimumLineHeight == 17 && copyable.attributedStringValue.isEqual(to: said), "the selection drew them in \(String(describing: ink)), line \(String(describing: line?.minimumLineHeight))")
        window.makeFirstResponder(keys)
    }

    /// `view` clicked at its middle through its window's own event path, as a person's click goes:
    /// the mouse-up posted first, so whatever tracks the press ends on it, then any mouse-up left
    /// unread taken back out. Whether the click reached `view` itself.
    static func click(_ view: NSView) throws -> Bool {
        let window = try #require(view.window), at = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ))
        }
        let reached = window.contentView.flatMap { $0.hitTest($0.superview?.convert(at, from: nil) ?? at) } === view
        let down = try event(.leftMouseDown), up = try event(.leftMouseUp)
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
        while NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) != nil {}
        return reached
    }

    static func words(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(words)
    }
}
