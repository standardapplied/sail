import Foundation
import Observation
import SailAPI
import SailSession

/// The company's templates as a list shows them, the same on the Mac and the phone: each with the channels that use it, the default
/// marked, where it stands in words, and what may be done with it from its row; and a new one's form. One write a template at a
/// time, none waiting on another's.
@MainActor @Observable
public final class TemplatesListModel {
    public static let kinds: SessionStore.Changed = [.templates, .me, .connection]

    public enum State: Equatable, Sendable {
        case reading
        case failed(String, mayTryAgain: Bool)
        /// None: ``NamedTemplateWords/empty``, with New template where it is offered.
        case empty
        case listed([Row])
    }

    public struct Row: Equatable, Identifiable, Sendable {
        /// Its slug.
        public let id: String
        public let name: String
        public let description: String?
        public let isDefault: Bool
        /// "Used by # app"; nil where no channel of the person's does.
        public let usedBy: String?
        /// Where it stands: "Current", "Building"; nil where the server has not said.
        public let standing: String?
        /// Make default and Delete, where they are the person's.
        public let offers: [TemplateOffer]
        public let busy: TemplateAct?
        public let refusal: TemplateRefusal?
    }

    public private(set) var state = State.reading
    public private(set) var mayCreate = false
    /// The new template being typed; nil while none is.
    public var form: TemplateForm?
    /// The slug of the template this list created last.
    public private(set) var created: String?
    public private(set) var standingUnread: String?

    /// A template was created, by its slug: the screen opens its page.
    @ObservationIgnored public var onCreated: @MainActor (String) -> Void = { _ in }

    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let standing: @MainActor () -> AgentsStanding
    @ObservationIgnored private let address: @MainActor () -> String
    @ObservationIgnored private var shows = false
    @ObservationIgnored private var hold: Int?
    /// This list's writes not settled yet, by slug.
    @ObservationIgnored private var asked: [String: TemplateAct] = [:]
    @ObservationIgnored private var refusals: [String: TemplateRefusal] = [:]
    /// The create not settled, or not known to have happened: its slug, and the server's refusal of it as taken where an earlier
    /// send of it had no answer, which the read of the slug judges.
    @ObservationIgnored private var creating: (slug: String, taken: SailError?)?
    /// By slug, the names this form's creates with no answer gave.
    @ObservationIgnored private var lost: [String: Set<String>] = [:]
    /// The name the create on its way gives.
    @ObservationIgnored private var naming = ""

    public init(store: SessionStore, standing: @escaping @MainActor () -> AgentsStanding, address: @escaping @MainActor () -> String = { "" }) {
        self.store = store
        self.standing = standing
        self.address = address
    }

    public func start() {
        shows = true
        heard()
    }

    public func stop() {
        let left = asked.keys.sorted()
        (shows, asked, refusals, creating, lost, form) = (false, [:], [:], nil, [:], nil)
        for slug in left { store.leave(templateWrite: slug) }
        store.hideTemplates(hold)
        hold = nil
    }

    public func heard() {
        take()
        settle()
        let may = standing()
        let writes = may.writes && may.unread == nil
        if writes != mayCreate { mayCreate = writes }
        if may.unreadSaid != standingUnread { standingUnread = may.unreadSaid }
        resolveLost()
        let state = drawn
        if state != self.state { self.state = state }
    }

    public func refresh() async {
        await store.refreshTemplates()
    }

    public func tryAgain() {
        store.readTemplatesAgain()
    }

    public var leaving: FormLeaving? {
        form?.edited == true ? .unsaved : nil
    }

    // MARK: Writes

    public func beginCreating() {
        guard mayCreate, form?.underWay != true else { return }
        (form, creating, lost) = (TemplateForm(), nil, [:])
    }

    /// Nothing while a create is on its way, whose outcome the form is there to say.
    public func cancelCreating() {
        guard form?.underWay != true else { return }
        (form, creating, lost) = (nil, nil, [:])
    }

    /// Create pressed: nothing while a write of the template it names is on its way.
    public func create() {
        guard mayCreate, shows, store.asks, var typed = form else { return }
        let slug = typed.slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard asked[slug] == nil, store.namedTemplateWrites[slug]?.underWay != true else { return }
        let sent = typed.send()
        form = typed
        guard case let .create(new)? = sent else { return }
        // One already held is another's, unless an earlier send of this one had no answer: seeing it later says nothing otherwise.
        creating = lost[new.slug] != nil || store.namedTemplates.template(new.slug) == nil ? (new.slug, nil) : nil
        naming = new.name ?? new.slug
        ask(new.slug, .create(new))
    }

    public func makeDefault(_ slug: String) {
        guard offers(slug).contains(.makeDefault) else { return }
        ask(slug, .makeDefault)
    }

    public func delete(_ slug: String) {
        guard offers(slug).contains(.delete) else { return }
        ask(slug, .delete)
    }

    public func dismissRefusal(_ slug: String) {
        guard refusals.removeValue(forKey: slug) != nil else { return }
        heard()
    }

    private func offers(_ slug: String) -> [TemplateOffer] {
        guard case let .listed(rows) = state else { return [] }
        return rows.first { $0.id == slug }?.offers ?? []
    }

    private func ask(_ slug: String, _ act: TemplateAct) {
        guard asked[slug] == nil, store.namedTemplateWrites[slug]?.underWay != true else { return }
        (asked[slug], refusals[slug]) = (act, nil)
        if !store.write(template: slug, act, asker: .list) {
            asked[slug] = nil
            if case .create = act { form?.rest() }
        }
        heard()
    }

    // MARK: The store

    private func take() {
        guard shows, hold == nil, store.asks, store.me != nil else { return }
        for (slug, write) in store.namedTemplateWrites where write.asker == .list && store.claim(templateWrite: slug) { asked[slug] = write.act }
        hold = 0
        hold = store.showTemplates()
    }

    private func settle() {
        for slug in asked.keys.sorted() {
            guard let act = asked[slug] else { continue }
            let write = store.namedTemplateWrites[slug].flatMap { $0.asker == .list && $0.act == act ? $0 : nil }
            guard write?.underWay != true else { continue }
            asked[slug] = nil
            guard let write else {
                if case .create = act { form?.rest() }
                continue
            }
            if case .create = act {
                settleCreate(slug, write.outcome)
            } else {
                refusals[slug] = TemplateRefusal.of(act, write.outcome)
            }
            store.letGo(templateWrite: slug)
        }
    }

    private func settleCreate(_ slug: String, _ outcome: NamedTemplateWrite.Outcome) {
        switch outcome {
        case .taken: made(slug)
        case let .refused(error):
            guard lost[slug] != nil, Self.takenSlug(error) else {
                creating = nil
                form?.refuse(error, at: address())
                return
            }
            // It may be the one the lost send made: the read says whose.
            creating = (slug, error)
            form?.doubt(NamedTemplateWords.unconfirmed)
            store.readTemplate(slug)
        case let .unconfirmed(error):
            lost[slug, default: []].insert(naming)
            form?.refuse(error, at: address())
        case .stale, .underWay: break
        }
    }

    private func made(_ slug: String) {
        (form, creating, lost, created) = (nil, nil, [:], slug)
        if shows { onCreated(slug) }
    }

    /// A create with no answer that the read since shows was made, and a write with no answer seen done after all.
    private func resolveLost() {
        resolveCreate()
        refusals = refusals.filter { slug, refusal in
            guard refusal.unconfirmed else { return true }
            return switch refusal.act {
            case .makeDefault: store.namedTemplates.template(slug)?.isDefault != true
            case .delete: !store.namedTemplates.missing.contains(slug)
            default: true
            }
        }
    }

    /// Whether the create with no answer was made: the template read under its slug is one this person made, named as a send of
    /// it named it. One that is another's, or not there to read, leaves the server's refusal of the slug standing.
    private func resolveCreate() {
        guard let creating, asked[creating.slug] == nil, let names = lost[creating.slug], !store.namedTemplates.reading(creating.slug) else { return }
        let template = store.namedTemplates.template(creating.slug)
        if let template, template.changed?.by == store.me?.person.id, names.contains(template.name) { return made(creating.slug) }
        guard let taken = creating.taken, template != nil || store.namedTemplates.missing.contains(creating.slug) else { return }
        (self.creating, lost[creating.slug]) = (nil, nil)
        form?.refuse(taken, at: address())
    }

    private static func takenSlug(_ error: SailError) -> Bool {
        guard case let .refused(refusal) = error else { return false }
        return error.settlesARetry && refusal.fieldErrors.contains { $0.field == "slug" }
    }

    private var drawn: State {
        let held = store.namedTemplates
        switch held.list {
        case .reading: return .reading
        case let .failed(error): return .failed(error.description, mayTryAgain: error.mayTryAgain)
        case let .read(templates):
            var facts = TemplateFacts()
            facts.standing = standing()
            facts.me = store.me?.person.id
            facts.channelNames = Dictionary((store.me?.channels ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            guard !templates.isEmpty else { return .empty }
            return .listed(templates.map { template in
                let write = store.namedTemplateWrites[template.slug]
                return Row(
                    id: template.slug, name: template.name, description: FoundationPage.oneLine(template.description), isDefault: template.isDefault,
                    usedBy: facts.usedBy(template), standing: TemplatePage.word(template.template),
                    offers: TemplateOffer.of(template, facts: facts).filter { $0 == .makeDefault || $0 == .delete },
                    busy: write?.underWay == true ? write?.act : nil, refusal: refusals[template.slug]
                )
            })
        }
    }
}
