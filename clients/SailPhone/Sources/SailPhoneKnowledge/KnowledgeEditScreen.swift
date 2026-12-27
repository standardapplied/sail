import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// A knowledge file's raw editor, or a new file's (WIRE.md 4zu): its words in the code face with the system's keyboard and nothing over
/// it. The bar, as Slack's editor has it: Back, a glass group of Undo and Redo, the file's name in the middle, and at its end a filled ink
/// circle with a check that saves, busy in place, and quiet until something changed. A save sends the revision the words were read at
/// (``KnowledgeDraft``): where someone wrote between, the server refuses it, the person's words stay, and a notice under the bar says
/// who, with their change to see. Any other refusal is said there in the server's words. Back with unsaved words asks first.
struct KnowledgeEditScreen: View {
    let session: PhoneSession
    let hub: KnowledgeHub
    let scope: KnowledgeScope
    let file: String?
    let path: String
    let launch: KnowledgeLaunch
    @State private var draft: KnowledgeDraft?
    @State private var failure: String?
    @State private var asksLeave = false
    @State private var canUndo = false
    @State private var canRedo = false
    @State private var launched = false
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undo

    private var name: String {
        DiffFacts.split(path).name
    }

    var body: some View {
        VStack(spacing: 0) {
            if let draft {
                notice(draft)
                TextEditor(text: Binding(get: { self.draft?.text ?? "" }, set: { self.draft?.text = $0 }))
                    .sailMono(.code)
                    .foregroundStyle(Color(look.text))
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focused)
                    .padding(.horizontal, Look.Space.m)
                    .accessibilityLabel(name)
                    .accessibilityIdentifier("knowledge-editor")
            } else if let failure {
                KnowledgeLack(title: KnowledgeWords.fileUnread, words: failure, action: Said.tryAgain) { Task { await load() } }
                Spacer()
            } else {
                TouchLoader(Array(repeating: .list(level: 0, glyph: false), count: 10), waitsOn: "Waiting for the server", said: KnowledgeWords.readingFile)
                    .padding(.horizontal, Look.Space.xl)
                    .padding(.top, Look.Space.l)
                Spacer()
            }
        }
        .easesSteps(on: draft?.notice)
        .easesSteps(on: draft?.refusal)
        .background(Color(look.surface).ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar { bar }
        .onChange(of: draft?.text) { _, _ in
            canUndo = undo?.canUndo == true
            canRedo = undo?.canRedo == true
        }
        .alert(KnowledgeWords.leave, isPresented: $asksLeave) {
            Button(KnowledgeWords.discard, role: .destructive) { dismiss() }
            Button(KnowledgeWords.keepEditing, role: .cancel) {}
        } message: {
            Text(KnowledgeWords.leaveNote)
        }
        .task { if draft == nil { await load() } }
        .accessibilityIdentifier("knowledge-edit-page")
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: leave) { BarSymbol.back.image }
                .tip("Back")
                .accessibilityLabel("Back")
                .accessibilityIdentifier("knowledge-edit-back")
        }
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItemGroup(placement: .topBarLeading) {
            Button { step(back: true) } label: { Image(systemName: Symbol.undo.rawValue).font(TouchFont.symbol(points: BarSymbolShape.square.points, weight: .medium)).imageScale(.large) }
                .disabled(!canUndo)
                .tip("Undo")
                .accessibilityLabel("Undo")
                .accessibilityIdentifier("knowledge-undo")
            Button { step(back: false) } label: { Image(systemName: Symbol.redo.rawValue).font(TouchFont.symbol(points: BarSymbolShape.square.points, weight: .medium)).imageScale(.large) }
                .disabled(!canRedo)
                .tip("Redo")
                .accessibilityLabel("Redo")
                .accessibilityIdentifier("knowledge-redo")
        }
        ToolbarItem(placement: .principal) {
            BarTitle(name).accessibilityAddTraits(.isHeader)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .topBarTrailing) {
            SaveDisc(busy: draft?.step == .saving, ready: draft?.saves == true, action: save)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    /// Someone else's write, or the server's refusal, under the bar; nothing while there is neither.
    @ViewBuilder private func notice(_ draft: KnowledgeDraft) -> some View {
        if let notice = draft.notice, let file = draft.file {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: Look.Space.xs) {
                    Text(notice.words).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                    Button(KnowledgeWords.seeTheirChange) {
                        shell?.push(.knowledge(.diff(file: file, path: path, from: notice.from, to: notice.to)))
                    }
                    .sailText(.small.weighted(.semibold))
                    .foregroundStyle(Color(look.text))
                    .buttonStyle(.plain)
                    .frame(minHeight: Look.Size.controlRegular)
                    .accessibilityIdentifier("knowledge-see-their-change")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Look.Space.m)
            .padding(.top, Look.Space.m)
            .padding(.bottom, Look.Space.xs)
            .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
            .padding(.horizontal, Look.Space.l)
            .padding(.top, Look.Space.xs)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("knowledge-conflict")
        } else if let refusal = draft.refusal {
            Text(refusal)
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Look.Space.m)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .padding(.horizontal, Look.Space.l)
                .padding(.top, Look.Space.xs)
                .accessibilityIdentifier("knowledge-save-refused")
        }
    }

    private func load() async {
        failure = nil
        guard let file else {
            arrived(KnowledgeDraft(scope: scope, path: path))
            return
        }
        guard let client = hub.reach() else { return }
        do throws(SailError) {
            let read = try await client.send(.knowledgeFile(file))
            arrived(KnowledgeDraft(scope: scope, path: read.file.path, file: read.file.id, revision: read.file.revision, content: read.content))
        } catch {
            failure = KnowledgeSaid.words(error)
        }
    }

    private func arrived(_ made: KnowledgeDraft) {
        var made = made
        if !launched, let typed = launch.typed { made.text = typed }
        draft = made
        focused = launch.typed == nil
        guard !launched else { return }
        launched = true
        if launch.saves { save() }
    }

    private func step(back: Bool) {
        if back { undo?.undo() } else { undo?.redo() }
        canUndo = undo?.canUndo == true
        canRedo = undo?.canRedo == true
    }

    private func leave() {
        if draft?.changed == true { asksLeave = true } else { dismiss() }
    }

    private func save() {
        guard var held = draft, let expected = held.save(), let client = hub.reach() else { return }
        draft = held
        let content = held.text
        let endpoint: Endpoint<KnowledgeSaved>
        do throws(SailError) {
            endpoint = try .writeKnowledge(held.scope, path: held.path, content: content, expectedRevision: expected)
        } catch {
            held.refused(KnowledgeSaid.words(error))
            draft = held
            return
        }
        Task {
            do throws(SailError) {
                switch try await client.writeKnowledge(endpoint) {
                case let .saved(file):
                    draft?.saved(file, content: content)
                    hub.saved(file)
                case let .conflict(conflict):
                    draft?.conflicted(conflict)
                }
            } catch {
                draft?.refused(KnowledgeSaid.words(error))
            }
        }
    }
}

/// The editor's save: a filled ink circle with a check, a finger's size; busy, the spinner in place of the check; quiet (dimmed, and
/// not pressable) until there is something to save.
private struct SaveDisc: View {
    let busy: Bool
    let ready: Bool
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color(look.inverse))
                if busy {
                    ProgressView().controlSize(.small).tint(Color(look.onInverse))
                } else {
                    Image(systemName: Symbol.check.rawValue)
                        .sailSymbol(.l, weight: .semibold)
                        .foregroundStyle(Color(look.onInverse))
                }
            }
            .frame(width: Look.Size.bar, height: Look.Size.bar)
            .opacity(ready || busy ? 1 : Look.dim)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(ready && !busy)
        .tip(KnowledgeWords.save)
        .accessibilityAddTraits(ready && !busy ? [] : .isStaticText)
        .accessibilityLabel(busy ? KnowledgeWords.saving : KnowledgeWords.save)
        .accessibilityIdentifier("knowledge-save")
    }
}
