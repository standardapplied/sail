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
    @ObservationIgnored private var shows = false
    @ObservationIgnored private var hold: Int?
    /// This list's writes not settled yet, by slug.
    @ObservationIgnored private var asked: [String: TemplateAct] = [:]
    @ObservationIgnored private var refusals: [String: TemplateRefusal] = [:]
    /// The slug of the create not settled, or not known to have happened.
    @ObservationIgnored private var creating: (slug: String, name: String?)?

    public init(store: SessionStore, standing: @escaping @MainActor () -> AgentsStanding) {
        self.store = store
        self.standing = standing
    }

    public func start() {
        shows = true
        heard()
    }

    public func stop() {
        let left = asked.keys.sorted()
        (shows, asked, refusals, creating, form) = (false, [:], [:], nil, nil)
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
        guard mayCreate else { return }
        (form, creating) = (TemplateForm(), nil)
    }

    public func cancelCreating() {
        (form, creating) = (nil, nil)
    }

    /// Create pressed: nothing while a write of the template it names is on its way.
    public func create() {
        guard mayCreate, shows, store.asks, var typed = form else { return }
        let slug = typed.slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard asked[slug] == nil, store.namedTemplateWrites[slug]?.underWay != true else { return }
        let sent = typed.send()
        form = typed
        guard case let .create(new)? = sent else { return }
        // One already held is another's: seeing it later says nothing of this create.
        creating = store.namedTemplates.template(new.slug) == nil ? (new.slug, new.name) : nil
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
                refusals[slug] = NamedTemplateWords.refusal(write.outcome).map { TemplateRefusal(act: act, problem: $0) }
            }
            store.letGo(templateWrite: slug)
        }
    }

    private func settleCreate(_ slug: String, _ outcome: NamedTemplateWrite.Outcome) {
        switch outcome {
        case .taken: made(slug)
        case let .refused(error):
            creating = nil
            form?.refuse(error)
        case let .unconfirmed(error): form?.refuse(error)
        case .stale, .underWay: break
        }
    }

    private func made(_ slug: String) {
        (form, creating, created) = (nil, nil, slug)
        if shows { onCreated(slug) }
    }

    /// A create with no answer that the read since shows was made, and a write with no answer seen done after all.
    private func resolveLost() {
        if let creating, asked[creating.slug] == nil, let template = store.namedTemplates.template(creating.slug), creating.name.map({ $0 == template.name }) ?? true {
            made(creating.slug)
        }
        refusals = refusals.filter { slug, refusal in
            guard refusal.problem.said == NamedTemplateWords.unconfirmed else { return true }
            return switch refusal.act {
            case .makeDefault: store.namedTemplates.template(slug)?.isDefault != true
            case .delete: !store.namedTemplates.missing.contains(slug)
            default: true
            }
        }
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
