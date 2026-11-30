import Foundation
import SailAPI

/// Show All Sessions as a value: a card for every pane of a window's workbench, ordered by what
/// needs the person, filtered as they type, one card chosen and moved through as a grid. It asks no
/// server; the window refreshes it from its workbench as that changes.
public struct SessionsOverview: Hashable, Sendable {
    /// Where a card stands in the order, first first: a chat's state, else when it was last used,
    /// ended last. Not ``TabMark``: a turn, seen or not, comes before an error here.
    public enum Attention: Int, Comparable, Sendable {
        case needsYou, yourTurn, error, working, lastUsed, ended

        public static func < (one: Attention, other: Attention) -> Bool {
            one.rawValue < other.rawValue
        }

        init(_ pane: Pane, ended: Bool) {
            guard !ended else {
                self = .ended
                return
            }
            guard pane.form == .chat, case let .known(state)? = pane.chatState else {
                self = .lastUsed
                return
            }
            self = switch state {
            case .needsYou: .needsYou
            case .yourTurn: .yourTurn
            case .error: .error
            case .working: .working
            case .idle: .lastUsed
            case .ended: .ended
            }
        }

        var words: String? {
            switch self {
            case .needsYou: "needs you"
            case .yourTurn: "your turn"
            case .error: "error"
            case .working: "working"
            case .lastUsed: "last used"
            case .ended: nil
            }
        }
    }

    /// One pane: its title as the strip says it, where it is ("harbor · dock", "This Mac"), its
    /// form and mark, and when its session ended.
    public struct Card: Hashable, Sendable {
        public let pane: PaneID
        public let tab: TabID
        public let title: String
        public let workspace: String
        public let form: Pane.Form
        public let mark: TabMark
        public let attention: Attention
        /// When its session ended, as the window saw it; nil while it runs, or when it was not seen.
        public let ended: Date?
        let lastFocused: Int

        /// What it says after its workspace: its state's word ("Needs you"), an ended one its end
        /// time as `locale` tells it ("Ended 10:42"); nil for the rest.
        public func state(locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) -> String? {
            switch attention {
            case .lastUsed:
                return nil
            case .ended:
                let time = ended?.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone))
                return time.map { "Ended \($0)" } ?? "Ended"
            default:
                return attention.words.map { $0.prefix(1).uppercased() + $0.dropFirst() }
            }
        }

        /// Whether it comes before `other`: by attention, the rest by last use, the ended by when,
        /// newest first; nil when they are equal, to keep the strip's order.
        func precedes(_ other: Card) -> Bool? {
            guard attention == other.attention else { return attention < other.attention }
            switch attention {
            case .lastUsed where lastFocused != other.lastFocused: return lastFocused > other.lastFocused
            case .ended where ended != other.ended: return (ended ?? .distantPast) > (other.ended ?? .distantPast)
            default: return nil
            }
        }

        func matches(_ query: String) -> Bool {
            [title, workspace].contains { SessionsOverview.folded($0).range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    public enum Key: Hashable, Sendable {
        case left, right, up, down, open, back, end
    }

    /// What a key asks of the window: open a pane (focus it), go back to the pane in front before
    /// (nil when it is gone), or end a pane's session as closing its tab would.
    public enum Outcome: Hashable, Sendable {
        case open(PaneID)
        case back(PaneID?)
        case end(PaneID)
    }

    /// The line over the grid, a part per style: the count ("8 sessions", "4 of 8"), how many need
    /// you, the order in words; filtered, what matches ("match “dock”", or "No session matches “x”"
    /// with no count).
    public struct Header: Hashable, Sendable {
        public let count: String?
        public let needYou: String?
        public let order: String?
        public let match: String?

        public init(count: String?, needYou: String?, order: String?, match: String? = nil) {
            self.count = count
            self.needYou = needYou
            self.order = order
            self.match = match
        }
    }

    /// Every card, in order.
    public private(set) var all: [Card] = []
    /// The cards that match the filter, in order.
    public private(set) var shown: [Card] = []
    public private(set) var query = ""
    /// The card Return opens: one shown, nil only when none is.
    public private(set) var chosen: PaneID?
    /// How many cards a row of the window fits.
    public private(set) var fitting: Int
    private let front: PaneID?
    private var chosenUnfiltered: PaneID?

    /// Shown over `workbench`, whose panes in `ended` ended then, `fitting` cards a row; the first
    /// card chosen, and the pane in front kept for Escape.
    public init(_ workbench: Workbench, ended: [PaneID: Date], fitting: Int = 4) {
        front = workbench.focusedPane?.id
        self.fitting = max(1, fitting)
        refresh(workbench, ended: ended)
    }

    /// Cards a row holds: as many as fit, four at most; three, larger, for three sessions or fewer.
    public var columns: Int {
        min(fitting, large ? 3 : 4)
    }

    public var large: Bool {
        all.count <= 3
    }

    public var header: Header {
        guard query.isEmpty else {
            guard !shown.isEmpty else { return Header(count: nil, needYou: nil, order: nil, match: "No session matches “\(query)”") }
            return Header(count: "\(shown.count) of \(all.count)", needYou: nil, order: nil, match: "\(shown.count == 1 ? "matches" : "match") “\(query)”")
        }
        let needing = all.count { $0.attention == .needsYou }
        return Header(
            count: all.isEmpty ? "No sessions" : "\(all.count) session\(all.count == 1 ? "" : "s")",
            needYou: needing == 0 ? nil : "\(needing) \(needing == 1 ? "needs" : "need") you",
            order: Self.order(of: Set(all.map(\.attention)))
        )
    }

    /// The order in words, naming only the kinds present, ended never: nil for fewer than two.
    static func order(of present: Set<Attention>) -> String? {
        let named = present.sorted().compactMap(\.words)
        guard named.count > 1 else { return nil }
        guard let last = named.last, last == Attention.lastUsed.words else { return named.joined(separator: ", ") }
        return named.dropLast().joined(separator: ", ") + ", then " + last
    }

    /// The window fits `columns` cards a row now, one at least.
    public mutating func fit(_ columns: Int) {
        fitting = max(1, columns)
    }

    /// The cards as `workbench` holds them now: the chosen card stays chosen wherever it moves; once
    /// it goes, the card that took its place.
    public mutating func refresh(_ workbench: Workbench, ended: [PaneID: Date]) {
        let place = chosenIndex
        all = workbench.tabs.flatMap { tab in
            tab.layout.leaves.compactMap { id in workbench.panes[id].map { Self.card($0, in: tab, of: workbench, ended: ended[id]) } }
        }
        .enumerated().sorted { one, other in one.element.precedes(other.element) ?? (one.offset < other.offset) }.map(\.element)
        shown = all.filter { query.isEmpty || $0.matches(query) }
        guard chosenIndex == nil else { return }
        chosen = shown.isEmpty ? nil : shown[min(place ?? 0, shown.count - 1)].pane
    }

    /// Filters by `text`, in titles and workspaces, case, diacritics, "·" and runs of spaces ignored: the first match
    /// chosen; emptied, every card shown with the one chosen before filtering chosen again.
    public mutating func filter(_ text: String) {
        let query = Self.folded(text)
        guard query != self.query else { return }
        if self.query.isEmpty { chosenUnfiltered = chosen }
        self.query = query
        shown = all.filter { query.isEmpty || $0.matches(query) }
        chosen = (query.isEmpty ? shown.first { $0.pane == chosenUnfiltered } : nil)?.pane ?? shown.first?.pane
    }

    /// What `key` does: ← → by one, from a row's end to the next row's start; ↑ ↓ by a row in the
    /// column, ↓ into a short last row to its last card; none past an edge; Return, Escape and ⌘W say what the window does.
    @discardableResult
    public mutating func press(_ key: Key) -> Outcome? {
        switch key {
        case .open: return chosen.map(Outcome.open)
        case .end: return chosen.map(Outcome.end)
        case .back: return .back(all.contains { $0.pane == front } ? front : nil)
        case .left: move(by: -1)
        case .right: move(by: 1)
        case .up: move(by: -columns)
        case .down: moveDown()
        }
        return nil
    }

    private var chosenIndex: Int? {
        shown.firstIndex { $0.pane == chosen }
    }

    private mutating func move(by step: Int) {
        guard let index = chosenIndex, shown.indices.contains(index + step) else { return }
        chosen = shown[index + step].pane
    }

    /// A row down in the column; into a short last row, its last card; on the last row, nowhere.
    private mutating func moveDown() {
        guard let index = chosenIndex, index / columns < (shown.count - 1) / columns else { return }
        chosen = shown[min(index + columns, shown.count - 1)].pane
    }

    /// `text` as names are matched: the "·" between a name's parts a space, and spaces run together.
    static func folded(_ text: String) -> String {
        text.replacingOccurrences(of: "·", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `pane` of `tab` as a card: the tab's focused pane by the tab's title, another by its own.
    static func card(_ pane: Pane, in tab: Tab, of workbench: Workbench, ended: Date?) -> Card {
        let own = workbench.named(pane) ?? (pane.programTitle.isEmpty ? Workbench.untitled : pane.programTitle)
        return Card(
            pane: pane.id, tab: tab.id, title: tab.focused == pane.id ? workbench.title(of: tab.id) : own,
            workspace: workbench.localWorkspace(of: pane)?.name ?? pane.place.label ?? Workbench.untitled, form: pane.form, mark: pane.mark,
            attention: Attention(pane, ended: ended != nil), ended: ended, lastFocused: pane.lastFocused
        )
    }
}
