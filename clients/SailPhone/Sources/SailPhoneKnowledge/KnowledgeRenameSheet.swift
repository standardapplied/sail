import SailAPI
import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// A knowledge file's rename (WIRE.md 4zw, AA2), asked on a fitted sheet: "Rename file", its name in the field (its folder kept), why
/// a name cannot be one or the server's refusal under it (its line held from the first frame, so the sheet keeps its height), and
/// Rename, the primary, busy in place while it goes and quiet until the name makes a new path. It sends the revision the page read, so
/// a write between is never moved unseen: refused for it (4zy, AC6), the notice in the line's place says who changed the file while the
/// person was looking, with See their change (the sheet goes, their change opens), and the file is read again, so a rename asked once
/// more is over what the person now sees, in the folder it is in now. Renamed, the sheet goes and the file's page and folders read it
/// again.
struct KnowledgeRenameSheet: View {
    let file: KnowledgeFile
    let hub: KnowledgeHub
    /// See their change asked: the change, and the name typed, kept for when the sheet is asked again.
    let see: (KnowledgeNotice, String) -> Void
    let done: () -> Void
    @State private var draft: KnowledgeRenameDraft
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    private let pressesRename: Bool

    init(
        file: KnowledgeFile, admin: Bool, hub: KnowledgeHub, typed: String? = nil, renames: Bool = false, see: @escaping (KnowledgeNotice, String) -> Void,
        done: @escaping () -> Void
    ) {
        self.file = file
        self.hub = hub
        self.see = see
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
            told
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
        .easesSteps(on: draft.notice)
        .fittedSheet(first: 220)
        .onAppear {
            focused = !pressesRename
            if pressesRename { rename() }
        }
        .onChange(of: file.path) { _, now in draft.reread(now) }
        .accessibilityIdentifier("knowledge-rename-sheet")
    }

    /// Under the field: someone else's change told, and why the name cannot be one or the server's refusal; the line held empty where
    /// nothing is told.
    @ViewBuilder private var told: some View {
        if let notice = draft.notice {
            KnowledgeNoticeView(notice: notice) { see(notice, draft.typed) }
        }
        if draft.notice == nil || draft.note != nil {
            Text(draft.note ?? " ")
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(draft.note == nil)
                .accessibilityIdentifier("knowledge-rename-refused")
        }
    }

    private func rename() {
        guard let client = hub.reach(), let path = draft.send() else { return }
        let shown = file
        let endpoint: Endpoint<KnowledgeSaved>
        do throws(SailError) {
            endpoint = try .renameKnowledge(shown.id, to: path, expectedRevision: shown.revision)
        } catch {
            draft.refused(KnowledgeSaid.words(error))
            return
        }
        Task {
            do throws(SailError) {
                switch try await client.writeKnowledge(endpoint) {
                case let .saved(renamed):
                    hub.moved(from: shown, to: renamed)
                    done()
                case let .conflict(conflict):
                    draft.conflicted(conflict, shown: shown.revision)
                    hub.outdated(shown.id, at: conflict.currentRevision)
                }
            } catch {
                draft.refused(KnowledgeSaid.words(error))
            }
        }
    }
}
