/// A menu's keyboard and its one highlight, shared by the pointer and the keys (DESIGN-SYSTEM.md section 5, Menu): ↑ and ↓ move
/// to the enabled row before or after, without wrapping; Home and End to the first and last; letters typed within
/// `Look.Timing.typeAhead` of each other jump to the first enabled row starting with them, or, past ``MenuMeasure/mostRows`` rows,
/// are typed into its filter; Return or Space chooses (or opens a submenu); → opens a submenu, ← and Escape close one level.
/// Opened by the keys, the value in force (else the first enabled row) is highlighted; by the pointer, none.
public struct MenuKeys: Equatable, Sendable {
    public enum Key: Equatable, Sendable {
        case up, down, home, end, choose, escape, forward, backward, delete
        case typed(Character)
    }

    public enum Effect: Equatable, Sendable {
        case none, close, closeSubmenu
        case choose(MenuChoice)
        case openSubmenu(MenuChoice)
    }

    public let all: [MenuItem]
    public private(set) var highlighted: String?
    public private(set) var filter = ""
    private var typed = ""
    private var typedAt = -Double.infinity

    public init(_ items: [MenuItem], byKeys: Bool) {
        all = items
        if byKeys {
            highlighted = (items.compactMap(\.choice).first { $0.checked && $0.enabled } ?? items.compactMap(\.choice).first(where: \.enabled))?.id
        }
    }

    /// It offers a filter: it has more rows than it shows at once.
    public var filters: Bool {
        all.compactMap(\.choice).count > MenuMeasure.mostRows
    }

    /// What it shows: every item, or with a filter typed the rows whose words hold it, with no heads or separators.
    public var items: [MenuItem] {
        guard !filter.isEmpty else { return all }
        return all.filter { $0.choice?.title.localizedCaseInsensitiveContains(filter) == true }
    }

    private var enabled: [MenuChoice] {
        items.compactMap(\.choice).filter(\.enabled)
    }

    private var current: MenuChoice? {
        items.compactMap(\.choice).first { $0.id == highlighted }
    }

    /// The pointer is over `id`'s row, or over no row; a disabled row takes no highlight.
    public mutating func point(at id: String?) {
        highlighted = id.flatMap { id in enabled.first { $0.id == id }?.id }
    }

    public mutating func press(_ key: Key, at time: Double) -> Effect {
        let rows = enabled
        let at = rows.firstIndex { $0.id == highlighted }
        switch key {
        case .up: highlighted = (at.map { rows[max($0 - 1, 0)] } ?? rows.last)?.id
        case .down: highlighted = (at.map { rows[min($0 + 1, rows.count - 1)] } ?? rows.first)?.id
        case .home: highlighted = rows.first?.id
        case .end: highlighted = rows.last?.id
        case .escape: return .close
        case .backward: return .closeSubmenu
        case .forward:
            guard let current, current.submenu != nil else { return .none }
            return .openSubmenu(current)
        case .choose:
            guard let current else { return .none }
            return current.submenu == nil ? .choose(current) : .openSubmenu(current)
        case .delete:
            guard filters, !filter.isEmpty else { return .none }
            filter.removeLast()
            highlighted = enabled.first?.id
        case let .typed(letter):
            type(letter, at: time)
        }
        return .none
    }

    private mutating func type(_ letter: Character, at time: Double) {
        if filters {
            filter.append(letter)
            highlighted = enabled.first?.id
            return
        }
        typed = time - typedAt < Look.Timing.typeAhead ? typed + String(letter) : String(letter)
        typedAt = time
        if let found = enabled.first(where: { $0.title.lowercased().hasPrefix(typed.lowercased()) }) { highlighted = found.id }
    }
}
