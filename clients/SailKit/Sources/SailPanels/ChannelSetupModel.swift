import Foundation
import Observation
import SailAPI
import SailSession

/// A write the person asks of a channel's Setup: a company skill attached or taken off, by its id, or a template assigned, by its slug.
public enum ChannelSetupAsk: Equatable, Sendable {
    case attach(String)
    case detach(String)
    case assign(String)
}

/// A write of a channel's Setup that did not take: which, and why, in the server's words with what to do where it says.
public struct ChannelSetupRefusal: Equatable, Sendable {
    public let ask: ChannelSetupAsk
    public let problem: FieldProblem
}

/// A channel's Setup over the store, the same on the Mac and the phone: the ``ChannelSetupPage`` it draws, told of what the store holds
/// by ``heard()``; and its three writes, one at a time on the channel wherever they were asked, each offered as the page offers it. A
/// refusal is kept until the person asks another, lets it go, or what was asked is seen done after all. Where a row leads is the app's.
@MainActor @Observable
public final class ChannelSetupModel {
    public let channel: String
    public private(set) var page = ChannelSetupPage(ChannelSetupFacts())
    /// The write on its way to the channel, this page's or another's: every other waits.
    public private(set) var busy: ChannelSetupAsk?
    public private(set) var refusal: ChannelSetupRefusal?

    /// Opens a row's own page in Configure, by its id.
    @ObservationIgnored public var onAgent: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored public var onSkill: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored public var onConnector: @MainActor (String) -> Void = { _ in }
    /// Opens the form of a new agent or connector of this channel, by the channel's id.
    @ObservationIgnored public var onNewAgent: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored public var onNewConnector: @MainActor (String) -> Void = { _ in }
    /// Opens the channel's Environment page, by the channel's id.
    @ObservationIgnored public var onEnvironment: @MainActor (String) -> Void = { _ in }

    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let standing: @MainActor () -> AgentsStanding
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var shows = false
    @ObservationIgnored private var holds = false
    @ObservationIgnored private var hold: Int?
    @ObservationIgnored private var skillsHold: Int?
    /// This page's write not settled yet.
    @ObservationIgnored private var asked: ChannelSetupAsk?

    /// The Setup of `channel`; `standing` says what the person may do.
    public init(
        store: SessionStore, channel: String, standing: @escaping @MainActor () -> AgentsStanding, now: @escaping @MainActor () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.store = store
        self.channel = channel
        self.standing = standing
        self.now = now
        self.calendar = calendar
    }

    /// The page shows: the channel's setup and the company's skills are read and held, once the store has read the person.
    public func start() {
        shows = true
        heard()
    }

    /// The page is gone: what it held is let go, and a write still on its way is acted on by no one, unless the channel's Setup shows
    /// again before it lands.
    public func stop() {
        let left = asked
        (shows, holds, asked, refusal) = (false, false, nil, nil)
        store.hideChannelSetup(channel, token: hold)
        store.hideFoundations(skillsHold)
        (hold, skillsHold) = (nil, nil)
        if let key = left?.skill { store.leave(skillWrite: key) } else if left != nil { store.leave(templateAssign: channel) }
    }

    /// The store, or what the person may do, changed: the page is drawn again where anything it says did, and this page's write settled
    /// once it landed.
    public func heard() {
        take()
        settle()
        let page = ChannelSetupPage(facts)
        if page != self.page { self.page = page }
        let busy = underWay
        if busy != self.busy { self.busy = busy }
        if let refusal, isDone(refusal.ask) { self.refusal = nil }
    }

    /// Try again, after the setup could not be read.
    public func tryAgain() {
        store.readChannelSetupAgain(channel)
    }

    /// A pull to refresh, or a list of choices opened: the setup, the templates and the company's skills are read again as the
    /// server has them now.
    public func refresh() async {
        async let setup: Void = store.refreshChannelSetup(channel)
        async let skills: Void = store.refreshFoundations()
        _ = await (setup, skills)
    }

    // MARK: Writes

    /// Attaches company skill `id`, one of ``ChannelSetupPage/skillChoices``; one picked from a list opened before it went says so.
    public func attach(skill id: String) {
        guard page.skillChoices.contains(where: { $0.id == id }) else { return notOffered(.attach(id)) }
        ask(.attach(id))
    }

    /// Takes skill `id` off the channel, one whose row ``ChannelSetupPage/Row/detaches``.
    public func detach(skill id: String) {
        guard page.skills.content?.contains(where: { $0.id == id && $0.detaches }) == true else { return }
        ask(.detach(id))
    }

    /// Assigns template `slug`, one of ``ChannelSetupPage/templateChoices`` that is not chosen already; one picked from a
    /// list opened before it went says so.
    public func assign(template slug: String) {
        guard page.templateChoices.contains(where: { $0.id == slug && !$0.chosen }) else { return notOffered(.assign(slug)) }
        ask(.assign(slug))
    }

    /// Lets go of what is said of a write that did not take.
    public func dismissRefusal() {
        refusal = nil
    }

    /// `ask` picked, which the page offers no longer: said, unless the channel holds it already or another write is on its way.
    private func notOffered(_ ask: ChannelSetupAsk) {
        guard underWay == nil, asked == nil, !isDone(ask) else { return }
        refusal = ChannelSetupRefusal(ask: ask, problem: ChannelSetupWords.notOffered(ask))
    }

    private func ask(_ ask: ChannelSetupAsk) {
        guard underWay == nil, asked == nil else { return }
        (asked, refusal) = (ask, nil)
        switch ask {
        case let .attach(id): store.write(.attach(channel: channel), skill: SkillKey(.company, id: id), asker: .setup)
        case let .detach(id): store.write(.detach(channel: channel), skill: SkillKey(.company, id: id), asker: .setup)
        case let .assign(slug): store.assign(template: slug, to: channel)
        }
        heard()
    }

    // MARK: The store

    /// Holds what the page shows, once the person is read: a setup read before them could miss what changed until the stream opened,
    /// so the store would read it twice. A write the channel's Setup left on its way is this page's again. Holding tells the store's
    /// listeners, who come back here: it is marked taken first.
    private func take() {
        guard shows, !holds, store.asks, store.me != nil else { return }
        holds = true
        if asked == nil { asked = claimed() }
        hold = store.showChannelSetup(channel)
        skillsHold = store.showFoundations([.skills])
    }

    /// The write a Setup of the channel left on its way, claimed; nil where none was.
    private func claimed() -> ChannelSetupAsk? {
        if let assign = store.templateAssigns[channel], store.claim(templateAssign: channel) { return .assign(assign.template) }
        return store.skillWrites.values.lazy.filter { $0.asker == .setup }.first { ask(of: $0) != nil && store.claim(skillWrite: $0.key) }.flatMap(ask(of:))
    }

    /// The write on its way to the channel, whichever page asked it.
    private var underWay: ChannelSetupAsk? {
        if let assign = store.templateAssigns[channel], assign.underWay { return .assign(assign.template) }
        return store.skillWrites.values.lazy.filter(\.underWay).compactMap(ask(of:)).first
    }

    /// What `write` asks of this channel; nil for a write of another channel's or of the skill itself.
    private func ask(of write: SkillWrite) -> ChannelSetupAsk? {
        switch write.kind {
        case .attach(channel): write.key.id.map(ChannelSetupAsk.attach)
        case .detach(channel): write.key.id.map(ChannelSetupAsk.detach)
        default: nil
        }
    }

    /// This page's write, once it landed, is let go of in the store; one that did not take is said. One already let go was taken.
    private func settle() {
        guard let asked else { return }
        let failed: SailError?
        if let key = asked.skill {
            let write = store.skillWrites[key].flatMap { $0.asker == .setup && ask(of: $0) == asked ? $0 : nil }
            guard write?.underWay != true else { return }
            failed = if case let .failed(error)? = write?.outcome { error } else { nil }
            self.asked = nil
            if write != nil { store.letGo(skillWrite: key) }
        } else {
            guard store.templateAssigns[channel]?.underWay != true else { return }
            failed = store.templateAssigns[channel]?.failed
            self.asked = nil
            store.letGo(templateAssign: channel)
        }
        if let failed { refusal = ChannelSetupRefusal(ask: asked, problem: ChannelSetupWords.refusal(failed)) }
    }

    /// Whether the channel holds what `ask` asked, as last read: a write whose answer was lost may have been taken.
    private func isDone(_ ask: ChannelSetupAsk) -> Bool {
        guard let setup = store.channelSetups[channel]?.setup.value else { return false }
        return switch ask {
        case let .attach(id): setup.skills.contains { $0.id == id }
        case let .detach(id): !setup.skills.contains { $0.id == id }
        case let .assign(slug): setup.template == slug
        }
    }

    private var facts: ChannelSetupFacts {
        var facts = ChannelSetupFacts()
        let held = store.channelSetups[channel]
        (facts.setup, facts.templates, facts.skills) = (held?.setup, held?.templates, store.foundations.skills)
        facts.standing = standing()
        facts.companyHeld = store.me?.server.agentsPaused == true
        facts.channelNames = Dictionary((store.me?.channels ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        facts.me = store.me?.person.id
        let template = held?.setup.value?.environment.template
        for id in [template?.build?.by, template?.editing?.by, template?.savedBy].compactMap(\.self) { facts.names[id] = store.name(of: id, in: channel) }
        facts.written = Set(store.skillWrites.values.filter { $0.underWay && $0.key.scope == .company && ask(of: $0) == nil }.compactMap(\.key.id))
        (facts.now, facts.calendar) = (now(), calendar)
        return facts
    }
}

extension ChannelSetupAsk {
    /// The company skill it writes; nil for a template's assignment.
    var skill: SkillKey? {
        switch self {
        case let .attach(id), let .detach(id): SkillKey(.company, id: id)
        case .assign: nil
        }
    }
}
