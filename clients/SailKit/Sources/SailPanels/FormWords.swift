/// What every form says the same way, on the Mac and the phone alike (an agent's, a skill's, a connector's, an OAuth app's, an
/// enrolment's): leaving it with changes not saved, and Cancel.
public enum FormWords {
    public static let leave = "Leave without saving?", leaveSaid = "What you changed here is not saved."
    public static let discard = "Discard", keepEditing = "Keep editing", cancel = "Cancel"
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
