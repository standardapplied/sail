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

    /// Words `Words.wrapping` made, offered the keys as a click offers them (a test sends no mouse
    /// event: that is the drive's): inert ones refuse, take no editor and keep their ink and line
    /// height; copyable ones take a selection, which the field editor draws in their own ink and
    /// line height.
    @Test func wordsTakeASelectionOnlyWhereCopyableAndKeepTheirLook() throws {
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
        window.makeFirstResponder(keys)
        let took = window.makeFirstResponder(inert)
        #expect(!took && inert.currentEditor() == nil && window.firstResponder === keys && inert.attributedStringValue.isEqual(to: said), "inert words took the keys: \(String(describing: window.firstResponder))")
        #expect(window.makeFirstResponder(copyable), "copyable words took no selection")
        let editor = try #require(copyable.currentEditor() as? NSTextView, "copyable words took no editor")
        let drawn = try #require(editor.textStorage.flatMap { $0.length > 0 ? $0.attributes(at: 0, effectiveRange: nil) : nil })
        let ink = drawn[.foregroundColor] as? NSColor, line = drawn[.paragraphStyle] as? NSParagraphStyle
        #expect(ink == NSColor.systemOrange && line?.minimumLineHeight == 17 && copyable.attributedStringValue.isEqual(to: said), "the selection drew them in \(String(describing: ink)), line \(String(describing: line?.minimumLineHeight))")
        window.makeFirstResponder(keys)
    }

    static func words(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(words)
    }
}
