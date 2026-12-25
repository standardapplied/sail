import AppKit
@testable import SailControls
import SailLook
import Testing

/// A code field (``Kit/TextField``, `code:`) leaves what is typed as it is: while it holds the keys the window's field editor corrects
/// no spelling, checks none, replaces no text, turns no quote or dash, completes nothing and detects no data or link; as it lets
/// them go the editor does again what it did, so every other field of the window stays as it was.
@MainActor
@Suite struct CodeFieldTests {
    @Test func theFieldEditorDoesNothingToACodeAndAfterwardsWhatItDidBefore() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        let field = NSTextField(string: "")
        window.contentView?.addSubview(field)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        try #require(editor.isFieldEditor)
        let usual = FieldEditorFlags(correctsSpelling: true, checksSpelling: true, replacesText: true, substitutesQuotes: true, substitutesDashes: true, completes: true, detectsData: true, detectsLinks: true)
        usual.apply(to: editor)

        let hardening = CodeEditing.Hardening()
        hardening.editing(true, in: window)
        #expect(FieldEditorFlags(of: editor) == .none)
        #expect(!editor.isAutomaticSpellingCorrectionEnabled && !editor.isContinuousSpellCheckingEnabled && !editor.isAutomaticTextReplacementEnabled)
        #expect(!editor.isAutomaticQuoteSubstitutionEnabled && !editor.isAutomaticDashSubstitutionEnabled && !editor.isAutomaticTextCompletionEnabled)
        #expect(!editor.isAutomaticDataDetectionEnabled && !editor.isAutomaticLinkDetectionEnabled)
        hardening.editing(true, in: window)
        hardening.editing(false, in: window)
        #expect(FieldEditorFlags(of: editor) == usual, "let go: the editor does what it did, for every other field")
        hardening.editing(false, in: window)
        #expect(FieldEditorFlags(of: editor) == usual)
    }
}
