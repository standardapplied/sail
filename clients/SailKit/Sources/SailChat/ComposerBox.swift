import Foundation

/// What a thread's composer decides of its words, whichever view draws it: whether they go, and whether Send is the one primary.
public enum ComposerBox {
    /// Whether `draft` holds words to send: blank words go nowhere.
    public static func hasWords(_ draft: String) -> Bool {
        !draft.allSatisfy(\.isWhitespace)
    }

    /// How long a person's message may be (WIRE.md section 4): 16,000 UTF-16 units of the text sent, its Markdown.
    public static let longest = 16000

    /// What is said above the composer where the words to send are `units` long, past ``longest``: the limit and how far past it
    /// they are; nil where they fit.
    public static func tooLong(_ units: Int) -> String? {
        guard units > longest else { return nil }
        return "A message is at most \(grouped(longest)) characters. This one is \(grouped(units - longest)) over."
    }

    /// `count` with a comma between its thousands, as the interface writes a number.
    static func grouped(_ count: Int) -> String {
        var digits = String(count), out = ""
        while digits.count > 3 {
            out = "," + digits.suffix(3) + out
            digits.removeLast(3)
        }
        return digits + out
    }

    /// Whether Send is drawn as the primary: always, its fill shown only while it has words to send and drawn as the disabled
    /// primary's neutral well while not, unless a card waits for the person, whose answer is then the one primary and Send a
    /// secondary.
    public static func primary(answering: Bool) -> Bool {
        !answering
    }
}
