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

extension Endpoint where Response == Me.Server {
    /// Names the company `name` (an admin's alone): the server trims it and answers the server as it now stands.
    public static func nameServer(_ name: String?) throws(SailError) -> Self {
        Self(.patch, Route.server, body: try SailJSON.encode(ServerName(name: name)))
    }
}

extension Endpoint where Response == Data {
    /// The company's logo, a square PNG, as the server keeps it; refused with `404` while none is set.
    public static let serverLogo = Self(.get, Route.server + ["logo"])
}

extension Route {
    package static let server = ["v1", "server"]
}
