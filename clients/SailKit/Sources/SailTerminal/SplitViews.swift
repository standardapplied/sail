import Foundation

/// This Mac's terminals split side by side: each split a ``SplitView`` of two or more terminals by session name, none held by two.
/// A terminal in no split shows alone. Each terminal keeps its own row in Terminals' list; a split's rows sit together, in its
/// reading order, where its earliest listed terminal would be (``ordered(_:)``), so a step along the list and ⌘1 to ⌘9 walk
/// through a split as through any rows. The row chosen is the split's focused terminal, so one choice means one terminal still.
public struct SplitViews: Hashable, Sendable {
    public private(set) var views: [SplitView] = []

    public init() {}

    /// Whether no terminal is split.
    public var isEmpty: Bool {
        views.isEmpty
    }

    /// The split holding `session`, nil where it shows alone.
    public func view(holding session: String) -> SplitView? {
        views.first { $0.holds(session) }
    }

    /// `sessions` (the list's order) with each split's sessions together, in its reading order, where its earliest one is; a
    /// session no split holds keeps its place.
    public func ordered(_ sessions: [String]) -> [String] {
        var placed = Set<String>()
        return sessions.flatMap { session -> [String] in
            guard !placed.contains(session) else { return [] }
            let together = view(holding: session)?.sessions.filter { sessions.contains($0) } ?? [session]
            placed.formUnion(together)
            return together
        }
    }

    /// `session` split along `axis` (alone, or in its split) with `adding` the new half, focused; false, nothing changed, where
    /// a half would be under `minimum` in `size`, or `adding` is split already.
    @discardableResult
    public mutating func split(_ session: String, _ axis: SplitLayout.Axis, adding: String, in size: SplitLayout.Size, minimum: SplitLayout.Size, scale: Double) -> Bool {
        guard view(holding: adding) == nil else { return false }
        let at = views.firstIndex { $0.holds(session) }
        var view = at.map { views[$0] } ?? SplitView(session)
        view.focus(session)
        guard view.split(axis, session: adding, in: size, minimum: minimum, scale: scale) else { return false }
        if let at { views[at] = view } else { views.append(view) }
        return true
    }

    /// `session` focused in its split, as choosing its row or a click in it does.
    public mutating func focus(_ session: String) {
        change(session) { $0.focus(session) }
    }

    /// `session` gone from its split, its sibling taking its room; a split left with one terminal is no split. Answers the
    /// terminal its split focuses after, nil where it was in none (the caller chooses, ``TerminalChoice``).
    @discardableResult
    public mutating func close(_ session: String) -> String? {
        guard let at = views.firstIndex(where: { $0.holds(session) }) else { return nil }
        var view = views[at]
        view.close(session)
        if view.sessions.count < 2 { views.remove(at: at) } else { views[at] = view }
        return view.focused
    }

    /// `body` done to the split holding `session`, where one does; answers whether one did.
    @discardableResult
    public mutating func change(_ session: String, _ body: (inout SplitView) -> Void) -> Bool {
        guard let at = views.firstIndex(where: { $0.holds(session) }) else { return false }
        body(&views[at])
        return true
    }

    /// What is kept of the splits between launches.
    public var kept: [SplitView.Kept] {
        views.map(\.kept)
    }

    /// The `kept` splits holding only sessions `live` names (``SplitView/restore(_:live:)``), a split left with one terminal no
    /// split.
    public static func restored(_ kept: [SplitView.Kept], live: some Sequence<String>) -> SplitViews {
        var made = SplitViews()
        made.views = SplitView.restore(kept, live: live).filter { $0.sessions.count > 1 }
        return made
    }
}

/// The split commands (``SplitCommand``) as the menu bar and the terminal's menu offer them: on, or off with the reason a disabled
/// item says as its tooltip (DESIGN-SYSTEM.md section 5, Actions are context-aware, rule 3).
public enum SplitCommand: Hashable, Sendable, CaseIterable {
    /// Split Right and Split Down.
    case split
    /// Select Split Left, Right, Above and Below; Zoom Split; Equalize Splits; Move Divider.
    case select, zoom, equalize, resize

    /// What Terminals shows, as the split commands ask it.
    public enum Shown: Equatable, Sendable {
        /// No terminal shows (none listed yet, or another place shows).
        case none
        /// A Cloud session: not split in this round.
        case cloud
        /// One of this Mac's terminals, in a split of `panes` (1 alone), zoomed or not.
        case mac(panes: Int, zoomed: Bool = false)
    }

    public static let cloudReason = "Cloud terminals can’t be split yet.", noneReason = "No terminal of this Mac’s shows."
    public static let aloneReason = "This terminal isn’t split.", zoomedReason = "The split is zoomed."

    /// Nil where it acts on `shown`; else why not, said as the item's tooltip.
    public func off(_ shown: Shown) -> String? {
        switch shown {
        case .none: Self.noneReason
        case .cloud: Self.cloudReason
        case let .mac(panes, zoomed):
            if self != .split, panes < 2 { Self.aloneReason } else if zoomed, self == .resize || self == .equalize { Self.zoomedReason } else { nil }
        }
    }
}
