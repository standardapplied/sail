import AppKit
import SailChat
import SailControls
import SailDesign
import SailLook

/// The composer's styles as its text storage holds them: one attribute of its own for each style of words (strong, stressed,
/// struck, code, a link's address) and one for what a paragraph is (``ComposedText/Kind``), on every character of the paragraph and
/// its line break. No style is ever read back from a font or a paragraph style, and no character is put in the text for one: the
/// text's offsets stay the person's words. The storage and ``ComposedText`` are turned into each other here and nowhere else
/// (``composed(_:last:)``, ``styled(_:)``); how the styles are drawn is ``ComposerDress``.
enum ComposerStyle {
    static let strong = NSAttributedString.Key("SailComposerStrong"), emphasis = NSAttributedString.Key("SailComposerEmphasis")
    static let struck = NSAttributedString.Key("SailComposerStruck"), code = NSAttributedString.Key("SailComposerCode")
    /// A link's address, a `URL`.
    static let link = NSAttributedString.Key("SailComposerLink")
    /// What the paragraph is, its ``ComposedText/Kind`` boxed (``ComposedText/Kind/boxed``); none, a paragraph.
    static let kind = NSAttributedString.Key("SailComposerKind")
    /// Every attribute that is a style: what a copy of the text keeps.
    static let all = [strong, emphasis, struck, code, link, kind]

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
    }

    /// The kind `attributes` say their paragraph is.
    static func kind(_ attributes: [NSAttributedString.Key: Any]) -> ComposedText.Kind {
        ComposedText.Kind(boxed: attributes[kind]) ?? .paragraph
    }

    /// `attributes` with only the styles among them.
    static func styles(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        attributes.filter { all.contains($0.key) }
    }

    /// `text` with only its styles: what the storage is given, to dress itself.
    static func styles(_ text: NSAttributedString) -> NSAttributedString {
        let bare = NSMutableAttributedString(string: text.string)
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            bare.setAttributes(styles(attributes), range: range)
        }
        return bare
    }

    /// The paragraph of `string` at `index`: all of it with its line break (`whole`), and its words alone.
    static func paragraph(of string: NSString, at index: Int) -> (whole: NSRange, words: NSRange) {
        var start = 0, end = 0, contents = 0
        string.getParagraphStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: index, length: 0))
        return (NSRange(location: start, length: end - start), NSRange(location: start, length: contents - start))
    }

    /// Whether `string` ends in an empty paragraph, one with no character of its own: it is empty, or ends with a line break.
    static func endsEmpty(_ string: NSString) -> Bool {
        guard string.length > 0 else { return true }
        let last = paragraph(of: string, at: string.length - 1)
        return NSMaxRange(last.words) < NSMaxRange(last.whole)
    }

    /// `text` as what a person composed: each paragraph a line of its kind, its words in runs of one style, a code line's words
    /// plain; the empty paragraph a text ends in is a line of `last`, the kind the field holds for it. Each of `mentions` (where
    /// one stands in the text and whose it is, in order, none overlapping) is a run of its own that mentions its member, in the
    /// style its first character has; one in code is code's words.
    static func composed(_ text: NSAttributedString, last: ComposedText.Kind, mentions: [(range: NSRange, id: String)] = []) -> ComposedText {
        let string = text.string as NSString
        var lines: [ComposedText.Line] = [], at = 0, mentions = mentions[...]
        while at < string.length {
            let paragraph = paragraph(of: string, at: at), kind = kind(text.attributes(at: at, effectiveRange: nil))
            var spans: [ComposedText.Span] = [], joins: Inline?
            func span(_ words: String, _ style: Inline, mention: String? = nil) -> ComposedText.Span {
                ComposedText.Span(words, strong: style.strong, emphasis: style.emphasis, struck: style.struck, code: style.code, link: style.link, mention: mention)
            }
            func take(_ stretch: NSRange) {
                guard stretch.length > 0 else { return }
                text.enumerateAttributes(in: stretch) { attributes, range, _ in
                    let style = kind == .code ? Inline() : Inline(attributes), words = string.substring(with: range)
                    if style == joins {
                        spans[spans.count - 1].text += words
                    } else {
                        spans.append(span(words, style))
                        joins = style
                    }
                }
            }
            var from = paragraph.words.location
            while let mention = mentions.first, NSMaxRange(mention.range) <= NSMaxRange(paragraph.words) {
                mentions = mentions.dropFirst()
                guard mention.range.location >= from, mention.range.length > 0 else { continue }
                let style = Inline(text.attributes(at: mention.range.location, effectiveRange: nil))
                guard kind != .code, !style.code else { continue }
                take(NSRange(location: from, length: mention.range.location - from))
                spans.append(span(string.substring(with: mention.range), style, mention: mention.id))
                joins = nil
                from = NSMaxRange(mention.range)
            }
            take(NSRange(location: from, length: NSMaxRange(paragraph.words) - from))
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
            for span in line.spans {
                var style = Inline()
                if line.kind != .code { (style.strong, style.emphasis, style.struck, style.code, style.link) = (span.strong, span.emphasis, span.struck, span.code, span.link) }
                text.append(NSAttributedString(string: span.text, attributes: kind.merging(style.attributes) { $1 }))
            }
            if index < composed.lines.count - 1 { text.append(NSAttributedString(string: "\n", attributes: kind)) }
        }
        return (text, composed.lines.last?.kind ?? .paragraph)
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

/// How the composer's styles are drawn (DESIGN-SYSTEM.md section 5, Composer), as a message draws the same Markdown
/// (``ChatInk/inline(_:_:ink:code:)``, ``ListBlock``, ``QuoteBlock``, ``CodeBlock``): the one pass that turns the styles of a
/// paragraph into fonts, lines and indents. Strong words in the semibold, stressed slanted, a mention in the medium weight unless
/// it is strong, the words raised to their line's middle (``rise(_:)``), code in the mono face with the wash's room before and after it, struck words struck, a link underlined; a list's
/// item and a quote's line indented for the marker and the bar the field draws there, a code block's line in the mono face inside
/// the block's padding; a block of another kind than the one before it a block's gap under it. It sets no colour: the field
/// draws its words in the look's ink as it draws them, so a change of look edits nothing.
@MainActor
struct ComposerDress {
    static let body = TextSetting.interface(.body)
    /// A code block's room round its lines, a message's code block's.
    static let codeRoom = ConversationMeasure.codePadding

    let code: TextSetting
    private let bodyFont = NSFont.interface(.body), mentionFont = NSFont.interface(.body.weighted(.medium))
    private var fonts: [Int: NSFont] = [:]
    private var paragraphs: [Int: NSParagraphStyle] = [:]

    init(mono: LabelFont) {
        code = .mono(.code, mono)
    }

    /// The font of words in `style` in a paragraph of `kind`, a mention's where `mention`.
    mutating func font(_ style: ComposerStyle.Inline, in kind: ComposedText.Kind, mention: Bool = false) -> NSFont {
        guard kind != .code, !style.code else { return code.font }
        let key = (style.strong ? 1 : 0) | (style.emphasis ? 2 : 0) | (mention ? 4 : 0)
        if let made = fonts[key] { return made }
        let made = (mention && !style.strong ? mentionFont : bodyFont).stressed(strong: style.strong, emphasis: style.emphasis)
        fonts[key] = made
        return made
    }

    /// The lines of a paragraph of `kind` after one of `previous` (nil, the text's first), its first words code where `codeFirst`.
    mutating func lines(_ kind: ComposedText.Kind, after previous: ComposedText.Kind?, codeFirst: Bool = false) -> NSParagraphStyle {
        let key = Int(truncating: kind.boxed) | (previous.map { Int(truncating: $0.boxed) + 1 } ?? 0) << 3 | (codeFirst ? 64 : 0)
        if let made = paragraphs[key] { return made }
        let lines = (kind == .code ? code : Self.body).lines(), indent = Self.indent(kind)
        lines.headIndent = indent
        lines.firstLineHeadIndent = indent + (codeFirst && kind != .code ? InlineCode.padding : 0)
        if kind == .code { lines.tailIndent = -Self.codeRoom.x }
        lines.paragraphSpacingBefore = previous.map { Self.gap(from: $0, to: kind) } ?? 0
        paragraphs[key] = lines
        return lines
    }

    /// How far a paragraph of `kind` stands in: a list's item past its marker, a quote's line past its bar, a code block's line
    /// inside its ground.
    static func indent(_ kind: ComposedText.Kind) -> Double {
        switch kind {
        case .paragraph: 0
        case .bullet, .numbered: ConversationMeasure.listIndent
        case .quote: ConversationMeasure.quoteIndent
        case .code: codeRoom.x
        }
    }

    /// The room between a paragraph of `previous` and one of `kind` under it: none between two lines of a paragraph or a quote or
    /// of code, a list's lead between its items, a block's gap between two kinds, and a code block's own room over and under it.
    static func gap(from previous: ComposedText.Kind, to kind: ComposedText.Kind) -> Double {
        guard previous != kind else { return kind.listed ? ConversationMeasure.itemLead : 0 }
        return ConversationMeasure.blockGap + (previous == .code || kind == .code ? codeRoom.y : 0)
    }

    /// The font an empty paragraph of `kind` is as tall as.
    func base(_ kind: ComposedText.Kind) -> NSFont {
        kind == .code ? code.font : bodyFont
    }

    /// How far a paragraph of `kind` raises its words in its line, so they stand in the line's middle: AppKit sets a line taller
    /// than its font with all the room over the words, and the caret and a selection, which are as tall as the line, then stand
    /// over them with a gap above and none below.
    func rise(_ kind: ComposedText.Kind) -> Double {
        let setting = kind == .code ? code : Self.body, font = setting.font
        return TextLine.centring(lineHeight: setting.lineHeight, ascent: Double(font.ascender), descent: -Double(font.descender))
    }

    /// The paragraphs of `storage` that `range` touches and the one after them (whose room over it is from the kind before it)
    /// dressed from their styles: each made of one kind, its first character's, then its lines, fonts, strikes, underlines and
    /// code's room set; underlines not a link's are left where `keepingUnderlines`, an input method's under the words it composes. `mentions` gives where mentions stand in a paragraph's words, nil where none can. Returns how many paragraphs it dressed.
    @discardableResult
    mutating func dress(_ storage: NSMutableAttributedString, around range: NSRange, keepingUnderlines: Bool = false, mentions: ((String) -> [NSRange])?) -> Int {
        let string = storage.mutableString
        guard string.length > 0 else { return 0 }
        var span = string.paragraphRange(for: NSRange(location: min(range.location, string.length), length: min(range.length, string.length - min(range.location, string.length))))
        if NSMaxRange(span) < string.length { span = NSUnionRange(span, string.paragraphRange(for: NSRange(location: NSMaxRange(span), length: 0))) }
        var previous = span.location > 0 ? ComposerStyle.kind(storage.attributes(at: span.location - 1, effectiveRange: nil)) : nil
        var at = span.location, dressed = 0
        while at < NSMaxRange(span) {
            let paragraph = ComposerStyle.paragraph(of: string, at: at), kind = ComposerStyle.kind(storage.attributes(at: at, effectiveRange: nil))
            dress(storage, paragraph, kind: kind, after: previous, keepingUnderlines: keepingUnderlines, mentions: mentions)
            previous = kind
            at = NSMaxRange(paragraph.whole)
            dressed += 1
        }
        return dressed
    }

    private mutating func dress(_ storage: NSMutableAttributedString, _ paragraph: (whole: NSRange, words: NSRange), kind: ComposedText.Kind, after previous: ComposedText.Kind?, keepingUnderlines: Bool, mentions: ((String) -> [NSRange])?) {
        let whole = paragraph.whole, words = paragraph.words
        var uniform = NSRange()
        _ = storage.attribute(ComposerStyle.kind, at: whole.location, longestEffectiveRange: &uniform, in: whole)
        if uniform != whole || storage.attribute(ComposerStyle.kind, at: whole.location, effectiveRange: nil) == nil { storage.addAttribute(ComposerStyle.kind, value: kind.boxed, range: whole) }
        let codeFirst = words.length > 0 && storage.attribute(ComposerStyle.code, at: words.location, effectiveRange: nil) != nil
        storage.addAttribute(.paragraphStyle, value: lines(kind, after: previous, codeFirst: codeFirst), range: whole)
        storage.addAttribute(.font, value: base(kind), range: whole)
        storage.addAttribute(.baselineOffset, value: rise(kind), range: whole)
        for key in [NSAttributedString.Key.kern, .strikethroughStyle, .underlineStyle] where key != .underlineStyle || !keepingUnderlines {
            storage.removeAttribute(key, range: whole)
        }
        guard kind != .code, words.length > 0 else { return }
        storage.enumerateAttributes(in: words) { attributes, range, _ in
            let style = ComposerStyle.Inline(attributes)
            guard style != ComposerStyle.Inline() else { return }
            storage.addAttribute(.font, value: font(style, in: kind), range: range)
            if style.struck, !style.code { storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
            if style.link != nil { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        }
        storage.enumerateAttribute(ComposerStyle.code, in: words) { value, range, _ in
            guard value != nil else { return }
            if range.location > words.location { storage.addAttribute(.kern, value: InlineCode.padding, range: NSRange(location: range.location - 1, length: 1)) }
            storage.addAttribute(.kern, value: InlineCode.padding, range: NSRange(location: NSMaxRange(range) - 1, length: 1))
        }
        for mention in mentions?(storage.mutableString.substring(with: words)) ?? [] {
            let stands = NSRange(location: words.location + mention.location, length: mention.length)
            storage.enumerateAttributes(in: stands) { attributes, range, _ in
                let style = ComposerStyle.Inline(attributes)
                if !style.code { storage.addAttribute(.font, value: font(style, in: kind, mention: true), range: range) }
            }
        }
    }
}
