import Foundation
import SailAPI

/// The words of a channel's template where it is built and edited: its card's actions and banners, its edit session and its sheets,
/// each once.
package enum TemplateWords {
    /// What a file dropped or pasted on a template's terminal says: nothing is uploaded there.
    package static let noDrops = "Files can’t be dropped on a template’s terminal."

    package static let build = "Build", buildAgain = "Build again", edit = "Edit", continueEditing = "Continue editing", takeOver = "Take over"
    package static let building = "Building", opening = "Opening", takingOver = "Taking over"
    package static let didNotStart = "The template did not start"

    // MARK: The card

    package static let openingForYou = "Opening the template for you to edit."
    package static let leftAlone = "It stopped after 2 hours with no terminal open.", notRunning = "It is not running."
    package static let yoursKept = "Your changes are kept."
    package static let savingYours = "Saving your changes.", discardingYours = "Discarding your changes."
    package static let keptAndOpen = "Your changes are kept and the edit stays open."
    package static let onlyAdmins = "Only an admin who is a member of this channel builds and edits its template."

    /// Whose changes a stopped edit keeps, to anyone but its editor.
    package static func othersKept(_ name: String) -> String {
        "\(name)’s changes are kept until they are saved or discarded."
    }

    package static func untilSaved(_ version: String?) -> String? {
        version.map { "New threads start from \($0) until the save ends." }
    }

    package static func staysAt(_ version: String?) -> String? {
        version.map { "The template stays at \($0)." }
    }

    package static func takingOverFrom(_ name: String?) -> String {
        name.map { "Taking over the edit from \($0)." } ?? "Taking over the edit."
    }

    /// The reader, where an edit is taken over from them.
    package static let you = "you"

    /// What someone else's edit is doing, where a verb is under way on it: a take-over says whom it takes from, `you` the reader.
    package static func other(_ name: String, _ phase: EditPhase, from: String?) -> String? {
        switch phase {
        case .opening: "\(name) is opening the template to edit it."
        case .saving: "\(name) is saving the template’s changes."
        case .discarding: "\(name) is discarding the template’s changes."
        case .takingOver: from.map { "\(name) is taking over the edit from \($0)." } ?? "\(name) is taking over the edit."
        case .open, .stopped: nil
        }
    }

    /// A verb of an edit that did not succeed, where the server gives its reader no reason: `name` asked it, `you` or another.
    package static func failed(_ verb: TemplateVerb?, by name: String, you: Bool) -> String {
        switch (verb, you) {
        case (.edit?, true): "The template could not be opened for editing."
        case (.edit?, false): "\(name) could not open the template for editing."
        case (.save?, true): "The template could not be saved."
        case (.save?, false): "\(name) could not save the template."
        case (.discard?, true): "Your changes could not be discarded."
        case (.discard?, false): "\(name) could not discard the template’s changes."
        case (.takeOver?, true): "The edit could not be taken over."
        case (.takeOver?, false): "\(name) could not take over the edit."
        case (nil, true): "What you asked of the template did not finish."
        case (nil, false): "What \(name) asked of the template did not finish."
        }
    }

    package static func savedAs(_ version: String?) -> String {
        version.map { "Your changes are saved as \($0)." } ?? "Your changes are saved."
    }

    package static let discarded = "Your changes are discarded."

    // MARK: The edit session

    package static let template = "Template", save = "Save", discard = "Discard", start = "Start", showEnvironment = "Show Environment"
    package static let saving = "Saving", discarding = "Discarding"
    package static let stoppedLeftAlone = "The template stopped after 2 hours with no terminal open.", stopped = "The template is not running."
    package static let startToGoOn = "Your changes are kept. Start it to go on editing.", startKept = "The changes in it are kept. Start it to go on editing."
    package static let openingTitle = "Opening the template"
    package static let running = "The template is running", openTerminal = "Open terminal"
    package static let terminalEndsWith = "Its terminal ended with it; it opens again if the edit stays open."
    package static let noLongerYours = "You can no longer edit this template"
    package static let endedElsewhere = "This edit has ended"
    package static let connecting = "Connecting to the template", cantOpen = "Sail can’t open the template’s terminal"
    /// What the template's terminal connects to, as its loader types it.
    package static let theTemplate = "the template"
    package static let anotherSignedIn = "Someone else signed in while it was asked."
    package static let readingAgain = "Sail is reading this channel’s Environment again before it asks for the template’s terminal."

    package static func since(_ clock: String, stopped: Bool = false) -> String {
        "Editing since \(clock)" + (stopped ? " · stopped" : "")
    }

    package static func tookOver(_ name: String) -> String {
        "\(name) took over this edit"
    }

    package static func theirsNow(_ name: String, since clock: String) -> String {
        "\(name) is editing the template since \(clock). What you changed stays in it, for \(name) to save or discard."
    }

    /// What became of an edit that ended while its session stood, by no verb of this person's: saved from elsewhere as a new
    /// version, or discarded.
    package static func ended(was: String?, now: String?) -> String {
        guard let now, now != was else { return "It was discarded from elsewhere." + (was.map { " The template stays at \($0)." } ?? "") }
        return "It was saved from elsewhere as \(now)."
    }

    // MARK: The sheets

    package static let saveTitle = "Save template", note = "Note", notePlaceholder = "What changed"
    package static let noteRule = "1 to 200 characters, with at least one letter or digit."
    package static let discardTitle = "Discard your changes?", discardChanges = "Discard changes"
    package static let takeOverTitle = "Take over the template?"

    package static func saves(keeping version: String?) -> String {
        "Saves your changes as a new version. New threads start from it; threads that have a sandbox keep " + (version ?? "the version they started from") + "."
    }

    /// What a note breaks of the server's rule, as it is typed; nil while it is empty, which only keeps Save off, or kept.
    package static func said(_ problem: TemplateNote.Problem?) -> String? {
        switch problem {
        case .tooLong?: "A note is at most \(TemplateNote.longest) characters."
        case .noLetterOrDigit?: "A note needs at least one letter or digit."
        case .control?: "A note holds no control characters."
        case .empty?, nil: nil
        }
    }

    package static func discards(since clock: String, version: String?) -> String {
        "Everything done in the template since \(clock) is thrown away: what was installed, the files changed and the settings."
            + (version.map { " The template stays at \($0)." } ?? "")
    }

    package static func takesOver(_ name: String, since clock: String) -> String {
        "\(name) is editing it since \(clock). Taking over ends their session; what they changed stays in the template, for you to save or discard."
    }

    /// A refused or unanswered ask as it is said: the server's sentence, then what to do where it says.
    package static func refusal(_ error: SailError) -> [String] {
        guard case let .refused(refusal) = error else { return [error.description] }
        let message = refusal.fieldErrors.first { $0.field == "note" }?.message ?? refusal.message
        return [message, Said.fix(refusal.remedy, otherwise: refusal.action)].compactMap(\.self)
    }
}
