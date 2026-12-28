import SailDesign
import SailPanels
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A webhook trigger just made (drawing `AgentWebhook`), on a fitted sheet: its address and its secret, each with a copy action, the
/// secret's header named, and that Sail shows the secret once. The secret is drawn as its first letters and dots (copy takes it whole,
/// to this device alone, for a few minutes, marked concealed); with no server address known, the route is said in its place. Once the
/// sheet closes, by Done or a swipe, this secret alone is let go (`done`), and the next one made, if any, is shown.
struct AgentWebhookSheet: View {
    let made: WebhookShown
    let done: () -> Void
    @Environment(\.look) private var look
    @Environment(\.toasts) private var toasts
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                Text(AgentFormWords.webhookAdded).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
                Text(AgentFormWords.shownOnce).sailText(.body).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            }
            if let address = made.address {
                AgentCopyBox(label: AgentFormWords.url, shown: address, copied: address, words: AgentFormWords.copyURL) { toasts?.show(AgentFormWords.copied) }
                    .accessibilityIdentifier("agent-webhook-url")
            } else {
                Text(AgentFormWords.addressOnServer(made.id))
                    .sailText(.body)
                    .foregroundStyle(Color(look.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agent-webhook-no-url")
            }
            AgentCopyBox(
                label: AgentFormWords.secretHeader(AgentFormWords.webhookHeader), shown: made.masked, copied: made.secret.revealed,
                words: AgentFormWords.copySecret, secret: true
            ) { toasts?.show(AgentFormWords.copied) }
            .accessibilityIdentifier("agent-webhook-secret")
            Button { dismiss() } label: { Text(AgentFormWords.done).frame(maxWidth: .infinity) }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .padding(.top, Look.Space.xs)
                .accessibilityIdentifier("agent-webhook-done")
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .fittedSheet(first: Look.Size.bar * 7)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .onDisappear(perform: done)
        .accessibilityIdentifier("agent-webhook-sheet")
    }
}
