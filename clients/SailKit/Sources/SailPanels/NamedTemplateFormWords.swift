import SailAPI

/// The words of a template's page and form, of its acts that are asked first and of the way to it, beside the rest of
/// ``NamedTemplateWords``.
public extension NamedTemplateWords {
    static let openTemplate = "Open template"
    /// A template as its terminal names where it is.
    static let theTemplate = "the template"
    static let opening = "Opening"

    static let namePrompt = "Backend Services", slugPrompt = "backend"
    static let repositoryPrompt = "github.com/acme/app", folderPrompt = "app"

    static let whatChanged = "What changed", saveSaid = "Saves the edit as a new version."
    static let discardAsk = "Discard the changes?", discardSaid = "The template stays as it was last saved."
    static let takeOverAsk = "Take over the template?"

    /// What Take over does, said before it: who edits, and since when.
    static func takesOver(_ name: String, since clock: String) -> String {
        "\(name) has been editing it since \(clock). Taking over ends their session; what they changed stays in the template, for you to save or discard."
    }

    /// The header of the terminal into a template's edit.
    static func terminalTitle(_ name: String) -> String {
        "\(name) · Editing"
    }

    /// What was refused once the page that asked had gone, naming the template.
    static func notDone(_ name: String, _ said: String) -> String {
        "\(name): \(said)"
    }

    /// Remove repository as VoiceOver hears it, naming which.
    static func removes(_ repository: String) -> String {
        removeRepository + " " + repository
    }
}
