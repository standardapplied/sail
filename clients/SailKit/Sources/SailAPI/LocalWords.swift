import Foundation

/// What a person reads of this Mac: its name, its home folder as a terminal's title and as where it is, and the way to its
/// privacy settings.
public enum LocalWords {
    /// What this Mac is called when it says no name.
    public static let thisMac = Device.mac.thisAtStart
    /// A terminal opened in the home folder, by its title; and where it is, in words.
    public static let home = "Home", homeFolder = "Your home folder"
    /// What a files panel offers when this Mac's privacy keeps Sail out of a folder.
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
}
