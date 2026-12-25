import Foundation

/// Where a search's words stand in what it found, for a row to mark them: the server's snippets are plain text (WIRE.md 4x), so the
/// client finds the matches itself, as the server matched them. Nothing is built from the query but its words: no pattern, so no
/// query can make one.
///
/// Threads and messages are matched by the server's full-text index (FTS5 `unicode61 remove_diacritics 2`, each word a prefix): its
/// tokenizer takes letters, digits, private-use characters (and the marks that dress a letter) as a word's and everything else,
/// `_` among it, as what parts words, so "northwind" finds "deploy_northwind". Here the same: the text and the query are parted
/// alike, at most 12 words of the query are read, and each word of the text that starts with one of them has that start marked,
/// case and diacritics folded, character by character (``ranges(in:query:)``).
///
/// People are matched by the server as the query anywhere in their handle or name, case aside (`LIKE '%q%'`), so their marks are
/// each place the whole query stands (``substrings(in:query:)``).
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

    /// The ranges of `text` where the whole of `query`, trimmed, stands, case aside, none overlapping: a person's handle or name.
    public static func substrings(in text: String, query: String) -> [Range<String.Index>] {
        let wanted = String(query.trimmingCharacters(in: .whitespacesAndNewlines)).folding(options: .caseInsensitive, locale: nil)
        guard wanted.count >= 2 else { return [] }
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        while start < text.endIndex {
            var folded = ""
            var end = start
            while end < text.endIndex, folded.count < wanted.count, wanted.hasPrefix(folded) {
                folded += String(text[end]).folding(options: .caseInsensitive, locale: nil)
                end = text.index(after: end)
            }
            if folded == wanted {
                found.append(start ..< end)
                start = end
            } else {
                start = text.index(after: start)
            }
        }
        return found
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

    /// The words of `text`, as the index's tokenizer parts them.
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

    /// A word's character to the index: its first scalar a letter, a digit or private use (`unicode61`'s `L* N* Co`), or a mark,
    /// which dresses the letter before it and which `remove_diacritics` folds away.
    private static func isWordCharacter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber, .privateUse,
             .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        default:
            return false
        }
    }

    /// `text` with case and diacritics folded, as the server compares words.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
