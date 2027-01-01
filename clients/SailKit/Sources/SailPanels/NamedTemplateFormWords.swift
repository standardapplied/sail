import SailAPI

/// The words of a template's form, of its acts that are asked twice and of the way to its page, beside the rest of
/// ``NamedTemplateWords``.
public extension NamedTemplateWords {
    static let openTemplate = "Open template"
    static let unreadTemplate = FoundationWords.unread("template")
    /// A template as its terminal names where it is.
    static let theTemplate = "the template"
    static let opening = "Opening"

    static let namePrompt = "Backend Services", slugPrompt = "backend"
    static let repository = "Repository", repositoryPrompt = "github.com/acme/app", folder = "Folder"
    static let addRepository = "Add repository", removeRepository = "Remove repository"
    static let size = "Size", cores = "Cores", memory = "Memory (GB)", disk = "Disk (GB)"

    static let whatChanged = "What changed", saveSaid = "Saves the edit as a new version."
    static let discardAsk = "Discard the changes?", discardSaid = "The template stays as it was last saved."
    static let deleteAsk = "Delete this template?", deleteSaid = "It cannot be brought back."

    /// Where a group of a build stands; nil for one still to come.
    static func built(_ mark: TemplateBuild.Mark) -> String? {
        switch mark {
        case .done: "Done"
        case .running: "Running"
        case .failed: "Failed"
        case .coming: nil
        }
    }
}
