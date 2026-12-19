import AppKit
import SailChat
import SailControls
import SailDesign
import SailKitTestSupport
import SailLook
@testable import SailShell
import Testing

/// Format's items in the menu the shell makes (DESIGN-SYSTEM.md section 6a): the composer's nine formats, each with its key from
/// the registry and no other item's; off, their keys let go, unless a composer holds the keys; on, each does its format there and
/// is ticked while the selection has it.
@MainActor @Suite struct ComposerMenuTests {
    init() {
        ExitWatch.install()
    }

    static func format(_ shell: ShellApp) throws -> [NSMenuItem] {
        try #require(shell.menu().items.first { $0.title == "Format" }?.submenu).items.filter { !$0.isSeparatorItem }
    }

    @Test func theFormatsHaveTheirKeysAndNoOtherItemHasThem() throws {
        let shell = try Support.shell(.light)
        let items = try Self.format(shell), all = ThreadMenuTests.items(shell.menu())
        #expect(items.map(\.title) == ["Bold", "Italic", "Strikethrough", "Link…", "Numbered List", "Bulleted List", "Quote", "Code", "Code Block"])
        #expect(ComposerFormat.allCases.map { Keys.chord($0.key).said } == ["⌘B", "⌘I", "⇧⌘X", "⇧⌘U", "⇧⌘7", "⇧⌘8", "⇧⌘9", "⇧⌘C", "⌥⇧⌘C"])
        for (item, format) in zip(items, ComposerFormat.allCases) {
            let chord = Keys.chord(format.key)
            #expect(item.keyEquivalent == chord.key && item.keyEquivalentModifierMask == chord.flags && item.target === shell, "\(item.title)")
            let same = all.filter { $0.keyEquivalent == chord.key && $0.keyEquivalentModifierMask == chord.flags }
            #expect(same.count == 1, "\(same.map(\.title)) share \(item.title)'s key")
            #expect(Keys.binding(format.key).contexts == [.composer], "\(item.title) fires outside the composer")
        }
    }

    @Test func theyAreOffAndLetGoOfTheirKeysUnlessAComposerHoldsTheKeys() throws {
        let shell = try Support.shell(.light)
        for item in try Self.format(shell) {
            #expect(!shell.validateMenuItem(item) && item.keyEquivalent.isEmpty && item.state == .off, "\(item.title)")
        }
    }

    @Test func eachDoesItsFormatInTheComposerThatHoldsTheKeys() throws {
        let shell = try Support.shell(.light), composer = try ComposerFieldTests.composer(), field = composer.field
        shell.window.contentView?.addSubview(composer)
        try #require(shell.window.makeFirstResponder(field))
        let items = try Self.format(shell)
        func item(_ format: ComposerFormat) throws -> NSMenuItem {
            try #require(zip(ComposerFormat.allCases, items).first { $0.0 == format }?.1)
        }
        field.insertText("ship it", replacementRange: NSRange(location: NSNotFound, length: 0))
        try ComposerFieldTests.select("it", in: composer)
        let bold = try item(.bold), list = try item(.bulletedList), link = try item(.link)
        #expect(shell.validateMenuItem(bold) && bold.keyEquivalent == "b" && bold.state == .off)
        shell.formatText(bold)
        shell.formatText(list)
        #expect(composer.text == "- ship **it**" && shell.validateMenuItem(bold) && bold.state == .on && shell.validateMenuItem(list) && list.state == .on)
        #expect(shell.validateMenuItem(link) && link.toolTip == nil)
        field.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(!shell.validateMenuItem(link) && link.toolTip == ComposerFormat.selectToLink && link.keyEquivalent == "U", "off with its reason, its key still its own")
        field.isEditable = false
        #expect(!shell.validateMenuItem(bold) && bold.state == .off, "words that are not the person's to change take no format")
    }
}
