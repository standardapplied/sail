import SailAPI
import SailSession

/// The words of the company's templates, their list and each one's page, the same on the Mac and the phone, each once. Where a
/// template stands is said in words; what has no value is not said.
public enum NamedTemplateWords {
    public static let templates = "Templates", template = FoundationWords.template
    public static let newTemplate = "New template", create = "Create template", change = "Change", saveChanges = EnvironmentWords.saveChanges
    public static let delete = "Delete", makeDefault = "Make default", defaultTemplate = "Default"
    public static let build = "Build", buildAgain = "Build again", edit = "Edit", continueEditing = "Continue editing"
    public static let saveVersion = "Save", discard = "Discard", takeOver = "Take over", refresh = "Refresh", startOver = EnvironmentWords.startOver
    public static let name = "Name", description = "Description", slug = "Short name"
    public static let slugHelp = "Lowercase letters, digits and hyphens. It cannot be changed later."
    public static let empty = "No templates yet", emptySaid = "A template is what a sandbox is made from: its repositories and size."
    public static let reading = "Reading the templates", unread = FoundationWords.unread("templates")
    public static let gone = "This template is gone", goneSaid = "It was deleted, or you can no longer see it."

    public static let current = FoundationWords.current, building = FoundationWords.building, editing = FoundationWords.editing
    public static let notBuilt = "Not built", buildFailed = "Build failed", outOfDate = "Out of date"
    public static let missingSaid = "No sandbox is made from it until it is built."
    public static let starting = "Starting the template.", savingChanges = "Saving the changes.", discardingChanges = "Discarding the changes."
    public static let stopped = "The template stopped. Continuing starts it again."
    /// What a template no channel of the person's uses says while something is under way on it: nothing tells the app as it moves.
    public static let refreshToSee = "Refresh to see where it stands."
    /// A write with no answer.
    public static let unconfirmed = "Sail didn’t hear back, so this may or may not have happened."

    static let needsNote = "Say what changed."
    /// A change found made over by another's, where no form of it is left to show theirs.
    public static let changedSince = "The template changed since you read it."

    /// The channels that use a template: "Used by # app, # ops".
    public static func usedBy(_ channels: [String]) -> String {
        "Used by " + channels.map(FoundationWords.channel).joined(separator: ", ")
    }

    public static func newSandboxesStart(_ version: String) -> String {
        "New sandboxes start from \(version)."
    }

    public static func takingOver(from name: String) -> String {
        "Taking over from \(name)."
    }

    /// A verb of an edit that did not finish, before the server's reason where it gives one.
    public static func failed(_ verb: Open<TemplateVerb>) -> String {
        guard case let .known(verb) = verb else { return "What was asked of the template did not finish." }
        return switch verb {
        case .edit: "The template could not be opened for editing."
        case .save: "The changes could not be saved."
        case .discard: "The changes could not be discarded."
        case .takeOver: "The edit could not be taken over."
        }
    }

    /// The write on its way: "Building", "Deleting".
    public static func underWay(_ act: TemplateAct) -> String {
        switch act {
        case .create: "Creating"
        case .change: EnvironmentWords.saving
        case .makeDefault: "Making default"
        case .delete: "Deleting"
        case .ask(.build): "Asking for a build"
        case .ask(.edit): "Starting an edit"
        case .ask(.save): EnvironmentWords.saving
        case .ask(.discard): "Discarding"
        case .ask(.takeOver): "Taking over"
        }
    }

    /// Why the server would refuse a save's note, said before it is sent.
    public static func note(_ problem: TemplateNote.Problem) -> String {
        switch problem {
        case .empty: needsNote
        case .tooLong: "A note is at most \(TemplateNote.longest) characters."
        case .noLetterOrDigit: "A note needs at least one letter or digit."
        case .control: "A note holds no control characters."
        }
    }

    /// A write that did not take, as it is said: the server's sentence with what to do where it says, or that no answer came.
    static func refusal(_ outcome: NamedTemplateWrite.Outcome) -> FieldProblem? {
        switch outcome {
        case let .refused(error):
            guard case let .refused(refusal) = error else { return FieldProblem(error.description) }
            let remedy = refusal.fieldErrors.lazy.compactMap(\.remedy).first ?? Said.fix(refusal.remedy, otherwise: refusal.action)
            return FieldProblem(refusal.message, remedy: remedy)
        case .unconfirmed: return FieldProblem(unconfirmed)
        case .stale: return FieldProblem(changedSince)
        case .underWay, .taken: return nil
        }
    }
}

extension NamedTemplateWords {
    public static let repositories = "Repositories", repositoryAddress = "Repository address", addRepository = "Add repository"
    public static let removeRepository = "Remove repository", folder = "Folder in " + RepositoriesAndSize.folder
    public static let size = "Size", cores = "Cores", memory = "Memory (GB)", disk = "Disk (GB)"
    public static let readingTemplate = "Reading the template", unreadTemplate = FoundationWords.unread("template")
    public static let deleteSaid = "It cannot be brought back."
    public static let actions = "Template actions"

    public static func deleteAsk(_ name: String) -> String {
        "Delete \(name)?"
    }

    /// Where a group of a build's steps stands, in words.
    public static func mark(_ mark: TemplateBuild.Mark) -> String {
        switch mark {
        case .done: "Done"
        case .running: "Running"
        case .failed: "Failed"
        case .coming: "To come"
        }
    }
}
