import AppKit
import Foundation
import Observation
import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailRenderer
import SailSession

/// What a template's page says once its edit's terminal ended by no press of the crumb back: what became of the edit.
package struct TemplateNotice: Equatable, Sendable {
    package let title: String
    package var line: String?
}

/// Settings ▸ Templates: the kit's list of the company's named templates (``TemplatesListModel``) while the page shows, the page of
/// the one opened from it (``TemplatePageModel``) with the sheets its verbs ask on, the new and change forms Settings' guard on
/// leaving sees, and the terminal into a template the person edits (``TemplateVisit``), which stands in the page's place. A form
/// is kept while Settings is away, with what was typed in it and what came of its write.
@Observable
@MainActor
package final class ConfigureTemplates {
    /// The list, while the page shows; kept while a create is on its way.
    package private(set) var list: TemplatesListModel?
    /// The template opened, while its page or its change form shows.
    package private(set) var page: TemplatePageModel?
    /// The edit's terminal in the page's place; nil while the page shows.
    package private(set) var visit: TemplateVisit?
    /// What became of the edit whose terminal ended, until the next ask or the page is left.
    package private(set) var notice: TemplateNotice?
    /// The sheet Save asks its note on, while it is up.
    @ObservationIgnored package private(set) var saveSheet: Sheet?

    @ObservationIgnored var store: SessionStore? {
        didSet { if store !== oldValue { forget() } }
    }

    @ObservationIgnored var standing: @MainActor () -> AgentsStanding = { AgentsStanding(nil) }
    @ObservationIgnored package var now: @MainActor () -> Date = { Date() }
    @ObservationIgnored package var timeZone = TimeZone.current
    /// The server's address, which a failure to reach it is said at.
    @ObservationIgnored var address: @MainActor () -> String = { "" }
    /// What a template's terminal is opened with; none, no terminal can be.
    @ObservationIgnored var machine: ThreadMachine?
    /// The window Save's sheet is asked on, and what it is drawn with.
    @ObservationIgnored var window: @MainActor () -> NSWindow? = { nil }
    @ObservationIgnored var look: Look? {
        didSet {
            guard let look else { return }
            saveSheet?.look = look
            visit?.relook(look)
        }
    }
    @ObservationIgnored var labels: LabelFont?
    @ObservationIgnored var titleFont: TitleFont?

    /// A template was made from the new form, and the change form's save was taken: the slug's page is shown.
    @ObservationIgnored var onCreated: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onSaved: @MainActor (String) -> Void = { _ in }
    /// The template opened was deleted from its own page.
    @ObservationIgnored var onDeleted: @MainActor (String) -> Void = { _ in }
    /// The form asked for may not be had: back to where it was asked from.
    @ObservationIgnored var onDenied: @MainActor () -> Void = {}

    @ObservationIgnored private let asks: ConfigureAsker
    @ObservationIgnored private var shows = false
    @ObservationIgnored private var opened: ConfigureOpened?
    /// A form asked for that the models could not begin yet: what the person may do, or the template, is not read.
    @ObservationIgnored private var beginsNew = false
    @ObservationIgnored private var beginsChange = false
    /// Delete was sent from the page of this slug, and a change from the form of this one.
    @ObservationIgnored private var deleting: String?
    @ObservationIgnored private var changing: String?
    /// The save or discard sent while the terminal stood, and the save or discard under way as it ended, whose outcome the
    /// page's notice says once the edit is gone.
    @ObservationIgnored private var sent: TemplateVerb?
    @ObservationIgnored private var ending: (phase: Open<EditPhase>, version: String?)?
    /// The question asked on a sheet, and whether what it asks about still stands as it says.
    @ObservationIgnored private var question: (ask: ConfigureAsk, holds: @MainActor () -> Bool)?
    /// Edit or Take over was pressed: the terminal stands once the edit is theirs to type in.
    @ObservationIgnored private var entering = false
    /// The slug the list made, told once the list has finished hearing the store.
    @ObservationIgnored private var made: String?
    @ObservationIgnored private let note = NoteReturn()
    @ObservationIgnored package private(set) lazy var newForm = NewTemplateForm(self)
    @ObservationIgnored package private(set) lazy var changeForm = ChangeTemplateForm(self)

    package init(asks: ConfigureAsker = ConfigureAsker()) {
        self.asks = asks
    }

    /// Terminals for a page drawn with no app behind it, the shots': their tickets asked of `client`.
    package func drawsTerminals(reaching client: SailClient, fonts directory: URL) throws {
        machine = ThreadMachine(signedIn: { ("shots", client) }, host: try LocalHost(binary: nil), fonts: try TerminalFonts(directory: directory))
    }

    /// New template is offered: to who may write, over a list that could be read.
    var adds: Bool {
        guard let list, list.mayCreate else { return false }
        if case .failed = list.state { return false }
        return true
    }

    /// The Templates page shows (`shows`) with `opened` over its list, or no longer does: away, only what holds a form is kept.
    func show(_ shows: Bool, opened: ConfigureOpened?) {
        self.shows = shows
        guard shows else {
            entering = false
            endVisit()
            dropSaveSheet()
            notice = nil
            return release()
        }
        let moved = opened != self.opened
        self.opened = opened
        let madeList = showList()
        let madePage = showPage()
        if opened != page.map({ .row($0.slug) }) { entering = false }
        // A form is begun as its place is come to, or its model made: one kept while away is as it was left.
        if moved || madeList { beginsNew = opened == .new }
        if moved || madePage {
            if case .edit? = opened { beginsChange = true } else { beginsChange = false }
        }
        begin()
        withdrawMoot()
    }

    /// Whether the list was made now.
    private func showList() -> Bool {
        guard list == nil, let store else { return false }
        let made = TemplatesListModel(store: store, standing: { [weak self] in self?.standing() ?? AgentsStanding(nil) }, address: { [weak self] in self?.address() ?? "" })
        made.onCreated = { [weak self] slug in self?.made = slug }
        list = made
        made.start()
        return true
    }

    private var openedSlug: String? {
        switch opened {
        case let .row(slug)?, let .edit(slug)?: slug
        default: nil
        }
    }

    /// Whether the page was made now.
    private func showPage() -> Bool {
        let slug = openedSlug
        if let page, page.slug != slug { letGoPage() }
        guard page == nil, let slug, let store else { return false }
        let made = TemplatePageModel(
            store: store, slug: slug, standing: { [weak self] in self?.standing() ?? AgentsStanding(nil) }, now: { [weak self] in self?.now() ?? Date() }, timeZone: timeZone,
            address: { [weak self] in self?.address() ?? "" }
        )
        page = made
        made.start()
        return true
    }

    private func letGoPage() {
        endVisit()
        dropSaveSheet()
        page?.stop()
        (page, notice, deleting, changing, entering, sent, ending) = (nil, nil, nil, nil, false, nil, nil)
    }

    /// Away, what holds no form is let go, the store's hold with it.
    fileprivate func releaseIfAway() {
        if !shows { release() }
    }

    private func release() {
        if let list, list.form == nil {
            list.stop()
            self.list = nil
        }
        if let page, page.form == nil { letGoPage() }
        withdrawMoot()
    }

    /// The forms asked for begun, where the models now may; one the person may not have leads back.
    private func begin() {
        if beginsNew, let list {
            if list.form == nil { list.beginCreating() }
            beginsNew = list.form == nil
            if beginsNew, list.state != .reading, !list.mayCreate, list.standingUnread == nil {
                beginsNew = false
                deny()
            }
        }
        if beginsChange, let page {
            if page.form == nil { page.beginChanging() }
            beginsChange = page.form == nil
            if beginsChange, page.page.state == .shown, !page.page.offers.contains(.change), page.page.standingUnread == nil {
                beginsChange = false
                deny()
            }
        }
    }

    /// Told once Settings has finished showing the form's place, unless it moved meanwhile.
    private func deny() {
        let asked = opened
        Task { [weak self] in
            guard let self, shows, opened == asked else { return }
            onDenied()
        }
    }

    /// The store, or what the person may do, changed.
    func heard() {
        list?.heard()
        if let page, page.form?.underWay == true { changing = page.slug }
        page?.heard()
        begin()
        if let slug = made {
            made = nil
            onCreated(slug)
        }
        if let page {
            // A change sent is told taken whether or not its form's place shows.
            if changing == page.slug, page.form?.underWay != true {
                changing = nil
                if page.form == nil, page.page.state != .gone { onSaved(page.slug) }
            }
            if deleting == page.slug {
                if page.page.state == .gone {
                    deleting = nil
                    onDeleted(page.slug)
                } else if page.busy == nil {
                    deleting = nil
                }
            }
        }
        follow()
        withdrawMoot()
        releaseIfAway()
    }

    /// Settings came forward, or Refresh was pressed on nothing in particular: what shows is read again, as nothing may have
    /// told of how it moved.
    func refresh() {
        let list = list, page = page
        Task {
            if let page { await page.refresh() } else { await list?.refresh() }
        }
    }

    /// Another person signed in, or none: nothing of the last one's is held.
    private func forget() {
        letGoPage()
        list?.stop()
        (list, opened, made, shows) = (nil, nil, nil, false)
        (beginsNew, beginsChange) = (false, false)
        withdrawMoot()
    }

    // MARK: Questions

    /// `ask`, about what `holds` while it stands as the question says: `confirmed`, once the person says so.
    private func put(_ ask: ConfigureAsk, holds: @escaping @MainActor () -> Bool, confirmed: @escaping @MainActor () -> Void) {
        guard question == nil else { return }
        question = (ask, holds)
        let shown = asks(ask) { [weak self] yes in
            self?.question = nil
            if yes { confirmed() }
        }
        if !shown { question = nil }
    }

    /// The question about what no longer stands is withdrawn.
    private func withdrawMoot() {
        guard let asked = question, !asked.holds() else { return }
        question = nil
        asks.withdraws(asked.ask)
    }

    // MARK: The list's rows

    /// Delete on a row: asked first, then the list's to send.
    func askDelete(_ slug: String, named name: String) {
        guard let list else { return }
        put(Self.delete(name), holds: { [weak self, weak list] in
            guard let list, self?.list === list, case let .listed(rows) = list.state else { return false }
            return rows.contains { $0.id == slug && $0.offers.contains(.delete) }
        }, confirmed: { [weak list] in list?.delete(slug) })
    }

    static func delete(_ name: String) -> ConfigureAsk {
        ConfigureAsk(title: NamedTemplateWords.deleteAsk(name), body: NamedTemplateWords.deleteSaid, confirm: NamedTemplateWords.delete, weight: .destroys)
    }

    // MARK: The page's verbs

    /// One of the page's offers pressed; Change opens its form, which is the window's place.
    package func perform(_ offer: TemplateOffer) {
        guard let page, page.busy == nil else { return }
        notice = nil
        switch offer {
        case .build: page.build()
        case .edit:
            page.edit()
            enter()
        case .continueEditing: stand()
        case .save: askSave()
        case .discard: askDiscard()
        case .takeOver: askTakeOver()
        case .makeDefault: page.makeDefault()
        case .delete:
            put(Self.delete(page.page.name ?? page.slug), holds: { [weak self, weak page] in
                guard let page, self?.page === page else { return false }
                return page.page.offers.contains(.delete)
            }, confirmed: { [weak self, weak page] in
                guard let self, let page else { return }
                deleting = page.slug
                page.delete()
            })
        case .change: break
        }
    }

    private var editing: ChannelEnvironment.Template.Editing? {
        page.flatMap { store?.namedTemplates.template($0.slug)?.template?.editing }
    }

    private var version: String? {
        page.flatMap { store?.namedTemplates.template($0.slug)?.template?.version }
    }

    private func clock(_ date: Date) -> String {
        TemplateBuild.clock(date, timeZone)
    }

    private func enter() {
        window()?.makeFirstResponder(nil)
        entering = true
        follow()
    }

    private func askDiscard() {
        guard let page, page.page.offers.contains(.discard), let editing else { return }
        let was = version
        let ask = ConfigureAsk(
            title: TemplateWords.discardTitle, body: TemplateWords.discards(since: clock(editing.since), version: was), confirm: TemplateWords.discardChanges, weight: .destroys
        )
        put(ask, holds: { [weak self, weak page] in
            guard let self, let page, self.page === page else { return false }
            return page.page.offers.contains(.discard) && self.editing?.since == editing.since && version == was
        }, confirmed: { [weak page] in page?.discard() })
    }

    private func askTakeOver() {
        guard let page, page.page.offers.contains(.takeOver), let editing else { return }
        let ask = ConfigureAsk(title: TemplateWords.takeOverTitle, body: TemplateWords.takesOver(named(editing.by), since: clock(editing.since)), confirm: TemplateWords.takeOver)
        put(ask, holds: { [weak self, weak page] in
            guard let self, let page, self.page === page else { return false }
            return page.page.offers.contains(.takeOver) && self.editing?.by == editing.by && self.editing?.since == editing.since
        }, confirmed: { [weak self, weak page] in
            guard let self, let page else { return }
            page.takeOver()
            enter()
        })
    }

    private func named(_ id: String) -> String {
        store?.namedTemplates.names[id] ?? "Someone"
    }

    // MARK: Save

    /// Save asks its note on a sheet that stays until the server answers, its refusal under the note.
    private func askSave() {
        guard saveSheet == nil, let page, page.page.offers.contains(.save), let window = window(), let look, let labels, let titleFont else { return }
        page.dismissRefusal()
        let sheet = TemplateEdit.save(keeping: version, look: look, mono: labels, titleFont: titleFont)
        note.sheet = sheet
        note.confirmed = { [weak self] in self?.save() }
        sheet.field?.field.delegate = note
        saveSheet = sheet
        sheet.hold(on: window, confirmed: { [weak self] in self?.save() }, ended: { [weak self, weak sheet] in
            // The person's Cancel: what the sheet said goes with it.
            guard let self, saveSheet === sheet else { return }
            saveSheet = nil
            self.page?.dismissRefusal()
        })
    }

    /// The sheet ended by no press of the person's: why a save did not take stays said on the page.
    private func dropSaveSheet() {
        let sheet = saveSheet
        saveSheet = nil
        sheet?.withdraw()
    }

    /// Save on the sheet: the note sent as typed.
    private func save() {
        guard let sheet = saveSheet, let page, let typed = sheet.field?.field.stringValue, TemplateNote.problem(of: typed) == nil, page.busy == nil else { return }
        page.save(note: typed)
        if page.busy != nil { TemplateEdit.fly(sheet, TemplateWords.saving) }
    }

    /// The save on its way answered: refused, said under the note; taken, the sheet ends.
    private func answered() {
        guard let sheet = saveSheet, sheet.confirm.busyWord != nil, let page, page.busy == nil else { return }
        TemplateEdit.fly(sheet, nil)
        guard let refusal = page.refusal, case .ask(.save) = refusal.act else { return dropSaveSheet() }
        sheet.say(error: refusal.problem.said, remedy: refusal.problem.remedy, help: nil)
        sheet.refit()
    }

    // MARK: The terminal

    /// Continue editing: the terminal stands in the page's place, the person's press for it, which starts one that stopped.
    private func stand() {
        entering = false
        guard visit == nil, shows, let page, opened == .row(page.slug), page.page.offers.contains(.continueEditing), let editing, let machine, let look, let labels, let titleFont,
              let me = store?.me?.person.id else { return }
        window()?.makeFirstResponder(nil)
        let visit = TemplateVisit(page: page, me: me, stoppedAt: editing.phase == .known(.stopped) ? editing : nil, machine: machine, look: look, labels: labels, titleFont: titleFont)
        visit.view.onSave = { [weak self] in self?.askSave() }
        visit.view.onDiscard = { [weak self] in self?.askDiscard() }
        visit.view.onAction = { [weak self] in self?.leaveVisit() }
        self.visit = visit
        (notice, sent, ending) = (nil, nil, nil)
        visit.show(editing, version: version, clock: clock(editing.since), busy: page.busy, refusal: page.refusal)
        visit.open()
    }

    /// The crumb back to the page: the terminal let go, the edit as the server holds it, and the template read again.
    package func leaveVisit() {
        guard visit != nil else { return }
        endVisit()
        if let page { Task { await page.refresh() } }
    }

    private func endVisit() {
        visit?.end()
        visit = nil
    }

    /// The terminal stood once the edit asked for is theirs, drawn as the edit is now, and let go once it is not theirs to type
    /// in, the page saying why.
    private func follow() {
        answered()
        guard let page else { return }
        if saveSheet != nil, page.busy == nil, page.page.state == .gone || !page.page.offers.contains(.save) { dropSaveSheet() }
        // A store that asks no longer takes no save nor discard.
        guard store?.asks == true else {
            entering = false
            visit?.disable()
            return
        }
        if entering, page.busy == nil {
            if page.page.offers.contains(.continueEditing) {
                stand()
            } else if page.refusal != nil || !(editing?.by == store?.me?.person.id && [.known(.opening), .known(.takingOver)].contains(editing?.phase)) {
                entering = false
            }
        }
        guard let visit else { return sayEnding() }
        switch page.busy {
        case .ask(.save)?: sent = .save
        case .ask(.discard)?: sent = .discard
        default: break
        }
        // One the server refused did nothing.
        if let refusal = page.refusal, !refusal.unconfirmed, [.save, .discard].contains(TemplatePageView.asks(refusal.act)) { sent = nil }
        // A template not held, and not gone, concludes nothing: its terminal stands until it is read.
        guard store?.namedTemplates.template(page.slug) != nil || page.page.state == .gone else { return }
        if let editing, editing.by == store?.me?.person.id, visit.keeps(editing) {
            return visit.show(editing, version: version, clock: clock(editing.since), busy: page.busy, refusal: saveSheet == nil ? page.refusal : nil)
        }
        notice = became(of: visit)
        dropSaveSheet()
        endVisit()
    }

    /// What became of the edit `visit` stood for; nil where the page says it by itself.
    private func became(of visit: TemplateVisit) -> TemplateNotice? {
        guard let page, let template = store?.namedTemplates.template(page.slug) else { return nil }
        guard template.may.template else { return TemplateNotice(title: TemplateWords.noLongerYours) }
        guard let editing = template.template?.editing else { return outcome(visit.last) }
        guard editing.by == store?.me?.person.id else { return takenOver(editing) }
        switch editing.phase {
        case .known(.stopped): return TemplateNotice(title: editing.leftAt != nil ? TemplateWords.stoppedLeftAlone : TemplateWords.stopped)
        case .known(.saving), .known(.discarding):
            ending = (editing.phase, visit.last.version)
            return nil
        case .known(.open), .known(.opening), .known(.takingOver), .unknown: return nil
        }
    }

    /// A save or discard still under way as the terminal ended, said once the edit is gone.
    private func sayEnding() {
        guard let was = ending, let page, page.busy == nil, let template = store?.namedTemplates.template(page.slug) else { return }
        let editing = template.template?.editing
        if let editing, editing.by == store?.me?.person.id, !editing.rests { return }
        ending = nil
        if let editing {
            if editing.by != store?.me?.person.id { notice = takenOver(editing) }
        } else {
            notice = outcome(was)
        }
    }

    private func takenOver(_ editing: ChannelEnvironment.Template.Editing) -> TemplateNotice {
        let name = named(editing.by)
        return TemplateNotice(title: TemplateWords.tookOver(name), line: TemplateWords.theirsNow(name, since: clock(editing.since)))
    }

    /// An edit gone: the person's own save or discard, else someone's doing elsewhere.
    private func outcome(_ was: (phase: Open<EditPhase>, version: String?)) -> TemplateNotice {
        let now = version
        if was.phase == .known(.saving) || sent == .save && now != was.version {
            return TemplateNotice(title: TemplateWords.savedAs(now), line: now.map(NamedTemplateWords.newSandboxesStart))
        }
        if was.phase == .known(.discarding) || sent == .discard && now == was.version {
            return TemplateNotice(title: TemplateWords.discarded, line: TemplateWords.staysAt(now))
        }
        return TemplateNotice(title: TemplateWords.endedElsewhere, line: TemplateWords.ended(was: was.version, now: now))
    }

    func reached() {
        visit?.terminal.reached()
    }

    func signedInAgain() {
        visit?.terminal.signedInAgain()
    }
}

/// The terminal into a named template the person edits, in its page's place: the edit's bar (``TemplateSession``) over the terminal
/// (``TemplateTerminal``). It keeps standing while the edit runs, or is stopped where the press that opened it was on a stopped one,
/// which that press starts.
@MainActor
package final class TemplateVisit {
    package let view: TemplateSession
    package let terminal: TemplateTerminal
    private var stoppedAt: ChannelEnvironment.Template.Editing?
    /// The edit as it was last shown: its phase and the template's version then.
    private(set) var last: (phase: Open<EditPhase>, version: String?) = (.known(.open), nil)

    init(
        page: TemplatePageModel, me: String, stoppedAt: ChannelEnvironment.Template.Editing?, machine: ThreadMachine, look: Look, labels: LabelFont, titleFont: TitleFont
    ) {
        self.stoppedAt = stoppedAt
        view = TemplateSession(look: look, titleFont: titleFont)
        terminal = TemplateTerminal(door: NamedTemplateDoor(slug: page.slug, me: me), machine: machine, look: look, mono: labels, titleFont: titleFont)
        terminal.onPress = { [weak page] in
            guard let page else { return }
            Task { await page.refresh() }
        }
    }

    func open() {
        view.terminal = terminal
        terminal.start()
    }

    /// Whether it still stands for `editing`.
    func keeps(_ editing: ChannelEnvironment.Template.Editing) -> Bool {
        switch editing.phase {
        case .known(.open):
            stoppedAt = nil
            return true
        case .known(.stopped): return editing == stoppedAt
        case .known(.opening), .known(.saving), .known(.discarding), .known(.takingOver), .unknown: return false
        }
    }

    /// Save and Discard off: nothing asked now would be sent.
    func disable() {
        guard var shows = view.shows else { return }
        (shows.save, shows.discard) = (.off, .off)
        view.show(shows)
    }

    func show(_ editing: ChannelEnvironment.Template.Editing, version: String?, clock: String, busy: TemplateAct?, refusal: TemplateRefusal?) {
        last = (editing.phase, version)
        var shows = TemplateSessionShows(since: TemplateWords.since(clock))
        if busy != nil { (shows.save, shows.discard) = (.off, .off) }
        if case .ask(.save)? = busy { shows.save = .flying }
        if busy == .ask(.discard) { shows.discard = .flying }
        shows.notice = refusal.map { .init(.error, $0.problem.said, line: $0.problem.remedy) }
        view.show(shows)
    }

    func relook(_ look: Look) {
        view.look = look
        terminal.look = look
    }

    /// The terminal let go, its session left to the host; keys held in it go to no view.
    func end() {
        if let window = view.window, (KeyHolder.of(window.firstResponder) as? NSView)?.isDescendant(of: view) == true { window.makeFirstResponder(nil) }
        terminal.end()
        view.terminal = nil
        view.removeFromSuperview()
    }
}

/// The note's field on Save's sheet: what breaks the server's rule said as it is typed, Return saves, Escape cancels.
@MainActor
private final class NoteReturn: NSObject, NSTextFieldDelegate {
    weak var sheet: Sheet?
    var confirmed: @MainActor () -> Void = {}

    func controlTextDidChange(_: Notification) {
        sheet.map(TemplateEdit.noted)
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): confirmed()
        case #selector(NSResponder.cancelOperation(_:)): if sheet?.cancel.isEnabled == true { sheet?.withdraw() }
        default: return false
        }
        return true
    }
}

/// The new template's form as Settings' guard on leaving and its keys see it.
@MainActor
package final class NewTemplateForm: ConfigureForm {
    private unowned let templates: ConfigureTemplates

    init(_ templates: ConfigureTemplates) {
        self.templates = templates
    }

    package var busy: Bool {
        templates.list?.form?.underWay == true
    }

    package var leaving: FormLeaving? {
        templates.list?.leaving
    }

    package func submit() {
        templates.list?.create()
    }

    package func discard() {
        templates.list?.cancelCreating()
        templates.releaseIfAway()
    }
}

/// A template's change form, the same way; back from it is the template's page.
@MainActor
package final class ChangeTemplateForm: ConfigureForm {
    private unowned let templates: ConfigureTemplates

    init(_ templates: ConfigureTemplates) {
        self.templates = templates
    }

    package var busy: Bool {
        templates.page?.form?.underWay == true
    }

    package var leaving: FormLeaving? {
        templates.page?.leaving
    }

    package func submit() {
        templates.page?.submit()
    }

    package func discard() {
        templates.page?.cancelChanging()
        templates.releaseIfAway()
    }

    package var back: ConfigureOpened? {
        templates.page.map { .row($0.slug) }
    }
}
