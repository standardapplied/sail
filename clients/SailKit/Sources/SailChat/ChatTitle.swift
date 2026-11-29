extension ChatModel {
    static let titleRead = 1024

    /// The server's title (`ChatListing.title`), of the first ``titleRead`` code points as it
    /// reads them (`TITLE_READ`): the first line with a letter, number, punctuation or symbol,
    /// each run of control characters, separators and bidi embeddings, overrides and isolates one
    /// space, cut on the last whole word within 80 code points, or the last whole grapheme when
    /// one word is longer.
    static func title(_ said: String) -> String? {
        let read = String(String.UnicodeScalarView(said.unicodeScalars.prefix(titleRead)))
        guard let line = read.split(whereSeparator: \.isNewline).lazy.map(folded).first(where: { $0.unicodeScalars.contains(where: worded) }) else { return nil }
        let scalars = Array(line.unicodeScalars), most = 80
        guard scalars.count > most else { return line }
        if let space = scalars[...most].lastIndex(of: " ") { return String(String.UnicodeScalarView(scalars[..<space])) }
        var whole = 0
        for grapheme in line {
            guard whole + grapheme.unicodeScalars.count <= most else { break }
            whole += grapheme.unicodeScalars.count
        }
        return String(String.UnicodeScalarView(scalars[..<(whole > 0 ? whole : most)]))
    }

    private static func folded(_ line: Substring) -> String {
        var out = String.UnicodeScalarView(), blank = false
        for scalar in line.unicodeScalars {
            if blanks(scalar) {
                blank = true
            } else {
                if blank, !out.isEmpty { out.append(" ") }
                out.append(scalar)
                blank = false
            }
        }
        return String(out)
    }

    private static func blanks(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .spaceSeparator, .lineSeparator, .paragraphSeparator: true
        default: (0x202A ... 0x202E).contains(scalar.value) || (0x2066 ... 0x2069).contains(scalar.value)
        }
    }

    private static func worded(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber,
             .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: true
        default: false
        }
    }
}
