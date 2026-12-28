import SailAPI
import SailChat
import SailDesign
import SailPanels
import SailPhoneComputer
import SailPhoneSession
import SailPhoneShell
import SailTouchChat
import SailTouchEditor
import SailTouchLook
import SwiftUI

/// A skill's text in the Markdown editor, over its page (the shared rich editor, as Knowledge's): the bar, as the knowledge editor's,
/// Back, Undo and Redo, the skill's name over "Markdown" while it is shown as its Markdown text, More (the other way to edit it), and the
/// filled ink check, which saves the whole page (the form is one: Back keeps the words for the page's check). Typing marks the form
/// once; the words are read only where the person touched them, so nothing they did not touch changes. Under the bar: someone else's
/// write told, the server's refusal of the text, and how much of the server's length it uses once near it, before it is hit.
struct SkillTextScreen: View {
    let draft: SkillDraft
    let person: String
    @State private var moreShown = false
    @State private var asksReplace = false
    /// Their change as it stood when Replace was asked: confirmed against a newer one, it is asked again.
    @State private var askedOver: SkillValues?
    @State private var length: String?
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            told
            if let editing = draft.editing {
                MarkdownEditorView(editing: editing)
                    .ignoresSafeArea(.keyboard)
                    .opacity(editing.opened ? 1 : 0)
                    .accessibilityLabel(draft.form.name)
            }
        }
        .easesSteps(on: draft.form.notice)
        .background(Color(look.ground).ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar { bar }
        .overlay(alignment: .topTrailing) { more }
        .sheet(item: Binding(get: { draft.editing?.linkAsk }, set: { draft.editing?.linkAsk = $0 })) { ask in
            MarkdownLinkSheet(ask: ask) { address in draft.editing?.link(address, for: ask) }
        }
        .confirmationDialog(SkillFormWords.replaceAsk(draft.form.notice?.who), isPresented: $asksReplace, titleVisibility: .visible) {
            Button(SkillFormWords.replace, role: .destructive) { if draft.form.notice?.theirs == askedOver { draft.save() } else { Task { save() } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(SkillFormWords.replaceNote)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup)) { _ in measure() }
        .onChange(of: scheme) { _, _ in redress() }
        .onChange(of: typeSize) { _, _ in redress() }
        .onAppear(perform: open)
        .onDisappear { draft.gather() }
        .accessibilityIdentifier("skill-text-page")
    }

    private var title: String {
        draft.form.name.isEmpty ? SkillFormWords.newSkill : draft.form.name
    }

    /// Under the bar: their write, the text's refusal or rule broken, or how much of the length it uses.
    @ViewBuilder private var told: some View {
        let words = [draft.form.refusal(on: .content), draft.form.invalid?.field == .content && draft.form.contentLength > 0 ? draft.form.invalid?.words : nil]
        if let notice = draft.form.notice {
            Text(notice.words)
                .sailText(.small.weighted(.medium))
                .foregroundStyle(Color(look.text))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Look.Space.m)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box, style: .continuous))
                .padding(.horizontal, Look.Space.l)
                .padding(.top, Look.Space.xs)
                .accessibilityIdentifier("skill-text-notice")
        } else if let said = words.compactMap(\.self).first {
            PageLine(words: said, error: true).accessibilityIdentifier("skill-text-refused")
        } else if let length {
            PageLine(words: length).accessibilityIdentifier("skill-text-length")
        }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: back) { BarSymbol.back.image }
                .tip("Back")
                .accessibilityLabel("Back")
                .accessibilityIdentifier("skill-text-back")
        }
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItemGroup(placement: .topBarLeading) {
            Button { draft.editing?.undo() } label: { EditGlyph(symbol: .undo) }
                .disabled(draft.editing?.canUndo != true)
                .tip("Undo")
                .accessibilityLabel("Undo")
                .accessibilityIdentifier("skill-undo")
            Button { draft.editing?.redo() } label: { EditGlyph(symbol: .redo) }
                .disabled(draft.editing?.canRedo != true)
                .tip("Redo")
                .accessibilityLabel("Redo")
                .accessibilityIdentifier("skill-redo")
        }
        BarTitleItem(title, detail: draft.editing?.mode == .text ? MarkdownWords.markdown : nil)
        ToolbarItem(placement: .topBarTrailing) {
            Button { moreShown.toggle() } label: { BarSymbol.more.image }
                .tip(SkillFormWords.more)
                .accessibilityLabel(SkillFormWords.more)
                .accessibilityIdentifier("skill-text-more")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            SaveDisc(busy: draft.form.step == .saving, ready: draft.saves && MarkdownEditing.sends(draft.editing), identifier: "skill-text-save", action: save)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    /// The editor's More: the other way to edit the text.
    @ViewBuilder private var more: some View {
        if moreShown, let editing = draft.editing {
            let rich = editing.mode == .rich
            let rows = [[EditorMenuRow(id: "mode", symbol: rich ? .code : .docText, title: rich ? MarkdownWords.editAsMarkdown : MarkdownWords.editAsRich)]]
            ZStack(alignment: .topTrailing) {
                Color.clear.contentShape(Rectangle()).onTapGesture { moreShown = false }.accessibilityHidden(true)
                EditorMenu(groups: rows) { _ in switchMode(editing) }
                    .padding(.trailing, Look.Space.l)
                    .padding(.top, Look.Space.xs)
                    .transition(.opacity)
                    .accessibilityAction(.escape) { moreShown = false }
                    .accessibilityIdentifier("skill-text-menu")
            }
        }
    }

    private func switchMode(_ editing: MarkdownEditing) {
        moreShown = false
        let next: MarkdownMode = editing.mode == .rich ? .text : .rich
        EditorModeMemory.remember(next, for: person)
        Task { await editing.show(next) }
    }

    /// The draft's editor, made and opened on the form's words the first time, in the person's last choice of rich text or Markdown.
    private func open() {
        if let editing = draft.editing {
            editing.focus()
            return
        }
        let made = MarkdownEditing(mode: EditorModeMemory.mode(for: person))
        made.touched = { [draft] in
            guard !draft.form.touched || draft.form.step == .saving else { return }
            draft.form.touch()
        }
        made.returned = { [draft] words in draft.form.returned(to: words) }
        made.saves = { [draft] in if draft.saves { draft.save() } }
        draft.editing = made
        let words = draft.form.content
        let dress = MarkdownDress(look: look, traits: UITraitCollection.current)
        Task {
            await made.open(words, dress: dress)
            made.focus()
            measure()
        }
    }

    private func redress() {
        guard let editing = draft.editing else { return }
        let dress = MarkdownDress(look: look, traits: UITraitCollection.current)
        Task { await editing.redress(dress) }
    }

    /// How much of the length the text uses, read as a step of typing closes: the words given to the form where touched.
    private func measure() {
        draft.gather()
        length = draft.form.lengthSaid
    }

    private func save() {
        if draft.form.replaces {
            askedOver = draft.form.notice?.theirs
            asksReplace = true
        } else {
            draft.save()
        }
    }

    private func back() {
        draft.gather()
        dismiss()
    }
}

/// Someone else's version of a skill, from the notice on its page: their name and line over their text drawn as a document, read-only.
struct SkillTheirsScreen: View {
    let notice: SkillNotice?
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MarkdownGap.block) {
                if let theirs = notice?.theirs {
                    Text(theirs.name).sailTitle(.heading).foregroundStyle(Color(look.text))
                    if !theirs.description.isEmpty {
                        Text(theirs.description).sailText(.body).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
                    }
                    let blocks = MessageBlocks.split(theirs.content)
                    ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in DocumentBlockView(block, first: index == 0).equatable() }
                }
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.s)
            .padding(.bottom, Look.Space.xxl)
            .textSelection(.enabled)
        }
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(SkillFormWords.theirVersion, detail: notice?.words)
        .accessibilityIdentifier("skill-theirs-page")
    }
}
