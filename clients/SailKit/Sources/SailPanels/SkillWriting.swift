import SailAPI
import SailSession

/// A skill's form and the store it is saved through, as both apps join them (``SkillForm``, ``SessionStore``): whose a skill held is,
/// which kinds the person may make, who the store can name as a version's maker, whether the form may be saved now, the save asked of
/// the store, and what the store now holds told to the form. Nothing here keeps anything: the screen holds its form and its key.
@MainActor
public enum SkillWriting {
    /// Whose skill `id` is, as the store holds it: the company's or the person's own; nil until either list holding it is read.
    public static func scope(of id: String, in store: SessionStore) -> SkillScope? {
        if store.foundations.skills?.value?.contains(where: { $0.id == id }) == true { return .company }
        if store.foundations.personalSkills?.value?.contains(where: { $0.id == id }) == true { return .personal }
        return nil
    }

    /// The kinds of skill the person may make: a company skill an admin's alone, one of their own anyone's who writes.
    public nonisolated static func makes(_ standing: AgentsStanding) -> [SkillScope] {
        [SkillScope.company, .personal].filter { SkillMay($0, standing: standing).writes }
    }

    /// Who made a skill's versions, as the store can name them: the person, the members of the channels held, and the skill's last
    /// writer.
    public static func authors(in store: SessionStore, skill: Skill?) -> SkillAuthors {
        var names: [String: String] = [:]
        for member in store.members.values.joined() where names[member.id] == nil { names[member.id] = member.name }
        if let by = skill?.updatedBy, let name = skill?.updatedByName { names[by] = name }
        return SkillAuthors(me: store.me?.person.id, names: names)
    }

    /// Whether another write of skill `key` (a save, an attach, a delete, a roll back) is on its way: the page's acts on it wait.
    public static func busy(_ key: SkillKey, in store: SessionStore) -> Bool {
        store.skillWrites[key]?.underWay == true
    }

    /// Whether `form` may be saved now: it may be, the store asks, and no other write of the skill is on its way.
    public static func saves(_ form: SkillForm, key: SkillKey, in store: SessionStore) -> Bool {
        form.saves && !busy(key, in: store) && store.asks
    }

    /// A save asked of `form`, where it may be saved and something differs: what to ask of the store (``SessionStore/write(_:skill:)``)
    /// once the screen has put `form`, now saving, back where it keeps it; asking tells the store's listeners, who read the form.
    public static func save(_ form: inout SkillForm, key: SkillKey, in store: SessionStore) -> SkillWrite.Kind? {
        guard saves(form, key: key, in: store), let write = form.save() else { return nil }
        switch write {
        case let .create(made): return .create(made)
        case let .change(change): return .change(change)
        }
    }

    /// A form's save that landed: the key it was asked under, and whether the server took it.
    public struct Landed: Equatable, Sendable {
        public let key: SkillKey
        public let took: Bool
    }

    /// What the store now holds told to `form`: its save's answer (then `key` names the skill made); the person's own roll back, which
    /// becomes the form's base; then the skill as the server holds it, or that it is gone. It answers the save that landed, for the
    /// screen to let go of once it has put `form` back where it keeps it: letting go tells the store's listeners, who would else hear
    /// while the form is still being changed. Whether it took is the write's own outcome: the form may hold no refusal of one that did
    /// not, where someone else's change is told in its place.
    public static func heard(_ form: inout SkillForm, key: inout SkillKey, in store: SessionStore) -> Landed? {
        var landed: Landed?
        let asked = key
        if form.step == .saving, let write = store.skillWrites[asked], !write.underWay, isSave(write.kind) {
            switch write.outcome {
            case let .done(skill?):
                form.saved(skill)
                (landed, key) = (Landed(key: asked, took: true), SkillKey(form.scope, id: skill.id))
            case let .failed(error):
                form.refused(error)
                landed = Landed(key: asked, took: false)
            case .done(nil), .underWay, .already:
                break
            }
        }
        if landed == nil, let write = store.skillWrites[key], case .rollBack = write.kind, case let .done(skill?) = write.outcome { form.rebased(skill) }
        if let skill = store.skill(key) {
            form.heard(skill)
        } else if listed(key.scope, in: store), store.skillWrites[key]?.kind != .delete {
            form.deleted()
        }
        return landed
    }

    /// Whether the skills of `scope` are read, so one missing from them is gone.
    private static func listed(_ scope: SkillScope, in store: SessionStore) -> Bool {
        switch scope {
        case .company: store.foundations.skills?.value != nil
        case .personal: store.foundations.personalSkills?.value != nil
        }
    }

    /// Whether `kind` is a form's save: a skill made or changed.
    public nonisolated static func isSave(_ kind: SkillWrite.Kind) -> Bool {
        switch kind {
        case .create, .change: true
        default: false
        }
    }
}
