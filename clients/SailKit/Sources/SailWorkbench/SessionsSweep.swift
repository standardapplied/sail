import Foundation
import SailAPI

/// What a sweep asks the server, one request each: the server lists sessions one workspace at a
/// time, so a sweep reads the projects, each project's workspaces, then each running one's sessions.
public protocol SessionsSource: Sendable {
    func projects() async throws(SailError) -> ProjectList
    func workspaces(of project: String) async throws(SailError) -> WorkspaceList
    func sessions(in project: String, workspace: String) async throws(SailError) -> RunnerSessions
}

extension SailClient: SessionsSource {
    public func projects() async throws(SailError) -> ProjectList {
        try await send(.projects)
    }

    public func workspaces(of project: String) async throws(SailError) -> WorkspaceList {
        try await send(.workspaces(project: project))
    }

    public func sessions(in project: String, workspace: String) async throws(SailError) -> RunnerSessions {
        try await send(.sessions(workspace: workspace, project: project))
    }
}

/// Every live session of the person's, read so the strip can hold each as a tab: a sweep asks the
/// projects listing, each project's workspaces, then each running workspace the person owns for its
/// sessions, at most ``inFlight`` requests at a time. Sweeps are numbered as they start, and only
/// the newest's answers are taken. A listing that fails holds back its own workspace (or project)
/// alone, and the sweep then ends not whole. Shown Sessions sweeps again once the last sweep is
/// ``freshFor`` old, and a landing waits for the first round at most ``landingWait``; the time is
/// the caller's clock, never read here.
public struct SessionsSweep: Equatable, Sendable {
    public static let inFlight = 4
    public static let freshFor: TimeInterval = 60
    public static let landingWait: TimeInterval = 3

    /// What one sweep found: the workspaces whose sessions it listed, in the order they answered;
    /// the person's own it listed, each with whether it runs; whether its first round is over, every
    /// project's workspaces listing answered or failed; and, once it ended, whether every listing
    /// answered.
    public struct Found: Equatable, Sendable {
        public fileprivate(set) var answered: [Place] = []
        public fileprivate(set) var owned: [Place: Bool] = [:]
        public fileprivate(set) var rounded = false
        public fileprivate(set) var whole: Bool?
    }

    /// Where a person with nothing open lands, by the newest sweep: in a workspace, in none since
    /// they have none running, or nowhere since a listing did not answer.
    public enum Landing: Equatable, Sendable {
        case workspace(Place)
        case none
        case unread
    }

    public private(set) var number = 0
    public private(set) var startedAt: Date?
    /// What the newest sweep found so far.
    public private(set) var finding = Found()
    /// What the last sweep to end found: the + and the move go by it while a newer one runs.
    public private(set) var found: Found?

    public init() {}

    /// A new sweep started at `now`: its number, which only its answers carry from now on.
    public mutating func start(at now: Date) -> Int {
        number += 1
        startedAt = now
        finding = Found()
        return number
    }

    /// The newest sweep stopped before its end: none of its answers is taken from now on, and the
    /// next showing sweeps again.
    public mutating func stop() {
        number += 1
        startedAt = nil
    }

    /// The newest sweep listed `list`: the workspaces of it `person` owns noted.
    public mutating func listed(_ list: WorkspaceList, for person: String) {
        for row in list.workspaces where row.owner == person {
            finding.owned[.workspace(project: list.project, name: row.name)] = Self.runs(row, for: person)
        }
    }

    /// The newest sweep's first round is over: every project's workspaces listing answered or failed.
    public mutating func rounded() {
        finding.rounded = true
    }

    /// The newest sweep listed the sessions of `place`.
    public mutating func answered(_ place: Place) {
        finding.answered.append(place)
    }

    /// The newest sweep ended, `whole` when every listing it asked answered.
    public mutating func ended(whole: Bool) {
        finding.whole = whole
        found = finding
    }

    private var known: Found {
        found ?? finding
    }

    /// Where a new session of the person's goes with no workspace in front: `last`, their last
    /// workspace, when the sweep gone by listed its sessions, else the first it did by project then
    /// name; never one it did not.
    public func workspace(last: Place?) -> Place? {
        Self.workspace(last: last, in: known.answered)
    }

    /// Where the newest sweep lands a person with nothing open at `now`, as soon as it can say,
    /// whatever order the answers come in: `last` once its sessions are listed; once the first round
    /// is over and `last` cannot be (none, not running, or its project's listing failed), the first
    /// running workspace of the person's by project then name, once its sessions are listed; at the
    /// end, the first listed, else none when every listing answered, else unread. Nil while it
    /// cannot say yet. The first round is over for a landing once it waited ``landingWait``: a project
    /// that has not answered by then counts as failed, so one that never answers holds no landing.
    public func landing(last: Place?, at now: Date) -> Landing? {
        if let last, finding.answered.contains(last) { return .workspace(last) }
        let ended = finding.whole != nil, rounded = finding.rounded || waitLeft(at: now) == 0
        guard ended || rounded && last.map({ finding.owned[$0] != true }) ?? true else { return nil }
        if let first = finding.owned.filter(\.value).keys.min(by: Self.byName), finding.answered.contains(first) { return .workspace(first) }
        guard ended else { return nil }
        return finding.answered.min(by: Self.byName).map(Landing.workspace) ?? (finding.whole == true ? .none : .unread)
    }

    /// How long a landing still waits at `now` for the newest sweep's first round: ``landingWait``
    /// from its start, none once waited out; nil while no sweep runs.
    public func waitLeft(at now: Date) -> TimeInterval? {
        startedAt.map { max(Self.landingWait - now.timeIntervalSince($0), 0) }
    }

    private static func workspace(last: Place?, in answered: [Place]) -> Place? {
        last.flatMap { answered.contains($0) ? $0 : nil } ?? answered.min(by: byName)
    }

    /// The person's own workspaces a new chat can move to: the running first, each part by project
    /// then name.
    public var choices: [Place] {
        known.owned.sorted { $0.value != $1.value ? $0.value : Self.byName($0.key, $1.key) }.map(\.key)
    }

    fileprivate static func byName(_ one: Place, _ other: Place) -> Bool {
        (one.names.project, one.names.name) < (other.names.project, other.names.name)
    }

    /// Whether an answer of sweep `number` is taken: the newest sweep's alone.
    public func takes(_ number: Int) -> Bool {
        number == self.number
    }

    /// Whether showing Sessions at `now` sweeps again: none has run, the last stopped, or it
    /// started ``freshFor`` ago or more.
    public func due(at now: Date) -> Bool {
        startedAt.map { now.timeIntervalSince($0) >= Self.freshFor } ?? true
    }

    /// The workspaces of `list` whose sessions are asked: those running that `person` owns, in order.
    public static func asked(_ list: WorkspaceList, for person: String) -> [Place] {
        list.workspaces.filter { runs($0, for: person) }.map { .workspace(project: list.project, name: $0.name) }
    }

    private static func runs(_ row: WorkspaceRow, for person: String) -> Bool {
        row.owner == person && row.state == .known(.running)
    }

    private enum Ask: Sendable {
        case workspaces(String)
        case sessions(Place)

        var lists: Bool {
            if case .workspaces = self { true } else { false }
        }

        /// Whether it is asked before `other`: a project's workspaces before any sessions, each by
        /// project then name, as a landing chooses.
        func precedes(_ other: Ask) -> Bool {
            switch (self, other) {
            case let (.workspaces(one), .workspaces(another)): one < another
            case (.workspaces, .sessions): true
            case (.sessions, .workspaces): false
            case let (.sessions(one), .sessions(another)): SessionsSweep.byName(one, another)
            }
        }

        func leads(to first: Place?) -> Bool {
            guard let first else { return false }
            return switch self {
            case let .workspaces(project): project == first.names.project
            case let .sessions(place): place == first
            }
        }
    }

    /// What `listed` and `rounded` are unless a caller listens: values, as a public default argument must name (``WallClock/sleep``
    /// says why).
    public static let unheard: @Sendable (WorkspaceList) async -> Void = { _ in }
    public static let untold: @Sendable () async -> Void = {}

    /// One sweep for `person` through `source`, no more than `inFlight` requests in flight at a
    /// time: each project's workspaces are handed to `listed` and each workspace's sessions to
    /// `found` as they land, `rounded` told once every project's workspaces listing answered or
    /// failed, and a request that fails asks nothing further down its branch; `first`, the workspace
    /// a landing waits for, is asked before the rest, which go by project then name, so the first
    /// workspace a landing takes without it is asked as soon as its project is listed. Answers
    /// whether every listing answered; cancelled, it asks nothing more and answers false.
    @discardableResult
    public static func run(
        for person: String, through source: some SessionsSource, first: Place? = nil, inFlight: Int = inFlight,
        listed: @escaping @Sendable (WorkspaceList) async -> Void = SessionsSweep.unheard, rounded: @escaping @Sendable () async -> Void = SessionsSweep.untold,
        found: @escaping @Sendable (Place, RunnerSessions) async -> Void
    ) async -> Bool {
        guard !Task.isCancelled, let projects = try? await source.projects() else { return false }
        var unlisted = projects.projects.count
        if unlisted == 0 { await rounded() }
        return await withTaskGroup(of: (lists: Bool, asks: [Ask], answered: Bool).self) { group in
            let leads = { (ask: Ask) in ask.leads(to: first) }
            let ordered = { (asks: [Ask]) in asks.filter(leads) + asks.filter { !leads($0) }.sorted { $0.precedes($1) } }
            var waiting = ordered(projects.projects.map { Ask.workspaces($0.name) }), running = 0, whole = true
            repeat {
                while running < inFlight, !waiting.isEmpty, !Task.isCancelled {
                    let ask = waiting.removeFirst()
                    running += 1
                    group.addTask {
                        let (asks, answered) = await answer(ask, for: person, through: source, listed: listed, found: found)
                        return (ask.lists, asks, answered)
                    }
                }
                guard let (lists, more, answered) = await group.next() else { return whole && !Task.isCancelled }
                running -= 1
                if lists {
                    unlisted -= 1
                    if unlisted == 0 { await rounded() }
                }
                waiting = ordered(waiting + more)
                whole = whole && answered
            } while running > 0 || !waiting.isEmpty
            return whole
        }
    }

    private static func answer(
        _ ask: Ask, for person: String, through source: some SessionsSource, listed: @Sendable (WorkspaceList) async -> Void, found: @Sendable (Place, RunnerSessions) async -> Void
    ) async -> (asks: [Ask], answered: Bool) {
        switch ask {
        case let .workspaces(project):
            guard let list = try? await source.workspaces(of: project) else { return ([], false) }
            await listed(list)
            return (asked(list, for: person).map(Ask.sessions), true)
        case let .sessions(place):
            let names = place.names
            guard let listing = try? await source.sessions(in: names.project, workspace: names.name) else { return ([], false) }
            await found(place, listing)
            return ([], true)
        }
    }
}
