import SailDesign
import SailTouchLook
import SwiftUI

/// The link sheet, fitted to what it asks: the address, focused, the words it links under it, and the primary (Add link, or Save
/// link for one already there), disabled until an address is typed; for a link already there, Remove link under it, quiet.
struct MarkdownLinkSheet: View {
    let ask: MarkdownLinkAsk
    let answer: (String) -> Void
    @State private var typed: String
    @FocusState private var focused: Bool
    @Environment(\.look) private var look

    init(ask: MarkdownLinkAsk, answer: @escaping (String) -> Void) {
        self.ask = ask
        self.answer = answer
        _typed = State(initialValue: ask.address)
    }

    private var trimmed: String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(MarkdownWords.linkTitle).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
            TextField(MarkdownWords.linkPrompt, text: $typed)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .focused($focused)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .onSubmit(add)
                .padding(.horizontal, Look.Space.m)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .accessibilityLabel(MarkdownWords.linkPrompt)
                .accessibilityIdentifier("knowledge-link-address")
            if !ask.words.isEmpty {
                Text(ask.words).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(2)
            }
            Button(action: add) { Text(ask.address.isEmpty ? MarkdownWords.addLink : MarkdownWords.saveLink).frame(maxWidth: .infinity) }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .disabled(trimmed.isEmpty)
                .accessibilityIdentifier("knowledge-link-add")
            if !ask.address.isEmpty {
                Button { answer("") } label: { Text(MarkdownWords.removeLink).frame(maxWidth: .infinity, minHeight: Look.Size.bar) }
                    .buttonStyle(.plain)
                    .sailText(.label)
                    .foregroundStyle(Color(look.textSecondary))
                    .accessibilityIdentifier("knowledge-link-remove")
            }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.l)
        .fittedSheet(first: 240)
        .onAppear { focused = true }
    }

    private func add() {
        guard !trimmed.isEmpty else { return }
        answer(trimmed)
    }
}
