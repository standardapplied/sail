import Foundation
import SailChat

/// A draft as a thread keeps it: Markdown, a mention written as its member's id (`<@id>`), as it is sent. Read back, the mentions
/// stand as mentions again, each named as its member is now, so a draft kept before a rename shows the new name.
enum ComposerDraft {
    private static let opening: Character = "\u{E000}", closing: Character = "\u{E001}"

    /// `markdown` as what a person composed.
    static func composed(_ markdown: String, name: (String) -> String?) -> ComposedText {
        guard markdown.contains("<@"), !markdown.unicodeScalars.contains(where: { $0 == "\u{E000}" || $0 == "\u{E001}" }) else {
            return ComposedText(markdown: markdown)
        }
        // The Markdown reader knows no token, so each mention stands as a mark of private-use characters while it reads.
        var members: [(id: String, name: String)] = [], marked = ""
        for part in MentionTokens.parts(markdown, name: name) {
            switch part {
            case let .words(words): marked += words
            case let .mention(id, named):
                marked += "\(opening)\(members.count)\(closing)"
                members.append((id, named))
            }
        }
        var text = ComposedText(markdown: marked)
        for index in text.lines.indices {
            let code = text.lines[index].kind == .code
            text.lines[index].spans = text.lines[index].spans.flatMap { span in resolved(span, members, asWords: code) }
        }
        return text
    }

    private static func resolved(_ span: ComposedText.Span, _ members: [(id: String, name: String)], asWords: Bool) -> [ComposedText.Span] {
        var pieces: [ComposedText.Span] = [], words = ""
        func piece(_ text: String, mention: String? = nil) {
            guard !text.isEmpty else { return }
            var piece = span
            piece.text = text
            piece.mention = mention
            if mention != nil { piece.code = false }
            pieces.append(piece)
        }
        var rest = span.text[...]
        while let open = rest.firstIndex(of: opening) {
            let after = rest[rest.index(after: open)...]
            guard let close = after.firstIndex(of: closing), let index = Int(after[..<close]), members.indices.contains(index) else { break }
            words += rest[..<open]
            if asWords {
                words += MentionTokens.token(members[index].id)
            } else {
                piece(words)
                words = ""
                piece(MentionTokens.shown(members[index].name), mention: members[index].id)
            }
            rest = after[after.index(after: close)...]
        }
        piece(words + rest)
        return pieces
    }
}
