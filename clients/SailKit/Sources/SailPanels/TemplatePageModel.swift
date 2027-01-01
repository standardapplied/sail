import Foundation
import Observation
import SailAPI
import SailSession

/// A write of a named template that did not take: which, and why, in the server's words with what to do where it says.
public struct TemplateRefusal: Equatable, Sendable {
    public let act: TemplateAct
    public let problem: FieldProblem
    /// No answer came: it is unsaid once the template is seen to stand as `act` asked.
    public let unconfirmed: Bool

    init(act: TemplateAct, problem: FieldProblem, unconfirmed: Bool = false) {
        (self.act, self.problem, self.unconfirmed) = (act, problem, unconfirmed)
    }

    /// What is said of `act` that ended in `outcome`; nil where there is nothing to say.
    static func of(_ act: TemplateAct, _ outcome: NamedTemplateWrite.Outcome) -> Self? {
        let unconfirmed = if case .unconfirmed = outcome { true } else { false }
        return NamedTemplateWords.refusal(outcome).map { Self(act: act, problem: $0, unconfirmed: unconfirmed) }
    }
}

/// One named template's page over the store, the same on the Mac and the phone: the ``TemplatePage`` it draws, and its writes, one
/// at a time on this template wherever they were asked, each offered as the page offers it. Another template's writes never hold
/// it back. A refusal is kept until the person asks another, lets it go, or a write with no answer is seen done after all. Its
/// terminal is the screen's to open, offered with ``TemplateOffer/continueEditing``. A template deleted, here or anywhere else, is
/// ``OpenedPageState/gone``: the one thing a screen leaves on.
@MainActor @Observable
public final class TemplatePageModel {
    /// The kinds of change ``heard()`` is told of.
    public static let kinds: SessionStore.Changed = [.templates, .me, .connection]

    public let slug: String
    public private(set) var page = TemplatePage(TemplateFacts())
    /// The write of this template on its way: every other of it waits.
    public private(set) var busy: TemplateAct?
    public private(set) var refusal: TemplateRefusal?
    /// The change being typed; nil while none is.
    public var form: TemplateForm?

    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let standing: @MainActor () -> AgentsStanding
    @ObservationIgnored private let address: @MainActor () -> String
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let timeZone: TimeZone
    @ObservationIgnored private var shows = false
    @ObservationIgnored private var hold: Int?
    /// This page's write not settled yet.
    @ObservationIgnored private var asked: TemplateAct?

    public init(
        store: SessionStore, slug: String, standing: @escaping @MainActor () -> AgentsStanding, now: @escaping @MainActor () -> Date = { Date() },
        timeZone: TimeZone = .current, address: @escaping @MainActor () -> String = { "" }
    ) {
        self.address = address
        self.store = store
        self.slug = slug
        self.standing = standing
        self.now = now
        self.timeZone = timeZone
    }

    /// The page shows: the templates are held, and this one read again where they were held already, as nothing may have told of
    /// how it moved.
    public func start() {
        shows = true
        heard()
    }

    /// The page is gone: what it held is let go, and a write still on its way is acted on by no one, unless it shows again before
    /// it lands.
    public func stop() {
        let left = asked != nil
        (shows, asked, refusal, form) = (false, nil, nil, nil)
        if left { store.leave(templateWrite: slug) }
        store.hideTemplates(hold)
        hold = nil
    }

    /// The store, or what the person may do, changed.
    public func heard() {
        take()
        adopt()
        settle()
        let page = TemplatePage(facts)
        if page != self.page { self.page = page }
        if page.state == .gone, form != nil || refusal != nil { (form, refusal) = (nil, nil) }
        let write = store.namedTemplateWrites[slug]
        let busy = write?.underWay == true ? write?.act : nil
        if busy != self.busy { self.busy = busy }
        if let refusal, refusal.unconfirmed, isDone(refusal.act) { self.refusal = nil }
    }

    /// The person asked (Refresh, a pull, coming back to the window): this template is read again.
    public func refresh() async {
        await store.refreshTemplate(slug)
    }

    /// Try again, after it could not be read.
    public func tryAgain() {
        store.readTemplatesAgain()
        store.readTemplate(slug)
    }

    /// What leaving the page now would lose, asked first; nil where it holds nothing to lose.
    public var leaving: FormLeaving? {
        form?.edited == true ? .unsaved : nil
    }

    // MARK: Writes

    public func build() {
        ask(.ask(.build), offered: .build)
    }

    public func edit() {
        ask(.ask(.edit), offered: .edit)
    }

    /// Saves the edit as a new version, `note` saying what changed; a note the server would refuse is said here and not sent.
    public func save(note: String) {
        guard page.offers.contains(.save) else { return }
        if let problem = TemplateNote.problem(of: note) {
            refusal = TemplateRefusal(act: .ask(.save(note: note)), problem: FieldProblem(NamedTemplateWords.note(problem)))
            return
        }
        ask(.ask(.save(note: note)), offered: .save)
    }

    public func discard() {
        ask(.ask(.discard), offered: .discard)
    }

    /// Takes the edit from the person the template says is editing it.
    public func takeOver() {
        guard let from = store.namedTemplates.template(slug)?.template?.editing?.by else { return }
        ask(.ask(.takeOver(from: from)), offered: .takeOver)
    }

    public func makeDefault() {
        ask(.makeDefault, offered: .makeDefault)
    }

    public func delete() {
        ask(.delete, offered: .delete)
    }

    public func beginChanging() {
        guard form?.underWay != true, page.offers.contains(.change), let template = store.namedTemplates.template(slug) else { return }
        (form, refusal) = (TemplateForm(template), nil)
    }

    /// Nothing while a save is on its way, whose outcome the form is there to say.
    public func cancelChanging() {
        guard form?.underWay != true else { return }
        form = nil
    }

    /// Save Changes pressed.
    public func submit() {
        guard asked == nil, busy == nil, store.asks, page.offers.contains(.change), var typed = form else { return }
        let sent = typed.send()
        form = typed
        guard case let .change(change, tag)? = sent else { return }
        if !ask(.change(change, tag: tag), offered: .change) { form?.rest() }
    }

    /// Start Over: theirs in place of the person's edits.
    public func startOver() {
        form?.startOver()
        refusal = nil
    }

    public func dismissRefusal() {
        refusal = nil
    }

    /// Sends `act` where the page offers it and no write of the template is on its way: whether it went.
    @discardableResult
    private func ask(_ act: TemplateAct, offered: TemplateOffer) -> Bool {
        guard asked == nil, page.offers.contains(offered), store.namedTemplateWrites[slug]?.underWay != true else { return false }
        (asked, refusal) = (act, nil)
        let went = store.write(template: slug, act, asker: .page)
        if !went { asked = nil }
        heard()
        return went
    }

    // MARK: The store

    private func take() {
        guard shows, hold == nil, store.asks, store.me != nil else { return }
        let held = store.namedTemplates.list.value != nil
        // Marked taken before the store tells its listeners, who come back here.
        hold = 0
        hold = store.showTemplates()
        if held { store.readTemplate(slug) }
    }

    /// A write a page of this template left on its way, its own before it was shown again or another's that went: this page's to
    /// say.
    private func adopt() {
        guard shows, asked == nil, let write = store.namedTemplateWrites[slug], write.asker == .page, store.claim(templateWrite: slug) else { return }
        asked = write.act
    }

    private func settle() {
        guard let asked else { return }
        let write = store.namedTemplateWrites[slug].flatMap { $0.asker == .page && $0.act == asked ? $0 : nil }
        guard write?.underWay != true else { return }
        self.asked = nil
        guard let write else {
            form?.rest()
            return
        }
        // A change goes to the form that sent it; one adopted, or whose form is gone, is said over the page.
        if case .change = asked, form?.underWay == true {
            settleForm(write.outcome)
        } else {
            refusal = TemplateRefusal.of(asked, write.outcome)
        }
        store.letGo(templateWrite: slug)
    }

    private func settleForm(_ outcome: NamedTemplateWrite.Outcome) {
        switch outcome {
        case .taken: form = nil
        case let .refused(error), let .unconfirmed(error): form?.refuse(error, at: address())
        case let .stale(theirs): form?.outdated(by: theirs)
        case .underWay: break
        }
    }

    /// Whether the template stands as `act` asked, as last read: a write whose answer was lost may have been taken.
    private func isDone(_ act: TemplateAct) -> Bool {
        if act == .delete { return store.namedTemplates.missing.contains(slug) }
        guard let template = store.namedTemplates.template(slug) else { return false }
        let stands = template.template
        return switch act {
        case .ask(.build): stands?.state == .known(.building) || stands?.state == .known(.ready) && stands?.stale == false
        case .ask(.edit), .ask(.takeOver): stands?.editing?.by == store.me?.person.id
        case .ask(.save): stands != nil && (stands?.editing == nil || stands?.editing?.phase == .known(.saving))
        case .ask(.discard): stands != nil && (stands?.editing == nil || stands?.editing?.phase == .known(.discarding))
        case .makeDefault: template.isDefault
        case .create, .change, .delete: false
        }
    }

    private var facts: TemplateFacts {
        var facts = TemplateFacts()
        let held = store.namedTemplates
        facts.template = held.template(slug)
        facts.gone = held.missing.contains(slug) || held.list.value != nil && facts.template == nil
        facts.failed = held.failed[slug] ?? held.list.failure
        facts.standing = standing()
        facts.me = store.me?.person.id
        facts.names = held.names
        facts.channelNames = Dictionary((store.me?.channels ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        (facts.now, facts.timeZone) = (now(), timeZone)
        return facts
    }
}
