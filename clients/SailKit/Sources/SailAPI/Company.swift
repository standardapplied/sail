/// The company a control plane is, as the Company Rail's tile and the side panel's title say it. The server names no company yet,
/// so it is the control plane the person signed in to, by its host as they know it (``ControlPlane/named``), and its monogram the
/// first letters of that host's first two words: the labels before its top-level domain, split at hyphens and underscores, past
/// a leading `www`, `app` or `sail`, which name a service and not the company; one word, its first two letters; no letter at all
/// (an address), its first two characters.
public struct Company: Equatable, Sendable {
    public let name: String
    public let monogram: String

    public init(name: String, monogram: String) {
        self.name = name
        self.monogram = monogram
    }

    /// The labels that name a service on a company's host, never the company.
    static let services: Set<String> = ["www", "app", "sail"]

    public static func of(_ plane: ControlPlane) -> Company {
        of(named: plane.named)
    }

    /// The company of the control plane named `named` (a host, an IPv6 literal in brackets, a port after either).
    public static func of(named: String) -> Company {
        let host = named.hasPrefix("[") ? String(named.dropFirst().prefix { $0 != "]" }) : String(named.prefix { $0 != ":" })
        var labels = host.split(separator: ".").map(String.init)
        if labels.count > 1 { labels.removeLast() }
        while labels.count > 1, let first = labels.first, services.contains(first.lowercased()) {
            labels.removeFirst()
        }
        let words = labels.flatMap { $0.split(whereSeparator: { $0 == "-" || $0 == "_" }) }.filter { $0.contains(where: \.isLetter) }
        let letters: String = switch words.count {
        case 0: String(host.filter { $0.isLetter || $0.isNumber }.prefix(2))
        case 1: String(words[0].prefix(2))
        default: String(words[0].prefix(1) + words[1].prefix(1))
        }
        return Company(name: named, monogram: letters.uppercased())
    }
}
