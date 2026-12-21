/// Whether a conversation follows its newest line: the pure rule behind "stays at the bottom while lines arrive, unless the person
/// scrolled up". It follows from the start; the person's own scroll away from the bottom lets go, and reaching the bottom again, by
/// scrolling or by the jump button, takes hold. Content growing under it (a line arrives, the keyboard shrinks the view) moves the
/// distance without the person's hand and never lets go.
public struct ScrollPin: Equatable, Sendable {
    /// How far from the bottom still counts as at it: a line's last words, never a line.
    public static let slack = 48.0

    public private(set) var following = true
    /// How many lines arrived while it was not following: what the jump button says.
    public private(set) var behind = 0

    /// `following` false opens a conversation at its first line, which stays where it is until the person scrolls to the end.
    public init(following: Bool = true) {
        self.following = following
    }

    /// The view moved or its content changed: `distance` is how far its bottom edge is above the content's end, and
    /// `byPerson` whether a finger moved it (a drag, or its fling) rather than the content or the code.
    public mutating func moved(distance: Double, byPerson: Bool) {
        if distance <= Self.slack {
            following = true
            behind = 0
        } else if byPerson {
            following = false
        }
    }

    /// `count` lines arrived at the end.
    public mutating func arrived(_ count: Int) {
        if !following { behind += count }
    }

    /// The jump button was pressed: the caller scrolls to the end.
    public mutating func jumped() {
        following = true
        behind = 0
    }
}
