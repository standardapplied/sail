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

    /// A message's Markdown is at most 16,000 UTF-16 units: one longer is told how far over it is, with the limit, and one that
    /// fits nothing.
    @Test func wordsTooLongAreToldByHowMuch() {
        #expect(ComposerBox.longest == 16000 && ComposerBox.tooLong(16000) == nil && ComposerBox.tooLong(0) == nil)
        #expect(ComposerBox.tooLong(16001) == "A message is at most 16,000 characters. This one is 1 over.")
        #expect(ComposerBox.tooLong(17234) == "A message is at most 16,000 characters. This one is 1,234 over.")
        #expect(ComposerBox.grouped(999) == "999" && ComposerBox.grouped(1000) == "1,000" && ComposerBox.grouped(1_234_567) == "1,234,567")
    }
}
