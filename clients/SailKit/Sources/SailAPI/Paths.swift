/// Paths as words, never looked up on a disk: what a local workspace and a terminal's reported
/// folder both resolve.
package enum Paths {
    /// Absolute `path` as written, its `.` and `..` taken and no part empty: no link is resolved.
    package static func lexical(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }
}
