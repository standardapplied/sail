import Testing

/// The shell suites' wait itself.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SupportTests {
    /// A wait ends at its ceiling however much of its own turns it has left, so what never comes cannot run unbounded.
    @Test func aWaitEndsAtItsCeiling() async {
        var asked = 0
        let came = await Support.until(0.2, ceiling: .zero) {
            asked += 1
            return false
        }
        #expect(!came && asked == 1, "past its ceiling, the wait asks no more")
    }
}
