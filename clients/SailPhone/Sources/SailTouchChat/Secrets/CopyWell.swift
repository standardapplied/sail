import SailDesign
import SailTouchLook
import SwiftUI
import UIKit

/// Words to copy that are a credential or lead to one, in a well (a machine's runner token and its address, shown once; a webhook's
/// address and its secret):
/// its label over the words in the code face on the quiet well, wrapped whole at every type size, and Copy beside them, which says
/// Copied once pressed. The words cannot be selected, so Copy is the only way to take them, and copying is ``CredentialCopy``'s. A
/// secret is covered while Sail is not in front (the app switcher's snapshot) and is not read out by VoiceOver.
public struct CopyWell: View {
    public static let copy = "Copy"
    public static let copied = "Copied"

    let label: String
    let shown: String
    let value: String
    let secret: Bool
    let id: String
    @State private var copiedNow = false
    @Environment(\.look) private var look
    @Environment(\.scenePhase) private var scenePhase

    /// `shown` is drawn (the secret whole, or its first letters and dots), `value` is what Copy takes; `id` names the words, and with
    /// `-copy` after it the button, for a frame.
    public init(label: String, shown: String, value: String, secret: Bool, id: String) {
        self.label = label
        self.shown = shown
        self.value = value
        self.secret = secret
        self.id = id
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(label).sailText(.small).foregroundStyle(Color(look.textSecondary))
            HStack(alignment: .center, spacing: Look.Space.s) {
                Text(Self.drawn(shown, secret: secret, phase: scenePhase))
                    .sailMono(.code)
                    .foregroundStyle(Color(look.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.disabled)
                    .accessibilityHidden(secret)
                    .accessibilityIdentifier(id)
                RowButton(copiedNow ? Self.copied : Self.copy) {
                    CredentialCopy.copy(value)
                    copiedNow = true
                }
                .accessibilityLabel((copiedNow ? Self.copied : Self.copy) + " " + label)
                .accessibilityIdentifier(id + "-copy")
            }
            .padding(Look.Space.m)
            .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
        }
    }

    /// What the well draws: a secret covered by dots while Sail is not in front; anything else as it is.
    static func drawn(_ shown: String, secret: Bool, phase: ScenePhase) -> String {
        guard secret, phase != .active else { return shown }
        return String(repeating: "•", count: min(shown.count, 24))
    }
}

/// The one rule for copying a credential a sheet shows once: on this phone alone (never Universal Clipboard), gone from the pasteboard
/// after five minutes, and marked concealed and transient (the nspasteboard.org types) so clipboard managers neither show nor keep it.
public enum CredentialCopy {
    /// How long a copied credential stays on the pasteboard.
    static let lasts: TimeInterval = 300

    @MainActor
    static func copy(_ words: String, now: Date = Date()) {
        UIPasteboard.general.setItems([item(words)], options: options(now: now))
    }

    static func item(_ words: String) -> [String: Any] {
        [UIPasteboard.typeAutomatic: words, "org.nspasteboard.ConcealedType": Data(), "org.nspasteboard.TransientType": Data()]
    }

    static func options(now: Date) -> [UIPasteboard.OptionsKey: Any] {
        [.localOnly: true, .expirationDate: now.addingTimeInterval(lasts)]
    }
}
