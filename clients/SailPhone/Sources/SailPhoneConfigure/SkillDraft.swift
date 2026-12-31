import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailSession
import SailTouchEditor

/// Which skill's page: a skill held, by its id, or a new one of a scope. Its text page and its draft are kept by its key.
enum SkillPage: Hashable {
    case open(String)
    case new(SkillScope)

    /// The key its text page is opened by (``ConfigurePlace/skillText(_:)``).
    var key: String {
        switch self {
        case let .open(id): id
        case let .new(scope): Self.newPrefix + scope.rawValue
        }
    }

    init(key: String) {
        if key.hasPrefix(Self.newPrefix), let scope = SkillScope(rawValue: String(key.dropFirst(Self.newPrefix.count))) {
            self = .new(scope)
        } else {
            self = .open(key)
        }
    }

    private static let newPrefix = "new:"
}

/// One skill's page being edited, shared by the page and its text page: the form (``SkillForm``), the Markdown editor that keeps its
/// steps while the person goes between the two, and the store it saves through. It hears the store as the skills change: a save's
/// answer lands on the form (and is let go), and the skill as the server now holds it is told to the form, which notices someone else's
/// write. It never sends anything by itself.
@MainActor
@Observable
final class SkillDraft {
    let page: SkillPage
    private(set) var key: SkillKey
    var form: SkillForm
    /// The text page's editor, made as it first opens and kept with the draft.
    var editing: MarkdownEditing?
    /// The editor's reopening on words the form took, while it runs (a test waits on it).
    @ObservationIgnored private(set) var reopening: Task<Void, Never>?
    /// The last save that landed was refused.
    private var refused = false
    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private var listening: Subscription?

    init(page: SkillPage, form: SkillForm, session: PhoneSession, me: Myself) {
        self.page = page
        self.form = form
        key = SkillKey(form.scope, id: form.id)
        store = session.store
        self.form.me = me
        listening = session.subscribe(to: .skills) { [weak self] _ in self?.heard() }
    }

    isolated deinit {
        listening?.cancel()
    }

    /// Whether the check may be pressed: the form may be saved and no other write of the skill (an attach, a delete) is on its way.
    var saves: Bool {
        SkillWriting.saves(form, key: key, in: store)
    }

    /// How the form's save stands, as it is felt.
    var write: ConfigureWrite {
        ConfigureWrite(underWay: form.step == .saving, refused: refused)
    }

    /// The editor's words given to the form where the person touched them, so a save or the page reads what they typed.
    func gather() {
        guard form.touched, let editing, editing.opened else { return }
        form.typed(editing.text)
    }

    /// The check: the editor's words gathered, and what the form sends asked of the store.
    func save() {
        gather()
        var saving = form
        guard let write = SkillWriting.save(&saving, key: key, in: store) else { return form = saving }
        form = saving
        store.write(write, skill: key)
    }

    /// Whether another write of the skill (an attach, a delete, a roll back) is on its way: the page's acts on it wait.
    var busy: Bool {
        SkillWriting.busy(key, in: store)
    }

    /// What the store now holds (``SkillWriting/heard(_:key:in:)``): a save's answer, let go once the form holds it; the person's own
    /// roll back; then the skill as the server holds it, or that it is gone. The editor, where the person has not touched it, is
    /// opened again on any words the form took.
    func heard() {
        var (told, named) = (form, key)
        let landed = SkillWriting.heard(&told, key: &named, in: store)
        (form, key) = (told, named)
        if let landed {
            refused = !landed.took
            store.letGo(skillWrite: landed.key)
        }
        syncEditor()
    }

    /// The person let their changes go for the skill as the server holds it: the editor opened again on its words.
    func useTheirs() {
        form.useTheirs()
        syncEditor()
    }

    /// The editor, where one is made and the person has not touched its words, opened again on the form's words where they differ
    /// (someone else's write, a save's answer, a roll back): an editor left on old words would send them back at the next keystroke.
    func syncEditor() {
        guard let editing, editing.opened, !form.touched, !editing.text.utf8.elementsEqual(form.content.utf8) else { return }
        let words = form.content
        reopening = Task { [editing] in await editing.reopen(words) }
    }
}

/// The drafts of the skills' pages open now, by their key, so a page and its text page edit one draft. A draft is let go when its
/// page leaves for good (saved and gone back, its changes let go, or the skill deleted); one left behind with nothing changed is made
/// again from the store the next time its page opens.
@MainActor
final class SkillDrafts {
    private var held: [String: SkillDraft] = [:]
    /// The session the drafts were made in: another (a sign-in again, another company) lets every draft go, so none shows another
    /// person's or company's words.
    private var session: ObjectIdentifier?

    private func adopt(_ given: PhoneSession) {
        let id = ObjectIdentifier(given)
        guard session != id else { return }
        held = [:]
        session = id
    }

    /// The draft of `page`: the one kept where it holds changes, else one made from the store (nil while an open skill is not read yet).
    func draft(_ page: SkillPage, session: PhoneSession, standing: AgentsStanding) -> SkillDraft? {
        adopt(session)
        if let kept = held[page.key], kept.form.changed || kept.form.step == .saving { return kept }
        let made: SkillForm
        switch page {
        case let .new(scope):
            made = SkillForm(new: scope, may: SkillMay(scope, standing: standing))
        case let .open(id):
            guard let scope = SkillWriting.scope(of: id, in: session.store), let skill = session.store.skill(SkillKey(scope, id: id)) else { return held[page.key] }
            made = SkillForm(skill, scope: scope, may: SkillMay(scope, standing: standing))
        }
        let draft = SkillDraft(page: page, form: made, session: session, me: Myself(session.store, standing: standing))
        held[page.key] = draft
        return draft
    }

    /// The draft kept for `key` in `session`.
    func kept(_ key: String, session: PhoneSession) -> SkillDraft? {
        adopt(session)
        return held[key]
    }

    /// The draft of `page` kept, or one made from the store where none is: for the text page, which may open before its page made one.
    func keptOrMade(_ page: SkillPage, session: PhoneSession, standing: AgentsStanding) -> SkillDraft? {
        adopt(session)
        return held[page.key] ?? draft(page, session: session, standing: standing)
    }

    func release(_ page: SkillPage) {
        held[page.key] = nil
    }
}
