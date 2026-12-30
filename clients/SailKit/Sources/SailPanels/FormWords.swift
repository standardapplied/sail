/// What every form says the same way, on the Mac and the phone alike (an agent's, a skill's, a connector's, an OAuth app's, an
/// enrolment's): leaving it with changes not saved, and Cancel.
public enum FormWords {
    public static let leave = "Leave without saving?", leaveSaid = "What you changed here is not saved."
    public static let discard = "Discard", keepEditing = "Keep editing", cancel = "Cancel"

    /// A credential as a page draws it while it shows it once: its kind's prefix and dots, so it is not read over a shoulder or
    /// on a shared screen. Its copy takes it whole. One with no short prefix before a `_` is dots alone, so none of it is drawn.
    public static func masked(_ secret: String) -> String {
        let dots = String(repeating: "•", count: 24)
        guard let mark = secret.firstIndex(of: "_"), secret.distance(from: secret.startIndex, to: mark) <= 8 else { return dots }
        return secret[..<mark] + "_" + dots
    }
}

/// What leaving a page now would lose, as the question asked first says it: its title, what is lost, and its two answers.
public struct FormLeaving: Equatable, Sendable {
    public let title: String
    public let said: String
    public let leave: String
    public let stay: String

    public init(title: String, said: String, leave: String, stay: String) {
        self.title = title
        self.said = said
        self.leave = leave
        self.stay = stay
    }

    /// A form with changes not saved.
    public static let unsaved = FormLeaving(title: FormWords.leave, said: FormWords.leaveSaid, leave: FormWords.discard, stay: FormWords.keepEditing)
}
