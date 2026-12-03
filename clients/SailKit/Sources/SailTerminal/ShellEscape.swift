/// A path as a shell reads it back, every special character backslash-escaped: Ghostty's
/// `Shell.escape`, so a dropped file pastes here as it does there.
public enum ShellEscape {
    private static let special = Set("\\ ()[]{}<>\"'`!#$&;|*?\t")

    public static func escape(_ path: String) -> String {
        var escaped = ""
        for character in path {
            if special.contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }
}

/// The name an item dropped or pasted into a terminal is stored under: every byte outside
/// `[A-Za-z0-9._-]` becomes `-`, at most ``longest`` bytes, a longer one cut before its extension
/// so a program still tells an image by its `.png`, and `file` when nothing, `.` or `..` is left, so
/// the path typed at the prompt reads the same to a shell and to an agent.
public enum UploadName {
    public static let longest = 96
    /// The longest extension, its dot counted, that a cut keeps.
    static let longestExtension = 16

    public static func reduce(_ name: String) -> String {
        let safe = name.utf8.map { byte -> UInt8 in
            switch byte {
            case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"),
                 UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
                byte
            default:
                UInt8(ascii: "-")
            }
        }
        let reduced = String(decoding: cut(safe), as: UTF8.self)
        return reduced.isEmpty || reduced == "." || reduced == ".." ? "file" : reduced
    }

    private static func cut(_ name: [UInt8]) -> [UInt8] {
        guard name.count > longest else { return name }
        guard let dot = name.lastIndex(of: UInt8(ascii: ".")), dot > 0, name.count - dot <= longestExtension else { return Array(name.prefix(longest)) }
        return Array(name.prefix(longest - (name.count - dot)) + name[dot...])
    }
}
