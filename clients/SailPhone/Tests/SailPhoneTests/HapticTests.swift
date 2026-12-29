@testable import SailTouchLook
import Testing

/// The phone's haptics (DESIGN-SYSTEM.md section 3.7): each meaning has the one feel the design gives it, and no two share one.
struct HapticTests {
    @Test func eachMeaningHasTheFeelTheDesignGivesIt() {
        #expect(Haptic.sent.feel == .lightImpact)
        #expect(Haptic.done.feel == .success)
        #expect(Haptic.refused.feel == .error)
        #expect(Haptic.step.feel == .selection)
        #expect(Haptic.bell.feel == .warning)
    }

    @Test func theMeaningsAreTheDesignsFiveAndNoTwoFeelTheSame() {
        #expect(Haptic.allCases == [.sent, .done, .refused, .step, .bell])
        for (place, meaning) in Haptic.allCases.enumerated() {
            for other in Haptic.allCases.dropFirst(place + 1) {
                #expect(meaning.feel != other.feel, "\(meaning) and \(other)")
            }
        }
    }
}
