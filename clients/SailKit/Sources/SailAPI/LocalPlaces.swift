import Foundation

/// Where on this Mac a folder is, as a person reads it and as macOS guards it: a path under the home said `~/…`, and the folders
/// macOS asks the person about before an app looks inside.
public enum LocalPlaces {
    /// The home's folders macOS asks about by name, besides its Library.
    static let guarded = ["Desktop", "Documents", "Downloads"]

    /// `path` under `home` from it as `~/…`, else whole, the home itself too: a `~` alone is no place a person reads at a glance.
    /// The one way a folder is written, wherever a terminal's folder or a tree's root is said.
    public static func shown(_ path: String, home: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// The folders of `home` macOS asks the person about before an app looks inside them, the Desktop, Documents, Downloads and
    /// Library (iCloud Drive, other apps' data), by name alone: where a link among them leads is never looked up, as that lookup is
    /// on the disk it leads to, so a Documents that is a link guards nothing.
    package static func guardedFolders(home: String) -> [String] {
        (guarded + ["Library"]).map { home + "/" + $0 }
    }

    /// The folder macOS asks the person about when Sail may not read `path`: the guarded folder of the home holding it
    /// ("Documents"), else its own, as Finder names it.
    public static func asked(about path: String, home: String) -> String {
        let first = path.hasPrefix(home + "/") ? path.dropFirst(home.count + 1).split(separator: "/").first.map(String.init) : nil
        return first.flatMap { guarded.contains($0) ? $0 : nil } ?? FileManager.default.displayName(atPath: path)
    }
}
