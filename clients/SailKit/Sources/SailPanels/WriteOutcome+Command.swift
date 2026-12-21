import SailDesign
import SailSession

extension WriteOutcome {
    /// A write's outcome as a card, a thread or an inbox row says it: one that failed, refused or not known; nil, under way or none.
    public init?(_ outcome: CommandOutcome) {
        switch outcome {
        case let .refused(words): self = .refused(words)
        case .unconfirmed: self = .unconfirmed
        case .underWay, .made: return nil
        }
    }
}
