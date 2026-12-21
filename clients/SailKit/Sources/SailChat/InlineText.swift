import Foundation

/// What the agent says inside a paragraph, read from its inline Markdown: runs of words, each
/// strong, stressed, struck, code or a link. A link is one only to `http`, `https` or `mailto`; an
/// image is its link, never fetched; nothing is read as HTML. A mention's token (``MentionTokens``) is a run of its own, `@` and
/// the member's name, where the reader names that member; in code it stays as typed.
public enum InlineText {
    public struct Run: Equatable, Sendable {
        public let text: String
        public var strong = false, emphasis = false, struck = false, code = false
        public var link: URL?
        /// Its words name a member: `@` and their name.
        public var mention = false

        public init(text: String, strong: Bool = false, emphasis: Bool = false, struck: Bool = false, code: Bool = false, link: URL? = nil, mention: Bool = false) {
            self.text = text
            self.strong = strong
            self.emphasis = emphasis
            self.struck = struck
            self.code = code
            self.link = link
            self.mention = mention
        }
    }

    /// A link the conversation opens: `http`, `https` or `mailto` alone.
    public static func opens(_ url: URL) -> URL? {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? url : nil
    }

    #if canImport(Darwin)
    /// `markdown`'s runs in order, its white space kept; words Markdown cannot read are one
    /// plain run. Read by Foundation's own parser, which only Apple's platforms have. Each token whose id `name` names a member
    /// is a run that mentions them, in the style of the words around it; none where `name` is nil.
    public static func runs(_ markdown: String, name: ((String) -> String?)? = nil) -> [Run] {
        guard let name, markdown.contains("<@"), !markdown.unicodeScalars.contains(where: marks.contains) else { return read(markdown) }
        // The parser reads Markdown and knows no token, and once it has read the text an escaped `<@` and a token are the same
        // words: so each token stands as a mark of private-use characters while it reads, and is named after.
        var names: [String] = [], tokens: [String] = [], marked = ""
        for part in MentionTokens.parts(markdown, name: name) {
            switch part {
            case let .words(words): marked += words
            case let .mention(id, named):
                marked += "\(opening)\(names.count)\(closing)"
                names.append(named)
                tokens.append(MentionTokens.token(id))
            }
        }
        guard !names.isEmpty else { return read(markdown) }
        return read(marked).flatMap { run -> [Run] in
            var pieces: [Run] = [], words = ""
            func piece(_ text: String, mention: Bool) {
                guard !text.isEmpty else { return }
                var piece = Run(text: text, strong: run.strong, emphasis: run.emphasis, struck: run.struck, code: run.code, link: run.link)
                piece.mention = mention
                pieces.append(piece)
            }
            var rest = run.text[...]
            while let open = rest.firstIndex(of: opening) {
                let after = rest[rest.index(after: open)...]
                guard let close = after.firstIndex(of: closing), let index = Int(after[..<close]), names.indices.contains(index) else { break }
                words += rest[..<open]
                if run.code {
                    words += tokens[index]
                } else {
                    piece(words, mention: false)
                    words = ""
                    piece(MentionTokens.shown(names[index]), mention: true)
                }
                rest = after[after.index(after: close)...]
            }
            piece(words + rest, mention: false)
            return pieces
        }
    }

    /// What stands for a token while Markdown is read: its number between two private-use characters, which no text holds.
    private static let opening: Character = "\u{E000}", closing: Character = "\u{E001}"
    private static let marks: Set<Unicode.Scalar> = ["\u{E000}", "\u{E001}"]

    private static func read(_ markdown: String) -> [Run] {
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return [Run(text: markdown)] }
        return parsed.runs.map { run in
            let intent = run.inlinePresentationIntent ?? []
            return Run(
                text: String(parsed[run.range].characters), strong: intent.contains(.stronglyEmphasized), emphasis: intent.contains(.emphasized),
                struck: intent.contains(.strikethrough), code: intent.contains(.code), link: (run.link ?? run.imageURL).flatMap(opens)
            )
        }
    }
    #endif
}
