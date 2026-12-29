import SailSession
import SailTouchLook

extension WritesStanding {
    /// Of the outcomes of a page's writes as the store holds them, each by its id. The store lets go of a write the server took,
    /// so one no longer held was taken.
    init(_ outcomes: some Sequence<(String, CommandOutcome?)>) {
        var busy: Set<String> = [], refused: Set<String> = []
        for (id, outcome) in outcomes {
            switch outcome {
            case .underWay?: busy.insert(id)
            case .refused?, .unconfirmed?: refused.insert(id)
            case .made?, nil: break
            }
        }
        self.init(busy: busy, refused: refused)
    }
}
