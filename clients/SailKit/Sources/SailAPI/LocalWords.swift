#if LOCAL_HOST
import Foundation

/// What a person reads of This Mac and its workspaces: the panel's group and rows, a workspace's
/// page, its tabs, and the question that removes one.
public enum LocalWords {
    /// What the group is headed by when this Mac says no name.
    public static let thisMac = Device.mac.thisAtStart
    public static let home = "Home"
    /// Where Home's page says it is, its folder whole in the lede's tooltip and in Copy Path.
    public static let homeFolder = "Your home folder"
    /// The head's + and its File menu item.
    public static let addWorkspace = "Add Workspace"
    /// The folder chooser's button.
    public static let add = "Add"
    public static let newShell = "New Shell"
    public static let shell = "Shell"
    /// The page's list head, before its count.
    public static let shells = "Shells"
    public static let noShells = "No shells open"
    public static let running = "Running"
    /// A gone workspace's row.
    public static let notFound = "Not found"
    /// A gone workspace's page, and its two actions.
    public static let folderNotFound = "Folder not found"
    public static let chooseFolder = "Choose Folder"
    public static let remove = "Remove"
    /// The page's ⋯ and the row's right-click menu.
    public static let showInFinder = "Show in Finder"
    public static let copyPath = "Copy Path"
    public static let removeFromSail = "Remove from Sail"
    /// What Files offers when this Mac's privacy keeps Sail out of a folder.
    public static let openSettings = "Open Settings"

    /// This Mac as its person knows it: `computer`, its name in System Settings › General › About,
    /// else `host` without its ".local", else This Mac.
    public static func macName(computer: String?, host: String?) -> String {
        let computer = computer?.trimmingCharacters(in: .whitespaces) ?? ""
        guard computer.isEmpty else { return computer }
        let host = host?.trimmingCharacters(in: .whitespaces) ?? ""
        let short = host.hasSuffix(".local") ? String(host.dropLast(".local".count)) : host
        return short.isEmpty ? thisMac : short
    }

    /// The question Remove from Sail asks of `workspace` with `shells` open in it, and its line.
    public static func removeQuestion(_ workspace: String, shells: Int) -> (title: String, detail: String) {
        let ending = switch shells {
        case 0: ""
        case 1: "Its shell ends. "
        default: "Its \(shells) shells end. "
        }
        return ("Remove \(workspace)?", ending + "The folder stays.")
    }

    /// A shell's state on its page: Running, else how it ended (``Said/ended(_:how:locale:timeZone:)``).
    public static func state(ended: String?) -> String {
        guard let ended, !ended.isEmpty else { return running }
        return ended
    }

    /// A shell's row on `workspace`'s page: its tab's title with the workspace said as Shell ("sail
    /// 2" is "Shell 2"); a title of the person's own as it is.
    public static func row(_ title: String, in workspace: String) -> String {
        if title == workspace { return shell }
        let numbered = workspace + " "
        guard title.hasPrefix(numbered), Int(title.dropFirst(numbered.count)) != nil else { return title }
        return shell + " " + title.dropFirst(numbered.count)
    }

    /// Where `workspace`'s page says its folder is: Home's in words, any other's as shown.
    public static func place(_ workspace: LocalWorkspace) -> String {
        workspace.isHome ? homeFolder : workspace.shownPath
    }

    /// A local tab's bar: its workspace and that workspace's folder ("sail · ~/workspace/sail").
    public static func bar(_ workspace: LocalWorkspace) -> String {
        "\(workspace.name) · \(workspace.shownPath)"
    }

    /// What Files and the page say of a folder this Mac's privacy, or the folder's own permissions,
    /// keep Sail out of, `name` the folder macOS asks about: the same words for both, and Open
    /// Settings beside them only for this Mac's privacy.
    public static func mayNotRead(_ name: String) -> String {
        "Sail may not read \(name)."
    }

    /// Why `/`, the start-up disk itself, is not added: `name` the disk as Finder names it.
    public static func wholeDisk(_ name: String) -> String {
        "\(name) is a whole disk. Add a folder on it."
    }

    /// What Files says when this Mac, or the permissions of what is there, keep Sail from making,
    /// saving, renaming, moving or deleting in `name`, the folder macOS asks about: the same words
    /// for both, as ``mayNotRead(_:)``'s.
    public static func mayNotChange(_ name: String) -> String {
        "Sail may not change \(name)."
    }

    /// What Files says when asked what git says changed in a local workspace.
    public static let noChanges = "Sail does not show git's changes on \(Device.mac.this)."
}
#endif
