import Foundation
import Observation
import SailAPI
import SailPanels
import SailSession

/// What a skill's page offers and lists past what the skill says (``SkillPageModel``), for the one looking at it: whose it is, Edit
/// and Delete where they may write it, the channels it is attached to with what they may do there, and its versions. A write of the
/// skill under way holds every other act on it (``waits``): the store sends one a skill at a time.
package struct SkillPageActs: Equatable, Sendable {
    package struct Channel: Equatable, Identifiable, Sendable {
        package let id: String
        /// "# deals".
        package let title: String
        /// It is being taken off this channel now.
        package let detaching: Bool
    }

    /// The person's channels the skill is attached to by hand, by name, and those of theirs it could be attached to; drawn only for
    /// a company skill that not every channel takes, and only where the server lists its channels.
    package struct Channels: Equatable, Sendable {
        package let rows: [Channel]
        package let offered: [Channel]
        /// The person may attach it and take it off.
        package let attaches: Bool
        package let attaching: Bool
    }

    package let scope: SkillScope
    /// "Company skill", "Your skill": the quiet line after its name.
    package let kind: String
    /// The person may change it, roll it back and delete it.
    package let writes: Bool
    package let deleting: Bool
    package let waits: Bool
    package let channels: Channels?
    package let history: SkillHistory
    /// Why the last delete, attach or detach did not take, in the server's words.
    package let refusal: String?
}

/// One version of a skill opened from its history, over the skill's page: what it said (``SkillVersionPage``), nil until the versions
/// are read; the skill it is of, which its crumb goes back to; and its roll back, under way or refused.
package struct SkillVersionShown: Equatable, Sendable {
    package let number: Int
    package let skill: String
    package let page: SkillVersionPage?
    package let rolling: Bool
    package let waits: Bool
    package let refusal: String?
}

/// Configure ▸ Skills' writes, the phone's shared models over the Mac's store (``SkillForm``, ``SkillWriting``, ``SkillHistory``):
/// whether the person is offered a new skill, the form that makes or changes one (``SkillEditor``), and what a skill's page offers:
/// Delete, asked first on a sheet whose purpose is to destroy; its versions, each opening what it said, with the roll back asked
/// first; and its channels, attached and taken off. Every write is the store's, one a skill at a time, asked only of the store the
/// person was looking at when they asked; what came of it is read from that store as it tells, so an answer for a store left behind
/// is never drawn. A write of a skill's page that ended is let go here, whichever page shows, so its refusal never comes back on a
/// later visit; one a channel's Setup asked is that page's to act on.
@Observable
@MainActor
package final class ConfigureSkills {
    /// What the page of the skill shown offers; nil while none shows or the skill is not held.
    package private(set) var acts: SkillPageActs?
    /// The version opened over the skill's page; nil while its page shows.
    package private(set) var version: SkillVersionShown?
    /// The person may make a skill of some kind: the list offers it.
    package private(set) var makes = false
    package let editor: SkillEditor

    /// The store of the person signed in; nil, no one is. Another store forgets what the last one's pages held.
    @ObservationIgnored var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            hold.letGo()
            editor.use(store)
            (opened, refusal, read) = (nil, nil, nil)
            redraw()
        }
    }

    /// What the person may do, as their sign-in says it, read each time the page draws.
    @ObservationIgnored package var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) } {
        didSet { editor.standing = standing }
    }

    @ObservationIgnored package var now: @MainActor () -> Date = { Date() }
    /// Skill `id` was deleted by the person: its page has nothing left to show.
    @ObservationIgnored package var onDeleted: @MainActor (_ id: String) -> Void = { _ in }
    /// The skill whose page shows, by its id.
    @ObservationIgnored private var page: String?
    /// The version opened over it, by its number.
    @ObservationIgnored private var opened: Int?
    @ObservationIgnored private var refusal: String?
    /// The skill, and its version, the history was last read for: read again once either differs.
    @ObservationIgnored private var read: (key: SkillKey, version: Int?)?
    /// The person signed in and the skill whose page shows: a question answered after either changed writes nothing.
    @ObservationIgnored private let hold = ConfigureHold()
    @ObservationIgnored private let asks: ConfigureAsker

    package init(asks: ConfigureAsker = ConfigureAsker()) {
        self.asks = asks
        editor = SkillEditor(asks: asks)
    }

    /// Skills shows `opened` over its list, its list (nil), or is no longer shown (nil): a skill's page drawn and its history read,
    /// the form made ready. A form left standing is kept as it was. It is told what shows now, not what was asked to show: a save
    /// that landed while Configure was away is acted on as the page takes its hold again, and shows its skill's page instead.
    func show(_ opened: ConfigureOpened?) {
        let shown: String? = if case let .row(id)? = opened { id } else { nil }
        if shown != page {
            hold.letGo()
            (self.opened, refusal, read) = (nil, nil, nil)
        }
        page = shown
        editor.show(opened)
        heard()
    }

    /// What the store told while Skills shows.
    func told(_ changed: SessionStore.Changed) {
        guard !changed.isDisjoint(with: [.skills, .me]) else { return }
        heard()
    }

    /// The store as it now stands: the form told of its save and of the skill, every other write of these pages that ended acted on
    /// and let go, the history of the skill shown read where it is not, and the page drawn again.
    private func heard() {
        editor.heard()
        settle()
        readHistory()
        redraw()
    }

    /// The key of the skill whose page shows, once the store holds it.
    private var key: SkillKey? {
        guard let store, let page, let scope = SkillWriting.scope(of: page, in: store) else { return nil }
        return SkillKey(scope, id: page)
    }

    private func settle() {
        guard let store else { return }
        for (key, write) in store.skillWrites where write.asker == .page && !write.underWay && store.skillWrites[key] == write {
            if SkillWriting.isSave(write.kind), editor.sent(key) { continue }
            store.letGo(skillWrite: key)
            landed(write)
        }
    }

    /// A write that ended: a delete takes its page away; a roll back goes back to the skill's page, which says its new version; one
    /// refused leaves the server's words on the page of its skill, if that still shows.
    private func landed(_ write: SkillWrite) {
        let shown = write.key.id != nil && write.key.id == page
        switch (write.kind, write.outcome) {
        case (.delete, .done):
            if let id = write.key.id { onDeleted(id) }
        case (.rollBack, .done):
            if shown { opened = nil }
        case let (.delete, .failed(error)):
            if shown { refusal = SkillFormWords.deleteFailed + " " + SkillFormWords.refusal(error) }
        case let (kind, .failed(error)):
            if shown, !SkillWriting.isSave(kind) { refusal = SkillFormWords.refusal(error, to: Myself(store, standing: standing())) }
        default:
            break
        }
    }

    private func readHistory() {
        guard let store, let key else { return }
        let version = store.skill(key)?.version
        guard read?.key != key || read?.version != version else { return }
        read = (key, version)
        store.readSkillVersions(key)
    }

    /// The history could not be read: Try again.
    package func readHistoryAgain() {
        guard let store, let key else { return }
        store.readSkillVersions(key)
    }

    /// The page of the skill shown, the version opened and what is offered drawn again from the store, as of now; each kept where
    /// nothing it shows changed.
    package func redraw() {
        let standing = standing()
        let offered = !SkillWriting.makes(standing).isEmpty
        if offered != makes { makes = offered }
        var drawn: SkillPageActs?, shown: SkillVersionShown?
        if let store, let key, let skill = store.skill(key) {
            let may = SkillMay(key.scope, standing: standing), write = store.skillWrites[key]
            let authors = SkillWriting.authors(in: store, skill: skill), versions = store.skillVersions[key]?.read
            let history = SkillHistory(versions, current: skill.version, authors: authors, now: now())
            let waits = write?.underWay == true
            drawn = SkillPageActs(
                scope: key.scope, kind: SkillFormWords.kind(key.scope, version: nil), writes: may.writes, deleting: waits && write?.kind == .delete, waits: waits,
                channels: Self.channels(of: skill, may: may, mine: store.me?.channels ?? [], write: write), history: history, refusal: opened == nil ? refusal : nil
            )
            if let opened, versions?.value == nil || versions?.value?.contains(where: { $0.version == opened }) == true {
                let found = versions?.value?.first { $0.version == opened }
                let page = found.map { SkillVersionPage($0, current: skill.version, may: may, authors: authors, now: now()) }
                let rolling: Bool = if case .rollBack(opened, _)? = write?.kind { waits } else { false }
                shown = SkillVersionShown(number: opened, skill: skill.name, page: page, rolling: rolling, waits: waits, refusal: refusal)
            } else {
                opened = nil
            }
        }
        if drawn != acts { acts = drawn }
        if shown != version { version = shown }
    }

    /// The channels' part of a skill's page: none for a person's own skill, one every channel takes (its page says so in a line),
    /// one whose channels the server does not list, or one attached nowhere that the person may attach nowhere.
    static func channels(of skill: Skill, may: SkillMay, mine: [Channel], write: SkillWrite?) -> SkillPageActs.Channels? {
        guard may.attaches || skill.channels?.isEmpty == false, !skill.autoAttach, let listed = skill.channels else { return nil }
        let detaching: String? = if case let .detach(channel)? = write?.kind, write?.underWay == true { channel } else { nil }
        let attaching = if case .attach? = write?.kind, write?.underWay == true { true } else { false }
        let byName = { (one: SkillPageActs.Channel, other: SkillPageActs.Channel) in one.title.localizedStandardCompare(other.title) == .orderedAscending }
        let rows = listed.map { SkillPageActs.Channel(id: $0.id, title: FoundationWords.channel($0.name), detaching: $0.id == detaching) }.sorted(by: byName)
        let free = mine.filter { channel in !listed.contains { $0.id == channel.id } }
        let offered = may.attaches ? free.map { SkillPageActs.Channel(id: $0.id, title: FoundationWords.channel($0.name), detaching: false) }.sorted(by: byName) : []
        guard !rows.isEmpty || !offered.isEmpty else { return nil }
        return SkillPageActs.Channels(rows: rows, offered: offered, attaches: may.attaches, attaching: attaching)
    }

    /// The person's sign-in was read again: what the page and the form offer them is drawn again.
    func standingChanged() {
        heard()
    }

    /// Asks `kind` of the skill shown, of the store shown, where no other write of the skill is on its way.
    private func write(_ kind: SkillWrite.Kind) {
        guard let store, let key, !SkillWriting.busy(key, in: store) else { return }
        refusal = nil
        store.write(kind, skill: key)
        redraw()
    }

    /// Delete on the skill's page: asked first, saying which channels lose it, then sent to the store it was asked of, and to no
    /// other, for the skill it was asked of.
    package func askDelete() {
        guard let store, let key, let acts, acts.writes, !acts.waits, let skill = store.skill(key) else { return }
        let ask = ConfigureAsk(
            title: SkillFormWords.deleteAsk(skill.name), body: SkillFormWords.deleteNote(key.scope, everyChannel: skill.autoAttach), confirm: SkillFormWords.delete,
            weight: .destroys
        )
        let mine = hold.mine()
        asks(ask) { [weak self] confirmed in
            guard confirmed, let self, mine() else { return }
            write(.delete)
        }
    }

    /// The skill attached to channel `channel`, one of those offered.
    package func attach(_ channel: String) {
        guard let channels = acts?.channels, channels.attaches, channels.offered.contains(where: { $0.id == channel }) else { return }
        write(.attach(channel: channel))
    }

    /// The skill taken off channel `channel`, one it is attached to. Nothing is asked: Attach puts it back.
    package func detach(_ channel: String) {
        guard let channels = acts?.channels, channels.attaches, channels.rows.contains(where: { $0.id == channel }) else { return }
        write(.detach(channel: channel))
    }

    /// A version's row pressed: what it said, over the skill's page.
    package func open(version number: Int) {
        guard acts?.history.rows.contains(where: { $0.id == number }) == true else { return }
        (opened, refusal) = (number, nil)
        redraw()
    }

    /// Back from a version to the skill's page; false where none is opened.
    @discardableResult
    package func closeVersion() -> Bool {
        guard opened != nil else { return false }
        (opened, refusal) = (nil, nil)
        redraw()
        return true
    }

    /// Roll back to the version opened: asked first, in words that say the version it becomes, then sent to the store it was
    /// asked of, for the skill as it stood when asked and the version it was asked of.
    package func askRollBack() {
        guard let version, let page = version.page, page.rollsBack, !version.waits, let store, let key, let skill = store.skill(key) else { return }
        let number = version.number, mine = hold.mine(), basis = SkillBasis(skill)
        asks(ConfigureAsk(title: page.ask, body: page.note, confirm: SkillFormWords.rollBack)) { [weak self] confirmed in
            guard confirmed, let self, mine(), opened == number else { return }
            write(.rollBack(number, over: basis))
        }
    }
}

/// A skill's form as Configure's (``SkillForm``, the phone's): a new skill, of the company's or the person's own where they may make
/// either, or one held being changed. Its save is asked of the store once at a time and its answer read from that store: saved, the
/// form did what it was for (``onSaved``); refused, the server's words stand on the part they are about and what was typed stays.
/// Someone else's write of the skill, heard while it is open, is taken where the person changed nothing and told where they did; a
/// save then replaces theirs only once the person says so, asked against the change as it then stands. One deleted meanwhile may
/// not be saved. While its save is on its way the form is not left.
@Observable
@MainActor
package final class SkillEditor: ConfigureForm {
    /// How the skill's Markdown shows on the form: as a file's does, read or raw, and someone else's version while their change is
    /// told.
    package enum Shows: String, Sendable {
        case preview, raw, theirs
    }

    /// The form drawn; nil while the skill it changes is not held, or the person may make none.
    package private(set) var form: SkillForm?
    /// Which of them the person chose: Raw, where it is typed, as the form opens.
    package var chosen = Shows.raw
    /// Which shows: the one chosen, but Raw once no one's change is told any more.
    package var shows: Shows {
        chosen == .theirs && form?.notice == nil ? .raw : chosen
    }
    /// The kinds of skill the person may make: a new skill's form asks which where there are two.
    package private(set) var makes: [SkillScope] = []
    @ObservationIgnored var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) }
    /// The form's save took: the skill it made or changed, by its id (``ConfigureModel/finish(showing:)``).
    @ObservationIgnored package var onSaved: @MainActor (_ id: String) -> Void = { _ in }
    @ObservationIgnored private var store: SessionStore?
    /// What the form is for: a new skill, or the one it changes.
    @ObservationIgnored private var target: ConfigureOpened?
    @ObservationIgnored private var key = SkillKey(.personal, id: nil)
    /// The form held: a question answered after it was let go changes nothing.
    @ObservationIgnored private let hold = ConfigureHold()
    @ObservationIgnored private let asks: ConfigureAsker

    init(asks: ConfigureAsker) {
        self.asks = asks
    }

    /// The store of the person signed in: nothing of the last one's is held, and an answer still on its way is no one's.
    func use(_ store: SessionStore?) {
        self.store = store
        discard()
    }

    /// Skills shows `opened`: the form made for it where it is one, unless it holds what the person typed for the same thing.
    func show(_ opened: ConfigureOpened?) {
        switch opened {
        case .new?, .edit?:
            target = opened
            begin()
        case .row?, .adding?, .setup?, nil:
            break
        }
    }

    /// The form made from the store for what it is for, as the person may write it now; one that holds changes, a save on its way
    /// or a skill deleted under it is kept.
    private func begin() {
        guard let store, let target else { return }
        let standing = standing(), offered = SkillWriting.makes(standing)
        if offered != makes { makes = offered }
        if let form, form.id == target.id || form.step == .saving, form.changed || form.touched || form.step == .saving || form.gone { return }
        var made: SkillForm?
        switch target {
        case .new:
            let kept = form.flatMap { $0.id == nil && offered.contains($0.scope) ? $0.scope : nil }
            made = (kept ?? offered.first).map { SkillForm(new: $0, may: SkillMay($0, standing: standing)) }
        case let .edit(id):
            guard let scope = SkillWriting.scope(of: id, in: store), let skill = store.skill(SkillKey(scope, id: id)) else { break }
            made = SkillForm(skill, scope: scope, may: SkillMay(scope, standing: standing))
        case .row, .adding, .setup:
            return
        }
        made?.me = Myself(store, standing: standing)
        if made != form { form = made }
        key = SkillKey(made?.scope ?? .personal, id: made?.id)
    }

    package var name: String {
        get { form?.name ?? "" }
        set { form?.name = newValue }
    }

    /// The line that says when to use it.
    package var summary: String {
        get { form?.description ?? "" }
        set { form?.description = newValue }
    }

    package var everyChannel: Bool {
        get { form?.autoAttach ?? false }
        set { form?.autoAttach = newValue }
    }

    /// The Markdown, as the text area holds it: typing marks it touched, and words that are the skill's own leave nothing to save.
    package var text: String {
        get { form?.content ?? "" }
        set {
            guard var typed = form, typed.step == .editing, newValue != typed.content else { return }
            typed.touch()
            typed.typed(newValue)
            form = typed
        }
    }

    /// Whose a new skill is: changed, what was typed is kept, but Every channel, which only the company's has.
    package var scope: SkillScope {
        get { form?.scope ?? .personal }
        set {
            guard let old = form, old.id == nil, old.step == .editing, old.scope != newValue, makes.contains(newValue) else { return }
            var made = SkillForm(new: newValue, may: SkillMay(newValue, standing: standing()))
            made.me = old.me
            made.name = old.name
            made.description = old.description
            if old.touched {
                made.touch()
                made.typed(old.content)
            }
            if made.may.everyChannel { made.autoAttach = old.autoAttach }
            form = made
            key = SkillKey(newValue, id: nil)
        }
    }

    package var busy: Bool {
        form?.step == .saving
    }

    /// Back from the form of a skill that exists is its page; from a new skill's, the list.
    package var back: ConfigureOpened? {
        if case let .edit(id)? = target { .row(id) } else { nil }
    }

    package var leaving: FormLeaving? {
        guard let form, form.changed || form.touched else { return nil }
        return .unsaved
    }

    /// Whether `key` is the save this form sent and still waits on.
    func sent(_ key: SkillKey) -> Bool {
        busy && key == self.key
    }

    /// Save, or Create skill. Past a notice of someone else's change it is asked first, and sent only where their change still
    /// stands as it was asked over, in the store it was asked of; one that moved meanwhile is asked again.
    package func submit() {
        guard let store, let form, SkillWriting.saves(form, key: key, in: store) else { return }
        guard let notice = form.notice else { return send() }
        let ask = ConfigureAsk(title: SkillFormWords.replaceAsk(notice.who), body: SkillFormWords.replaceNote, confirm: SkillFormWords.replace, weight: .discards)
        let mine = hold.mine()
        asks(ask) { [weak self] confirmed in
            guard confirmed, let self, mine(), let now = self.form, now.id == form.id else { return }
            if now.notice?.theirs == notice.theirs { send() } else { submit() }
        }
    }

    private func send() {
        guard let store, var saving = form else { return }
        let write = SkillWriting.save(&saving, key: key, in: store)
        form = saving
        if let write { store.write(write, skill: key) }
    }

    /// Use theirs, on the notice: asked first, since the person's changes go.
    package func askUseTheirs() {
        guard let form, form.notice != nil, form.step == .editing else { return }
        let ask = ConfigureAsk(title: SkillFormWords.useTheirs + "?", body: SkillFormWords.useTheirsNote, confirm: SkillFormWords.useTheirs, weight: .discards)
        let mine = hold.mine()
        asks(ask) { [weak self] confirmed in
            guard confirmed, let self, mine(), self.form?.id == form.id, self.form?.step == .editing else { return }
            self.form?.useTheirs()
        }
    }

    /// What the store now holds (``SkillWriting/heard(_:key:in:)``): the save's answer, let go once the form holds it, and then told
    /// done where it took; the skill as the server holds it now, or that it is gone. A form not made yet is made once its skill is
    /// held.
    func heard() {
        guard let store, var told = form else { return begin() }
        var named = key
        let landed = SkillWriting.heard(&told, key: &named, in: store)
        if told != form { form = told }
        key = named
        guard let landed else { return begin() }
        if let id = told.id { target = .edit(id) }
        store.letGo(skillWrite: landed.key)
        if landed.took, let id = told.id { onSaved(id) }
    }

    package func discard() {
        hold.letGo()
        if form != nil { form = nil }
        if chosen != .raw { chosen = .raw }
        target = nil
        key = SkillKey(.personal, id: nil)
    }
}
