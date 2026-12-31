import AppKit
import SailAPI
@testable import SailControls
import SailLook
import SwiftUI
import Testing

/// The form kit's decisions that are no drawing: what a select says and offers, what the value picked is; what a text area is
/// measured by; and how words shown once are copied.
@MainActor
@Suite struct FormKitTests {
    private static let channels: [(value: String, title: String)] = [("c1", "# sail"), ("c2", "# infra")]

    @Test func aSelectSaysTheValueChosenAndChecksItInItsMenu() {
        typealias Select = Kit.Select<String>
        #expect(Select.said("c2", among: Self.channels) == "# infra" && Select.said(nil, among: Self.channels) == nil && Select.said("gone", among: Self.channels) == nil)
        let items = Select.items(Self.channels, chosen: "c2")
        #expect(items.compactMap(\.choice).map(\.title) == ["# sail", "# infra"] && items.compactMap(\.choice).map(\.checked) == [false, true])
        #expect(Select.items(Self.channels, chosen: nil).compactMap(\.choice).allSatisfy { !$0.checked })
        let picked = items.compactMap(\.choice).map { Select.value($0.id, among: Self.channels) }
        #expect(picked == ["c1", "c2"] && Select.value("7", among: Self.channels) == nil && Select.value("x", among: Self.channels) == nil)
    }

    @Test func aTextAreaCountsTheEmptyLineAfterALineBreak() {
        #expect(Kit.TextArea.measured("one") == "one" && Kit.TextArea.measured("one\n") != "one\n" && Kit.TextArea.measured("") == "")
    }

    /// A credential is copied concealed and transient, in place of what the pasteboard held; anything else as plain words.
    @Test func aCredentialIsCopiedConcealedAndTransient() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("before", forType: .string)
        let count = CredentialCopy.copy("a-credential", to: pasteboard)
        let types = pasteboard.pasteboardItems?.first?.types ?? []
        #expect(types.contains(CredentialCopy.concealed) && types.contains(CredentialCopy.transient) && pasteboard.pasteboardItems?.count == 1)
        #expect(pasteboard.string(forType: .string) == "a-credential" && count == pasteboard.changeCount)
        CredentialCopy.copy("wss://an.address", concealed: false, to: pasteboard)
        let plain = pasteboard.pasteboardItems?.first?.types ?? []
        #expect(!plain.contains(CredentialCopy.concealed) && !plain.contains(CredentialCopy.transient) && pasteboard.string(forType: .string) == "wss://an.address")
    }

    /// A secret's row draws what it is given to show in the secret's place and offers no selection, so its Copy, which takes the
    /// secret whole and concealed, is the only way out of it; words that are no secret are drawn whole, may be selected, and are
    /// copied plain.
    @Test func aSecretIsDrawnMaskedNeverSelectedAndCopiedWholeConcealed() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("sail.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let secret = Kit.SecretRow("Token", value: "sail_run_0000specimen", shown: "sail_••••", pasteboard: pasteboard)
        #expect(secret.drawn == "sail_••••" && !secret.selects)
        secret.take()
        let types = pasteboard.pasteboardItems?.first?.types ?? []
        #expect(types.contains(CredentialCopy.concealed) && types.contains(CredentialCopy.transient) && pasteboard.string(forType: .string) == "sail_run_0000specimen")
        let plain = Kit.SecretRow("Address", value: "wss://an.address", pasteboard: pasteboard)
        #expect(plain.drawn == "wss://an.address" && plain.selects)
        plain.take()
        let marks = pasteboard.pasteboardItems?.first?.types ?? []
        #expect(!marks.contains(CredentialCopy.concealed) && pasteboard.string(forType: .string) == "wss://an.address")
    }

    /// What VoiceOver finds in a form's field and a page's row as each says what is wrong: its words, in order.
    private static func spoken(_ view: some View) -> [String] {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view.frame(width: 320).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        NSApp.accessibilitySetValue(true, forAttribute: SectionHeadMenuTests.assistive)
        defer { NSApp.accessibilitySetValue(false, forAttribute: SectionHeadMenuTests.assistive) }
        window.layoutIfNeeded()
        window.displayIfNeeded()
        var found: [String] = []
        func walk(_ node: AnyObject, _ depth: Int) {
            guard depth < 64 else { return }
            let value = node.accessibilityRole?() == .staticText ? node.perform(#selector(NSAccessibilityProtocol.accessibilityValue))?.takeUnretainedValue() as? String : nil
            if let words = [node.accessibilityLabel?(), value].compactMap({ $0 }).first(where: { !$0.isEmpty }), node.accessibilityRole?() != .window { found.append(words) }
            for child in node.accessibilityChildren?() ?? [] { walk(child as AnyObject, depth + 1) }
        }
        walk(window, 0)
        return found
    }

    @Test func aRefusedFieldSaysItsSentenceThenWhatToDo() {
        let problem = FieldProblem("That slug is taken.", remedy: "Try ops-2.")
        let field = Self.spoken(Kit.FormField(error: problem) { EmptyView() })
        #expect(field.joined(separator: " ").contains("That slug is taken., Try ops-2."), "\(field)")
        let row = Self.spoken(PageRow("Every weekday", failed: problem))
        #expect(row.contains { $0.contains("That slug is taken., Try ops-2.") }, "\(row)")
        let alone = Self.spoken(Kit.FormField(error: FieldProblem("That slug is taken.")) { EmptyView() })
        #expect(alone.contains { $0.hasSuffix("That slug is taken.") } && !alone.joined().contains("Try"), "\(alone)")
    }
}
