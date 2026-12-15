@testable import SailChat
import Testing

/// What a thread's composer decides of its words, for whichever view draws it.
@Suite struct ComposerBoxTests {
    /// Blank words go nowhere.
    @Test func blankWordsAreNoneToSend() {
        #expect(ComposerBox.hasWords("go") && ComposerBox.hasWords(" go\n") && !ComposerBox.hasWords(" \n") && !ComposerBox.hasWords(""))
    }

    /// Send is the one primary only with words to send and no card waiting.
    @Test func whatSendWeighs() {
        #expect(ComposerBox.primary(sends: true, answering: false) && !ComposerBox.primary(sends: false, answering: false) && !ComposerBox.primary(sends: true, answering: true))
    }
}
