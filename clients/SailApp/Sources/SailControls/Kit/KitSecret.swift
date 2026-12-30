import AppKit
import SailLook
import SwiftUI

extension Kit {
    /// Words to copy that are a credential or lead to one, shown once (a machine's token and the address it connects to, a webhook's
    /// secret): a form's row whose box is the read-only field (the `well`, no edge), the words in the mono `code` face, wrapped
    /// where they are long, and Copy after it, which says Copied once pressed. A secret is given what to draw in its place (`shown`:
    /// its kind's prefix and dots), so it is never read over a shoulder or on a shared screen; it cannot be selected, so Copy is the
    /// only way to take it, and it is not read out by VoiceOver. Words that are no secret are drawn whole and may be selected.
    /// Copying is ``CredentialCopy``'s: a secret is put on the pasteboard whole, concealed and transient.
    public struct SecretRow: View {
        let label: String
        let value: String
        let shown: String?
        let helper: String?
        let id: String?
        let pasteboard: NSPasteboard
        @State private var copied = false
        @Environment(\.look) private var look
        @Environment(\.mono) private var mono

        /// `value` is what Copy takes; `shown`, what is drawn in a secret's place, nil for words that are no secret. `id` names the
        /// words, and with `.copy` after it the button.
        public init(_ label: String, value: String, shown: String? = nil, helper: String? = nil, id: String? = nil, pasteboard: NSPasteboard = .general) {
            self.label = label
            self.value = value
            self.shown = shown
            self.helper = helper
            self.id = id
            self.pasteboard = pasteboard
        }

        var secret: Bool {
            shown != nil
        }

        /// The words its box draws.
        var drawn: String {
            shown ?? value
        }

        /// Its words may be selected.
        var selects: Bool {
            !secret
        }

        /// Copy pressed: the words whole on the pasteboard, a secret's concealed.
        func take() {
            CredentialCopy.copy(value, concealed: secret, to: pasteboard)
        }

        public var body: some View {
            Kit.FormField(label, helper: helper) {
                HStack(alignment: .top, spacing: Look.Space.s) {
                    words
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fieldBox(.regular, FieldState(readOnly: true), grows: true)
                        .accessibilityHidden(secret)
                        .accessibilityIdentifier(id ?? "")
                    Kit.Button(copied ? KitWords.copied : KitWords.copy) {
                        take()
                        copied = true
                    }
                    .accessibilityLabel((copied ? KitWords.copied : KitWords.copy) + " " + label)
                    .accessibilityIdentifier(id.map { $0 + ".copy" } ?? "")
                }
            }
        }

        @ViewBuilder private var words: some View {
            let text = Text(drawn).font(mono.code).foregroundStyle(Color(look.text))
            if selects { text.textSelection(.enabled) } else { text.textSelection(.disabled) }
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
