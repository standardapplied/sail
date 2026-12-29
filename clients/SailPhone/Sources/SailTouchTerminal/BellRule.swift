import SailDesign

/// Which of a terminal's bells are felt (DESIGN-SYSTEM.md section 3.7, Haptics: the terminal's bell, once): only one rung while the
/// terminal is on screen with the app in front, and no closer to the last one felt than ``Look/Timing/bellRest``, so a program that
/// rings over and over, or one parked behind another page, does not buzz the phone.
struct BellRule: Equatable, Sendable {
    /// When the last bell was felt, on the view's clock of seconds.
    private(set) var felt: Double?

    /// Whether a bell rung at `now` is felt: `shown`, whether its terminal is on screen.
    mutating func rings(at now: Double, shown: Bool) -> Bool {
        guard shown, felt.map({ now - $0 >= Look.Timing.bellRest }) ?? true else { return false }
        felt = now
        return true
    }
}
