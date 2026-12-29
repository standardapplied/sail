import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchEditor
import SailTouchLook
import SwiftUI

/// One skill's page, or a new one's (drawing `SkillEdit`, ``SkillForm``): grouped cards on the page's ground. Its slug in the bar
/// over "Company skill · version 4", ⋯ (History; Delete skill, asked first, for one who may write it) and the filled ink check that
/// saves, busy in place and quiet until something changed that may be saved. Then Name and Says when to use it, each opening a small
/// sheet, a new skill's slug made from its name, and for a company skill Every channel (an admin's to change) with its line; Attached to,
/// with Attach to a channel (or, where every channel takes it, that one line); and The skill, its Markdown drawn as a document with Edit,
/// which opens it in the Markdown editor. Refusals are said under what they are about in the server's words; someone else's write of a
/// part the person changed is told under the bar with their version to see, and the check then asks before it replaces their change.
/// Leaving with changes not saved asks first, whatever takes the page away (``UnsavedWork``). Nothing is offered to one who may not do it.
struct SkillScreen: View {
    let session: PhoneSession
    let page: SkillPage
    let standing: @MainActor () -> AgentsStanding
    let drafts: SkillDrafts
    let launch: SkillLaunch
    @State private var holds: ConfigureHolds
    @State private var draft: SkillDraft?
    @State private var watcher = EditWatcher()
    @State private var asked: SkillAsk?
    @State private var field: SkillField?
    @State private var picking = false
    @State private var launched = false
    /// Back was pressed while a save was on its way: the page goes once it lands, and stays to say why where it did not.
    @State private var leaving = false
    /// Their change as it stood when Replace was asked: confirmed against a newer one, it is asked again.
    @State private var askedOver: SkillValues?
    /// The skeleton of the first read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toasts) private var toasts

    init(session: PhoneSession, page: SkillPage, standing: @escaping @MainActor () -> AgentsStanding, drafts: SkillDrafts, launch: SkillLaunch = SkillLaunch()) {
        self.session = session
        self.page = page
        self.standing = standing
        self.drafts = drafts
        self.launch = launch
        _holds = State(initialValue: ConfigureHolds(store: session.store, kinds: ConfigurePanelModel.Page.skills.foundations))
    }

    private var place: PhoneDestination {
        switch page {
        case let .open(id): .configure(.skill(id))
        case let .new(scope): .configure(.newSkill(scope))
        }
    }

    var body: some View {
        Watching(session, [.skills, .me]) { store in
            content(store)
                .onChange(of: store.skillWrites[draft?.key ?? SkillKey(.company, id: nil)]) { _, write in landed(write) }
                .onChange(of: store.foundations.skills?.value != nil && store.foundations.personalSkills?.value != nil) { _, _ in open() }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar { bar }
        .easesSteps(on: draft?.form.notice)
        .feels(ConfigureWrite(underWay: draft?.form.step == .saving, refused: draft?.form.refusal != nil))
        .onChange(of: draft?.form.notice != nil) { _, told in if told, launch.replaces { save() } }
        .onChange(of: draft?.form.step) { _, step in if step == .editing, leaving { landedLeaving() } }
        .modifier(SkillAsks(asked: $asked, draft: draft, act: act))
        .sheet(item: $field) { field in
            if let draft { SkillFieldSheet(field: field, draft: draft) }
        }
        .sheet(isPresented: $picking) {
            SkillAttachSheet(channels: session.store.me?.channels ?? []) { channel in attach(channel) }
        }
        .onAppear {
            holds.appear()
            open()
            guardWords()
        }
        .onDisappear {
            holds.disappear()
            letGoFailedDelete()
        }
        .accessibilityIdentifier("configure-skill")
    }

    private var title: String {
        guard let form = draft?.form else { return ConfigurePlace.skill("").title }
        return form.id == nil ? SkillFormWords.newSkill : form.slug
    }

    // MARK: The page

    @ViewBuilder private func content(_ store: SessionStore) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let draft {
                    SkillCards(draft: draft, store: store, open: openText, pick: pick, attach: { picking = true }, see: seeTheirs, useTheirs: { asked = .useTheirs })
                        .transition(TouchLoader.arrival(arrived))
                } else {
                    unread(store)
                }
            }
            .padding(.horizontal, TouchCard.side)
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// While the skill is not held: its list read, could not be, or the skill gone.
    @ViewBuilder private func unread(_ store: SessionStore) -> some View {
        if case let .open(id) = page {
            let model = SkillPageModel(id, read: store.foundations.skills, personal: store.foundations.personalSkills, now: Date())
            switch model.state {
            case .reading, .shown: ConfigureLoader(rows: 3, said: FoundationWords.reading(FoundationWords.skills)) { arrived = true }
            case let .failed(words, again):
                ConfigureLack(title: FoundationWords.unread(FoundationWords.skills), words: words, retry: again ? { store.readFoundationsAgain() } : nil)
                    .transition(TouchLoader.arrival(arrived))
            case .gone: ConfigureLack(title: FoundationWords.skillGone, words: FoundationWords.skillGoneSaid).transition(TouchLoader.arrival(arrived))
            }
        }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: leave) {
                BarSymbol.back.image.busy(leaving, side: TouchBusyMark.bar)
            }
            .disabled(leaving)
            .tip("Back")
            .accessibilityLabel(leaving ? MarkdownWords.saving : "Back")
            .accessibilityIdentifier("skill-back")
        }
        BarTitleItem(title, detail: draft.map { SkillFormWords.kind($0.form.scope, version: $0.form.base.version) })
        if let draft, draft.form.id != nil, !draft.form.gone {
            ToolbarItem(placement: .topBarTrailing) {
                SkillMore(writes: draft.form.may.writes, busy: deleting, blocked: draft.busy) { picked in
                    switch picked {
                    case .history: if let id = draft.form.id { shell?.push(.configure(.skillHistory(id))) }
                    case .delete: asked = .delete
                    }
                }
            }
        }
        if let draft, draft.form.may.writes {
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                SaveDisc(busy: draft.form.step == .saving, ready: draft.saves, identifier: "skill-save", action: save)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    private var deleting: Bool {
        guard let key = draft?.key, let write = session.store.skillWrites[key] else { return false }
        return write.kind == .delete && write.underWay
    }

    // MARK: Acts

    /// The draft of this page, made once the skill is held; what the launch asks, once.
    private func open() {
        guard draft == nil, let made = drafts.draft(page, session: session, standing: standing()) else { return }
        draft = made
        guard !launched else { return }
        launched = true
        launch.type(into: made)
        if launch.saves { save() }
        if launch.attaching { picking = true }
        if launch.deleting { asked = .delete }
        if launch.editsText { openText() }
        if launch.names { field = .name }
        if launch.describes { field = .description }
        if launch.deletes { act(.delete) }
        if let channel = launch.attachesTo, let picked = session.store.me?.channels.first(where: { $0.id == channel }) { attach(picked) }
    }

    private func pick(_ picked: SkillField) {
        field = picked
    }

    private func openText() {
        shell?.push(.configure(.skillText(page.key)))
    }

    private func seeTheirs() {
        guard let id = draft?.form.id else { return }
        shell?.push(.configure(.skillText(SkillTextKey.theirs(id))))
    }

    /// The check: past a notice of someone else's write, asked first.
    private func save() {
        guard let draft else { return }
        if draft.form.replaces {
            askedOver = draft.form.notice?.theirs
            asked = .replace
        } else {
            draft.save()
        }
    }

    private func act(_ ask: SkillAsk) {
        guard let draft else { return }
        switch ask {
        case .replace:
            if draft.form.notice?.theirs == askedOver { draft.save() } else { Task { save() } }
        case .useTheirs: draft.useTheirs()
        case .delete: if !draft.busy { session.store.write(.delete, skill: draft.key) }
        case .leave: discard()
        }
    }

    private func attach(_ channel: Channel) {
        picking = false
        guard let draft, !draft.busy else { return }
        session.store.write(.attach(channel: channel.id), skill: draft.key)
    }

    /// A write of this skill that landed: a delete takes the page away; an attach is said by a toast with Undo; a detach is let go; one
    /// of them refused is felt as its words appear.
    private func landed(_ write: SkillWrite?) {
        guard let write, !write.underWay, let draft else { return }
        switch (write.kind, write.outcome) {
        case (.delete, .done):
            session.store.letGo(skillWrite: write.key)
            drafts.release(page)
            shell?.releaseUnsaved(watcher)
            Haptic.play(.done)
            toasts?.show(SkillFormWords.deleted + " " + draft.form.base.name)
            dismiss()
        case let (.attach(channel), .done):
            session.store.letGo(skillWrite: write.key)
            let name = session.store.me?.channels.first { $0.id == channel }?.name ?? ""
            Haptic.play(.done)
            toasts?.show(SkillFormWords.attached(name), action: SkillToastWords.undo) { [store = session.store, toasts] in
                guard store.skillWrites[write.key]?.underWay != true else {
                    toasts?.show(SkillFormWords.cannotUndo)
                    return
                }
                store.write(.detach(channel: channel), skill: write.key)
            }
        case let (.attach(channel), .already):
            session.store.letGo(skillWrite: write.key)
            let name = session.store.me?.channels.first { $0.id == channel }?.name ?? ""
            toasts?.show(SkillFormWords.alreadyAttachedPrefix + name)
        case (.detach, .done):
            session.store.letGo(skillWrite: write.key)
        case (.delete, .failed), (.attach, .failed), (.detach, .failed):
            Haptic.play(.refused)
        default:
            break
        }
    }

    // MARK: Leaving

    private func leave() {
        if draft?.form.step == .saving {
            leaving = true
        } else if draft?.form.changed == true || draft?.form.touched == true {
            asked = .leave
        } else {
            drafts.release(page)
            dismiss()
        }
    }

    /// A save asked before Back landed: gone where it took and left nothing unsaved, else the page stays to say why.
    private func landedLeaving() {
        leaving = false
        guard draft?.form.changed == false, draft?.form.touched == false else { return }
        drafts.release(page)
        shell?.releaseUnsaved(watcher)
        dismiss()
    }

    /// A delete that failed is let go as the page goes, so its refusal does not come back on the next visit.
    private func letGoFailedDelete() {
        guard let key = draft?.key, let write = session.store.skillWrites[key], write.kind == .delete, case .failed = write.outcome else { return }
        session.store.letGo(skillWrite: key)
    }

    private func discard() {
        drafts.release(page)
        shell?.releaseUnsaved(watcher)
        if !watcher.goOn() { dismiss() }
    }

    /// The shell asks this page before anything takes it off its path while it holds changes not saved.
    private func guardWords() {
        watcher.page = place
        watcher.holds = { [draft = $draft] in
            guard let held = draft.wrappedValue else { return false }
            return held.form.changed || held.form.touched
        }
        watcher.ask = { [asked = $asked] in
            asked.wrappedValue = .leave
            return true
        }
        shell?.guardUnsaved(watcher)
    }
}

/// What the page asks before it acts: replacing someone else's change, letting the person's go for theirs, deleting the skill, or
/// leaving with changes not saved.
enum SkillAsk: Identifiable, Equatable {
    case replace
    case useTheirs
    case delete
    case leave

    var id: String {
        switch self {
        case .replace: "replace"
        case .useTheirs: "theirs"
        case .delete: "delete"
        case .leave: "leave"
        }
    }
}

/// The page's asks, each in the system's dialog: Replace (destructive) past a notice; Use theirs; Delete, saying which channels lose
/// the skill; Discard or Keep editing.
private struct SkillAsks: ViewModifier {
    @Binding var asked: SkillAsk?
    let draft: SkillDraft?
    let act: (SkillAsk) -> Void

    private func shown(_ ask: SkillAsk) -> Binding<Bool> {
        Binding(get: { asked?.id == ask.id }, set: { if !$0 { asked = nil } })
    }

    func body(content: Content) -> some View {
        let form = draft?.form
        content
            .confirmationDialog(SkillFormWords.replaceAsk(form?.notice?.who), isPresented: shown(.replace), titleVisibility: .visible) {
                Button(SkillFormWords.replace, role: .destructive) { act(.replace) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(SkillFormWords.replaceNote)
            }
            .confirmationDialog(SkillFormWords.useTheirs + "?", isPresented: shown(.useTheirs), titleVisibility: .visible) {
                Button(SkillFormWords.useTheirs, role: .destructive) { act(.useTheirs) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(SkillFormWords.useTheirsNote)
            }
            .confirmationDialog(SkillFormWords.deleteAsk(form?.base.name ?? ""), isPresented: shown(.delete), titleVisibility: .visible) {
                Button(SkillFormWords.delete, role: .destructive) { act(.delete) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(SkillFormWords.deleteNote(form?.scope ?? .company, everyChannel: form?.base.autoAttach == true))
            }
            .alert(FormWords.leave, isPresented: shown(.leave)) {
                Button(FormWords.discard, role: .destructive) { act(.leave) }
                Button(FormWords.keepEditing, role: .cancel) {}
            } message: {
                Text(FormWords.leaveSaid)
            }
    }
}

/// The bar's More of an open skill: History for anyone, Delete skill for one who may write it; busy in place while a delete is on its way.
private struct SkillMore: View {
    enum Picked {
        case history, delete
    }

    let writes: Bool
    let busy: Bool
    /// Another write of the skill is on its way: Delete waits.
    let blocked: Bool
    let pick: (Picked) -> Void

    var body: some View {
        Menu {
            Button(SkillFormWords.history, systemImage: Symbol.clock.rawValue) { pick(.history) }
                .accessibilityIdentifier("skill-history")
            if writes {
                Button(SkillFormWords.deleteSkill, systemImage: Symbol.trash.rawValue, role: .destructive) { pick(.delete) }
                    .disabled(blocked)
                    .accessibilityIdentifier("skill-delete")
            }
        } label: {
            BarSymbol.more.image.busy(busy, side: TouchBusyMark.bar)
        }
        .disabled(busy)
        .tip(SkillFormWords.more)
        .accessibilityLabel(busy ? SkillFormWords.deleting : SkillFormWords.more)
        .accessibilityIdentifier("skill-more")
    }
}

/// What a toast of a skill's page offers.
enum SkillToastWords {
    static let undo = "Undo"
}
