import SailAPI

/// The company's foundations a page of Configure lists, each read whole (WIRE.md 4o, 4x, 4y): the machines the person's work runs
/// on (`GET /v1/runners`), the company's skills (`GET /v1/skills`) and the person's own beside them (`GET /v1/me/skills`), and its
/// connectors and those of the person's channels (`GET /v1/connectors`) and the person's own beside them (`GET /v1/me/connectors`).
public enum Foundation: CaseIterable, Hashable, Sendable {
    case runners, skills, personalSkills, connectors
    case personalConnectors

    /// What a read of it, or the stream's word that it changed, tells a screen. A skill's `foundations.changed` does not say whose it
    /// is, so both kinds of skill are told by it.
    public var changed: SessionStore.Changed {
        switch self {
        case .runners: .runners
        case .skills, .personalSkills: .skills
        case .connectors: .connectors
        case .personalConnectors: .connectors
        }
    }

    /// The kinds of `changed` the stream told of.
    static func told(in changed: SessionStore.Changed) -> Set<Self> {
        Set(allCases.filter { !changed.isDisjoint(with: $0.changed) })
    }
}

/// The foundations held: each nil until a page first shows it, then its read. One read of a kind is kept after its last page goes,
/// so a page shown again paints it at once and reads it again behind it.
public struct Foundations: Equatable, Sendable {
    public var runners: PageRead<[CompanyRunner]>?
    public var skills: PageRead<[Skill]>?
    /// The person's own skills, held beside the company's under the same rules.
    public var personalSkills: PageRead<[Skill]>?
    public var connectors: PageRead<[Connector]>?
    /// The person's own connectors, held beside the company's under the same rules.
    public var personalConnectors: PageRead<[Connector]>?

    public init(
        runners: PageRead<[CompanyRunner]>? = nil, skills: PageRead<[Skill]>? = nil, personalSkills: PageRead<[Skill]>? = nil,
        connectors: PageRead<[Connector]>? = nil, personalConnectors: PageRead<[Connector]>? = nil
    ) {
        self.runners = runners
        self.skills = skills
        self.personalSkills = personalSkills
        self.connectors = connectors
        self.personalConnectors = personalConnectors
    }

    /// Whether `kind` was read and could not be, with nothing of it held.
    func failed(_ kind: Foundation) -> Bool {
        switch kind {
        case .runners: runners?.failure != nil
        case .skills: skills?.failure != nil
        case .personalSkills: personalSkills?.failure != nil
        case .connectors: connectors?.failure != nil
        case .personalConnectors: personalConnectors?.failure != nil
        }
    }

    func held(_ kind: Foundation) -> Bool {
        switch kind {
        case .runners: runners != nil
        case .skills: skills != nil
        case .personalSkills: personalSkills != nil
        case .connectors: connectors != nil
        case .personalConnectors: personalConnectors != nil
        }
    }

    /// `kind` set to read, keeping what was read of it.
    mutating func reading(_ kind: Foundation) {
        switch kind {
        case .runners: if runners?.value == nil { runners = .reading }
        case .skills: if skills?.value == nil { skills = .reading }
        case .personalSkills: if personalSkills?.value == nil { personalSkills = .reading }
        case .connectors: if connectors?.value == nil { connectors = .reading }
        case .personalConnectors: if personalConnectors?.value == nil { personalConnectors = .reading }
        }
    }
}

/// One kind's list as the server answered it.
enum FoundationRead: Sendable {
    case runners([CompanyRunner])
    case skills([Skill])
    case personalSkills([Skill])
    /// Connectors carry the cursor they were read at: a write's answer placed in their list may be later.
    case connectors([Connector], at: Cursor)
    case personalConnectors([Connector], at: Cursor)

    var kind: Foundation {
        switch self {
        case .runners: .runners
        case .skills: .skills
        case .personalSkills: .personalSkills
        case .connectors: .connectors
        case .personalConnectors: .personalConnectors
        }
    }
}

/// Where a list a write's answer is placed in is true: the cursor of its last read, and that of the latest answer placed since.
struct FoundationAt: Equatable {
    private var read: Cursor?
    private var placed: Cursor?

    /// Whether a read at `cursor` is held: not one from before an answer placed, which it would take back.
    mutating func take(_ cursor: Cursor) -> Bool {
        if let placed, cursor < placed { return false }
        read = cursor
        return true
    }

    /// Whether what a write answered at `cursor` is placed: not where a read as late already shows it.
    mutating func place(_ cursor: Cursor) -> Bool {
        if let read, cursor <= read { return false }
        placed = max(placed ?? cursor, cursor)
        return true
    }
}

/// The pages that hold the foundations, by the token each was given and the kinds it shows, each kind's reads, and where it is true.
struct FoundationsHold: Equatable {
    var holders: [Int: Set<Foundation>] = [:]
    var tokens = 0
    var reads: [Foundation: Floored] = [:]
    var at: [Foundation: FoundationAt] = [:]

    /// The kinds some page shows now.
    var shown: Set<Foundation> {
        holders.values.reduce(into: Set<Foundation>()) { $0.formUnion($1) }
    }
}

extension SessionStore {
    /// A page shows `kinds`: each one no page showed yet is read, kept shown meanwhile where it was read before, and again while one
    /// shows as the stream says it changed (`runner.changed`, `foundations.changed`), no closer than ``agentsFloor``; each page holds
    /// them until it gives back the token this returns (``hideFoundations(_:)``). Nothing, and no token, unless the store ``asks``;
    /// a kind another page shows is read nothing twice.
    @discardableResult
    public func showFoundations(_ kinds: Set<Foundation>) -> Int? {
        guard asks else { return nil }
        let shown = foundationsHold.shown
        foundationsHold.tokens += 1
        foundationsHold.holders[foundationsHold.tokens] = kinds
        for kind in kinds.subtracting(shown) { readFoundation(kind, saying: true) }
        return foundationsHold.tokens
    }

    /// The page given `token` is gone (one given none gives back nothing): a kind no page shows any more is read no more, and an
    /// answer on its way is not held; what was read of it is kept for the next page.
    public func hideFoundations(_ token: Int?) {
        guard let token, let kinds = foundationsHold.holders.removeValue(forKey: token) else { return }
        for kind in kinds.subtracting(foundationsHold.shown) { foundationsHold.reads[kind]?.letGo() }
        settlePulls()
    }

    /// The stream came back after a break: the server may be at any cursor now, so a read asked before it is let go where its cursor
    /// would be judged, and every kind a page shows is read again.
    func readFoundationsAfterBreak() {
        for kind in foundationsHold.at.keys { foundationsHold.reads[kind]?.letGo() }
        foundationsHold.at = [:]
        readFoundationsAgain()
    }

    /// The person asked (Try again, a pull) or the stream came back after a break: every kind a page shows is read again, one read of
    /// each (one already on its way is that read); one that could not be read is said read again.
    public func readFoundationsAgain() {
        for kind in foundationsHold.shown where foundationsHold.reads[kind]?.reading != true { readFoundation(kind, saying: foundations.failed(kind)) }
    }

    /// The stream said foundations of the kinds in `changed` changed: each a page shows is read again, no closer than the floor.
    func foundationsChanged(_ changed: Changed) {
        for kind in Foundation.told(in: changed).intersection(foundationsHold.shown) { readFoundation(kind, saying: false) }
    }

    /// `kind` read, after the floor; `saying` says it is read, where nothing of it is held yet, before the read goes. A read that fails
    /// says so only where nothing of it is held: a list held stays as it was read.
    private func readFoundation(_ kind: Foundation, saying: Bool) {
        if saying || !foundations.held(kind) {
            foundations.reading(kind)
            onChange(kind.changed)
        }
        guard let number = foundationsHold.reads[kind, default: Floored()].want() else { return }
        spawn { [self] in
            defer { settlePulls() }
            let wait = foundationsHold.reads[kind]?.wait(now: uptime(), floor: Self.agentsFloor) ?? .zero
            if wait > .zero { guard (try? await sleep(wait)) != nil else { return } }
            guard !Task.isCancelled, foundationsHold.reads[kind]?.send(number, now: uptime()) == true else { return }
            let read: Result<FoundationRead, SailError>
            do throws(SailError) {
                read = .success(try await askFoundation(kind))
            } catch {
                guard !Task.isCancelled, !ends(error) else { return }
                read = .failure(error)
            }
            guard !Task.isCancelled, let landed = foundationsHold.reads[kind]?.landed(number), landed.newest else { return }
            var overtaken = false
            switch read {
            case let .success(list): overtaken = !holdFoundation(list)
            case let .failure(error): failedFoundation(kind, error)
            }
            if landed.again || overtaken { readFoundation(kind, saying: false) }
        }
    }

    private func askFoundation(_ kind: Foundation) async throws(SailError) -> FoundationRead {
        switch kind {
        case .runners: return .runners(try await client.send(.runners).runners)
        case .skills: return .skills(try await client.send(.skills).skills)
        case .personalSkills: return .personalSkills(try await client.send(.personalSkills).skills)
        case .connectors:
            let (read, at) = try await client.read(.connectors)
            return .connectors(read.connectors, at: at)
        case .personalConnectors:
            let (read, at) = try await client.read(.personalConnectors)
            return .personalConnectors(read.connectors, at: at)
        }
    }

    /// A read that is the newest of its kind, held in place of what was, and told; false where a write's answer placed since overtook
    /// it, and nothing is held.
    private func holdFoundation(_ list: FoundationRead) -> Bool {
        switch list {
        case let .runners(runners): foundations.runners = .read(runners)
        case let .skills(skills): foundations.skills = .read(skills)
        case let .personalSkills(skills): foundations.personalSkills = .read(skills)
        case let .connectors(connectors, at):
            guard foundationsHold.at[.connectors, default: FoundationAt()].take(at) else { return false }
            foundations.connectors = .read(connectors)
        case let .personalConnectors(connectors, at):
            guard foundationsHold.at[.personalConnectors, default: FoundationAt()].take(at) else { return false }
            foundations.personalConnectors = .read(connectors)
        }
        onChange(list.kind.changed)
        return true
    }

    /// `kind` could not be read: said so where nothing of it is held.
    private func failedFoundation(_ kind: Foundation, _ error: SailError) {
        switch kind {
        case .runners: if foundations.runners?.value == nil { foundations.runners = .failed(error) } else { return }
        case .skills: if foundations.skills?.value == nil { foundations.skills = .failed(error) } else { return }
        case .personalSkills: if foundations.personalSkills?.value == nil { foundations.personalSkills = .failed(error) } else { return }
        case .connectors: if foundations.connectors?.value == nil { foundations.connectors = .failed(error) } else { return }
        case .personalConnectors: if foundations.personalConnectors?.value == nil { foundations.personalConnectors = .failed(error) } else { return }
        }
        onChange(kind.changed)
    }
}
