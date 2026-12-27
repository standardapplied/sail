import SailAPI
import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// A knowledge file's rename (WIRE.md 4zw, AA2), asked on a fitted sheet: "Rename file", its name in the field (its folder kept), why
/// a name cannot be one or the server's refusal under it (its line held from the first frame, so the sheet keeps its height), and Rename, the primary, busy in place while it goes and quiet until the name
/// makes a new path. It sends the revision the page read, so a write between is never moved unseen. Renamed, the sheet goes and the
/// file's page and folders read it again.
struct KnowledgeRenameSheet: View {
    let file: KnowledgeFile
    let hub: KnowledgeHub
    let done: () -> Void
    @State private var draft: KnowledgeRenameDraft
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    private let pressesRename: Bool

    init(file: KnowledgeFile, admin: Bool, hub: KnowledgeHub, typed: String? = nil, renames: Bool = false, done: @escaping () -> Void) {
        self.file = file
        self.hub = hub
        self.done = done
        var made = KnowledgeRenameDraft(path: file.path, admin: admin)
        if let typed { made.typed = typed }
        _draft = State(initialValue: made)
        pressesRename = renames
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(KnowledgeWords.renameTitle).sailTitle(.heading).foregroundStyle(Color(look.text)).accessibilityAddTraits(.isHeader)
            TextField(KnowledgeWords.namePrompt, text: $draft.typed)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .focused($focused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .onSubmit(rename)
                .disabled(draft.step == .saving)
                .padding(.horizontal, Look.Space.m)
                .frame(minHeight: Look.Size.bar)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .accessibilityLabel(KnowledgeWords.name)
                .accessibilityIdentifier("knowledge-rename-field")
            Text(draft.note ?? " ")
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(draft.note == nil)
                .accessibilityIdentifier("knowledge-rename-refused")
            Button(action: rename) {
                BusyLabel(KnowledgeWords.rename, busy: draft.step == .saving, saying: KnowledgeWords.renaming).frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(kind: .primary, look: look))
            .disabled(draft.target == nil || draft.step == .saving)
            .accessibilityIdentifier("knowledge-rename")
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.l)
        .easesSteps(on: draft.note)
        .fittedSheet(first: 220)
        .onAppear {
            focused = !pressesRename
            if pressesRename { rename() }
        }
        .accessibilityIdentifier("knowledge-rename-sheet")
    }

    private func rename() {
        guard let client = hub.reach(), let path = draft.send() else { return }
        let endpoint: Endpoint<KnowledgeSaved>
        do throws(SailError) {
            endpoint = try .renameKnowledge(file.id, to: path, expectedRevision: file.revision)
        } catch {
            draft.refused(KnowledgeSaid.words(error))
            return
        }
        Task {
            do throws(SailError) {
                let renamed = try await client.send(endpoint)
                hub.moved(from: file, to: renamed.file)
                done()
            } catch {
                draft.refused(KnowledgeSaid.words(error))
            }
        }
    }
}
