import Foundation

/// What a thread's composer decides of its words, whichever view draws it: whether they go, and whether Send is the one primary.
public enum ComposerBox {
    /// Whether `draft` holds words to send: blank words go nowhere.
    public static func hasWords(_ draft: String) -> Bool {
        !draft.allSatisfy(\.isWhitespace)
    }

    /// Whether Send is drawn as the primary: always, its fill shown only while it has words to send and drawn as the disabled
    /// primary's neutral well while not, unless a card waits for the person, whose answer is then the one primary and Send a
    /// secondary.
    public static func primary(answering: Bool) -> Bool {
        !answering
    }
}
