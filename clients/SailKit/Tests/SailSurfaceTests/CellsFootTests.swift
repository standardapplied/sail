import SailSurface
import Testing

@Suite struct CellsFootTests {
    @Test func theCellsFollowTheKeys() {
        #expect(CellsFoot(keys: true, covered: false) == .keyboard)
        #expect(CellsFoot(keys: false, covered: false) == .screen)
    }

    @Test func theCellsAreHeldWhileASheetIsOverATerminalThatHoldsTheKeys() {
        #expect(CellsFoot(keys: true, covered: true) == .held)
    }

    @Test func withoutKeysNothingIsHeld() {
        #expect(CellsFoot(keys: false, covered: true) == .screen)
    }
}
