import Foundation

/// An artifact's words as a text view draws them: at most ``shown`` bytes of the file, decoded as UTF-8 (what is not mended as
/// such), in rows of at most ``row`` characters, a long line split into as many rows as it needs, so no row is laid out longer than a
/// screenful of words. Made off the main actor; a view draws the rows lazily.
public enum ArtifactText {
    /// The most bytes drawn: the rest is for Share.
    public static let shown = 256 * 1024
    /// The most characters in one row.
    public static let row = 1000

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
        for plain in String(decoding: data, as: UTF8.self).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard plain.count > row else {
                rows.append(String(plain))
                continue
            }
            var rest = plain[...]
            while !rest.isEmpty {
                rows.append(String(rest.prefix(row)))
                rest = rest.dropFirst(row)
            }
        }
        return Rows(rows: rows, cut: cut)
    }
}
