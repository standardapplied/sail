import SailDesign
import SailTouchLook
import SwiftUI

/// The link sheet, fitted to what it asks: the address, focused, the words it links under it, and the primary (Add link, or Save
/// link for one already there), disabled until an address is typed; for a link already there, Remove link under it, quiet. A
/// reference link's address (its definition's) is shown, selectable, with a line saying where it is changed, and Done.
public struct MarkdownLinkSheet: View {
    let ask: MarkdownLinkAsk
    /// The address answered (empty takes the link away), or nil where nothing is to change.
    let answer: (String?) -> Void
    @State private var typed: String
    @FocusState private var focused: Bool
    @Environment(\.look) private var look

    public init(ask: MarkdownLinkAsk, answer: @escaping (String?) -> Void) {
        self.ask = ask
        self.answer = answer
        _typed = State(initialValue: ask.address)
    }

    private var trimmed: String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(MarkdownWords.linkTitle).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
            if ask.editable { editable } else { reference }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.l)
        .fittedSheet(first: 240)
        .onAppear { focused = ask.editable }
    }

    /// A reference link's address, read from its definition: shown, not changed here.
    @ViewBuilder private var reference: some View {
        Text(ask.address)
            .sailText(.body)
            .foregroundStyle(Color(look.text))
            .textSelection(.enabled)
            .accessibilityIdentifier("knowledge-link-reference")
        Text(MarkdownWords.referenceNote).sailText(.small).foregroundStyle(Color(look.textSecondary))
        Button { answer(nil) } label: { Text(MarkdownWords.done).frame(maxWidth: .infinity) }
            .buttonStyle(CardButtonStyle(kind: .primary, look: look))
            .accessibilityIdentifier("knowledge-link-done")
    }

    @ViewBuilder private var editable: some View {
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

    private func add() {
        guard !trimmed.isEmpty else { return }
        answer(trimmed)
    }
}
