import Foundation
import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession

/// What the one who composes the app asks the templates' pages to open with, for frames. The app itself asks nothing.
public struct TemplatesLaunch: Equatable, Sendable {
    /// The new template's form, or a change's, filled as a person would.
    public var fills = false
    /// ... and sent as it shows.
    public var submits = false
    /// The list asks Delete of this template as it shows.
    public var deletes: String?
    /// The template's page presses this as it shows: `build`, `edit`, `continue`, `save`, `delete`, `discard`.
    public var presses: String?
    /// The pages start at their end.
    public var scrolled = false

    public init() {}
}

/// The way from a template's page to the terminal into its edit, which the person's Terminals hold: asked by the template's slug, as
/// `me`; `shown` is told the terminal's row id once it is held, `refused` why it is not, in the server's words.
public struct TemplateTerminals {
    let open: @MainActor (
        _ slug: String, _ name: String, _ me: String, _ shown: @escaping @MainActor (String) -> Void, _ refused: @escaping @MainActor (String) -> Void
    ) -> Void

    public init(open: @escaping @MainActor (
        _ slug: String, _ name: String, _ me: String, _ shown: @escaping @MainActor (String) -> Void, _ refused: @escaping @MainActor (String) -> Void
    ) -> Void) {
        self.open = open
    }

    public static var none: Self {
        Self { _, _, _, _, _ in }
    }
}

/// A model of the templates' pages as its hold drives it.
@MainActor
protocol HeldTemplatesModel: AnyObject {
    var form: TemplateForm? { get }
    var leaving: FormLeaving? { get }
    func start()
    func stop()
    func heard()
    func cancelForm()
}

extension TemplatesListModel: HeldTemplatesModel {
    func cancelForm() {
        cancelCreating()
    }
}

extension TemplatePageModel: HeldTemplatesModel {
    func cancelForm() {
        cancelChanging()
    }
}

/// A templates page's model on the phone's session, held for as long as a path of the shell's holds the page or the form over it, and
/// not by the page: a page drawn again (the width changed, the fold opened, its tab shown again) finds what was typed and the write on
/// its way. Told of each change it is drawn from, asked by the shell before the form is taken away with what was typed
/// (``EditWatcher``), and let go when no path holds either.
@MainActor @Observable
final class TemplateHold {
    /// The person is asked whether to let what they typed go.
    var asksLeave = false
    /// The form page saw the form, so the form going is the page's cue to go back.
    @ObservationIgnored var sawForm = false
    @ObservationIgnored var launched = false
    @ObservationIgnored let session: PhoneSession
    @ObservationIgnored var onClose: @MainActor () -> Void = {}
    @ObservationIgnored let model: any HeldTemplatesModel
    /// The page itself, and the form over it.
    @ObservationIgnored private let place: ConfigurePlace
    @ObservationIgnored let formPlace: ConfigurePlace
    @ObservationIgnored private let watcher = EditWatcher()
    @ObservationIgnored private(set) weak var shell: PhoneShellModel?
    @ObservationIgnored private var subscription: Subscription?
    @ObservationIgnored private var heldForm = false
    @ObservationIgnored private var closed = false

    init(session: PhoneSession, model: any HeldTemplatesModel, place: ConfigurePlace, form: ConfigurePlace) {
        self.session = session
        self.model = model
        self.place = place
        formPlace = form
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
        if shell?.holds(.configure(formPlace)) == true {
            // Marked here, so a form left before the path's change is followed is still let go.
            heldForm = true
            shell?.guardUnsaved(watcher)
        }
        guard subscription == nil else { return }
        self.shell = shell
        subscription = session.subscribe(to: TemplatesListModel.kinds) { [weak model] _ in model?.heard() }
        model.start()
        if let shell { follow(shell) }
    }

    /// Lets go of the form once its page is off every path, and of the whole once the page under it is too.
    private func follow(_ shell: PhoneShellModel) {
        let (page, form) = withObservationTracking {
            (shell.holds(.configure(place)), shell.holds(.configure(formPlace)))
        } onChange: { [weak self, weak shell] in
            Task { @MainActor in
                guard let self, let shell, self.shows else { return }
                self.follow(shell)
            }
        }
        if heldForm, !form {
            model.cancelForm()
            sawForm = false
            shell.releaseUnsaved(watcher)
        }
        heldForm = form
        if !page, !form { close() }
    }

    /// What the form page does as it shows and as the form changes: begins the form where there is none yet (once it is `ready`),
    /// and goes back once the form it showed is done with. Nothing while its page is off every path.
    func syncForm(ready: Bool, begin: () -> Void) {
        guard shell?.holds(.configure(formPlace)) == true else { return }
        if model.form != nil {
            sawForm = true
        } else if sawForm {
            sawForm = false
            shell?.pop(.configure(formPlace))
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

/// The templates' list as it is held.
@MainActor
final class TemplatesListHold {
    let hold: TemplateHold
    let model: TemplatesListModel

    init(session: PhoneSession, standing: @escaping @MainActor () -> AgentsStanding, address: @escaping @MainActor () -> String) {
        model = TemplatesListModel(store: session.store, standing: standing, address: address)
        hold = TemplateHold(session: session, model: model, place: .templates, form: .newTemplate)
        // Made, the form's page becomes the template's.
        model.onCreated = { [weak hold] slug in hold?.shell?.replace(.configure(.newTemplate), with: .configure(.template(slug))) }
    }
}

/// One template's page as it is held, and what the page asked of the person that the model does not hold: the note of a save, the
/// terminal asked for and why it was refused, and that the delete was asked here.
@MainActor @Observable
final class TemplatePageHold {
    @ObservationIgnored let hold: TemplateHold
    @ObservationIgnored let model: TemplatePageModel
    var asksNote = false
    var note = ""
    /// The terminal asked for and not answered yet.
    private(set) var opening = false
    var terminalRefusal: String?
    /// The person pressed Delete here, so the template gone is the page's cue to go back.
    @ObservationIgnored var deleted = false

    init(session: PhoneSession, slug: String, standing: @escaping @MainActor () -> AgentsStanding, address: @escaping @MainActor () -> String) {
        model = TemplatePageModel(store: session.store, slug: slug, standing: standing, address: address)
        hold = TemplateHold(session: session, model: model, place: .template(slug), form: .templateChange(slug))
    }

    /// What the page does as it is drawn anew: goes back where the template the person deleted here is gone, and lets go of a
    /// delete that was refused and of a save's note once there is nothing to save.
    func settle() {
        if model.page.state == .gone, deleted { hold.shell?.pop(.configure(.template(model.slug))) }
        if model.refusal?.act == .delete { deleted = false }
        if !model.page.offers.contains(.save), model.busy == nil, model.page.state == .shown { (note, asksNote) = ("", false) }
    }

    func delete() {
        deleted = true
        model.delete()
    }

    /// Save pressed on the note's sheet: the sheet goes once the write is on its way, and stays where the note is refused here.
    func save() {
        model.save(note: note)
        if model.busy != nil { asksNote = false }
    }

    /// The note's sheet put away: what was said here of a note the server would refuse goes with it.
    func noteDismissed() {
        if TemplateNote.problem(of: note) != nil, model.busy == nil { model.dismissRefusal() }
    }

    /// Continue editing: the terminal into the edit asked of `terminals`, and shown over the page where it still stands on top.
    func openTerminal(_ terminals: TemplateTerminals) {
        guard !opening, let me = hold.session.store.me?.person.id else { return }
        let slug = model.slug
        (opening, terminalRefusal) = (true, nil)
        terminals.open(slug, model.page.name ?? slug, me) { [weak self] id in
            guard let self else { return }
            opening = false
            let shell = hold.shell
            if shell?.selection == .configure(.template(slug)) { shell?.push(.terminal(id)) }
        } _: { [weak self] why in
            guard let self else { return }
            (opening, terminalRefusal) = (false, why)
        }
    }
}

/// The templates' pages open now, each held once for the person signed in.
@MainActor
final class TemplatePages {
    private let standing: @MainActor () -> AgentsStanding
    private let address: @MainActor () -> String
    private var list: TemplatesListHold?
    private var pages: [String: TemplatePageHold] = [:]
    let standingNow: @MainActor () -> AgentsStanding

    init(standing: @escaping @MainActor () -> AgentsStanding, address: @escaping @MainActor () -> String = { "" }) {
        self.standing = standing
        standingNow = standing
        self.address = address
    }

    func list(for session: PhoneSession) -> TemplatesListHold {
        if let list, list.hold.session === session { return list }
        list?.hold.close()
        let made = TemplatesListHold(session: session, standing: standing, address: address)
        made.hold.onClose = { [weak self, weak made] in
            if let self, self.list === made { self.list = nil }
        }
        list = made
        return made
    }

    func page(_ slug: String, for session: PhoneSession) -> TemplatePageHold {
        if let held = pages[slug], held.hold.session === session { return held }
        pages[slug]?.hold.close()
        let made = TemplatePageHold(session: session, slug: slug, standing: standing, address: address)
        made.hold.onClose = { [weak self, weak made] in
            if let self, pages[slug] === made { pages[slug] = nil }
        }
        pages[slug] = made
        return made
    }
}
