import Foundation

/// What a thread's composer decides of its words, whichever view draws it: whether they go, and whether Send is the one primary.
public enum ComposerBox {
    /// Whether `draft` holds words to send: blank words go nowhere.
    public static func hasWords(_ draft: String) -> Bool {
        !draft.allSatisfy(\.isWhitespace)
    }

    /// Whether Send is the one primary: it has words to send and no card waits for the person, whose answer is then the action to
    /// take.
    public static func primary(sends: Bool, answering: Bool) -> Bool {
        sends && !answering
    }
}
