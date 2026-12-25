import Foundation

/// What the person searched for last, newest first, as Search lists it before they type: a few, kept on the device for one person at
/// one server, never sent anywhere, and taken off the device as they sign out. A query is kept as typed, trimmed; one already kept
/// (case aside) moves to the top.
struct SearchRecents: Equatable {
    /// How many searches are kept.
    static let cap = 8
    /// The longest a kept search is, in characters: the server's own most.
    static let longest = 200

    private(set) var items: [String] = []

    init(_ items: [String] = []) {
        self.items = Array(items.lazy.map { String($0.prefix(Self.longest)) }.filter { !$0.isEmpty }.prefix(Self.cap))
    }

    mutating func remember(_ query: String) {
        let trimmed = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.longest))
        guard !trimmed.isEmpty else { return }
        items.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        items.insert(trimmed, at: 0)
        if items.count > Self.cap { items.removeLast(items.count - Self.cap) }
    }

    static func key(scope: String) -> String {
        "phone.shell.searches\u{1F}" + scope
    }

    static func read(scope: String, from defaults: UserDefaults) -> SearchRecents {
        SearchRecents(defaults.stringArray(forKey: key(scope: scope)) ?? [])
    }

    func write(scope: String, to defaults: UserDefaults) {
        defaults.set(items, forKey: Self.key(scope: scope))
    }
}
