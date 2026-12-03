import Foundation

/// What the agent says inside a paragraph, read from its inline Markdown: runs of words, each
/// strong, stressed, struck, code or a link. A link is one only to `http`, `https` or `mailto`; an
/// image is its link, never fetched; nothing is read as HTML.
public enum InlineText {
    public struct Run: Equatable, Sendable {
        public let text: String
        public var strong = false, emphasis = false, struck = false, code = false
        public var link: URL?

        public init(text: String, strong: Bool = false, emphasis: Bool = false, struck: Bool = false, code: Bool = false, link: URL? = nil) {
            self.text = text
            self.strong = strong
            self.emphasis = emphasis
            self.struck = struck
            self.code = code
            self.link = link
        }
    }

    /// A link the conversation opens: `http`, `https` or `mailto` alone.
    public static func opens(_ url: URL) -> URL? {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? url : nil
    }

    #if canImport(Darwin)
    /// `markdown`'s runs in order, its white space kept; words Markdown cannot read are one
    /// plain run. Read by Foundation's own parser, which only Apple's platforms have.
    public static func runs(_ markdown: String) -> [Run] {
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
