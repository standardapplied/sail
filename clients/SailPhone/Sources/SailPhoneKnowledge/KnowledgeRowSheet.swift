import SailAPI
import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// A row to add to the end of a table (WIRE.md 4zw AA8, by its id as 4zy AC7 adds), asked on a fitted sheet: "Add row", then one field a column of the table's
/// header in its order, each under its column's name, the keyboard going field to field and adding from the last; the server's words
/// under the fields where it refused, on a line held from the first frame so the sheet keeps its height; Add, the primary, busy in place while the row goes and quiet until something is typed. Added, the
/// sheet goes and the table reads itself again.
struct KnowledgeRowSheet: View {
    let file: KnowledgeFile
    let hub: KnowledgeHub
    let done: () -> Void
    @State private var draft: KnowledgeRowDraft
    @FocusState private var focused: Int?
    @Environment(\.look) private var look
    @Environment(\.toasts) private var toasts
    private let pressesAdd: Bool

    init(file: KnowledgeFile, columns: [String], hub: KnowledgeHub, typed: [String] = [], adds: Bool = false, done: @escaping () -> Void) {
        self.file = file
        self.hub = hub
        self.done = done
        var made = KnowledgeRowDraft(columns: columns)
        for (at, value) in typed.prefix(columns.count).enumerated() { made.values[at] = value }
        _draft = State(initialValue: made)
        pressesAdd = adds
    }

    var body: some View {
        let busy = draft.step == .saving
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(KnowledgeWords.addRow).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: Look.Space.m) {
                    ForEach(Array(draft.columns.enumerated()), id: \.offset) { at, column in field(at, column: column) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            Text(draft.refusal ?? " ")
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(draft.refusal == nil)
                .accessibilityIdentifier("knowledge-row-refused")
            Button(action: add) { BusyLabel(KnowledgeWords.add, busy: busy, saying: KnowledgeWords.adding).frame(maxWidth: .infinity) }
                .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                .disabled(!draft.saves)
                .accessibilityIdentifier("knowledge-row-add")
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.l)
        .easesSteps(on: draft.refusal)
        .sailSheet(.fitted(first: 320))
        .onAppear {
            if draft.values.allSatisfy(\.isEmpty) { focused = 0 }
            if pressesAdd { add() }
        }
        .accessibilityIdentifier("knowledge-row-sheet")
    }

    private func field(_ at: Int, column: String) -> some View {
        let last = at == draft.columns.count - 1
        return VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(column).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(1)
            TextField("", text: $draft.values[at])
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .focused($focused, equals: at)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(last ? .done : .next)
                .onSubmit { if last { add() } else { focused = at + 1 } }
                .disabled(draft.step == .saving)
                .padding(.horizontal, Look.Space.m)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .accessibilityLabel(column)
                .accessibilityIdentifier("knowledge-row-field-\(at)")
        }
    }

    /// Adds the row; once the server took it the sheet goes and a toast says so.
    private func add() {
        guard let client = hub.reach(), let rows = draft.send() else { return }
        let endpoint: Endpoint<KnowledgeAppended>
        do throws(SailError) {
            endpoint = try .appendKnowledgeRows(file.id, rows: rows)
        } catch {
            draft.refused(KnowledgeSaid.words(error))
            return
        }
        Task {
            do throws(SailError) {
                let added = try await client.send(endpoint)
                draft.added()
                hub.saved(added.file)
                Haptic.play(.done)
                done()
                toasts?.show(KnowledgeToastWords.rowAdded)
            } catch {
                draft.refused(KnowledgeSaid.words(error))
                Haptic.play(.refused)
            }
        }
    }
}
