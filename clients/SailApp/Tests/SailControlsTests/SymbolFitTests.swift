import SailControls
import Testing

/// How a list row's symbol is set to stand in one column with the rest, with no window.
@MainActor
@Suite struct SymbolFitTests {
    /// A symbol drawn in the usual box keeps its size; one drawn wider is set smaller, never larger, and stands in that box.
    @Test func aWideSymbolIsSetSmallerToStandInTheColumn() {
        #expect(SymbolFit.size("cpu", side: 16) == 16)
        let wide = SymbolFit.size("puzzlepiece", side: 16)
        #expect(wide < 16 && wide > 8)
        #expect(SymbolFit.size("puzzlepiece", side: 16) == wide, "measured once, the same each time")
    }
}
