import Foundation

/// A view's terminals as a tree: one pane holding a session, by its name, or a split of two layouts along an axis, the first side
/// taking `ratio` of the room the divider leaves. Its types are nested so none shadows SwiftUI's `Axis`, `Divider` or `Layout`; its
/// geometry is its own, in `Double` points, since the terminal core imports no CoreGraphics (`SweepTests`).
public indirect enum SplitLayout: Hashable, Sendable {
    case pane(String)
    case split(Axis, ratio: Double, SplitLayout, SplitLayout)

    /// How a split lays its sides out: side by side (split right) or stacked (split down).
    public enum Axis: String, Codable, Sendable {
        case sideBySide, stacked
    }

    /// One side of a split; a path of sides leads from the root to a node.
    public enum Side: Hashable, Sendable {
        case first, second
    }

    /// A way focus or a divider moves.
    public enum Direction: Sendable, CaseIterable {
        case left, right, up, down

        var axis: Axis {
            self == .left || self == .right ? .sideBySide : .stacked
        }

        var towardStart: Bool {
            self == .left || self == .up
        }
    }

    /// A rectangle in points, y growing down: the room a view's panes and dividers are laid out in, and each one's frame.
    public struct Rect: Hashable, Sendable, CustomStringConvertible {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        /// The room of `size` from its top left.
        public init(_ size: Size) {
            self.init(x: 0, y: 0, width: size.width, height: size.height)
        }

        public var minX: Double { x }
        public var minY: Double { y }
        public var maxX: Double { x + width }
        public var maxY: Double { y + height }

        /// It grown or shrunk by `dx` on its left and right and `dy` on its top and bottom.
        public func insetBy(dx: Double, dy: Double) -> Rect {
            Rect(x: x + dx, y: y + dy, width: width - 2 * dx, height: height - 2 * dy)
        }

        public var description: String {
            "(\(x), \(y), \(width), \(height))"
        }
    }

    /// A width and a height in points: a view's room, or the least a pane may have.
    public struct Size: Hashable, Sendable {
        public static let zero = Size(width: 0, height: 0)

        public var width: Double
        public var height: Double

        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    /// Where a view's panes and dividers go, in points from the view's top left, every edge on a display pixel.
    public struct Frames: Equatable, Sendable {
        public var panes: [String: Rect] = [:]
        public var dividers: [Divider] = []

        public init(panes: [String: Rect] = [:], dividers: [Divider] = []) {
            self.panes = panes
            self.dividers = dividers
        }
    }

    /// The line between a split's two sides: the split's `path`, its axis, the line drawn and the whole split's room.
    public struct Divider: Equatable, Sendable {
        public let path: [Side]
        public let axis: Axis
        public let line: Rect
        public let split: Rect

        /// Where the pointer takes the divider: ``SplitLayout/dividerHitWidth`` across, centred on the line.
        public var hitArea: Rect {
            let grow = (SplitLayout.dividerHitWidth - SplitLayout.dividerWidth) / 2
            return axis == .sideBySide ? line.insetBy(dx: -grow, dy: 0) : line.insetBy(dx: 0, dy: -grow)
        }
    }

    /// How wide a divider's line is, in points.
    public static let dividerWidth = 1.0
    /// How wide a divider is to the pointer, in points.
    public static let dividerHitWidth = 7.0

    /// The sessions in reading order: first side before second, depth first.
    public var leaves: [String] {
        switch self {
        case let .pane(session): [session]
        case let .split(_, _, first, second): first.leaves + second.leaves
        }
    }

    func contains(_ session: String) -> Bool {
        path(to: session) != nil
    }

    func path(to session: String) -> [Side]? {
        switch self {
        case let .pane(held): held == session ? [] : nil
        case let .split(_, _, first, second):
            first.path(to: session).map { [.first] + $0 } ?? second.path(to: session).map { [.second] + $0 }
        }
    }

    func node(at path: [Side]) -> SplitLayout? {
        guard let side = path.first else { return self }
        guard case let .split(_, _, first, second) = self else { return nil }
        return (side == .first ? first : second).node(at: Array(path.dropFirst()))
    }

    func replacing(_ session: String, with layout: SplitLayout) -> SplitLayout {
        switch self {
        case let .pane(held): held == session ? layout : self
        case let .split(axis, ratio, first, second):
            .split(axis, ratio: ratio, first.replacing(session, with: layout), second.replacing(session, with: layout))
        }
    }

    /// The layout without `session`, its split's other side taking the split's place; nil when the pane was all there was.
    func removing(_ session: String) -> SplitLayout? {
        switch self {
        case let .pane(held): return held == session ? nil : self
        case let .split(axis, ratio, first, second):
            let (kept, other) = (first.removing(session), second.removing(session))
            guard let kept, let other else { return kept ?? other }
            return .split(axis, ratio: ratio, kept, other)
        }
    }

    func settingRatio(_ ratio: Double, at path: [Side]) -> SplitLayout {
        guard case let .split(axis, own, first, second) = self else { return self }
        guard let side = path.first else { return .split(axis, ratio: ratio, first, second) }
        let rest = Array(path.dropFirst())
        return side == .first
            ? .split(axis, ratio: own, first.settingRatio(ratio, at: rest), second)
            : .split(axis, ratio: own, first, second.settingRatio(ratio, at: rest))
    }

    /// How many panes share the room along `axis`: a pane is one, a split along the same axis its sides' sum, a split across it its
    /// larger side.
    public func weight(along axis: Axis) -> Double {
        switch self {
        case .pane: 1
        case let .split(own, _, first, second):
            own == axis
                ? first.weight(along: axis) + second.weight(along: axis)
                : max(first.weight(along: axis), second.weight(along: axis))
        }
    }

    /// Every split's first share its first side's weight over both.
    func equalized() -> SplitLayout {
        guard case let .split(axis, _, first, second) = self else { return self }
        let share = first.weight(along: axis) / (first.weight(along: axis) + second.weight(along: axis))
        return .split(axis, ratio: share, first.equalized(), second.equalized())
    }

    /// Its panes and dividers laid out in `rect`, every edge rounded to `scale`'s pixels.
    public func frames(in rect: Rect, scale: Double) -> Frames {
        var frames = Frames()
        place(in: rect, scale: scale, path: [], into: &frames)
        return frames
    }

    private func place(in rect: Rect, scale: Double, path: [Side], into frames: inout Frames) {
        switch self {
        case let .pane(session):
            frames.panes[session] = rect
        case let .split(axis, ratio, first, second):
            let room = max(0, Self.extent(of: rect, along: axis) - Self.dividerWidth)
            let lead = min(room, (room * ratio * scale).rounded() / scale)
            let (one, line, other) = axis == .sideBySide
                ? (
                    Rect(x: rect.minX, y: rect.minY, width: lead, height: rect.height),
                    Rect(x: rect.minX + lead, y: rect.minY, width: Self.dividerWidth, height: rect.height),
                    Rect(x: rect.minX + lead + Self.dividerWidth, y: rect.minY, width: room - lead, height: rect.height)
                )
                : (
                    Rect(x: rect.minX, y: rect.minY, width: rect.width, height: lead),
                    Rect(x: rect.minX, y: rect.minY + lead, width: rect.width, height: Self.dividerWidth),
                    Rect(x: rect.minX, y: rect.minY + lead + Self.dividerWidth, width: rect.width, height: room - lead)
                )
            frames.dividers.append(Divider(path: path, axis: axis, line: line, split: rect))
            first.place(in: one, scale: scale, path: path + [.first], into: &frames)
            second.place(in: other, scale: scale, path: path + [.second], into: &frames)
        }
    }

    static func extent(of rect: Rect, along axis: Axis) -> Double {
        axis == .sideBySide ? rect.width : rect.height
    }

    /// Whether every pane of the layout is at least `minimum` in `size`, edges on `scale`'s pixels; against `before`, a pane already
    /// under the minimum there need only be no smaller, so a move toward fitting always fits.
    func fits(in size: Size, minimum: Size, scale: Double, against before: SplitLayout? = nil) -> Bool {
        fits(in: size, minimum: minimum, scale: scale, against: before?.frames(in: Rect(size), scale: scale).panes ?? [:])
    }

    /// Whether every pane is at least `minimum` in `size`, or no smaller than it was in `was`, the panes as laid out before.
    func fits(in size: Size, minimum: Size, scale: Double, against was: [String: Rect]) -> Bool {
        frames(in: Rect(size), scale: scale).panes.allSatisfy { session, frame in
            let floor = was[session].map { Size(width: min(minimum.width, $0.width), height: min(minimum.height, $0.height)) } ?? minimum
            return frame.width >= floor.width - 1e-9 && frame.height >= floor.height - 1e-9
        }
    }

    /// Every split's ratio clamped so each pane keeps at least `sliver` along its axis where the room allows, else equal shares: no
    /// stored ratio lays a pane out at nothing.
    func withSlivers(in rect: Rect, sliver: Double) -> SplitLayout {
        guard case let .split(axis, ratio, first, second) = self else { return self }
        let room = max(0, Self.extent(of: rect, along: axis) - Self.dividerWidth)
        let (one, two) = (first.weight(along: axis), second.weight(along: axis))
        let share = (one + two) * sliver <= room ? min(max(ratio, one * sliver / room), 1 - two * sliver / room) : one / (one + two)
        let lead = room * share
        let (near, far) = axis == .sideBySide
            ? (Rect(x: rect.minX, y: rect.minY, width: lead, height: rect.height),
               Rect(x: rect.minX + lead + Self.dividerWidth, y: rect.minY, width: room - lead, height: rect.height))
            : (Rect(x: rect.minX, y: rect.minY, width: rect.width, height: lead),
               Rect(x: rect.minX, y: rect.minY + lead + Self.dividerWidth, width: rect.width, height: room - lead))
        return .split(axis, ratio: share, first.withSlivers(in: near, sliver: sliver), second.withSlivers(in: far, sliver: sliver))
    }

    /// The session nearest past `from`'s edge toward `direction` that overlaps it on the other axis; of sessions as near, the one
    /// focused most recently (latest in `history`), then the least name.
    static func neighbour(of from: Rect, toward direction: Direction, among frames: [String: Rect], history: [String]) -> String? {
        func gap(_ other: Rect) -> Double? {
            let gap = switch direction {
            case .left: from.minX - other.maxX
            case .right: other.minX - from.maxX
            case .up: from.minY - other.maxY
            case .down: other.minY - from.maxY
            }
            let overlap = direction.axis == .sideBySide
                ? min(from.maxY, other.maxY) - max(from.minY, other.minY)
                : min(from.maxX, other.maxX) - max(from.minX, other.minX)
            return gap > -0.5 && overlap > 0.5 ? gap : nil
        }
        let past = frames.compactMap { session, frame in gap(frame).map { (session: session, gap: $0) } }
        guard let nearest = past.map(\.gap).min() else { return nil }
        func recency(_ session: String) -> Int {
            history.lastIndex(of: session) ?? -1
        }
        return past.filter { $0.gap < nearest + 0.5 }.map(\.session).max { (recency($0), $1) < (recency($1), $0) }
    }

    /// What a view's tree is kept as between launches, by session name.
    public indirect enum Node: Codable, Equatable, Sendable {
        case pane(session: String)
        case split(axis: Axis, ratio: Double, first: Node, second: Node)

        /// Its panes' sessions, in reading order.
        public var sessions: [String] {
            switch self {
            case let .pane(session): [session]
            case let .split(_, _, first, second): first.sessions + second.sessions
            }
        }
    }

    /// It as kept.
    public var node: Node {
        switch self {
        case let .pane(session): .pane(session: session)
        case let .split(axis, ratio, first, second): .split(axis: axis, ratio: ratio, first: first.node, second: second.node)
        }
    }

    /// The kept `node` holding only sessions `unheld` still names, each taken from it; a split losing a side collapses to the other,
    /// and a ratio not strictly inside (0, 1) is halved. Nil when it holds none.
    static func adopt(_ node: Node, from unheld: inout Set<String>) -> SplitLayout? {
        switch node {
        case let .pane(session):
            return unheld.remove(session) == nil ? nil : .pane(session)
        case let .split(axis, ratio, first, second):
            let (one, other) = (adopt(first, from: &unheld), adopt(second, from: &unheld))
            guard let one, let other else { return one ?? other }
            return .split(axis, ratio: ratio > 0 && ratio < 1 ? ratio : 0.5, one, other)
        }
    }
}

/// One view of terminals side by side: its tree, the session focused, `history` (its sessions in the order last focused, the focused
/// one last) and the session zoomed to fill the view, if any. Each operation leaves the value whole: every session in the tree once,
/// the focused and the zoomed ones in it, and the history its sessions once each.
public struct SplitView: Hashable, Sendable {
    public private(set) var layout: SplitLayout
    public private(set) var focused: String
    public private(set) var history: [String]
    public private(set) var zoomed: String?

    /// The least ratio a drag stores, so no side is ever laid out at nothing.
    static let leastRatio = 1e-6

    /// A view of `session` alone.
    public init(_ session: String) {
        self.init(layout: .pane(session), focused: session)
    }

    init(layout: SplitLayout, focused: String) {
        self.layout = layout
        self.focused = focused
        history = layout.leaves.filter { $0 != focused } + [focused]
        zoomed = nil
    }

    /// Its sessions in reading order.
    public var sessions: [String] {
        layout.leaves
    }

    /// Whether `session` is one of its panes.
    public func holds(_ session: String) -> Bool {
        layout.contains(session)
    }

    private mutating func focusing(_ session: String) {
        focused = session
        history.removeAll { $0 == session }
        history.append(session)
    }

    /// Halves the focused pane along `axis`, `session` second and focused, ending a zoom; false, and nothing changed, when either
    /// half would be under `minimum` in `size`, or `session` is held already.
    @discardableResult
    public mutating func split(_ axis: SplitLayout.Axis, session: String, in size: SplitLayout.Size, minimum: SplitLayout.Size, scale: Double) -> Bool {
        guard !holds(session) else { return false }
        let halved = layout.replacing(focused, with: .split(axis, ratio: 0.5, .pane(focused), .pane(session)))
        guard halved.fits(in: size, minimum: minimum, scale: scale) else { return false }
        layout = halved
        zoomed = nil
        focusing(session)
        return true
    }

    /// Closes `session`'s pane: its sibling takes the split's room, the most recently focused session the focus, and a zoom ends.
    /// False, and nothing changed, when it is not here or is the view's only pane, which the caller closes with the view.
    @discardableResult
    public mutating func close(_ session: String) -> Bool {
        guard let rest = layout.removing(session), rest != layout else { return false }
        layout = rest
        history.removeAll { $0 == session }
        zoomed = nil
        if focused == session, let last = history.last { focusing(last) }
        return true
    }

    /// The session focused once `session` closes: the most recently focused of the rest when it was focused, else the focused one;
    /// nil when it is not here or is the view's only pane, and the caller chooses.
    public func afterClosing(_ session: String) -> String? {
        var closed = self
        return closed.close(session) ? closed.focused : nil
    }

    /// Focuses `session`, as a click on it does; focusing another pane ends a zoom.
    public mutating func focus(_ session: String) {
        guard holds(session) else { return }
        if focused != session { zoomed = nil }
        focusing(session)
    }

    /// Focuses the pane nearest past the focused one's edge toward `direction`, ending a zoom; at an edge nothing changes and false
    /// is answered.
    @discardableResult
    public mutating func moveFocus(_ direction: SplitLayout.Direction, in size: SplitLayout.Size, scale: Double) -> Bool {
        let frames = layout.frames(in: SplitLayout.Rect(size), scale: scale).panes
        guard let from = frames[focused], let to = SplitLayout.neighbour(of: from, toward: direction, among: frames, history: history)
        else { return false }
        zoomed = nil
        focusing(to)
        return true
    }

    /// Focuses the next pane in reading order, or the previous, wrapping, ending a zoom.
    public mutating func focusNeighbour(next: Bool) {
        let leaves = layout.leaves
        guard leaves.count > 1, let at = leaves.firstIndex(of: focused) else { return }
        zoomed = nil
        focusing(leaves[(at + (next ? 1 : leaves.count - 1)) % leaves.count])
    }

    /// Moves the divider of the focused pane's nearest split along `direction`'s axis by `points` that way, stopping where a pane
    /// would go under `minimum`; false when there is none to move.
    @discardableResult
    public mutating func moveDivider(_ direction: SplitLayout.Direction, by points: Double, in size: SplitLayout.Size, minimum: SplitLayout.Size, scale: Double) -> Bool {
        guard let path = layout.path(to: focused) else { return false }
        let dividers = layout.frames(in: SplitLayout.Rect(size), scale: scale).dividers
        for depth in stride(from: path.count - 1, through: 0, by: -1) {
            guard let divider = dividers.first(where: { $0.path == Array(path.prefix(depth)) }), divider.axis == direction.axis else { continue }
            let position = divider.axis == .sideBySide ? divider.line.minX : divider.line.minY
            return drag(divider.path, to: position + (direction.towardStart ? -points : points), in: size, minimum: minimum, scale: scale)
        }
        return false
    }

    /// Puts the divider of the split at `path` at `position` along its axis, in points from the view's top left, or as near to it as
    /// leaves every pane at least `minimum`, or no smaller than it was when it was already under it; false when nothing moved.
    @discardableResult
    public mutating func drag(_ path: [SplitLayout.Side], to position: Double, in size: SplitLayout.Size, minimum: SplitLayout.Size, scale: Double) -> Bool {
        let rect = SplitLayout.Rect(size)
        let was = layout.frames(in: rect, scale: scale)
        guard case let .split(axis, ratio, _, _)? = layout.node(at: path), let divider = was.dividers.first(where: { $0.path == path })
        else { return false }
        let before = layout
        let room = SplitLayout.extent(of: divider.split, along: axis) - SplitLayout.dividerWidth
        let start = axis == .sideBySide ? divider.split.minX : divider.split.minY
        guard room > 0 else { return false }
        func fits(_ candidate: Double) -> Bool {
            before.settingRatio(candidate, at: path).fits(in: size, minimum: minimum, scale: scale, against: was.panes)
        }
        var (held, wanted) = (ratio, min(max((position - start) / room, Self.leastRatio), 1 - Self.leastRatio))
        if !fits(wanted) {
            for _ in 0 ..< 40 {
                let middle = (held + wanted) / 2
                if fits(middle) { held = middle } else { wanted = middle }
            }
            wanted = held
        }
        let moved = before.settingRatio(wanted, at: path)
        guard moved.frames(in: rect, scale: scale).panes != was.panes else { return false }
        layout = moved
        return true
    }

    /// Gives the panes equal shares, by weight (see ``SplitLayout/weight(along:)``), unless that would leave a pane under `minimum`.
    public mutating func equalize(in size: SplitLayout.Size, minimum: SplitLayout.Size, scale: Double) {
        let equal = layout.equalized()
        if equal.fits(in: size, minimum: minimum, scale: scale) { layout = equal }
    }

    /// When the view is too small at `size` for every pane to have `minimum` (the window shrank, or a kept ratio was made for a
    /// wider one): equal shares when they fit, else its ratios kept, each pane given at least a divider's grip of room. Focus leaves
    /// a pane with no room.
    public mutating func fit(in size: SplitLayout.Size, minimum: SplitLayout.Size, scale: Double) {
        guard !layout.fits(in: size, minimum: minimum, scale: scale) else { return }
        let equal = layout.equalized()
        layout = equal.fits(in: size, minimum: minimum, scale: scale)
            ? equal : layout.withSlivers(in: SplitLayout.Rect(size), sliver: SplitLayout.dividerHitWidth)
        let panes = layout.frames(in: SplitLayout.Rect(size), scale: scale).panes
        let area = { (session: String) in panes[session].map { $0.width * $0.height } ?? 0 }
        if area(focused) < 1, let roomiest = layout.leaves.max(by: { area($0) < area($1) }) { focusing(roomiest) }
    }

    /// Zooms the focused pane to fill the view, or ends the zoom; a view of one pane has none.
    public mutating func toggleZoom() {
        guard layout.leaves.count > 1 else { return }
        zoomed = zoomed == nil ? focused : nil
    }

    /// Its panes and dividers in `size`, rounded to `scale`'s pixels; a zoomed pane alone, filling the view.
    public func frames(in size: SplitLayout.Size, scale: Double) -> SplitLayout.Frames {
        let room = SplitLayout.Rect(size)
        if let zoomed { return SplitLayout.Frames(panes: [zoomed: room], dividers: []) }
        return layout.frames(in: room, scale: scale)
    }

    /// What a view keeps between launches, on this Mac alone: its tree with its ratios, by session name, and the focused session.
    /// Zoom is not kept.
    public struct Kept: Codable, Equatable, Sendable {
        public static let currentVersion = 1

        public var version: Int
        public var focused: String
        public var layout: SplitLayout.Node

        public init(version: Int = currentVersion, focused: String, layout: SplitLayout.Node) {
            self.version = version
            self.focused = focused
            self.layout = layout
        }
    }

    /// It as kept.
    public var kept: Kept {
        Kept(focused: focused, layout: layout.node)
    }

    /// The `kept` views holding only sessions `live` names, in order, each focused as kept, else on its first pane; a view of another
    /// version is dropped, one holding no live session too, a session held twice keeps its first holder, a split losing a side
    /// collapses to the other, and a ratio not strictly inside (0, 1) is halved.
    public static func restore(_ kept: [Kept], live: some Sequence<String>) -> [SplitView] {
        var unheld = Set(live)
        return kept.filter { $0.version == Kept.currentVersion }.compactMap { one in
            guard let layout = SplitLayout.adopt(one.layout, from: &unheld), let first = layout.leaves.first else { return nil }
            return SplitView(layout: layout, focused: layout.contains(one.focused) ? one.focused : first)
        }
    }
}
