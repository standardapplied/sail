import Foundation

/// The company a control plane is, as the rail's tile and Home's side panel say it: named by the server (`me.server.name`), and
/// `Sail` while it names none. A host or an address is never its name. Its monogram is the first letters of the name's first two
/// words; of one word, its first two letters.
public struct Company: Equatable, Sendable {
    public let name: String
    public let monogram: String
    /// Whether the server names it: an admin is offered a name while it does not.
    public let named: Bool

    public init(name: String, monogram: String, named: Bool) {
        self.name = name
        self.monogram = monogram
        self.named = named
    }

    /// What a company the server names none of is called.
    public static let unnamed = Company(name: "Sail", monogram: "S", named: false)

    /// The company the server names `name`; ``unnamed`` for none, or a name of nothing but spaces.
    public static func named(_ name: String?) -> Company {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let words = name.split(whereSeparator: \.isWhitespace).map { $0.filter { $0.isLetter || $0.isNumber } }.filter { !$0.isEmpty }
        guard !name.isEmpty else { return unnamed }
        let letters: String = switch words.count {
        case 0: String(name.prefix(2))
        case 1: String(words[0].prefix(2))
        default: String(words[0].prefix(1) + words[1].prefix(1))
        }
        return Company(name: name, monogram: letters.uppercased(), named: true)
    }
}

/// What `PATCH /v1/server` sends: the company's name, or null to clear it.
private struct ServerName: Encodable {
    let name: String?

    func encode(to encoder: any Encoder) throws {
        var keyed = encoder.container(keyedBy: CodingKeys.self)
        try keyed.encode(name, forKey: .name)
    }

    private enum CodingKeys: String, CodingKey {
        case name
    }
}

/// What `PATCH /v1/server` sends of the company's agents (WIRE.md 4r, 4w): whether they are all held, and its cap on a day's API
/// spend; each only where given.
private struct ServerAgents: Encodable {
    let agentsPaused: Bool?
    let dailyBudgetCents: Int?

    private enum CodingKeys: String, CodingKey {
        case agentsPaused = "agents_paused"
        case dailyBudgetCents = "daily_budget_cents"
    }
}

extension Endpoint where Response == Me.Server {
    /// Holds every agent of the company, or lets them go again (`agentsPaused`), and sets its cap on a UTC day's API spend in cents
    /// (`dailyBudgetCents`, 0 for none): an admin's alone (`403`). Only what is given is sent. The server answers the server as it
    /// now stands, and tells everyone by `server.changed`.
    public static func changeServer(agentsPaused: Bool? = nil, dailyBudgetCents: Int? = nil) throws(SailError) -> Self {
        Self(.patch, Route.server, body: try SailJSON.encode(ServerAgents(agentsPaused: agentsPaused, dailyBudgetCents: dailyBudgetCents)))
    }
}

extension Endpoint where Response == Me.Server {
    /// Names the company `name` (an admin's alone): the server trims it and answers the server as it now stands.
    public static func nameServer(_ name: String?) throws(SailError) -> Self {
        Self(.patch, Route.server, body: try SailJSON.encode(ServerName(name: name)))
    }
}

/// What the server takes as the company's logo (WIRE.md 4n, `PUT /v1/server/logo`): a square PNG, 32 to 1024 pixels a side, of at
/// most 256 KiB; anything else it refuses.
public enum ServerLogo {
    public static let mostBytes = 256 * 1024
    public static let sides = 32 ... 1024
}

extension Endpoint where Response == Me.Server {
    /// The company's logo set to `png` (an admin's alone), sent as its bytes: the server answers the server as it now stands, its
    /// logo's new `etag` with it.
    public static func setServerLogo(_ png: Data) -> Self {
        Self(.put, Route.server + ["logo"], headers: ["Content-Type": "image/png"], body: png)
    }

    /// The company's logo cleared (an admin's alone): the server answers the server with no logo.
    public static let removeServerLogo = Self(.delete, Route.server + ["logo"])
}

extension Endpoint where Response == Data {
    /// The company's logo, a square PNG, as the server keeps it; refused with `404` while none is set.
    public static let serverLogo = Self(.get, Route.server + ["logo"])
}

extension Route {
    package static let server = ["v1", "server"]
}
