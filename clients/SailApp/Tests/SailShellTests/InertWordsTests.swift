import AppKit
import Foundation
import SailKitTestSupport
import SailControls
import SailDesign
import SailLook
import Testing

/// The words a sheet and an empty state show take no click, so none is selectable, which is what
/// AppKit asks before a click starts a selection: a selectable label clicked becomes the first
/// responder, takes the keys from what it lies over and hands its words to the field editor, drawn
/// in the field's own font and colour, without their ink or line height. A card's and a banner's
/// words are copied (``SaidText``): a text view of their own, drawn as they are when selected.
@MainActor @Suite(.timeLimit(.minutes(1))) struct InertWordsTests {
    init() {
        ExitWatch.install()
    }

    @Test func noSharedWordsTakeAClick() throws {
        let look = Look.light, titleFont = try TitleFont(directory: LookTests.fonts)
        let card = Card(look: look)
        card.show("harbor is still running.", tone: .warning)
        #expect(card.said.string == "harbor is still running." && Self.words(in: card).isEmpty, "the card's words are a label")
        let sheet = Sheet(title: "Delete dock?", body: "Its files go with it.", confirm: "Delete", kind: .destructive, look: look, titleFont: titleFont)
        let empty = EmptyState(icon: .box, title: "No workspaces in harbor yet", body: "A workspace is your own copy of harbor.", actions: [], look: look, titleFont: titleFont, mono: try LabelFont(directory: LookTests.fonts))
        let shown: [(String, NSView)] = [("sheet", try #require(sheet.window.contentView)), ("empty state", empty)]
        let taking = shown.flatMap { name, view in Self.words(in: view).filter { $0.isSelectable || $0.allowsEditingTextAttributes }.map { "\(name): “\($0.stringValue)”" } }
        #expect(shown.allSatisfy { !Self.words(in: $1).isEmpty } && taking.isEmpty, "these take a click: \(taking)")
    }

    /// What AppKit reads before a click selects: words `Words.wrapping` makes are not selectable,
    /// and copyable ones are, with their attributes kept while the field editor draws a selection.
    /// A test sends no mouse event (the drive's `ml-click-the-warning` clicks for real): a real
    /// click, run once on the Mac before this test, drew selectable words in the field's own colour
    /// and kept a copyable label's ink and line height.
    @Test func onlyCopyableWordsAreSelectedAndTheyKeepTheirLook() {
        let inert = Words.wrapping("Runs everything without asking."), copyable = Words.wrapping("sail.standardapplied.com", copyable: true)
        #expect(!inert.isSelectable && !inert.allowsEditingTextAttributes && !inert.isEditable, "inert words are selectable")
        #expect(copyable.isSelectable && copyable.allowsEditingTextAttributes && !copyable.isEditable, "copyable words lose their look when selected")
    }

    static func words(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(words)
    }
}
