import AppKit
import SailLook
import SwiftUI

extension Kit {
    /// Words to copy that are a credential or lead to one, shown once (a machine's token and the address it connects to, a webhook's
    /// secret): a form's row whose box is the read-only field (the `well`, no edge), the words whole in the mono `code` face, wrapped
    /// where they are long, and Copy after it, which says Copied once pressed. The words may be selected. Copying is
    /// ``CredentialCopy``'s: a `secret` is put on the pasteboard concealed and transient, and is not read out by VoiceOver.
    public struct SecretRow: View {
        let label: String
        let value: String
        let secret: Bool
        let helper: String?
        let id: String?
        let pasteboard: NSPasteboard
        @State private var copied = false
        @Environment(\.look) private var look
        @Environment(\.mono) private var mono

        /// `id` names the words, and with `.copy` after it the button.
        public init(_ label: String, value: String, secret: Bool = true, helper: String? = nil, id: String? = nil, pasteboard: NSPasteboard = .general) {
            self.label = label
            self.value = value
            self.secret = secret
            self.helper = helper
            self.id = id
            self.pasteboard = pasteboard
        }

        public var body: some View {
            Kit.FormField(label, helper: helper) {
                HStack(alignment: .top, spacing: Look.Space.s) {
                    Text(value)
                        .font(mono.code)
                        .foregroundStyle(Color(look.text))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fieldBox(.regular, FieldState(readOnly: true), grows: true)
                        .accessibilityHidden(secret)
                        .accessibilityIdentifier(id ?? "")
                    Kit.Button(copied ? KitWords.copied : KitWords.copy) {
                        CredentialCopy.copy(value, concealed: secret, to: pasteboard)
                        copied = true
                    }
                    .accessibilityLabel((copied ? KitWords.copied : KitWords.copy) + " " + label)
                    .accessibilityIdentifier(id.map { $0 + ".copy" } ?? "")
                }
            }
        }
    }
}

/// The one rule for copying words a page shows to be copied: a credential (`concealed`) goes on the pasteboard marked concealed and
/// transient (``CredentialMarks``, the nspasteboard.org types), so clipboard managers and history neither show nor keep it; anything
/// else as plain words. It says nothing of what it copied.
@MainActor
public enum CredentialCopy {
    public static let concealed = NSPasteboard.PasteboardType(CredentialMarks.concealed), transient = NSPasteboard.PasteboardType(CredentialMarks.transient)

    /// `words` put on `pasteboard` in place of what it held; the pasteboard's change count once they are on it, by which a caller
    /// tells later whether they are still what it holds.
    @discardableResult
    public static func copy(_ words: String, concealed: Bool = true, to pasteboard: NSPasteboard = .general) -> Int {
        let item = NSPasteboardItem()
        item.setString(words, forType: .string)
        if concealed {
            item.setData(Data(), forType: Self.concealed)
            item.setData(Data(), forType: Self.transient)
        }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }
}
