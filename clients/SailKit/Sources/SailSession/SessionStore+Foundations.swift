import SailAPI

/// The company's foundations a page of Configure lists, each read whole (WIRE.md 4o, 4p, 4x, 4y): the computers the person's work
/// runs on (`GET /v1/runners`), the company's skills (`GET /v1/skills`) and the person's own beside them (`GET /v1/me/skills`), its
/// MCP integrations (`GET /v1/integrations`) and its connectors and those of the person's channels (`GET /v1/connectors`).
public enum Foundation: CaseIterable, Hashable, Sendable {
    case runners, skills, personalSkills, integrations, connectors

    /// What a read of it, or the stream's word that it changed, tells a screen. A skill's `foundations.changed` does not say whose it
    /// is, so both kinds of skill are told by it.
    public var changed: SessionStore.Changed {
        switch self {
        case .runners: .runners
        case .skills, .personalSkills: .skills
        case .integrations: .integrations
        case .connectors: .connectors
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
    public var integrations: PageRead<[Integration]>?
    public var connectors: PageRead<[Connector]>?

    public init(
        runners: PageRead<[CompanyRunner]>? = nil, skills: PageRead<[Skill]>? = nil, personalSkills: PageRead<[Skill]>? = nil,
        integrations: PageRead<[Integration]>? = nil, connectors: PageRead<[Connector]>? = nil
    ) {
        self.runners = runners
        self.skills = skills
        self.personalSkills = personalSkills
        self.integrations = integrations
        self.connectors = connectors
    }

    /// Whether `kind` was read and could not be, with nothing of it held.
    func failed(_ kind: Foundation) -> Bool {
        switch kind {
        case .runners: runners?.failure != nil
        case .skills: skills?.failure != nil
        case .personalSkills: personalSkills?.failure != nil
        case .integrations: integrations?.failure != nil
        case .connectors: connectors?.failure != nil
        }
    }

    func held(_ kind: Foundation) -> Bool {
        switch kind {
        case .runners: runners != nil
        case .skills: skills != nil
        case .personalSkills: personalSkills != nil
        case .integrations: integrations != nil
        case .connectors: connectors != nil
        }
    }

    /// `kind` set to read, keeping what was read of it.
    mutating func reading(_ kind: Foundation) {
        switch kind {
        case .runners: if runners?.value == nil { runners = .reading }
        case .skills: if skills?.value == nil { skills = .reading }
        case .personalSkills: if personalSkills?.value == nil { personalSkills = .reading }
        case .integrations: if integrations?.value == nil { integrations = .reading }
        case .connectors: if connectors?.value == nil { connectors = .reading }
        }
    }
}

/// One kind's list as the server answered it.
enum FoundationRead: Sendable {
    case runners([CompanyRunner])
    case skills([Skill])
    case personalSkills([Skill])
    case integrations([Integration])
    case connectors([Connector])

    var kind: Foundation {
        switch self {
        case .runners: .runners
        case .skills: .skills
        case .personalSkills: .personalSkills
        case .integrations: .integrations
        case .connectors: .connectors
        }
    }
}

/// The pages that hold the foundations, by the token each was given and the kinds it shows, and each kind's reads.
struct FoundationsHold: Equatable {
    var holders: [Int: Set<Foundation>] = [:]
    var tokens = 0
    var reads: [Foundation: Floored] = [:]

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
            switch read {
            case let .success(list): holdFoundation(list)
            case let .failure(error): failedFoundation(kind, error)
            }
            if landed.again { readFoundation(kind, saying: false) }
        }
    }

    private func askFoundation(_ kind: Foundation) async throws(SailError) -> FoundationRead {
        switch kind {
        case .runners: .runners(try await client.send(.runners).runners)
        case .skills: .skills(try await client.send(.skills).skills)
        case .personalSkills: .personalSkills(try await client.send(.personalSkills).skills)
        case .integrations: .integrations(try await client.send(.integrations).integrations)
        case .connectors: .connectors(try await client.send(.connectors).connectors)
        }
    }

    /// A read that is the newest of its kind, held in place of what was, and told.
    private func holdFoundation(_ list: FoundationRead) {
        switch list {
        case let .runners(runners): foundations.runners = .read(runners)
        case let .skills(skills): foundations.skills = .read(skills)
        case let .personalSkills(skills): foundations.personalSkills = .read(skills)
        case let .integrations(integrations): foundations.integrations = .read(integrations)
        case let .connectors(connectors): foundations.connectors = .read(connectors)
        }
        onChange(list.kind.changed)
    }

    /// `kind` could not be read: said so where nothing of it is held.
    private func failedFoundation(_ kind: Foundation, _ error: SailError) {
        switch kind {
        case .runners: if foundations.runners?.value == nil { foundations.runners = .failed(error) } else { return }
        case .skills: if foundations.skills?.value == nil { foundations.skills = .failed(error) } else { return }
        case .personalSkills: if foundations.personalSkills?.value == nil { foundations.personalSkills = .failed(error) } else { return }
        case .integrations: if foundations.integrations?.value == nil { foundations.integrations = .failed(error) } else { return }
        case .connectors: if foundations.connectors?.value == nil { foundations.connectors = .failed(error) } else { return }
        }
        onChange(kind.changed)
    }
}
