import Foundation
import Observation
import SailAPI
import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession

/// What the one who composes the app asks the templates' pages to open with, for frames. The app itself asks nothing.
public struct TemplatesLaunch: Equatable, Sendable {
    /// The new template's form, or a change's, filled as a person would; with how many repositories, and with Custom's size.
    public var fills = false
    public var repositories = 1
    public var custom = false
    /// ... and sent as it shows, or left with Back.
    public var submits = false
    public var leaves = false
    /// The list asks Delete of this template as it shows.
    public var deletes: String?
    /// The template's page presses this as it shows: `build`, `edit`, `continue`, `save`, `delete`, `discard`, `takeover`,
    /// or `build-leave`, Build and then Back.
    public var presses: String?
    /// The pages start at their end.
    public var scrolled = false

    public init() {}
}

/// The way from a template's page to the terminal into its edit, which the person's Terminals hold. `open` asks it by the
/// template's slug, as `me`: `shown` is told the terminal's row id once it is held, `refused` why it is not, in the server's words,
/// or nothing where it was let go with nothing to say. `row` is the id its page has; `close` lets its session go.
public struct TemplateTerminals {
    public typealias Open = @MainActor (
        _ slug: String, _ name: String, _ me: String, _ shown: @escaping @MainActor (String) -> Void, _ refused: @escaping @MainActor (String?) -> Void
    ) -> Void

    let open: Open
    let row: @MainActor (_ slug: String) -> String
    let close: @MainActor (_ slug: String) -> Void

    public init(open: @escaping Open, row: @escaping @MainActor (String) -> String = { $0 }, close: @escaping @MainActor (String) -> Void = { _ in }) {
        self.open = open
        self.row = row
        self.close = close
    }

    public static var none: Self {
        Self { _, _, _, _, refused in refused(nil) }
    }
}

/// What was refused of a template once the page that asked had gone.
struct UnsaidRefusal: Equatable {
    let slug: String
    let name: String
    let problem: FieldProblem
}

/// The refusals no page was left to say: each is said on its template's row and page until let go, and by the house toast where
/// neither is on screen.
@MainActor @Observable
final class TemplatesUnsaid {
    private(set) var bySlug: [String: UnsaidRefusal] = [:]

    func say(_ refusal: UnsaidRefusal, shell: PhoneShellModel?) {
        bySlug[refusal.slug] = refusal
        guard let shell, shell.selection != .configure(.templates), shell.selection != .configure(.template(refusal.slug)) else { return }
        shell.toasts.show(NamedTemplateWords.notDone(refusal.name, refusal.problem.said))
    }

    func letGo(_ slug: String) {
        bySlug[slug] = nil
    }

    func clear() {
        bySlug = [:]
    }
}

/// A model of the templates' pages as its hold drives it.
@MainActor
protocol HeldTemplatesModel: AnyObject {
    var form: TemplateForm? { get }
    var leaving: FormLeaving? { get }
    /// A write it asked is on its way.
    var writing: Bool { get }
    /// What was refused of its writes, beside a form's.
    var refused: [UnsaidRefusal] { get }
    func start()
    func stop()
    func heard()
    func cancelForm()
    func forgetRefusals()
}

extension HeldTemplatesModel {
    /// What was refused of the form's send, once it is over.
    var formRefused: UnsaidRefusal? {
        guard let form, !form.underWay else { return nil }
        let fields = form.fields
        let problem = form.theirs != nil ? FieldProblem(NamedTemplateWords.changedSince)
            : fields.refused.first.map { FieldProblem($0) } ?? form.problems.values.first ?? fields.urlsRefused.values.first
            ?? fields.pathsRefused.values.first ?? fields.customRefused.values.first
        let slug = form.slug.trimmingCharacters(in: .whitespacesAndNewlines)
        return problem.map { UnsaidRefusal(slug: slug, name: form.name.isEmpty ? slug : form.name, problem: $0) }
    }
}

extension TemplatesListModel: HeldTemplatesModel {
    private var rows: [Row] {
        if case let .listed(rows) = state { rows } else { [] }
    }

    var writing: Bool {
        form?.underWay == true || rows.contains { $0.busy != nil }
    }

    var refused: [UnsaidRefusal] {
        rows.compactMap { row in row.refusal.map { UnsaidRefusal(slug: row.id, name: row.name, problem: $0.problem) } }
    }

    func cancelForm() {
        cancelCreating()
    }

    func forgetRefusals() {
        for row in rows where row.refusal != nil { dismissRefusal(row.id) }
    }
}

extension TemplatePageModel: HeldTemplatesModel {
    var writing: Bool {
        busy != nil || form?.underWay == true
    }

    var refused: [UnsaidRefusal] {
        refusal.map { [UnsaidRefusal(slug: slug, name: page.name ?? slug, problem: $0.problem)] } ?? []
    }

    func cancelForm() {
        cancelChanging()
    }

    func forgetRefusals() {
        dismissRefusal()
    }
}

/// A templates page's model on the phone's session, held for as long as a path of the shell's holds the page or the form over it, and
/// not by the page: a page drawn again (the width changed, the fold opened, its tab shown again) finds what was typed and the write on
/// its way. Told of each change it is drawn from, asked by the shell before the form is taken away with what was typed
/// (``EditWatcher``), and let go when no path holds either, once its own write has settled: what that write was refused is said
/// where the person is (``TemplatesUnsaid``).
@MainActor @Observable
final class TemplateHold {
    /// The person is asked whether to let what they typed go.
    var asksLeave = false
    /// The size's pick is up over the form.
    var picksSize = false
    /// The form page saw the form, so the form going is the page's cue to go back.
    @ObservationIgnored var sawForm = false
    @ObservationIgnored var launched = false
    @ObservationIgnored let session: PhoneSession
    @ObservationIgnored var onClose: @MainActor () -> Void = {}
    /// Told after each change is taken in and each change of the paths.
    @ObservationIgnored var onSync: @MainActor () -> Void = {}
    @ObservationIgnored let model: any HeldTemplatesModel
    /// The page itself, and the form over it.
    @ObservationIgnored private let place: ConfigurePlace
    @ObservationIgnored let formPlace: ConfigurePlace
    @ObservationIgnored private let unsaid: TemplatesUnsaid
    @ObservationIgnored private let watcher = EditWatcher()
    @ObservationIgnored private(set) weak var shell: PhoneShellModel?
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var heldPage = false
    @ObservationIgnored private var heldForm = false
    /// The page, or the form, went while a write was on its way.
    @ObservationIgnored private var leftPage = false
    @ObservationIgnored private var leftForm = false
    @ObservationIgnored private(set) var closed = false

    init(session: PhoneSession, model: any HeldTemplatesModel, place: ConfigurePlace, form: ConfigurePlace, unsaid: TemplatesUnsaid) {
        self.session = session
        self.model = model
        self.place = place
        formPlace = form
        self.unsaid = unsaid
        watcher.page = .configure(form)
        // A write on its way is not asked about: leaving would not undo it.
        watcher.holds = { [weak model] in model?.form?.underWay != true && model?.leaving != nil }
        watcher.ask = { [weak self] in
            self?.asksLeave = true
            return self != nil
        }
    }

    var shows: Bool {
        subscription != nil
    }

    /// A page of it shows on `shell`, the first time or again.
    func appear(in shell: PhoneShellModel?) {
        guard !closed else { return }
        let first = subscription == nil
        if first { self.shell = shell }
        // Marked here, so a page left before the path's change is followed is still let go.
        if shell?.holds(.configure(place)) == true { (heldPage, leftPage) = (true, false) }
        if shell?.holds(.configure(formPlace)) == true {
            (heldForm, leftForm) = (true, false)
            if model.form != nil { sawForm = true }
            shell?.guardUnsaved(watcher)
        }
        guard first else { return }
        subscription = session.subscribe(to: TemplatesListModel.kinds) { [weak self] _ in self?.heard() }
        model.start()
        follow()
    }

    private func heard() {
        // The paths first, so a page that went is known to have gone while its write was still on its way.
        sync()
        guard !closed else { return }
        model.heard()
        sync()
    }

    /// Follows the shell's paths for as long as it is held.
    private func follow() {
        guard let shell, shows else { return }
        withObservationTracking {
            for destination in PhoneTab.allCases { _ = shell.path(of: destination) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        sync()
    }

    private func sync() {
        guard let shell, shows else { return }
        let page = shell.holds(.configure(place)), form = shell.holds(.configure(formPlace))
        if heldForm, !form {
            if model.writing { leftForm = true } else { model.cancelForm() }
            sawForm = false
            shell.releaseUnsaved(watcher)
        }
        if heldPage, !page, model.writing { leftPage = true }
        (heldPage, heldForm) = (page, form)
        if page { leftPage = false }
        if form { leftForm = false }
        // Back once the form shown is done with, from whichever tab the page is on top of.
        if sawForm, model.form == nil, shell.removeFromTop(.configure(formPlace)) { sawForm = false }
        onSync()
        // A write nothing will answer any more is not waited for.
        let writing = model.writing && session.store.asks
        guard !writing else { return }
        if leftForm {
            leftForm = false
            if let refused = model.formRefused { unsaid.say(refused, shell: shell) }
            model.cancelForm()
        }
        if leftPage {
            leftPage = false
            for refused in model.refused { unsaid.say(refused, shell: shell) }
            model.forgetRefusals()
        }
        if !page, !form { close() }
    }

    /// What the form page does as it shows and as the form changes: begins the form where there is none yet (once it is `ready`),
    /// and goes back once the form it showed is done with. Nothing while its page is off every path.
    func syncForm(ready: Bool, begin: () -> Void) {
        guard shell?.holds(.configure(formPlace)) == true else { return }
        if model.form != nil {
            sawForm = true
        } else if sawForm {
            if shell?.removeFromTop(.configure(formPlace)) == true { sawForm = false }
        } else if ready {
            begin()
        }
    }

    /// The person let what they typed go: the leave that asked goes on.
    func discard() {
        asksLeave = false
        shell?.releaseUnsaved(watcher)
        watcher.goOn()
    }

    func keepEditing() {
        asksLeave = false
        watcher.stay()
    }

    func close() {
        guard !closed else { return }
        closed = true
        end()
        onClose()
    }

    private func end() {
        shell?.releaseUnsaved(watcher)
        guard let subscription else { return }
        subscription.cancel()
        self.subscription = nil
        model.stop()
    }

    isolated deinit {
        end()
    }
}

/// The templates' list as it is held, and the row it asks to delete.
@MainActor @Observable
final class TemplatesListHold {
    @ObservationIgnored let hold: TemplateHold
    @ObservationIgnored let model: TemplatesListModel
    let unsaid: TemplatesUnsaid
    /// The row whose delete is asked.
    var deleting: TemplatesListModel.Row?

    init(session: PhoneSession, unsaid: TemplatesUnsaid, standing: @escaping @MainActor () -> AgentsStanding, address: @escaping @MainActor () -> String) {
        model = TemplatesListModel(store: session.store, standing: standing, address: address)
        hold = TemplateHold(session: session, model: model, place: .templates, form: .newTemplate, unsaid: unsaid)
        self.unsaid = unsaid
        // Made, the form's page becomes the template's.
        model.onCreated = { [weak hold] slug in hold?.shell?.replace(.configure(.newTemplate), with: .configure(.template(slug))) }
    }

    /// The list's page shows: the templates are read again, as the server tells nothing of how one no channel uses moved.
    @discardableResult
    func appear(in shell: PhoneShellModel?) -> Task<Void, Never> {
        hold.appear(in: shell)
        model.heard()
        return Task { await model.refresh() }
    }

    func makeDefault(_ slug: String) {
        unsaid.letGo(slug)
        model.makeDefault(slug)
    }

    func delete(_ slug: String) {
        unsaid.letGo(slug)
        model.delete(slug)
    }

    func create() {
        if let slug = model.form?.slug { unsaid.letGo(slug) }
        model.create()
    }

    /// What is said refused of `row`: its own, else what no page was left to say.
    func problem(of row: TemplatesListModel.Row) -> FieldProblem? {
        row.refusal?.problem ?? unsaid.bySlug[row.id]?.problem
    }

    func dismiss(_ slug: String) {
        unsaid.letGo(slug)
        model.dismissRefusal(slug)
    }
}

/// Who Take over would take the edit from, as it is asked.
struct TakeOverAsk: Equatable {
    let by: String
    let name: String
    let since: String

    var said: String {
        NamedTemplateWords.takesOver(name, since: since)
    }
}

/// One template's page as it is held, and what the page asked of the person that the model does not hold: what it asks before an act,
/// the note of a save, the terminal asked for and why it was refused, and that the delete was asked here.
@MainActor @Observable
final class TemplatePageHold {
    @ObservationIgnored let hold: TemplateHold
    @ObservationIgnored let model: TemplatePageModel
    @ObservationIgnored let terminals: TemplateTerminals
    let unsaid: TemplatesUnsaid
    var asksNote = false
    var note = ""
    var asksDiscard = false
    var asksDelete = false
    var takingOver: TakeOverAsk?
    /// The terminal asked for and not answered yet.
    private(set) var opening = false
    var terminalRefusal: String?
    /// Why nothing can be sent now, in the connection's words; nil while it can.
    private(set) var unsendable: String?
    /// The person pressed Delete here, so the template gone is the page's cue to go back.
    @ObservationIgnored var deleted = false

    init(
        session: PhoneSession, slug: String, unsaid: TemplatesUnsaid, terminals: TemplateTerminals, standing: @escaping @MainActor () -> AgentsStanding,
        address: @escaping @MainActor () -> String
    ) {
        model = TemplatePageModel(store: session.store, slug: slug, standing: standing, address: address)
        hold = TemplateHold(session: session, model: model, place: .template(slug), form: .templateChange(slug), unsaid: unsaid)
        self.unsaid = unsaid
        self.terminals = terminals
        hold.onSync = { [weak self] in self?.settle() }
    }

    /// What the page does as anything it is drawn from changes: goes back where the template the person deleted here is gone, lets go
    /// of what it asks once that no longer stands, and of the terminal once the edit is not the person's to type in.
    func settle() {
        let store = hold.session.store
        let word = store.asks ? nil : (store.connection == .needsUpdate ? ChannelConnection.needsUpdate : .signedOut).said
        if word != unsendable { unsendable = word }
        if model.page.state == .gone, deleted, hold.shell?.removeFromTop(.configure(.template(model.slug))) == true { deleted = false }
        if model.refusal?.act == .delete { deleted = false }
        if !model.page.offers.contains(.save), model.busy == nil, model.page.state == .shown, asksNote || !note.isEmpty { (note, asksNote) = ("", false) }
        if let takingOver, editor != takingOver.by { self.takingOver = nil }
        releaseTerminal()
    }

    private var editor: String? {
        hold.session.store.namedTemplates.template(model.slug)?.template?.editing?.by
    }

    /// Lets the terminal's session go once nothing shows it and the page it is reached from is gone or offers it no more.
    private func releaseTerminal() {
        guard let shell = hold.shell, !shell.holds(.terminal(terminals.row(model.slug))) else { return }
        let page = model.page
        let over = page.state == .gone || page.state == .shown && page.standingUnread == nil && !page.offers.contains(.continueEditing)
        if over || !shell.holds(.configure(.template(model.slug))) { terminals.close(model.slug) }
    }

    /// A press on the page forgets what was said here of an earlier one no page was left to say.
    func pressed() {
        unsaid.letGo(model.slug)
    }

    func delete() {
        deleted = true
        model.delete()
    }

    /// Take over pressed: asked first, naming who edits and since when.
    func askTakeOver() {
        let store = hold.session.store
        guard let editing = store.namedTemplates.template(model.slug)?.template?.editing else { return }
        let name = editing.by == "sail" ? "Sail" : store.namedTemplates.names[editing.by] ?? "Someone"
        takingOver = TakeOverAsk(by: editing.by, name: name, since: TemplateBuild.clock(editing.since, .current))
    }

    /// Taken from exactly whom was named.
    func takeOver(_ ask: TakeOverAsk) {
        takingOver = nil
        guard editor == ask.by else { return }
        model.takeOver()
    }

    /// Save pressed on the note's sheet: the sheet goes once the write is on its way, and stays where the note is refused here.
    func save() {
        guard hold.session.store.asks else { return settle() }
        model.save(note: note)
        if model.busy != nil { asksNote = false }
    }

    /// The note's sheet put away: what was said here of a note the server would refuse goes with it.
    func noteDismissed() {
        if TemplateNote.problem(of: note) != nil, model.busy == nil { model.dismissRefusal() }
    }

    /// Continue editing: the terminal into the edit asked for, and shown over the page where it still stands on top.
    func openTerminal() {
        guard !opening, let me = hold.session.store.me?.person.id else { return }
        let slug = model.slug
        (opening, terminalRefusal) = (true, nil)
        terminals.open(slug, model.page.name ?? slug, me) { [weak self] id in
            guard let self else { return }
            opening = false
            if hold.shell?.selection == .configure(.template(slug)) { hold.shell?.push(.terminal(id)) }
        } _: { [weak self] why in
            guard let self else { return }
            (opening, terminalRefusal) = (false, why)
        }
    }
}

/// The templates' pages open now, each held once for the person signed in.
@MainActor
final class TemplatePages {
    /// What the person may do, which each page is drawn by and follows.
    let standing: @MainActor () -> AgentsStanding
    private let address: @MainActor () -> String
    private let terminals: TemplateTerminals
    let unsaid = TemplatesUnsaid()
    private var session: ObjectIdentifier?
    private var list: TemplatesListHold?
    private var pages: [String: TemplatePageHold] = [:]

    init(standing: @escaping @MainActor () -> AgentsStanding, address: @escaping @MainActor () -> String = { "" }, terminals: TemplateTerminals = .none) {
        self.standing = standing
        self.address = address
        self.terminals = terminals
    }

    /// What one person was told is not another's to read.
    private func signedIn(_ now: PhoneSession) {
        let now = ObjectIdentifier(now)
        if let session, session != now { unsaid.clear() }
        session = now
    }

    /// The list held, made where none is. Asked as a page appears, never as a view is made, so none is left unheld.
    func list(for session: PhoneSession) -> TemplatesListHold {
        signedIn(session)
        if let list, list.hold.session === session { return list }
        list?.hold.close()
        let made = TemplatesListHold(session: session, unsaid: unsaid, standing: standing, address: address)
        made.hold.onClose = { [weak self, weak made] in
            if let self, self.list === made { self.list = nil }
        }
        list = made
        return made
    }

    func page(_ slug: String, for session: PhoneSession) -> TemplatePageHold {
        signedIn(session)
        if let held = pages[slug], held.hold.session === session { return held }
        pages[slug]?.hold.close()
        let made = TemplatePageHold(session: session, slug: slug, unsaid: unsaid, terminals: terminals, standing: standing, address: address)
        made.hold.onClose = { [weak self, weak made] in
            if let self, pages[slug] === made { pages[slug] = nil }
        }
        pages[slug] = made
        return made
    }
}
