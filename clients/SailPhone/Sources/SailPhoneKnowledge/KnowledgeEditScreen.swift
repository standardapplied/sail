import Combine
import SailAPI
import SailDesign
import SailPanels
import SailPhoneComputer
import SailPhoneSession
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// A knowledge file's raw editor, or a new file's (WIRE.md 4zu): its words in the code face with the system's keyboard and nothing over
/// it. The bar, as Slack's editor has it: Back, a glass group of Undo and Redo (enabled as the undo manager says), the file's name in
/// the middle, and at its end a filled ink circle with a check that saves, busy in place, and quiet until something changed.
///
/// The file is read exactly as stored (``reading(_:)``, WIRE.md 4zw AA6), and a save sends the words whole over the revision they were
/// read at (``KnowledgeDraft``), so no byte the person did not touch changes. Where someone wrote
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
    let person: String
    let launch: KnowledgeLaunch
    @State private var draft: KnowledgeDraft?
    @State private var editing: MarkdownEditing?
    @State private var plain: PlainTextEditing?
    @State private var asksDiscard = false
    @State private var moreShown = false
    @State private var failure: String?
    /// Why the file is not opened to edit: too large for a phone, or not read exactly.
    @State private var closed: String?
    @State private var asksLeave = false
    @State private var asksReplace = false
    @State private var asksTheirs = false
    @State private var canUndo = false
    @State private var canRedo = false
    @State private var launched = false
    @State private var watcher = EditWatcher()
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undo
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var name: String {
        DiffFacts.split(path).name
    }

    /// A Markdown file is edited as rich text or as its Markdown text; any other file as its raw text.
    private var markdown: Bool {
        KnowledgeKind(path) == .markdown
    }

    var body: some View {
        asks(framed)
            .accessibilityIdentifier("knowledge-edit-page")
    }

    /// What the page shows: the editor under any notice, or why the file is not read, or its loading shape.
    private var page: some View {
        VStack(spacing: 0) {
            if let draft {
                notice(draft)
                if let editing {
                    MarkdownEditorView(editing: editing)
                        .ignoresSafeArea(.keyboard)
                        .opacity(editing.opened ? 1 : 0)
                        .accessibilityLabel(name)
                } else {
                    raw
                }
            } else if let closed {
                PageLine(words: closed).padding(.top, Look.Space.l).accessibilityIdentifier("knowledge-edit-closed")
                Spacer()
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
    }

    /// The page in its bar, its More menu over it, the discard asked and the link sheet.
    private var framed: some View {
        page
        .easesSteps(on: draft?.notice)
        .easesSteps(on: draft?.refusal)
        .background(Color(look.surface).ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar { bar }
        .overlay(alignment: .topTrailing) { moreMenu }
        .confirmationDialog(MarkdownWords.discardAsk, isPresented: $asksDiscard, titleVisibility: .visible) {
            Button(MarkdownWords.discard, role: .destructive) { discardChanges() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(MarkdownWords.discardNote)
        }
        .sheet(item: Binding(get: { editing?.linkAsk }, set: { editing?.linkAsk = $0 })) { ask in
            MarkdownLinkSheet(ask: ask) { address in editing?.link(address, for: ask) }
        }
    }

    /// What the page asks and hears: the person's look and type size, the undo's steps, leaving, replacing, using theirs.
    private func asks(_ framed: some View) -> some View {
        framed
        .onChange(of: scheme) { _, _ in redress() }
        .onChange(of: typeSize) { _, _ in redress() }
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
    }

    /// A file that is not Markdown: UIKit's text view in the code face with the system's keyboard and nothing over it, its words kept as
    /// given (``PlainTextEditing``).
    @ViewBuilder private var raw: some View {
        if let plain {
            PlainEditorView(editing: plain)
                .accessibilityLabel(name)
        }
    }

    /// The editor's More: the other way to edit a Markdown file, and Discard changes (asked first).
    @ViewBuilder private var moreMenu: some View {
        if moreShown {
            ZStack(alignment: .topTrailing) {
                Color.clear.contentShape(Rectangle()).onTapGesture { moreShown = false }.accessibilityHidden(true)
                EditorMenu(groups: moreRows) { id in picked(id) }
                    .padding(.trailing, Look.Space.l)
                    .padding(.top, Look.Space.xs)
                    .transition(.opacity)
                    .accessibilityAction(.escape) { moreShown = false }
                    .accessibilityIdentifier("knowledge-edit-menu")
            }
        }
    }

    private var moreRows: [[EditorMenuRow]] {
        var first: [EditorMenuRow] = []
        if let editing {
            let rich = editing.mode == .rich
            first.append(EditorMenuRow(id: "mode", symbol: rich ? .code : .docText, title: rich ? MarkdownWords.editAsMarkdown : MarkdownWords.editAsRich))
        }
        let discard = [EditorMenuRow(id: "discard", symbol: .close, title: MarkdownWords.discard, destroys: true)]
        return first.isEmpty ? [discard] : [first, discard]
    }

    private func picked(_ id: String) {
        moreShown = false
        switch id {
        case "mode":
            guard let editing else { return }
            let next: MarkdownMode = editing.mode == .rich ? .text : .rich
            EditorModeMemory.remember(next, for: person)
            Task { await editing.show(next) }
        case "discard":
            if draft?.changed == true { asksDiscard = true } else { dismiss() }
        default:
            break
        }
    }

    /// The person let their changes go: the page goes back, the file as it was saved.
    private func discardChanges() {
        shell?.releaseUnsaved(watcher)
        dismiss()
    }

    private func redress() {
        plain?.dress(look: look, traits: UITraitCollection.current)
        guard let editing else { return }
        let dress = MarkdownDress(look: look, traits: UITraitCollection.current)
        Task { await editing.redress(dress) }
    }

    /// The bar: where the file is not opened to edit (``closed``) it is Back and the name alone, so nothing dead is drawn.
    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: leave) { BarSymbol.back.image }
                .tip("Back")
                .accessibilityLabel("Back")
                .accessibilityIdentifier("knowledge-edit-back")
        }
        if closed == nil {
            ToolbarSpacer(.fixed, placement: .topBarLeading)
            ToolbarItemGroup(placement: .topBarLeading) {
                Button { if let editing { editing.undo() } else { (plain?.view.undoManager ?? undo)?.undo() } } label: { EditGlyph(symbol: .undo) }
                    .disabled(!(editing?.canUndo ?? canUndo))
                    .tip("Undo")
                    .accessibilityLabel("Undo")
                    .accessibilityIdentifier("knowledge-undo")
                Button { if let editing { editing.redo() } else { (plain?.view.undoManager ?? undo)?.redo() } } label: { EditGlyph(symbol: .redo) }
                    .disabled(!(editing?.canRedo ?? canRedo))
                    .tip("Redo")
                    .accessibilityLabel("Redo")
                    .accessibilityIdentifier("knowledge-redo")
            }
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                BarTitle(name)
                if let editing, editing.mode == .text {
                    Text(MarkdownWords.markdown)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
        .sharedBackgroundVisibility(.hidden)
        if closed == nil {
            ToolbarItem(placement: .topBarTrailing) {
                Button { moreShown.toggle() } label: { BarSymbol.more.image }
                    .disabled(draft == nil)
                    .tip(KnowledgeWords.more)
                    .accessibilityLabel(KnowledgeWords.more)
                    .accessibilityIdentifier("knowledge-edit-more")
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                SaveDisc(busy: draft?.step == .saving, ready: draft?.saves == true && Self.sends(editing), action: save)
            }
            .sharedBackgroundVisibility(.hidden)
        }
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
        closed = nil
        guard let file else {
            arrived(KnowledgeDraft(scope: scope, path: path))
            return
        }
        guard let client = hub.reach() else { return }
        do throws(SailError) {
            switch Self.opening(try await client.send(Self.reading(file)), scope: scope) {
            case let .draft(made): arrived(made)
            case let .closed(words): (draft, editing, plain, closed) = (nil, nil, nil, words)
            }
        } catch {
            failure = KnowledgeSaid.words(error)
        }
    }

    private func arrived(_ made: KnowledgeDraft) {
        var made = made
        if !launched, let typed = launch.typed { made.text = typed }
        draft = made
        if markdown { openRich(made.text) } else { openPlain(made.text) }
        guard !launched else { return }
        launched = true
        if launch.saves { save() }
    }

    /// A Markdown file's editor, opened in the person's last choice of rich text or Markdown text on this device.
    private func openRich(_ words: String) {
        let made = editing ?? MarkdownEditing(mode: launch.mode ?? EditorModeMemory.mode(for: person))
        made.touched = { [draft = $draft] in
            guard let held = draft.wrappedValue, !held.changed || held.step == .saving else { return }
            draft.wrappedValue?.touch()
        }
        made.saves = { [draft = $draft, editing = made] in
            guard draft.wrappedValue?.saves == true, Self.sends(editing) else { return }
            save()
        }
        made.returned = { [draft = $draft] words in draft.wrappedValue?.returned(to: words) }
        editing = made
        let dress = MarkdownDress(look: look, traits: UITraitCollection.current)
        Task {
            await made.open(words, dress: dress)
            if launch.typed == nil || launch.select != nil { made.view.becomeFirstResponder() }
            if let select = launch.select { made.select(select) }
            if launch.styles { made.stylesShown = true }
            if launch.linking { made.perform(.link) }
            if launch.moreMenu { moreShown = true }
        }
    }

    /// Any other file's editor: its words as given, a change told to the draft once.
    private func openPlain(_ words: String) {
        let made = plain ?? PlainTextEditing()
        made.touched = { [draft = $draft] in
            guard let held = draft.wrappedValue, !held.changed || held.step == .saving else { return }
            draft.wrappedValue?.touch()
        }
        made.open(words, look: look, traits: UITraitCollection.current)
        plain = made
        if launch.typed == nil { made.view.becomeFirstResponder() }
    }

    private func steps() {
        let steps = plain?.view.undoManager ?? undo
        canUndo = steps?.canUndo == true
        canRedo = steps?.canRedo == true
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

    /// Whether a save may read the words: never from a Markdown editor still opening, whose text view holds nothing yet.
    static func sends(_ editing: MarkdownEditing?) -> Bool {
        editing?.opened ?? true
    }

    private func send() {
        guard var held = draft, Self.sends(editing), let client = hub.reach() else { return }
        if held.changed, let words = editing?.text ?? plain?.text { held.text = words }
        let write = held.save()
        draft = held
        guard let write else { return }
        let endpoint: Endpoint<KnowledgeSaved>
        do throws(SailError) {
            endpoint = try .writeKnowledge(held.scope, path: held.path, content: write.content, expectedRevision: write.over)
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

    /// What a read opens: a draft of it, or, where it is too large for a phone or not the file exactly, why not.
    enum Opening: Equatable {
        case draft(KnowledgeDraft)
        case closed(String)
    }

    static func opening(_ read: KnowledgeRead, scope: KnowledgeScope) -> Opening {
        if let words = KnowledgeDraft.refusal(opening: read) { return .closed(words) }
        return .draft(KnowledgeDraft(scope: scope, path: read.file.path, file: read.file.id, revision: read.file.revision, content: read.content))
    }

    /// The read an editor opens: the file exactly as stored, so a save of it changes nothing the person did not touch.
    static func reading(_ file: String) -> Endpoint<KnowledgeRead> {
        .exactKnowledgeFile(file)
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
