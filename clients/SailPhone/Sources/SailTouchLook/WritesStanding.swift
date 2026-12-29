/// How a page's writes stand, for its haptics (DESIGN-SYSTEM.md section 3.7, Haptics), each write by an id of its own (its row's,
/// its agent's, a name for a page's one write): which are on their way, and which the server refused or never answered, whose words
/// are on the page. A page tells ``Haptic`` an act is done as the server takes one, and refused as one's words appear, and at no
/// other moment. Writes are followed by id, never counted: a write that leaves because its row did, or because the page lost what
/// it showed, is not one taken, and a write refused while another's refusal still stands is a refusal.
public struct WritesStanding: Equatable, Sendable {
    /// The writes on their way.
    public let busy: Set<String>
    /// The writes whose refusal stands on the page; one sent again is on its way, not refused.
    public let refused: Set<String>
    /// The writes the page can still say of: one that was on its way and is no longer among these was not taken, it went with
    /// what showed it. Nil where a write taken leaves the page by itself (a row deleted, a person added): every one is said of.
    public let present: Set<String>?
    /// Whether the page holds what its writes are of: one that does not (its list being read again, its page gone) says nothing.
    public let held: Bool

    public init(busy: Set<String>, refused: Set<String>, present: Set<String>? = nil, held: Bool = true) {
        self.busy = busy
        self.refused = refused.subtracting(busy)
        self.present = present
        self.held = held
    }

    /// The server took a write: one that was on its way is no longer, the page can still say of it, and nothing was refused
    /// in the same moment.
    public static func took(_ old: WritesStanding, _ new: WritesStanding) -> Bool {
        guard new.held, !refused(old, new) else { return false }
        return old.busy.contains { !new.busy.contains($0) && !new.refused.contains($0) && new.present?.contains($0) != false }
    }

    /// A write was refused or never answered: its words are on the page now, and were not before.
    public static func refused(_ old: WritesStanding, _ new: WritesStanding) -> Bool {
        !new.refused.isSubset(of: old.refused)
    }
}
