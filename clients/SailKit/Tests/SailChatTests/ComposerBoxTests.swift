@testable import SailChat
import Testing

/// What a thread's composer decides of its words, for whichever view draws it.
@Suite struct ComposerBoxTests {
    /// Blank words go nowhere.
    @Test func blankWordsAreNoneToSend() {
        #expect(ComposerBox.hasWords("go") && ComposerBox.hasWords(" go\n") && !ComposerBox.hasWords(" \n") && !ComposerBox.hasWords(""))
    }

    /// Send is drawn as the primary (its fill only with words to send) unless a card waits, whose button is then the one primary.
    @Test func whatSendWeighs() {
        #expect(ComposerBox.primary(answering: false) && !ComposerBox.primary(answering: true))
    }
}
