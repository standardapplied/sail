import Foundation
import SailAPI
import SailChat
import SailDesign

/// A draft as a thread keeps it: Markdown, a mention written as its member's id (`<@id>`), as it is sent; and a reference written as
/// a link of its own, `[label](sail-ref:kind/id?glyph=symbol)`, which reads as its label in any Markdown reader and is never sent
/// (what is sent says the label alone, and carries the reference beside the words). Read back, the mentions stand as mentions again,
/// each named as its member is now, so a draft kept before a rename shows the new name; and the references stand as references. A
/// draft kept before references were is plain Markdown, and reads as it always did.
enum ComposerDraft {
    private static let opening: Character = "\u{E000}", closing: Character = "\u{E001}"
    private static let referring: Character = "\u{E002}"
    static let scheme = "sail-ref"

    /// What a field holding `storage` keeps as its draft.
    static func written(_ storage: NSAttributedString, last: ComposedText.Kind) -> String {
        var references: [String: ComposerReference] = [:]
        let marking = { (reference: ComposerReference) -> String in
            let id = "\(referring)\(references.count)"
            references[id] = reference
            return id
        }
        var markdown = ComposerStyle.composed(storage, last: last, marking: marking).markdown
        for (id, reference) in references {
            markdown = markdown.replacingOccurrences(of: MentionTokens.token(id), with: token(reference))
        }
        return markdown
    }

    /// The link a draft keeps `reference` as.
    static func token(_ reference: ComposerReference) -> String {
        let label = reference.label.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let id = reference.ref.id.addingPercentEncoding(withAllowedCharacters: idCharacters) ?? reference.ref.id
        return "[\(label)](\(scheme):\(reference.ref.kind.rawValue)/\(id)?glyph=\(reference.symbol.rawValue))"
    }

    private static let idCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    /// A reference's link: its `[` unescaped (after an even run of backslashes, each pair one written backslash, held in the first
    /// group), so words typed as a link (`\[x](sail-ref:…)` in the draft) stay words.
    // swiftlint:disable:next force_try
    private static let link = try! NSRegularExpression(
        pattern: #"(?<!\\)((?:\\\\)*)\[((?:\\.|[^\\\[\]\n])*)\]\(sail-ref:(file|artifact|thread|skill)/([A-Za-z0-9%._~-]+)(?:\?glyph=([A-Za-z0-9._-]+))?\)"#
    )

    /// `markdown` as what a person composed, and the references it holds by the id each one's run mentions.
    static func composed(_ markdown: String, name: (String) -> String?) -> (text: ComposedText, references: [String: ComposerReference]) {
        let marks: Set<Character> = [opening, closing, referring]
        guard markdown.contains("<@") || markdown.contains("](\(scheme):"), !markdown.contains(where: { marks.contains($0) }) else {
            return (ComposedText(markdown: markdown), [:])
        }
        // The Markdown reader knows no token, so each mention and each reference stands as a mark of private-use characters while it
        // reads: a mention's number between two marks, a reference's after one.
        let (referred, references) = referencesMarked(markdown)
        var members: [(id: String, name: String)] = [], marked = ""
        for part in MentionTokens.parts(referred, name: name) {
            switch part {
            case let .words(words): marked += words
            case let .mention(id, named):
                marked += "\(opening)\(members.count)\(closing)"
                members.append((id, named))
            }
        }
        var text = ComposedText(markdown: marked)
        var keyed: [String: ComposerReference] = [:]
        for (index, reference) in references.enumerated() { keyed[key(index)] = reference }
        for index in text.lines.indices {
            let code = text.lines[index].kind == .code
            text.lines[index].spans = text.lines[index].spans.flatMap { span in resolved(span, members, references, asWords: code) }
        }
        return (text, keyed)
    }

    /// The id a reference's run mentions in what ``composed(_:name:)`` reads.
    private static func key(_ index: Int) -> String {
        "\(referring)\(index)"
    }

    /// `markdown` with each reference's link a mark (``referring``, its number, ``closing``), and the references in order.
    private static func referencesMarked(_ markdown: String) -> (String, [ComposerReference]) {
        let whole = markdown as NSString
        var out = "", from = 0, references: [ComposerReference] = []
        for found in link.matches(in: markdown, range: NSRange(location: 0, length: whole.length)) {
            guard let reference = reference(found, in: whole) else { continue }
            out += whole.substring(with: NSRange(location: from, length: found.range.location - from))
            out += whole.substring(with: found.range(at: 1))
            out += "\(referring)\(references.count)\(closing)"
            references.append(reference)
            from = NSMaxRange(found.range)
        }
        out += whole.substring(from: from)
        return (out, references)
    }

    private static func reference(_ found: NSTextCheckingResult, in whole: NSString) -> ComposerReference? {
        let label = whole.substring(with: found.range(at: 2)).replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
        let kind = Open<MessageRef.Kind>(rawValue: whole.substring(with: found.range(at: 3)))
        guard let id = whole.substring(with: found.range(at: 4)).removingPercentEncoding, !id.isEmpty else { return nil }
        let glyph = found.range(at: 5).location == NSNotFound ? nil : Symbol(rawValue: whole.substring(with: found.range(at: 5)))
        let symbol = glyph ?? ArtifactGlyph.symbol(kind)
        return ComposerReference(ref: MessageRef(kind: kind, id: id, label: label), symbol: symbol)
    }

    private static func resolved(
        _ span: ComposedText.Span, _ members: [(id: String, name: String)], _ references: [ComposerReference], asWords: Bool
    ) -> [ComposedText.Span] {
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
        while let open = rest.firstIndex(where: { $0 == opening || $0 == referring }) {
            let after = rest[rest.index(after: open)...]
            guard let close = after.firstIndex(of: closing), let index = Int(after[..<close]) else { break }
            let isReference = rest[open] == referring
            guard isReference ? references.indices.contains(index) : members.indices.contains(index) else { break }
            words += rest[..<open]
            if isReference {
                if asWords {
                    words += references[index].label
                } else {
                    piece(words)
                    words = ""
                    piece(references[index].label, mention: key(index))
                }
            } else if asWords {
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
