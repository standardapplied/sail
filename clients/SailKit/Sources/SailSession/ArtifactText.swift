import Foundation

/// An artifact's words as a text view draws them: at most ``shown`` bytes of the file, decoded as UTF-8 (what is not mended as
/// such), in rows of at most ``row`` characters, a long line split into as many rows as it needs, so no row is laid out longer than a
/// screenful of words. Made off the main actor; a view draws the rows lazily.
public enum ArtifactText {
    /// The most bytes drawn: the rest is for Share.
    public static let shown = 256 * 1024
    /// The most bytes of UTF-8 in one row, and in one character of it: a character is unbounded (a letter and any number of marks
    /// over it), so one past ``character`` is cut there and marked with "…", and a row never lays out more than ``row`` bytes.
    public static let row = 4096, character = 64

    public struct Rows: Equatable, Sendable {
        public let rows: [String]
        /// The file holds more than was drawn.
        public let cut: Bool
    }

    /// The rows of the words in `file`.
    public static func rows(of file: URL) -> Rows {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Rows(rows: [], cut: false) }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: shown + 1)) ?? Data()
        return rows(of: data.prefix(shown), cut: data.count > shown)
    }

    static func rows(of data: Data, cut: Bool) -> Rows {
        var rows: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var current = "", bytes = 0
            for character in line {
                let drawn = bounded(character)
                let size = drawn.utf8.count
                if bytes + size > row {
                    rows.append(current)
                    (current, bytes) = ("", 0)
                }
                current += drawn
                bytes += size
            }
            rows.append(current)
        }
        return Rows(rows: rows, cut: cut)
    }

    /// `character` as a row draws it: whole up to ``character`` bytes, else its first scalars within that and "…".
    static func bounded(_ character: Character) -> String {
        guard character.utf8.count > Self.character else { return String(character) }
        var kept = String.UnicodeScalarView()
        for scalar in character.unicodeScalars {
            guard String(kept).utf8.count + String(scalar).utf8.count <= Self.character - 3 else { break }
            kept.append(scalar)
        }
        return String(kept) + "…"
    }
}
