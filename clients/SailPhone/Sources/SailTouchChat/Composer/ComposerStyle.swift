import Foundation
import SailChat
import UIKit

/// The composer's styles as its text storage holds them: one attribute of its own for each style of words, one for what a
/// paragraph is (``ComposedText/Kind``) on every character of the paragraph and its line break, and one on a mention's words naming
/// whose they are. No style is ever read back from a font or a paragraph style, and no character is put in the text for one, so the
/// text's offsets are the person's words. ``ComposedText`` and the storage are turned into each other here and nowhere else; how
/// the styles are drawn is ``ComposerDress``.
enum ComposerStyle {
    static let strong = NSAttributedString.Key("SailComposerStrong"), emphasis = NSAttributedString.Key("SailComposerEmphasis")
    static let struck = NSAttributedString.Key("SailComposerStruck"), code = NSAttributedString.Key("SailComposerCode")
    /// A link's address, a `URL`.
    static let link = NSAttributedString.Key("SailComposerLink")
    /// What the paragraph is, its ``ComposedText/Kind`` boxed; none, a paragraph.
    static let kind = NSAttributedString.Key("SailComposerKind")
    /// A mention's words, a ``MentionRef``: the member whose they are, and the words as they were put there.
    static let mention = NSAttributedString.Key("SailComposerMention")
    /// Every attribute that is a style: what a copy of the text keeps.
    static let all = [strong, emphasis, struck, code, link, kind, mention]

    /// The styles of words in one run.
    struct Inline: Equatable {
        var strong = false, emphasis = false, struck = false, code = false
        var link: URL?

        init() {}

        init(_ attributes: [NSAttributedString.Key: Any]) {
            strong = attributes[ComposerStyle.strong] != nil
            emphasis = attributes[ComposerStyle.emphasis] != nil
            struck = attributes[ComposerStyle.struck] != nil
            code = attributes[ComposerStyle.code] != nil
            link = attributes[ComposerStyle.link] as? URL
        }

        var attributes: [NSAttributedString.Key: Any] {
            var attributes: [NSAttributedString.Key: Any] = [:]
            if strong { attributes[ComposerStyle.strong] = true }
            if emphasis { attributes[ComposerStyle.emphasis] = true }
            if struck { attributes[ComposerStyle.struck] = true }
            if code { attributes[ComposerStyle.code] = true }
            if let link { attributes[ComposerStyle.link] = link }
            return attributes
        }

        var plain: Bool {
            self == Inline()
        }
    }

    /// The kind `attributes` say their paragraph is.
    static func kind(_ attributes: [NSAttributedString.Key: Any]) -> ComposedText.Kind {
        ComposedText.Kind(boxed: attributes[kind]) ?? .paragraph
    }

    /// The paragraph of `string` at `index`: all of it with its line break (`whole`), and its words alone.
    static func paragraph(of string: NSString, at index: Int) -> (whole: NSRange, words: NSRange) {
        var start = 0, end = 0, contents = 0
        string.getParagraphStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: min(index, string.length), length: 0))
        return (NSRange(location: start, length: end - start), NSRange(location: start, length: contents - start))
    }

    /// Whether `string` ends in an empty paragraph, one with no character of its own: it is empty, or ends with a line break.
    static func endsEmpty(_ string: NSString) -> Bool {
        guard string.length > 0 else { return true }
        let last = paragraph(of: string, at: string.length - 1)
        return NSMaxRange(last.words) < NSMaxRange(last.whole)
    }

    /// `text` as what a person composed: each paragraph a line of its kind, its words in runs of one style, a code line's words
    /// plain; each mention a run of its own that mentions its member (one in code is code's words); the empty paragraph a text
    /// ends in is a line of `last`, the kind the field holds for it.
    static func composed(_ text: NSAttributedString, last: ComposedText.Kind) -> ComposedText {
        let string = text.string as NSString
        var lines: [ComposedText.Line] = [], at = 0
        while at < string.length {
            let paragraph = paragraph(of: string, at: at), kind = kind(text.attributes(at: at, effectiveRange: nil))
            var spans: [ComposedText.Span] = [], joins: Inline?
            if paragraph.words.length > 0 {
                text.enumerateAttributes(in: paragraph.words) { attributes, range, _ in
                    let style = kind == .code ? Inline() : Inline(attributes), words = string.substring(with: range)
                    if kind != .code, let ref = attributes[mention] as? MentionRef, ref.shown == words {
                        spans.append(ComposedText.Span(words, strong: style.strong, emphasis: style.emphasis, struck: style.struck, code: false, link: style.link, mention: ref.id))
                        joins = nil
                    } else if style == joins {
                        spans[spans.count - 1].text += words
                    } else {
                        spans.append(ComposedText.Span(words, strong: style.strong, emphasis: style.emphasis, struck: style.struck, code: style.code, link: style.link))
                        joins = style
                    }
                }
            }
            lines.append(ComposedText.Line(kind, spans))
            at = NSMaxRange(paragraph.whole)
        }
        if endsEmpty(string) { lines.append(ComposedText.Line(last)) }
        return ComposedText(lines)
    }

    /// `composed` as the storage holds it, with its styles and nothing else, and the kind of its last line, which the field holds
    /// where that line is empty.
    static func styled(_ composed: ComposedText) -> (text: NSAttributedString, last: ComposedText.Kind) {
        let text = NSMutableAttributedString()
        for (index, line) in composed.lines.enumerated() {
            let kind: [NSAttributedString.Key: Any] = [Self.kind: line.kind.boxed]
            for span in line.spans where !span.text.isEmpty {
                var style = Inline()
                if line.kind != .code { (style.strong, style.emphasis, style.struck, style.code, style.link) = (span.strong, span.emphasis, span.struck, span.code, span.link) }
                var attributes = kind.merging(style.attributes) { $1 }
                if let id = span.mention, line.kind != .code { attributes[mention] = MentionRef(id: id, shown: span.text) }
                text.append(NSAttributedString(string: span.text, attributes: attributes))
            }
            if index < composed.lines.count - 1 { text.append(NSAttributedString(string: "\n", attributes: kind)) }
        }
        return (text, composed.lines.last?.kind ?? .paragraph)
    }
}

/// A mention standing in the text: whose it is, and the words that stand for them, `@` and their name, as they were put there. A
/// reference of its own for each, so two mentions side by side are two runs.
final class MentionRef: NSObject, @unchecked Sendable {
    let id: String
    let shown: String

    init(id: String, shown: String) {
        self.id = id
        self.shown = shown
    }
}

extension ComposedText.Kind {
    private static let order: [ComposedText.Kind] = [.paragraph, .bullet, .numbered, .quote, .code]

    /// It as an attribute's value, which two runs of one kind share.
    var boxed: NSNumber {
        NSNumber(value: Self.order.firstIndex(of: self) ?? 0)
    }

    init?(boxed: Any?) {
        guard let index = (boxed as? NSNumber)?.intValue, Self.order.indices.contains(index) else { return nil }
        self = Self.order[index]
    }

    /// A list's item.
    var listed: Bool {
        self == .bullet || self == .numbered
    }

    /// What VoiceOver says a line of it is; nil for a paragraph, which needs no word.
    var said: String? {
        switch self {
        case .paragraph: nil
        case .bullet: "Bulleted list item"
        case .numbered: "Numbered list item"
        case .quote: "Quote"
        case .code: "Code block"
        }
    }
}
