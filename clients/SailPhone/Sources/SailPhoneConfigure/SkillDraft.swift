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

    /// Whose skill `id` is, as the store holds it: the company's or the person's own; nil until either list holding it is read.
    @MainActor
    static func scope(of id: String, in store: SessionStore) -> SkillScope? {
        if store.foundations.skills?.value?.contains(where: { $0.id == id }) == true { return .company }
        if store.foundations.personalSkills?.value?.contains(where: { $0.id == id }) == true { return .personal }
        return nil
    }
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
    @ObservationIgnored var editing: MarkdownEditing?
    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private var listening: Subscription?

    init(page: SkillPage, form: SkillForm, session: PhoneSession) {
        self.page = page
        self.form = form
        key = SkillKey(form.scope, id: form.id)
        store = session.store
        listening = session.subscribe(to: .skills) { [weak self] _ in self?.heard() }
    }

    isolated deinit {
        listening?.cancel()
    }

    /// Whether the check may be pressed: the form may be saved and no other write of the skill (an attach, a delete) is on its way.
    var saves: Bool {
        form.saves && store.skillWrites[key]?.underWay != true && store.asks
    }

    /// The editor's words given to the form where the person touched them, so a save or the page reads what they typed.
    func gather() {
        guard form.touched, let editing, editing.opened else { return }
        form.typed(editing.text)
    }

    /// The check: the editor's words gathered, and what the form sends asked of the store.
    func save() {
        gather()
        guard saves, let write = form.save() else { return }
        switch write {
        case let .create(made): store.write(.create(made), skill: key)
        case let .change(change): store.write(.change(change), skill: key)
        }
    }

    /// What the store now holds: a save's answer, then the skill as the server holds it.
    func heard() {
        if form.step == .saving, let write = store.skillWrites[key], !write.underWay, Self.isSave(write.kind) {
            switch write.outcome {
            case let .done(skill?):
                form.saved(skill)
                store.letGo(skillWrite: key)
                key = SkillKey(form.scope, id: skill.id)
            case let .failed(error):
                form.refused(error)
                store.letGo(skillWrite: key)
            case .done(nil), .underWay:
                break
            }
        }
        if let skill = store.skill(key) { form.heard(skill) }
    }

    private static func isSave(_ kind: SkillWrite.Kind) -> Bool {
        switch kind {
        case .create, .change: true
        default: false
        }
    }

    /// The person let their changes go for the skill as the server holds it: the editor opened again on its words.
    func useTheirs() {
        form.useTheirs()
        reopen()
    }

    /// The editor, where one is made, opened again on the form's words: after their write was taken, nothing of the person's is in it.
    func reopen() {
        guard let editing, !form.touched else { return }
        let words = form.content
        Task { [editing] in await editing.reopen(words) }
    }
}

/// The drafts of the skills' pages open now, by their key, so a page and its text page edit one draft. A draft is let go when its
/// page leaves for good (saved and gone back, its changes let go, or the skill deleted); one left behind with nothing changed is made
/// again from the store the next time its page opens.
@MainActor
final class SkillDrafts {
    private var held: [String: SkillDraft] = [:]

    /// The draft of `page`: the one kept where it holds changes, else one made from the store (nil while an open skill is not read yet).
    func draft(_ page: SkillPage, session: PhoneSession, standing: AgentsStanding) -> SkillDraft? {
        if let kept = held[page.key], kept.form.changed || kept.form.step == .saving { return kept }
        let made: SkillForm
        switch page {
        case let .new(scope):
            made = SkillForm(new: scope, may: SkillMay(scope, standing: standing))
        case let .open(id):
            guard let scope = SkillPage.scope(of: id, in: session.store), let skill = session.store.skill(SkillKey(scope, id: id)) else { return held[page.key] }
            made = SkillForm(skill, scope: scope, may: SkillMay(scope, standing: standing))
        }
        let draft = SkillDraft(page: page, form: made, session: session)
        held[page.key] = draft
        return draft
    }

    /// The draft kept for `key`.
    func kept(_ key: String) -> SkillDraft? {
        held[key]
    }

    /// The draft of `page` kept, or one made from the store where none is: for the text page, which may open before its page made one.
    func keptOrMade(_ page: SkillPage, session: PhoneSession, standing: AgentsStanding) -> SkillDraft? {
        held[page.key] ?? draft(page, session: session, standing: standing)
    }

    func release(_ page: SkillPage) {
        held[page.key] = nil
    }
}
