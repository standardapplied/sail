import AppKit
@testable import SailControls
import SailLook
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
}
