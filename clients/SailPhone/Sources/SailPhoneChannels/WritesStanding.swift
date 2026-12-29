import SailSession

/// How a page's writes stand, for its haptics (DESIGN-SYSTEM.md section 3.7, Haptics): how many are on their way, and how many the
/// server refused or never answered, whose words are on the page. A page tells the kit's ``SailTouchLook/Haptic`` an act is done as
/// the server takes one, and refused as one's words appear, and at no other moment.
struct WritesStanding: Equatable {
    let busy: Int
    let refused: Int

    init(busy: Int, refused: Int) {
        self.busy = busy
        self.refused = refused
    }

    /// Of the outcomes of a page's writes, as the store holds them.
    init(_ outcomes: some Sequence<CommandOutcome?>) {
        var busy = 0, refused = 0
        for outcome in outcomes {
            switch outcome {
            case .underWay?: busy += 1
            case .refused?, .unconfirmed?: refused += 1
            case .made?, nil: break
            }
        }
        self.init(busy: busy, refused: refused)
    }

    /// The server took a write: one fewer is on its way and none more is refused.
    static func took(_ old: WritesStanding, _ new: WritesStanding) -> Bool {
        new.busy < old.busy && new.refused <= old.refused
    }

    /// A write was refused or never answered: its words are on the page now.
    static func refused(_ old: WritesStanding, _ new: WritesStanding) -> Bool {
        new.refused > old.refused
    }
}
