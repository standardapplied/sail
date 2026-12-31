import Foundation
import Observation
import SailAPI
import SailChat
import SailSession

/// The New workspace form over the store, the same on the Mac and the phone: a title, the channel it belongs to, and, where there is
/// anything to choose, the template it is made from and the machine it runs on. ``create()`` creates the person's own thread with a kept
/// sandbox started, and says which thread, whose terminal the screen opens. One model is one opening of the form.
///
/// What was sent keeps its client id until its title, channel or template changes, so one whose answer was lost, or whose sandbox the
/// server would not start, is never created twice by asking again.
@MainActor @Observable
public final class NewWorkspaceModel {
    public enum Field: Hashable, Sendable {
        case title, channel, template, host
    }

    /// One of a field's choices: what is picked by it, nil for the one that leaves it to the channel or the server; its words; and more
    /// of it, where there is more (the channel's own template by name, where a machine stands when it is not online).
    public struct Choice: Equatable, Identifiable, Sendable {
        public let id: String?
        public let title: String
        public let detail: String?
    }

    /// Why a field's choices could not be read, in words that name them and say why in the server's, and whether asking again may
    /// help (``tryAgain(_:)``).
    public struct Unread: Equatable, Sendable {
        public let words: String
        public let again: Bool

        init?(_ field: Field, _ error: SailError?) {
            guard let error, let why = ChatWords.refusal(error) else { return nil }
            (words, again) = (NewWorkspaceWords.unread(field, why), error.mayTryAgain)
        }
    }

    /// The most UTF-16 units the server takes as a thread's title.
    public nonisolated static let longestTitle = 200
    /// The kinds of change ``heard()`` is told of.
    public static let kinds: SessionStore.Changed = [.me, .channelSetup, .runners, .connection]

    public var title = "" {
        didSet { if title != oldValue { refusals[.title] = nil } }
    }

    /// The template picked, by its slug; nil, the channel's own.
    public var template: String? {
        didSet { if template != oldValue { refusals[.template] = nil } }
    }

    /// The machine picked, by its id; nil, the server's own choice.
    public var host: String? {
        didSet { if host != oldValue { refusals[.host] = nil } }
    }

    /// The channels the person may post in, by name.
    public private(set) var channels: [Channel] = []
    /// The channel's own template and the others the company has; empty, the field then hidden, where there is no other
    /// or they could not be read (``unread``).
    public private(set) var templates: [Choice] = []
    /// The server's own choice and each machine the person may use; empty, the field then hidden, of fewer than two or
    /// where they could not be read (``unread``).
    public private(set) var hosts: [Choice] = []
    /// Why the choices of ``Field/template`` or ``Field/host`` could not be read, said in that field's place: the form creates all the
    /// same, leaving them to the channel and the server.
    public private(set) var unread: [Field: Unread] = [:]
    public private(set) var busy = false
    /// What was refused under a field, and over the whole form where no field is named.
    public private(set) var refusals: [Field: FieldProblem] = [:]
    public private(set) var refusal: FieldProblem?
    /// The thread created: the form is done.
    public private(set) var created: String?
    /// The thread created as the server made it, with its channel and title: set before ``onCreated`` is told.
    public private(set) var createdThread: ChannelThread?

    /// The workspace was created, by its thread's id: the screen opens its terminal. Never said once the form is gone.
    @ObservationIgnored public var onCreated: @MainActor (String) -> Void = { _ in }

    /// The channel the person picked; nil while they left the one the form opened with.
    private var picked: String?
    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let home: String?
    @ObservationIgnored private let standing: @MainActor () -> AgentsStanding
    @ObservationIgnored private var shows = false
    @ObservationIgnored private var holdsMachines = false
    @ObservationIgnored private var machines: Int?
    @ObservationIgnored private var setup: (channel: String, token: Int?)?
    /// What was last sent and not known created.
    @ObservationIgnored private var sent: Sent?

    private struct Sent {
        let clientID = ClientID()
        let channel: String
        let title: String
        let template: String?
    }

    /// The form opened in channel `home`, else in the first of the person's; `standing` says what the person may do.
    public init(store: SessionStore, home: String? = nil, standing: @escaping @MainActor () -> AgentsStanding) {
        self.store = store
        self.home = home
        self.standing = standing
    }

    /// The form shows: the channel's templates and the machines are read and held, once the store has read the person.
    public func start() {
        shows = true
        heard()
    }

    /// The form is gone: what it held is let go, and a workspace still on its way is created and opened by no one.
    public func stop() {
        shows = false
        store.hideFoundations(machines)
        (machines, holdsMachines) = (nil, false)
        holdSetup(of: nil)
    }

    /// The store changed: what may be chosen is drawn again.
    public func heard() {
        guard shows, store.asks, let me = store.me else { return }
        channels = me.channels.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        holdMachines()
        holdSetup(of: channel)
        templates = offeredTemplates
        hosts = offeredHosts
        unread = failedReads
    }

    /// Try again where `field`'s choices could not be read: they are read again.
    public func tryAgain(_ field: Field) {
        guard shows, unread[field] != nil else { return }
        switch field {
        case .template: channel.map(store.readChannelSetupAgain)
        case .host: store.readFoundationsAgain()
        case .title, .channel: break
        }
    }

    /// The channel it is created in, by its id; nil where the one picked is the person's no longer, or they have none.
    public var channel: String? {
        get {
            let wanted = picked ?? home.flatMap { home in channels.contains { $0.id == home } ? home : nil } ?? channels.first?.id
            return channels.contains { $0.id == wanted } ? wanted : nil
        }
        set {
            guard let newValue, newValue != channel else { return }
            picked = newValue
            template = nil
            refusals[.channel] = nil
            heard()
        }
    }

    /// Whether Create may be pressed: the person may write, it has a title and a channel, and none is on its way.
    public var creates: Bool {
        !busy && created == nil && !trimmed.isEmpty && !channels.isEmpty && standing().writes && standing().unread == nil
    }

    /// What leaving the form now would lose, asked first; nil where it holds nothing to lose.
    public var leaving: FormLeaving? {
        created == nil && (busy || !trimmed.isEmpty || picked != nil || template != nil || host != nil) ? .unsaved : nil
    }

    /// Create pressed: the workspace created and said by ``onCreated``, or why it was not, under the field it is about where the
    /// server names one. Nothing while one is on its way.
    @discardableResult
    public func create() -> Task<Void, Never>? {
        guard creates, shows else { return nil }
        (refusals, refusal) = (stale, nil)
        guard refusals.isEmpty, let channel else { return nil }
        let again = sent.map { $0.channel == channel && $0.title == trimmed && $0.template == template } ?? false
        let sending = again ? sent ?? Sent(channel: channel, title: trimmed, template: template) : Sent(channel: channel, title: trimmed, template: template)
        (sent, busy) = (sending, true)
        let new = NewWorkspace(
            clientID: sending.clientID, channel: channel, title: sending.title, template: sending.template, runner: host, again: again
        )
        return Task { [weak self, store] in
            let answer = await store.createWorkspace(new)
            self?.land(answer)
        }
    }

    private func land(_ answer: Result<ChannelThread, SailError>?) {
        busy = false
        switch answer {
        case let .success(thread)?:
            (created, createdThread) = (thread.id, thread)
            if shows { onCreated(thread.id) }
        case let .failure(error)?: refused(error)
        case nil: break
        }
    }

    private func refused(_ error: SailError) {
        let fields: [FieldError] = if case let .refused(refusal) = error { refusal.fieldErrors } else { [] }
        for field in fields {
            if let named = Self.wired[field.field] { refusals[named] = FieldProblem(field) }
        }
        let rest = fields.filter { Self.wired[$0.field] == nil }
        refusal = fields.isEmpty ? ChatWords.refusal(error).map { FieldProblem($0) } : FieldProblem.joined(rest.map { FieldProblem($0) })
    }

    private static let wired: [String: Field] = ["title": .title, "text": .title, "channel_id": .channel, "template": .template, "runner_id": .host]

    private var trimmed: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the form holds that would be refused now: a title too long, or a pick that is offered no longer.
    private var stale: [Field: FieldProblem] {
        var stale: [Field: FieldProblem] = [:]
        if trimmed.utf16.count > Self.longestTitle { stale[.title] = NewWorkspaceWords.titleTooLong }
        if channel == nil { stale[.channel] = NewWorkspaceWords.channelGone }
        if let template, !templates.contains(where: { $0.id == template }) { stale[.template] = NewWorkspaceWords.templateGone }
        if let host, !hosts.contains(where: { $0.id == host }) { stale[.host] = NewWorkspaceWords.hostGone }
        return stale
    }

    // MARK: What may be chosen

    /// Every template of the company's, any of which the server takes for a thread of a channel the person is in; the channel's own once,
    /// as the choice that names none. A pick no longer offered keeps the field, which then says so.
    private var offeredTemplates: [Choice] {
        guard let channel, let held = store.channelSetups[channel], let own = held.setup.value, let all = held.templates.value else { return [] }
        let others = all.filter { $0.slug != own.template }
        guard !others.isEmpty || template != nil else { return [] }
        let named = own.template.map { slug in all.first { $0.slug == slug }?.name ?? slug }
        return [Choice(id: nil, title: NewWorkspaceWords.channelsTemplate, detail: named)] + others.map { Choice(id: $0.slug, title: $0.name, detail: $0.description) }
    }

    /// Every machine the server lists for the person, which are those it lets them name; a pick no longer offered keeps the field.
    private var offeredHosts: [Choice] {
        guard let runners = store.foundations.runners?.value, runners.count > 1 || host != nil else { return [] }
        return [Choice(id: nil, title: NewWorkspaceWords.anyHost, detail: nil)] + runners.map { runner in
            Choice(id: runner.id, title: runner.name, detail: runner.status == .known(.online) ? nil : FoundationWords.status(runner.status))
        }
    }

    /// The first reads that failed, by the field each is of.
    private var failedReads: [Field: Unread] {
        let setup = channel.flatMap { store.channelSetups[$0] }
        var failed: [Field: Unread] = [:]
        failed[.template] = Unread(.template, setup?.setup.failure ?? setup?.templates.failure)
        failed[.host] = Unread(.host, store.foundations.runners?.failure)
        return failed
    }

    /// Holds the machines, once. Holding tells the store's listeners, who come back here: it is marked held first, as a setup is.
    private func holdMachines() {
        guard !holdsMachines else { return }
        holdsMachines = true
        machines = store.showFoundations([.runners])
    }

    /// Holds what `channel` is set up with in place of the last one held.
    private func holdSetup(of channel: String?) {
        guard setup?.channel != channel else { return }
        if let setup { store.hideChannelSetup(setup.channel, token: setup.token) }
        setup = channel.map { ($0, nil) }
        guard let channel else { return }
        let token = store.showChannelSetup(channel)
        setup = (channel, token)
    }
}
