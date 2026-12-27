import Combine
import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// A knowledge file's raw editor, or a new file's (WIRE.md 4zu): its words in the code face with the system's keyboard and nothing over
/// it. The bar, as Slack's editor has it: Back, a glass group of Undo and Redo (enabled as the undo manager says), the file's name in
/// the middle, and at its end a filled ink circle with a check that saves, busy in place, and quiet until something changed.
///
/// A save sends the revision the words were read at (``KnowledgeDraft``), whole where the server's read is the file byte for byte, else
/// only the changed lines (sail-plan/BACKEND-GAPS.md AA6); a file the server would not read whole is not opened. Where someone wrote
/// between, the person's words stay and a notice under the bar says who, with their change to see and Use theirs (asked first); the
/// check then asks before it replaces their change. A 409 for another file than this one (moved, or a new file at its path) is said, and
/// nothing is sent again. Any other refusal is said there in the server's words. Leaving with words not saved asks first, whatever
/// takes the page away (its Back, a place chosen elsewhere: the shell asks this page, ``UnsavedWork``).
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
    @State private var asksReplace = false
    @State private var asksTheirs = false
    @State private var canUndo = false
    @State private var canRedo = false
    @State private var launched = false
    @State private var watcher = EditWatcher()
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
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup)) { _ in steps() }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)) { _ in steps() }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)) { _ in steps() }
        .alert(KnowledgeWords.leave, isPresented: $asksLeave) {
            Button(KnowledgeWords.discard, role: .destructive) { discard() }
            Button(KnowledgeWords.keepEditing, role: .cancel) { watcher.leave = nil }
        } message: {
            Text(KnowledgeWords.leaveNote)
        }
        .confirmationDialog(KnowledgeWords.replaceAsk(draft?.notice?.who), isPresented: $asksReplace, titleVisibility: .visible) {
            Button(KnowledgeWords.replace, role: .destructive) { send() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(KnowledgeWords.replaceNote)
        }
        .confirmationDialog(KnowledgeWords.useTheirs + "?", isPresented: $asksTheirs, titleVisibility: .visible) {
            Button(KnowledgeWords.useTheirs, role: .destructive) { Task { await load() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(KnowledgeWords.useTheirsNote)
        }
        .onChange(of: draft?.notice != nil) { _, told in
            if told, launch.replaces { save() }
        }
        .onAppear(perform: guardWords)
        .onDisappear { if let shell { shell.releaseUnsaved(watcher) } }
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
            Button { undo?.undo() } label: { EditGlyph(symbol: .undo) }
                .disabled(!canUndo)
                .tip("Undo")
                .accessibilityLabel("Undo")
                .accessibilityIdentifier("knowledge-undo")
            Button { undo?.redo() } label: { EditGlyph(symbol: .redo) }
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

    /// Someone else's write, or a refusal, under the bar; nothing while there is neither.
    @ViewBuilder private func notice(_ draft: KnowledgeDraft) -> some View {
        if let notice = draft.notice, let file = draft.file {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                Text(notice.words).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Look.Space.l) {
                    Button(KnowledgeWords.seeTheirChange) {
                        shell?.push(.knowledge(.diff(file: file, path: path, from: notice.from, to: notice.to)))
                    }
                    .sailText(.small.weighted(.semibold))
                    .foregroundStyle(Color(look.text))
                    .accessibilityIdentifier("knowledge-see-their-change")
                    Button(KnowledgeWords.useTheirs) { asksTheirs = true }
                        .sailText(.small.weighted(.medium))
                        .foregroundStyle(Color(look.textSecondary))
                        .accessibilityIdentifier("knowledge-use-theirs")
                }
                .buttonStyle(.plain)
                .frame(minHeight: Look.Size.controlRegular)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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

    /// The shell asks this page before anything takes it off its path while it holds words not saved.
    private func guardWords() {
        watcher.page = .knowledge(.edit(scope, file: file, path: path))
        watcher.holds = { [draft = $draft] in draft.wrappedValue?.changed == true }
        watcher.ask = { [asks = $asksLeave, watcher] leave in
            watcher.leave = leave
            asks.wrappedValue = true
        }
        shell?.guardUnsaved(watcher)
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
            guard !read.truncated else {
                failure = KnowledgeWords.tooLongToEdit
                return
            }
            let made = KnowledgeDraft(
                scope: scope, path: read.file.path, file: read.file.id, revision: read.file.revision, content: read.content, sizeBytes: read.file.sizeBytes
            )
            arrived(made)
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

    private func steps() {
        canUndo = undo?.canUndo == true
        canRedo = undo?.canRedo == true
    }

    private func leave() {
        if draft?.changed == true { asksLeave = true } else { dismiss() }
    }

    /// The person let their words go: whatever was taking the page away goes on, or the page goes back.
    private func discard() {
        shell?.releaseUnsaved(watcher)
        if let leave = watcher.leave {
            watcher.leave = nil
            leave()
        } else {
            dismiss()
        }
    }

    /// The check: past a notice of someone else's write, asked first.
    private func save() {
        if draft?.notice != nil { asksReplace = true } else { send() }
    }

    private func send() {
        guard var held = draft else { return }
        let write = held.save()
        draft = held
        guard let write, let client = hub.reach() else { return }
        let endpoint: Endpoint<KnowledgeSaved>
        do throws(SailError) {
            endpoint = try Self.endpoint(write, of: held)
        } catch {
            held.refused(KnowledgeSaid.words(error))
            draft = held
            return
        }
        Task {
            do throws(SailError) {
                switch try await client.writeKnowledge(endpoint) {
                case let .saved(file):
                    draft?.saved(file)
                    hub.saved(file)
                case let .conflict(conflict):
                    await conflicted(conflict, client: client)
                }
            } catch {
                draft?.refused(KnowledgeSaid.words(error))
            }
        }
    }

    /// A 409: told as someone else's write where this file is still at this path; said as a move where it is not (the save went to
    /// another file, or to none).
    private func conflicted(_ conflict: KnowledgeConflict, client: SailClient) async {
        guard let id = draft?.file, let at = draft?.path else {
            draft?.conflicted(conflict)
            return
        }
        let still: Bool
        do throws(SailError) {
            still = try await client.send(.knowledgeFile(id, from: 1, count: 1)).file.path == at
        } catch {
            still = false
        }
        if still { draft?.conflicted(conflict) } else { draft?.refused(KnowledgeWords.moved(at)) }
    }

    static func endpoint(_ write: KnowledgeDraft.Write, of draft: KnowledgeDraft) throws(SailError) -> Endpoint<KnowledgeSaved> {
        switch write {
        case let .whole(content, over):
            try .writeKnowledge(draft.scope, path: draft.path, content: content, expectedRevision: over)
        case let .lines(span, over):
            try .writeKnowledge(draft.scope, path: draft.path, replacing: span.old, with: span.new, expectedRevision: over)
        }
    }
}

/// What the shell asks of the editor (``UnsavedWork``): its page, whether it holds words not saved, and the ask, with the leave the
/// person's Discard goes on with.
@MainActor
final class EditWatcher: UnsavedWork {
    var page = PhoneDestination.home
    var holds: @MainActor () -> Bool = { false }
    var ask: @MainActor (_ leave: @escaping @MainActor () -> Void) -> Void = { _ in }
    var leave: (@MainActor () -> Void)?

    var holdsUnsaved: Bool {
        holds()
    }

    func askToLeave(_ leave: @escaping @MainActor () -> Void) {
        ask(leave)
    }
}

/// Undo or Redo in the bar, at a bar glyph's size.
private struct EditGlyph: View {
    let symbol: Symbol

    var body: some View {
        Image(systemName: symbol.rawValue)
            .font(TouchFont.symbol(points: BarSymbolShape.square.points, weight: .medium))
            .imageScale(.large)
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
