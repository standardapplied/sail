import Observation
import SailAPI
import SailPanels
import SailPhoneSession
import SailSession
import SailTouchChat

/// What a composer's `@` list finds to refer to (WIRE.md 4zg), for one page's composer: the thread's own artifacts, the company's
/// skills and, where the server would hand them to the agent, the person's own (``offersPersonalSkills``), as the store holds them, a search of the thread's channel for what is typed (``SearchModel``: nothing under two
/// characters, one request a pause, the newest answer taken), and the thread's files as its owner is offered them (``ReferenceFilesJoin``;
/// none on a new thread's page, which has no computer). Nothing is asked until
/// the list first opens: then the thread's artifacts are listed and the skills held (``SessionStore/showFoundations(_:)``),
/// both let go as it closes; skills read before paint at once the next time it opens.
@MainActor @Observable
final class ReferenceFinder {
    @ObservationIgnored private let session: PhoneSession
    /// The thread written in; none on a new thread's page, which has no artifacts of its own yet and no thread to leave out.
    @ObservationIgnored let thread: String?
    @ObservationIgnored private let channel: @MainActor () -> String?
    @ObservationIgnored let files: ReferenceFilesJoin?
    /// The search of the channel it was made for; made again when the channel changes (a new thread's page chooses another).
    private var search: SearchModel?
    @ObservationIgnored private var searched: String?
    /// The token of the skills' hold while the list is open; nil while it is closed.
    @ObservationIgnored private var skillsHold: Int?
    @ObservationIgnored private var listing = false

    init(session: PhoneSession, thread: String?, channel: @escaping @MainActor () -> String?, files: ReferenceFilesJoin? = nil) {
        self.session = session
        self.thread = thread
        self.channel = channel
        self.files = files
    }

    private var store: SessionStore {
        session.store
    }

    /// The source the composer is given.
    var source: ReferenceSource {
        ReferenceSource(
            list: { [weak self] typed, held in self?.list(typed: typed, held: held) ?? ReferenceList() },
            typing: { [weak self] typed in self?.typing(typed) },
            startComputer: { [weak self] in self?.startComputer() }
        )
    }

    /// What is typed after the `@` changed; nil, the list closed.
    func typing(_ typed: String?) {
        files?.typing(typed)
        guard let typed else { return close() }
        if !listing {
            listing = true
            if let thread { store.list(artifactsOf: thread) }
            skillsHold = store.showFoundations([.skills, .personalSkills])
        }
        searchOfChannel()?.type(typed)
    }

    private func close() {
        guard listing else { return }
        listing = false
        if let thread { store.unlist(artifactsOf: thread) }
        store.hideFoundations(skillsHold)
        skillsHold = nil
        search?.type("")
    }

    /// The search of the thread's channel, made again for another channel; none until the channel is known.
    private func searchOfChannel() -> SearchModel? {
        guard let channel = channel() else { return nil }
        if searched != channel || search == nil {
            searched = channel
            search = SearchModel(channel: channel, reach: { [weak store] in store?.searcher })
        }
        return search
    }

    /// The list's things for `typed`, the words referring to `held` things already.
    func list(typed: String, held: Int) -> ReferenceList {
        _ = session.watch([.artifacts, .skills, .thread, .computers])
        let offered = files?.offer ?? .absent
        let found = search
        var facts = ReferenceFacts(typed: typed, thread: thread, skills: store.foundations.skills, files: offered, held: held)
        if offersPersonalSkills { facts.personalSkills = store.foundations.personalSkills }
        if let thread {
            facts.threadArtifacts = store.artifacts[thread]
            facts.threadArtifactsFailed = store.failed[.artifacts(thread)]?.description
        }
        if let found {
            facts.search = found.shown
            facts.searchCurrent = found.current
            facts.searching = found.searching
            facts.searchFailed = found.failure?.description
        }
        let full = ReferenceListing.isFull(facts)
        let hint = typed.isEmpty && !full ? ReferenceWords.hint(files: offered != .absent) : nil
        let groups = ReferenceListing.groups(facts)
        let asked = typed.trimmingCharacters(in: .whitespaces)
        let nothing = groups.isEmpty && !full && asked.unicodeScalars.count >= SearchModel.least ? ReferenceWords.nothing(asked) : nil
        return ReferenceList(groups: groups, hint: hint, full: full, nothing: nothing)
    }

    /// Whether the person's own skills are offered: the server hands a personal skill to the agent only on a turn of a thread its
    /// author owns and directs alone (WIRE.md 4zg), which a new thread is, its author its owner and every new thread directed by its
    /// owner alone (WIRE.md 4); elsewhere it would reach the agent as unavailable.
    var offersPersonalSkills: Bool {
        guard let thread else { return true }
        return Self.offersPersonalSkills(in: store.held(thread: thread), me: store.me?.person.id)
    }

    /// Whether a thread written in, as held, takes the person's own skills: theirs, directed by them alone; none not held yet.
    nonisolated static func offersPersonalSkills(in held: ChannelThread?, me: String?) -> Bool {
        guard let held, let me else { return false }
        return held.owner == me && held.direct != .known(.participants)
    }

    private func startComputer() {
        guard let thread else { return }
        store.startComputer(thread: thread)
    }
}
