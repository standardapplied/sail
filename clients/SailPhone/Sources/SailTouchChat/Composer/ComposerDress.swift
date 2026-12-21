import SailChat
import SailDesign
import SailTouchLook
import UIKit

/// How the composer's styles are drawn (DESIGN-SYSTEM.md section 5, Composer), as a message draws the same Markdown: the one pass
/// that turns the styles of a paragraph into fonts, lines and indents. Strong words in the semibold, stressed slanted, a mention in
/// the medium weight unless it is strong, code in the mono face, struck words struck, a link underlined; a list's item and a quote's
/// line indented for the marker and the bar the layout manager draws there, a code block's line inside the block's ground.
///
/// Every line is one fixed height whatever fonts it holds, and every character is raised by the same amount, the one that puts the
/// body's words in the line's middle: UIKit sets a line taller than its font with all the room over the words, and the caret and a
/// selection, which are as tall as the line, would stand over them with a gap above and none below. Code and mentions are raised
/// by that amount too, so their baselines are the body's.
@MainActor
struct ComposerDress {
    /// The words' ink, and the look the layout manager draws its grounds in.
    var look: Look
    let body: UIFont
    let code: UIFont
    let lineHeight: Double
    /// How far every character is raised to stand in the middle of its line.
    let rise: Double
    let indents: (list: Double, quote: Double, code: Double)
    /// The room a code block keeps over and under its lines.
    let codeRoom: Double
    private var fonts: [Int: UIFont] = [:]

    init(look: Look, traits: UITraitCollection = .current) {
        self.look = look
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        let size = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).pointSize
        let metrics = UIFontMetrics(forTextStyle: .body)
        self.body = body
        code = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        lineHeight = (body.pointSize * 1.4).rounded()
        rise = ((lineHeight - body.lineHeight) / 2).rounded(.down)
        indents = (
            metrics.scaledValue(for: ConversationMeasure.listIndent * TouchScale.growth, compatibleWith: traits),
            metrics.scaledValue(for: ConversationMeasure.quoteIndent * TouchScale.growth, compatibleWith: traits),
            metrics.scaledValue(for: ConversationMeasure.codePadding.x, compatibleWith: traits)
        )
        codeRoom = metrics.scaledValue(for: ConversationMeasure.codePadding.y, compatibleWith: traits)
    }

    /// The font of words in `style` in a paragraph of `kind`, a mention's where `mention`.
    mutating func font(_ style: ComposerStyle.Inline, in kind: ComposedText.Kind, mention: Bool = false) -> UIFont {
        guard kind != .code, !style.code else { return code }
        let key = (style.strong ? 1 : 0) | (style.emphasis ? 2 : 0) | (mention ? 4 : 0)
        if let made = fonts[key] { return made }
        let weight: UIFont.Weight = style.strong ? .semibold : mention ? .medium : .regular
        var made = UIFont.systemFont(ofSize: body.pointSize, weight: weight)
        if style.emphasis, let slanted = made.fontDescriptor.withSymbolicTraits(.traitItalic) { made = UIFont(descriptor: slanted, size: body.pointSize) }
        fonts[key] = made
        return made
    }

    /// The paragraph style of a paragraph of `kind` after one of `previous` (nil, the text's first).
    func lines(_ kind: ComposedText.Kind, after previous: ComposedText.Kind?) -> NSParagraphStyle {
        let lines = NSMutableParagraphStyle()
        lines.minimumLineHeight = lineHeight
        lines.maximumLineHeight = lineHeight
        lines.lineBreakMode = .byWordWrapping
        let indent = self.indent(kind)
        lines.firstLineHeadIndent = indent
        lines.headIndent = indent
        if kind == .code { lines.tailIndent = -indents.code }
        lines.paragraphSpacingBefore = previous.map { gap(from: $0, to: kind) } ?? 0
        return lines
    }

    /// How far a paragraph of `kind` stands in: a list's item past its marker, a quote's line past its bar, a code block's line
    /// inside its ground.
    func indent(_ kind: ComposedText.Kind) -> Double {
        switch kind {
        case .paragraph: 0
        case .bullet, .numbered: indents.list
        case .quote: indents.quote
        case .code: indents.code
        }
    }

    /// The room between a paragraph of `previous` and one of `kind` under it: none between two lines of a paragraph, a quote or
    /// code, a list's lead between its items, a block's gap between two kinds, and a code block's own room over and under it.
    func gap(from previous: ComposedText.Kind, to kind: ComposedText.Kind) -> Double {
        guard previous != kind else { return kind.listed ? ConversationMeasure.itemLead : 0 }
        return ConversationMeasure.blockGap + (previous == .code || kind == .code ? codeRoom : 0)
    }

    /// What typed words carry in a paragraph of `kind`: its look, its lines and the styles `inline` keeps.
    mutating func typing(_ kind: ComposedText.Kind, inline: ComposerStyle.Inline = ComposerStyle.Inline(), after previous: ComposedText.Kind?) -> [NSAttributedString.Key: Any] {
        var attributes = inline.attributes
        attributes[ComposerStyle.kind] = kind.boxed
        attributes[.font] = font(inline, in: kind)
        attributes[.foregroundColor] = UIColor(look.text)
        attributes[.paragraphStyle] = lines(kind, after: previous)
        attributes[.baselineOffset] = rise
        if inline.struck, !inline.code { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if inline.link != nil { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return attributes
    }

    /// The whole of `storage` dressed from its styles: each paragraph made of one kind, its first character's, then its lines,
    /// fonts, strikes and underlines set. Underlines not a link's are left where `keepingUnderlines` (an input method's, under the
    /// words it composes). Returns the kind of each paragraph, in order.
    @discardableResult
    mutating func dress(_ storage: NSMutableAttributedString, lastKind: ComposedText.Kind, keepingUnderlines: Bool = false) -> [ComposedText.Kind] {
        let string = storage.mutableString
        var kinds: [ComposedText.Kind] = [], at = 0
        storage.beginEditing()
        defer { storage.endEditing() }
        while at < string.length {
            let paragraph = ComposerStyle.paragraph(of: string, at: at), kind = ComposerStyle.kind(storage.attributes(at: paragraph.whole.location, effectiveRange: nil))
            dress(storage, paragraph, kind: kind, after: kinds.last, keepingUnderlines: keepingUnderlines)
            kinds.append(kind)
            at = NSMaxRange(paragraph.whole)
        }
        return kinds
    }

    private mutating func dress(_ storage: NSMutableAttributedString, _ paragraph: (whole: NSRange, words: NSRange), kind: ComposedText.Kind, after previous: ComposedText.Kind?, keepingUnderlines: Bool) {
        let whole = paragraph.whole, words = paragraph.words
        storage.addAttribute(ComposerStyle.kind, value: kind.boxed, range: whole)
        storage.addAttribute(.paragraphStyle, value: lines(kind, after: previous), range: whole)
        storage.addAttribute(.font, value: kind == .code ? code : body, range: whole)
        storage.addAttribute(.foregroundColor, value: UIColor(look.text), range: whole)
        storage.addAttribute(.baselineOffset, value: rise, range: whole)
        storage.removeAttribute(.strikethroughStyle, range: whole)
        if !keepingUnderlines { storage.removeAttribute(.underlineStyle, range: whole) }
        guard kind != .code, words.length > 0 else { return }
        storage.enumerateAttributes(in: words) { attributes, range, _ in
            let style = ComposerStyle.Inline(attributes), mention = attributes[ComposerStyle.mention] != nil
            guard !style.plain || mention else { return }
            storage.addAttribute(.font, value: font(style, in: kind, mention: mention), range: range)
            if style.struck, !style.code { storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
            if style.link != nil { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        }
    }
}
