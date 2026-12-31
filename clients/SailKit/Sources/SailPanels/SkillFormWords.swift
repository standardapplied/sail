import Foundation
import SailAPI
import SailChat

/// The words of a skill's form and history, each once; the Mac says them alike.
public enum SkillFormWords {
    public static let newSkill = "New skill", companySkill = "Company skill", yourSkill = "Your skill"
    public static let name = "Name", slug = "Slug", whenToUse = "Says when to use it", everyChannel = "Every channel"
    public static let everyChannelOff = "Off: only channels it is attached to", everyChannelOn = "On: every channel takes it"
    public static let attach = "Attach to a channel", theSkill = "The skill"
    public static let edit = "Edit", write = "Write what it says", namePrompt = "Renewal playbook", whenPrompt = "When a customer is within 60 days of renewal"
    public static let history = "History", deleteSkill = "Delete skill", delete = "Delete", more = "More"
    public static let nameNeeded = "Give it a name.", slugNeeded = "Its name needs a letter or a digit to make a slug from."
    public static let textNeeded = "Write what it says."
    public static let replace = "Replace", replaceNote = "Your changes are saved over theirs.", useTheirs = "Use theirs"
    public static let useTheirsNote = "Your changes to this skill go."
    public static let seeTheirs = "See theirs", theirVersion = "Their version"
    public static let rollBack = "Roll back to this version", rollingBack = "Rolling back", rolledBack = "Rolled back"
    public static let attaching = "Attaching", deleting = "Deleting"
    public static let chooseChannel = "Attach to a channel", noChannels = "You are in no channel yet."
    public static let readingHistory = "Reading the history", historyUnread = "Sail can’t read this skill’s history."
    public static let you = "You"
    public static let changedElsewhere = "You changed this skill on another device."
    public static let deletedElsewhere = "Someone deleted this skill. Copy what you need: it can’t be saved."
    public static let alreadyAttachedPrefix = "Already attached to # "
    public static let cannotUndo = "Couldn’t undo: another change to this skill is on its way."
    public static let deleteFailed = "Couldn’t delete it."
    public static let textAlone = "Its text as it was then."
    public static let deleted = "Deleted"
    public static let between = " · "
    public static let current = "Current"
    public static let createSkill = "Create skill", creating = "Creating", save = "Save", saving = "Saving"
    public static let whose = "Whose", forCompany = "The company’s agents may be given it.", forYou = "Only your agents use it."
    public static let attachedTo = "Attached to", detach = "Detach", detaching = "Detaching"
    public static let preview = "Preview", raw = "Raw"

    /// A new skill's slug, under its name: "Slug: release-checklist".
    public static func slugSaid(_ slug: String) -> String {
        "Slug: " + slug
    }

    /// The form that changes a skill, as a place is named: "Edit Release Checklist".
    public static func editing(_ name: String) -> String {
        edit + " " + name
    }

    /// The bar's line under a skill's name: "Company skill · version 4"; a new one's "Company skill".
    public static func kind(_ scope: SkillScope, version: Int?) -> String {
        let kind = scope == .company ? companySkill : yourSkill
        return version.map { kind + between + "version \($0)" } ?? kind
    }

    /// "Ada Lovelace changed this skill."; "Someone changed this skill." where the server names no one; the person's own write
    /// (`mine`), as made on another device.
    public static func changed(by who: String?, mine: Bool = false) -> String {
        if mine { return changedElsewhere }
        return (who.flatMap { $0.isEmpty ? nil : $0 } ?? "Someone") + " changed this skill."
    }

    /// The check's ask past a notice: "Replace Ada Lovelace’s change?"; "Replace their change?" where no one is named.
    public static func replaceAsk(_ who: String?) -> String {
        who.flatMap { $0.isEmpty ? nil : "Replace \($0)’s change?" } ?? "Replace their change?"
    }

    /// What a save made, said once: "Made." for a new skill, "Saved as version 5." where its Markdown changed; nothing where the save
    /// changed no Markdown (the server makes no version then, WIRE.md 4zzd AE4).
    static func saved(made: Bool, version: Int?, before: Int?) -> String? {
        if made { return "Made." }
        guard let version, let before, version > before else { return nil }
        return "Saved as version \(version)."
    }

    /// The server's words for a refusal, with what to do where it says: "Only an admin may manage people. Ask an admin to do it."; for
    /// one someone else's write got ahead of, who, or that it was the person's own (`me`).
    public static func refusal(_ error: SailError, to me: Myself = Myself()) -> String {
        if let moved = error.moved { return changed(by: moved.updatedByName, mine: me.wrote(moved.updatedBy)) }
        return ChatWords.refusal(error) ?? error.description
    }

    /// The Markdown past its limit: "32,400 characters: the most is 32,000."
    static func tooLong(_ length: Int) -> String {
        "\(length.formatted()) characters: the most is \(SkillForm.contentLimit.formatted())."
    }

    /// How much of the limit the Markdown uses, before it is hit: "29,100 of 32,000 characters".
    static func length(_ length: Int, of limit: Int) -> String {
        "\(length.formatted()) of \(limit.formatted()) characters"
    }

    /// A version's row: "Version 3".
    public static func version(_ number: Int) -> String {
        "Version \(number)"
    }

    /// Roll back asked: "Roll back to version 2?"
    public static func rollBackAsk(_ number: Int) -> String {
        "Roll back to version \(number)?"
    }

    /// What a roll back does: "Its name, line and text become version 5."; "… become the newest version." where the current is not
    /// known.
    public static func rollBackNote(current: Int?) -> String {
        let becomes = current.map { "version \($0 + 1)" } ?? "the newest version"
        return "Its name, line and text become \(becomes)."
    }

    /// Delete asked: "Delete Release Checklist?"
    public static func deleteAsk(_ name: String) -> String {
        "Delete \(name)?"
    }

    /// Which channels lose a skill deleted: every one where every channel takes it; else the ones it is attached to (the wire does not
    /// list them for a skill); a person's own, only them.
    public static func deleteNote(_ scope: SkillScope, everyChannel: Bool) -> String {
        switch scope {
        case .personal: "Your agents stop using it. This can’t be undone."
        case .company: everyChannel ? "Every channel loses it. This can’t be undone." : "Every channel it is attached to loses it. This can’t be undone."
        }
    }

    /// A channel attached, said by a toast with Undo: "Attached to # deals".
    public static func attached(_ channel: String) -> String {
        "Attached to # \(channel)"
    }
}
