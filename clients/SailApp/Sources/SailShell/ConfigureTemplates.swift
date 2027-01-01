import AppKit
import Foundation
import Observation
import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession

/// Settings ▸ Templates: the kit's list of the company's named templates (``TemplatesListModel``) while the page shows, the page of
/// the one opened from it (``TemplatePageModel``) with the sheets its verbs ask on, the new and change forms Settings' guard on
/// leaving sees, and the terminal into a template the person edits (``TemplateVisit``), which stands in the page's place. A form
/// whose write is under way is kept while Settings is away, to say what came of it when it shows again.
@Observable
@MainActor
package final class ConfigureTemplates {
    /// The list, while the page shows; kept while a create is on its way.
    package private(set) var list: TemplatesListModel?
    /// The template opened, while its page or its change form shows.
    package private(set) var page: TemplatePageModel?
    /// The edit's terminal in the page's place; nil while the page shows.
    package private(set) var visit: TemplateVisit?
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

    @ObservationIgnored private let asks: ConfigureAsker
    @ObservationIgnored private var shows = false
    @ObservationIgnored private var opened: ConfigureOpened?
    /// A form asked for that the models could not begin yet: what the person may do, or the template, is not read.
    @ObservationIgnored private var beginsNew = false
    @ObservationIgnored private var beginsChange = false
    /// Delete was sent from the page of this slug.
    @ObservationIgnored private var deleting: String?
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

    /// The Templates page shows (`shows`) with `opened` over its list, or no longer does.
    func show(_ shows: Bool, opened: ConfigureOpened?) {
        let before = self.opened
        self.shows = shows
        self.opened = shows ? opened : nil
        showList()
        showPage()
        if self.opened != before {
            beginsNew = self.opened == .new
            if case .edit? = self.opened { beginsChange = true } else { beginsChange = false }
        }
        begin()
    }

    private func showList() {
        if shows, list == nil, let store {
            let made = TemplatesListModel(store: store, standing: { [weak self] in self?.standing() ?? AgentsStanding(nil) }, address: { [weak self] in self?.address() ?? "" })
            made.onCreated = { [weak self] slug in self?.made = slug }
            list = made
            made.start()
        } else if !shows, let list, list.form?.underWay != true {
            list.stop()
            self.list = nil
        }
    }

    private var openedSlug: String? {
        switch opened {
        case let .row(slug)?, let .edit(slug)?: slug
        default: nil
        }
    }

    private func showPage() {
        let slug = openedSlug
        if let page, page.slug != slug {
            guard shows || page.form?.underWay != true else { return endVisit() }
            endVisit()
            saveSheet?.withdraw()
            page.stop()
            (self.page, deleting, entering) = (nil, nil, false)
        }
        if page == nil, let slug, let store {
            let made = TemplatePageModel(
                store: store, slug: slug, standing: { [weak self] in self?.standing() ?? AgentsStanding(nil) }, now: { [weak self] in self?.now() ?? Date() }, timeZone: timeZone,
                address: { [weak self] in self?.address() ?? "" }
            )
            page = made
            made.start()
        }
    }

    /// The forms asked for begun, where the models now may.
    private func begin() {
        if beginsNew, let list {
            if list.form == nil { list.beginCreating() }
            beginsNew = list.form == nil
        }
        if beginsChange, let page {
            if page.form == nil { page.beginChanging() }
            beginsChange = page.form == nil
        }
    }

    /// The store, or what the person may do, changed.
    func heard() {
        list?.heard()
        let sending = page?.form?.underWay == true
        page?.heard()
        begin()
        if let slug = made {
            made = nil
            onCreated(slug)
        }
        if let page {
            if sending, page.form == nil, page.page.state != .gone, opened == .edit(page.slug) { onSaved(page.slug) }
            if deleting == page.slug, page.page.state == .gone {
                deleting = nil
                onDeleted(page.slug)
            }
        }
        follow()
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
        endVisit()
        saveSheet?.withdraw()
        list?.stop()
        page?.stop()
        (list, page, opened, deleting, made, shows) = (nil, nil, nil, nil, nil, false)
        (beginsNew, beginsChange, entering) = (false, false, false)
    }

    // MARK: The list's rows

    /// Delete on a row: asked first, then the list's to send.
    func askDelete(_ slug: String, named name: String) {
        guard let list else { return }
        _ = asks(Self.delete(name)) { [weak list] confirmed in
            if confirmed { list?.delete(slug) }
        }
    }

    static func delete(_ name: String) -> ConfigureAsk {
        ConfigureAsk(title: NamedTemplateWords.deleteAsk(name), body: NamedTemplateWords.deleteSaid, confirm: NamedTemplateWords.delete, weight: .destroys)
    }

    // MARK: The page's verbs

    /// One of the page's offers pressed; Change opens its form, which is the window's place.
    package func perform(_ offer: TemplateOffer) {
        guard let page, page.busy == nil else { return }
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
            _ = asks(Self.delete(page.page.name ?? page.slug)) { [weak self, weak page] confirmed in
                guard confirmed, let self, let page, self.page === page else { return }
                deleting = page.slug
                page.delete()
            }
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
        let ask = ConfigureAsk(
            title: TemplateWords.discardTitle, body: TemplateWords.discards(since: clock(editing.since), version: version), confirm: TemplateWords.discardChanges, weight: .destroys
        )
        _ = asks(ask) { [weak self, weak page] confirmed in
            if confirmed, self?.page === page { page?.discard() }
        }
    }

    private func askTakeOver() {
        guard let page, page.page.offers.contains(.takeOver), let editing else { return }
        let name = store?.namedTemplates.names[editing.by] ?? "Someone"
        let ask = ConfigureAsk(title: TemplateWords.takeOverTitle, body: TemplateWords.takesOver(name, since: clock(editing.since)), confirm: TemplateWords.takeOver)
        _ = asks(ask) { [weak self, weak page] confirmed in
            guard confirmed, let self, let page, self.page === page else { return }
            page.takeOver()
            enter()
        }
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
        sheet.hold(on: window, confirmed: { [weak self] in self?.save() }, ended: { [weak self] in
            self?.saveSheet = nil
            self?.page?.dismissRefusal()
        })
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
        guard let refusal = page.refusal, case .ask(.save) = refusal.act else { return sheet.withdraw() }
        sheet.say(error: refusal.problem.said, remedy: refusal.problem.remedy, help: nil)
        sheet.refit()
    }

    // MARK: The terminal

    /// Continue editing: the terminal stands in the page's place, the person's press for it, which starts one that stopped.
    private func stand() {
        entering = false
        guard visit == nil, let page, page.page.offers.contains(.continueEditing), let editing, let machine, let look, let labels, let titleFont,
              let me = store?.me?.person.id else { return }
        window()?.makeFirstResponder(nil)
        let visit = TemplateVisit(page: page, me: me, stoppedAt: editing.phase == .known(.stopped) ? editing : nil, machine: machine, look: look, labels: labels, titleFont: titleFont)
        visit.view.onSave = { [weak self] in self?.askSave() }
        visit.view.onDiscard = { [weak self] in self?.askDiscard() }
        visit.view.onAction = { [weak self] in self?.endVisit() }
        self.visit = visit
        visit.show(editing, clock: clock(editing.since), busy: page.busy, refusal: page.refusal)
        visit.open()
    }

    /// The crumb back to the page: the terminal let go, the edit as the server holds it.
    func endVisit() {
        guard let visit else { return }
        visit.end()
        self.visit = nil
        if let page { Task { await page.refresh() } }
    }

    /// The terminal stood once the edit asked for is theirs, drawn as the edit is now, and let go once it is not theirs to type in.
    private func follow() {
        answered()
        guard let page else { return }
        if entering, page.busy == nil {
            if page.page.offers.contains(.continueEditing) {
                stand()
            } else if page.refusal != nil || !(editing?.by == store?.me?.person.id && [.known(.opening), .known(.takingOver)].contains(editing?.phase)) {
                entering = false
            }
        }
        // A template not held, and not gone, concludes nothing: its terminal stands until it is read.
        guard let visit, store?.namedTemplates.template(page.slug) != nil || page.page.state == .gone else { return }
        guard let editing, editing.by == store?.me?.person.id, visit.keeps(editing) else {
            saveSheet?.withdraw()
            return endVisit()
        }
        visit.show(editing, clock: clock(editing.since), busy: page.busy, refusal: saveSheet == nil ? page.refusal : nil)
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

    func show(_ editing: ChannelEnvironment.Template.Editing, clock: String, busy: TemplateAct?, refusal: TemplateRefusal?) {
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
    }

    package var back: ConfigureOpened? {
        templates.page.map { .row($0.slug) }
    }
}
