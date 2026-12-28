import Foundation
import SailAPI
import SailDesign
import SailPanels
import SailPhoneShell
import SailSession

/// What Home shows, apart from how it draws: a row of tiles, each a count that opens its list, then the person's channels, the
/// company's agents and its newest artifacts, each a section the person may fold. A pure function of the store, the places the
/// person last opened and the time, worked out once each time one of them changes and never while the page scrolls.
///
/// - **Tiles**: Needs you (the server's own count of what needs the person, the Inbox's), Working (the server's count of threads an
///   agent's turn is open in), Unread (the server's count of the person's unread threads across channels; how many of their channels hold
///   something unread when the server tells none) and Recent (the threads last opened on this device). Each is said from what the store holds: no tile asks
///   anything of the server to be drawn.
/// - **Channels**: each with its "Needs you" in words, its unread weight and how many threads of it are at work; a handful, then Show all.
/// - **Agents**: the company's agents that need the person first, then those at work, then the rest, as the Agents page groups them;
///   a few.
/// - **Artifacts**: the newest few the person may see across the company.
struct HomeFacts: Equatable, Sendable {
    /// How many channels show before Show all.
    static let channelsShown = 8
    /// How many agents and artifacts their sections show: the rest are a tap on the section's title away.
    static let fewShown = 3
    /// The largest count said in full; above it, "99+".
    static let mostCounted = 99

    enum Phase: Equatable, Sendable {
        /// The person is not read yet.
        case loading
        /// The person could not be read: why, in the store's words, and whether Try again may help.
        case failed(String, again: Bool)
        /// The person is in no channel: nothing can need them or be at work.
        case noChannels
        case ready
    }

    /// The tiles, in their order.
    enum Tile: String, CaseIterable, Identifiable, Sendable {
        case needsYou, working, unread, recent

        var id: String {
            rawValue
        }
    }

    /// A tile as it stands: its count in words, and whether it wants the person (Needs you's alone, said by its ink and weight).
    struct TileLine: Equatable, Identifiable, Sendable {
        let tile: Tile
        let count: String
        let lit: Bool

        var id: String {
            tile.id
        }

        /// One element's words.
        var said: String {
            HomeWords.title(of: tile) + ", " + count
        }
    }

    /// The folding sections, in their order.
    enum Section: String, CaseIterable, Sendable {
        case channels, agents, artifacts
    }

    /// A section read apart from the person: being read, why it could not be, or its rows and how many it holds.
    struct Listing<Row: Equatable & Sendable>: Equatable, Sendable {
        enum State: Equatable, Sendable {
            case reading
            case failed(String, again: Bool)
            case read
        }

        var state: State
        var rows: [Row]

        static var reading: Self {
            Self(state: .reading, rows: [])
        }

        static func failed(_ error: SailError) -> Self {
            Self(state: .failed(error.description, again: error.mayTryAgain), rows: [])
        }
    }

    /// A channel as Home lists it.
    struct ChannelLine: Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let unread: Bool
        let needsYou: Bool
        /// How many of its threads are at work, of those read.
        let working: Int

        /// One element's words.
        var said: String {
            let state = [needsYou ? "Needs you" : nil, unread ? "Unread" : nil, working > 0 ? "\(working) working" : nil].compactMap(\.self)
            return ([ChannelRow.sign + " " + name] + state).joined(separator: ", ")
        }
    }

    /// A company agent as Home lists it: its mark's letters, its name, and at its end where it stands: needing the person ("Needs you"
    /// in flare), at work, or the quiet fact the Agents page says (when it runs next, paused).
    struct AgentLine: Equatable, Identifiable, Sendable {
        enum Stands: Equatable, Sendable {
            case needsYou, working
            case quiet(String?)
        }

        let id: String
        let letters: String
        let name: String
        let stands: Stands
        /// One element's words, the Agents page's.
        let said: String
    }

    /// An artifact as Home lists it: its kind's glyph, its title and its kind in words.
    struct ArtifactLine: Equatable, Identifiable, Sendable {
        let id: String
        let kind: Artifact.Kind
        let title: String
        let kindName: String
    }

    var phase: Phase
    var tiles: [TileLine]
    var channels: [ChannelLine]
    var agents: Listing<AgentLine>
    var artifacts: Listing<ArtifactLine>

    static let loading = HomeFacts(phase: .loading, tiles: [], channels: [], agents: .reading, artifacts: .reading)

    init(phase: Phase, tiles: [TileLine], channels: [ChannelLine], agents: Listing<AgentLine>, artifacts: Listing<ArtifactLine>) {
        self.phase = phase
        self.tiles = tiles
        self.channels = channels
        self.agents = agents
        self.artifacts = artifacts
    }

    /// Home as `store` holds it, with the places the person last opened, and the agents' and artifacts' sections as worked out apart
    /// (``agents(_:now:)``, ``artifacts(_:)``), which change on their own kinds of change alone.
    @MainActor
    init(store: SessionStore, recents: [Recent], agents: Listing<AgentLine>, artifacts: Listing<ArtifactLine>) {
        guard let me = store.me else {
            let failure: SailError? = store.connection == .signedOut ? .signIn(.ended) : store.failed[.me]
            self = failure.map { Self(phase: .failed($0.description, again: $0.mayTryAgain), tiles: [], channels: [], agents: .reading, artifacts: .reading) } ?? .loading
            return
        }
        let atWork = Self.atWork(store)
        let counts = Dictionary(grouping: atWork, by: \.channelID).mapValues(\.count)
        let channels = store.sidebar().compactMap { entry -> ChannelLine? in
            guard case let .channel(channel) = entry else { return nil }
            return ChannelLine(id: channel.id, name: channel.name, unread: channel.unread, needsYou: channel.needsYou, working: counts[channel.id] ?? 0)
        }
        // The server's count, but never fewer than the threads at work held, which a count told before them may be behind.
        let held = store.runningThreads?.isRead == true ? atWork.count : nil
        let working = me.runningTurns.map { max($0, held ?? 0) } ?? held
        let recent = recents.filter { $0.kind == .thread && !store.forgot(thread: $0.place) }.count
        let tiles = Self.tiles(needsYou: me.inboxNeedsYou ?? 0, working: working, unread: channels.filter(\.unread).count, unreadThreads: me.unreadThreads, recent: recent)
        self.init(phase: channels.isEmpty ? .noChannels : .ready, tiles: tiles, channels: channels, agents: agents, artifacts: artifacts)
    }

    /// The tiles, given what each counts; Working's count is nil until it is known. Unread says the server's count of unread
    /// threads (`unreadThreads`, WIRE.md 4zs), and the channels holding something unread (`unread`) when the server tells none.
    static func tiles(needsYou: Int, working: Int?, unread: Int, unreadThreads: Int? = nil, recent: Int) -> [TileLine] {
        [
            TileLine(tile: .needsYou, count: HomeWords.waiting(needsYou), lit: needsYou > 0),
            TileLine(tile: .working, count: working.map(HomeWords.agents) ?? HomeWords.counting, lit: false),
            TileLine(tile: .unread, count: unreadThreads.map(HomeWords.unread) ?? HomeWords.unreadIn(unread), lit: false),
            TileLine(tile: .recent, count: HomeWords.threads(recent), lit: false),
        ]
    }

    /// The channels the section shows: a handful, unless the person asked for every one (Show all) or only one more is left, and
    /// whether Show all follows them.
    func shownChannels(every: Bool) -> (lines: [ChannelLine], more: Bool) {
        every || channels.count <= Self.channelsShown + 1 ? (channels, false) : (Array(channels.prefix(Self.channelsShown)), true)
    }

    /// `count` as a tile or a foot says it: "99+" past ``mostCounted``.
    static func counted(_ count: Int) -> String {
        count > mostCounted ? "\(mostCounted)+" : "\(count)"
    }

    /// The threads at work that an agent's turn is open in, in the server's order as the store holds it.
    @MainActor
    static func atWork(_ store: SessionStore) -> [ChannelThread] {
        (store.runningThreads?.threads ?? []).filter { $0.turn != nil }
    }

    // MARK: Agents

    /// The agents' section from the store's agents' list (the one the Agents page reads): the company's own agents, grouped as the
    /// Agents page groups them (needs you, working, scheduled, paused, idle), the first ``fewShown``.
    @MainActor
    static func agents(_ store: SessionStore, now: Date) -> Listing<AgentLine> {
        switch store.companyAgents {
        case nil, .reading?: return .reading
        case let .failed(error)?: return .failed(error)
        case let .read(list)?:
            var facts = AgentsFacts()
            facts.agents = list
            facts.me = store.me
            facts.now = now
            let model = AgentsPanelModel(facts, whole: Set(AgentsPanelModel.Group.allCases))
            var rows: [AgentLine] = []
            for section in model.sections where section.group != .coding {
                for row in section.rows where rows.count < fewShown { rows.append(line(row, in: section.group)) }
            }
            return Listing(state: .read, rows: rows)
        }
    }

    private static func line(_ row: AgentsPanelModel.Row, in group: AgentsPanelModel.Group) -> AgentLine {
        let letters: String
        switch row.face {
        case let .company(initials): letters = initials
        case let .harness(_, name): letters = String(name.prefix(2))
        }
        let stands: AgentLine.Stands = switch group {
        case .needsYou: .needsYou
        case .working: .working
        case .paused: .quiet(group.title)
        case .scheduled, .idle, .coding: .quiet(row.trailing)
        }
        return AgentLine(id: row.id, letters: letters, name: row.name, stands: stands, said: row.said)
    }

    // MARK: Artifacts

    /// The artifacts' section from every artifact the store holds for the person (``SessionStore/everyArtifact``): the newest
    /// ``fewShown``.
    @MainActor
    static func artifacts(_ store: SessionStore) -> Listing<ArtifactLine> {
        let key = SessionStore.everyArtifact
        guard let held = store.artifacts[key] else { return store.failed[.artifacts(key)].map(Listing.failed) ?? .reading }
        let rows = held.prefix(fewShown).map { artifact in
            ArtifactLine(id: artifact.id, kind: artifact.kind.known ?? .file, title: Shown(artifact.title).text, kindName: ArtifactWords.name(of: artifact.kind))
        }
        return Listing(state: .read, rows: Array(rows))
    }
}

extension Open {
    /// The word this client knows, nil for one a newer server sent.
    fileprivate var known: Known? {
        if case let .known(known) = self { known } else { nil }
    }
}
