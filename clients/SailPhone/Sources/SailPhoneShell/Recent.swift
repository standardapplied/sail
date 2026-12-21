import Foundation

/// A thread or a terminal session the person opened, as the drawer's Recent lists it: what it is called and where it is, kept as it
/// was last read, so a place opened in an earlier launch is named before the app has read it again. Read back leniently: a field
/// an older version did not write is empty, one a newer version wrote is ignored, and an entry of a kind this version does not know is
/// left out, never the whole list.
public struct Recent: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case thread, terminal
    }

    public let kind: Kind
    public let place: String
    public let title: String
    /// The line under the title: the thread's channel, or the terminal's computer.
    public let subtitle: String

    public init(kind: Kind, place: String, title: String, subtitle: String) {
        self.kind = kind
        self.place = place
        self.title = title
        self.subtitle = subtitle
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(Kind.self, forKey: .kind)
        place = try values.decode(String.self, forKey: .place)
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try values.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case kind, place, title, subtitle
    }

    public var id: String { kind.rawValue + "\u{1F}" + place }

    public var destination: PhoneDestination {
        switch kind {
        case .thread: .thread(place)
        case .terminal: .terminal(place)
        }
    }
}

/// The places the person last opened, newest first, as many as the drawer lists, kept on the device for one person at one server.
struct Recents: Equatable {
    /// How many places the drawer lists.
    static let cap = 8

    private(set) var items: [Recent] = []

    /// `recent` is now the newest; its earlier entry, if any, is replaced, and the oldest beyond the cap is let go.
    mutating func remember(_ recent: Recent) {
        items.removeAll { $0.id == recent.id }
        items.insert(recent, at: 0)
        if items.count > Self.cap { items.removeLast(items.count - Self.cap) }
    }

    init(_ items: [Recent] = []) {
        self.items = Array(items.prefix(Self.cap))
    }

    static func key(scope: String) -> String {
        "phone.shell.recents\u{1F}" + scope
    }

    /// What the defaults hold for `scope`, none while it holds nothing it can read.
    static func read(scope: String, from defaults: UserDefaults) -> Recents {
        let items = defaults.data(forKey: key(scope: scope)).flatMap { try? JSONDecoder().decode([Lossy].self, from: $0) }
        return Recents((items ?? []).compactMap(\.recent))
    }

    func write(scope: String, to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(items), forKey: Self.key(scope: scope))
    }

    /// An entry read if it can be, nothing if it cannot, so one the version does not know leaves the rest.
    private struct Lossy: Decodable {
        let recent: Recent?

        init(from decoder: any Decoder) throws {
            recent = try? Recent(from: decoder)
        }
    }
}
