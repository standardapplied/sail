import Foundation

/// Where a search's words stand in what it found, for a row to mark them: the server's snippets are plain text (WIRE.md 4x), so the
/// client finds the matches itself, as the server matched them. The server splits a query into words of letters, digits and `_`
/// (at most 12), and a word of the text matches where it starts with one of them, case and diacritics aside (`unicode61
/// remove_diacritics 2`, each word a prefix). So here: each word of the text that starts with a word of the query has that start
/// marked, compared character by character with case and diacritics folded. Nothing is built from the query but those words: no
/// pattern, so no query can make one.
public enum SearchMarks {
    /// The most words of a query the server reads.
    public static let mostWords = 12

    /// The words of `query`, folded, as the server reads them; none under two characters in all, where the server matches nothing.
    public static func words(of query: String) -> [String] {
        let words = Array(split(query).prefix(mostWords)).map { fold(String(query[$0])) }
        return words.reduce(0) { $0 + $1.count } < 2 ? [] : words.filter { !$0.isEmpty }
    }

    /// The ranges of `text` that match a word of `query`: the start of each word of the text that a word of the query begins.
    public static func ranges(in text: String, query: String) -> [Range<String.Index>] {
        let wanted = words(of: query)
        guard !wanted.isEmpty else { return [] }
        return split(text).compactMap { word in marked(text[word], by: wanted) }
    }

    /// The longest start of `word` that one of `wanted` is, folded, where any is.
    private static func marked(_ word: Substring, by wanted: [String]) -> Range<String.Index>? {
        var folded = ""
        var best: String.Index?
        var index = word.startIndex
        while index < word.endIndex {
            folded += fold(String(word[index]))
            index = word.index(after: index)
            // What is read so far is a word of the query; read on while a longer one may still be.
            if wanted.contains(folded) { best = index }
            if !wanted.contains(where: { $0.hasPrefix(folded) }) { break }
        }
        return best.map { word.startIndex ..< $0 }
    }

    /// The words of `text`, as runs of letters, digits and `_`.
    private static func split(_ text: String) -> [Range<String.Index>] {
        var runs: [Range<String.Index>] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let inWord = isWordCharacter(text[index])
            if inWord, start == nil { start = index }
            if !inWord, let begun = start {
                runs.append(begun ..< index)
                start = nil
            }
            index = text.index(after: index)
        }
        if let begun = start { runs.append(begun ..< text.endIndex) }
        return runs
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character == "_" || character.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil }
    }

    /// `text` with case and diacritics folded, as the server compares words.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
