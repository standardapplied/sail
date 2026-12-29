import Foundation
import SailDesign
import SailPanels
import SailTouchLook
import UIKit

/// The attributes the editor puts on its text: none of them changes a character. Hidden marks are laid out as nothing; a line's
/// decoration (a bullet, a box, a quote's bar, a rule, a code block's ground) is drawn by ``MarkdownLayoutManager`` beside its words;
/// inline code stands in a well; a link's words are marked to open the link sheet.
enum MarkdownKey {
    static let hidden = NSAttributedString.Key("SailMarkdownHidden")
    static let decor = NSAttributedString.Key("SailMarkdownDecor")
    static let well = NSAttributedString.Key("SailMarkdownWell")
    static let link = NSAttributedString.Key("SailMarkdownLink")
}

/// What the layout manager draws beside a line's words.
final class MarkdownDecor: NSObject {
    enum Kind: Equatable {
        case bullet, box(ticked: Bool), quote(depth: Int), rule, code
    }

    let kind: Kind
    /// Where the line's words start, from the text's edge.
    let indent: Double

    init(_ kind: Kind, indent: Double) {
        self.kind = kind
        self.indent = indent
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? MarkdownDecor else { return false }
        return other.kind == kind && other.indent == indent
    }

    override var hash: Int {
        indent.hashValue
    }
}

/// The two ways the editor shows a Markdown file: as rich text, drawn as the read page draws it, its marks hidden; or as its
/// Markdown text in the code face, its marks quiet.
public enum MarkdownMode: String, Sendable {
    case rich, text
}

/// The fonts, inks and measures the editor draws with, made once on the main actor for a look and a type size, at the read page's
/// document scale (``DocumentBlockView``): a level 1 heading in the serif's page title, a level 2 in the panel title's face, the rest
/// in the body's face at a title's weight; the words at the body's size; code and the Markdown text in the code face.
public struct MarkdownDress: @unchecked Sendable {
    /// One face's fonts: its words, strong, stressed, both, and code at its size. Made on the main actor, so painting off it makes
    /// no font.
    struct Faces {
        let regular: UIFont
        let strong: UIFont
        let stressed: UIFont
        let both: UIFont
        let code: UIFont

        @MainActor
        init(_ words: TouchWords) {
            regular = words.ui()
            strong = words.ui(strong: true)
            stressed = words.ui(emphasis: true)
            both = words.ui(strong: true, emphasis: true)
            code = words.uiCode()
        }
    }

    let look: Look
    let words: Faces
    let second: Faces
    let third: Faces
    let title: UIFont
    let mono: UIFont
    let ink: UIColor
    let quiet: UIColor
    let faint: UIColor
    let underline: UIColor
    let lineSpacing: Double
    let list: Double
    let quote: Double
    let codeInset: Double
    let gap: Double
    let above: (major: Double, minor: Double)
    let ruleHeight: Double

    @MainActor
    public init(look: Look, traits: UITraitCollection) {
        self.look = look
        let metrics = UIFontMetrics(forTextStyle: .body)
        func scaled(_ size: Double) -> Double {
            TouchScale.scaled(size, traits: traits)
        }
        words = Faces(TouchWords(.body, size: scaled(TextStyle<TextFace.Sans>.body.size)))
        second = Faces(TouchWords(.panelTitle, size: scaled(TextStyle<TextFace.Sans>.panelTitle.size)))
        third = Faces(TouchWords(.body.weighted(.semibold), size: scaled(TextStyle<TextFace.Sans>.body.size)))
        title = TouchFont.ui(TouchFont.serif(.pageTitle, size: scaled(TextStyle<TextFace.Serif>.pageTitle.size)))
        mono = TouchFont.ui(TouchFont.mono(.code, size: scaled(TextStyle<TextFace.Mono>.code.size)))
        ink = UIColor(look.text)
        quiet = UIColor(look.textSecondary)
        faint = UIColor(look.textTertiary)
        underline = UIColor(look.separatorDashed)
        lineSpacing = metrics.scaledValue(for: TouchMeasure.lineLead, compatibleWith: traits)
        list = metrics.scaledValue(for: ConversationMeasure.listIndent * TouchScale.growth, compatibleWith: traits)
        quote = metrics.scaledValue(for: ConversationMeasure.quoteIndent * TouchScale.growth, compatibleWith: traits)
        codeInset = metrics.scaledValue(for: ConversationMeasure.codePadding.x, compatibleWith: traits)
        gap = metrics.scaledValue(for: MarkdownGap.block, compatibleWith: traits)
        above = (metrics.scaledValue(for: Look.Space.l, compatibleWith: traits), metrics.scaledValue(for: Look.Space.s, compatibleWith: traits))
        ruleHeight = metrics.scaledValue(for: ConversationMeasure.rule.height + Look.Space.s, compatibleWith: traits)
    }

    /// The words' face for a heading of `level` (0 for words).
    func face(_ level: Int) -> Faces {
        switch level {
        case 2: second
        case 3 ... 6: third
        default: words
        }
    }
}

/// Paints the editor's text from its outline, a line at a time, so an edit repaints only the blocks it changed. Pure over a storage,
/// an outline and a dress: the whole file is painted off the main actor when it opens or changes mode, and a block on it as it is
/// typed in.
enum MarkdownPaint {
    /// Lines `lines` of `storage` painted for `mode`. `open` is the blank line the caret stands on, drawn a whole line tall so the
    /// caret has room; other blank lines are the gap between blocks.
    static func paint(_ storage: NSMutableAttributedString, lines: Range<Int>, outline: MarkdownOutline, mode: MarkdownMode, dress: MarkdownDress, open: Int? = nil) {
        guard !lines.isEmpty else { return }
        let text = storage.mutableString as NSString
        let whole = outline.range(ofLines: lines)
        storage.beginEditing()
        defer { storage.endEditing() }
        for key in [MarkdownKey.hidden, MarkdownKey.decor, MarkdownKey.well, MarkdownKey.link, .strikethroughStyle, .underlineStyle, .underlineColor, .accessibilityTextHeadingLevel] {
            storage.removeAttribute(key, range: whole)
        }
        for index in lines {
            let marks = outline.marks(line: index, in: text)
            let line = outline.range(ofLines: index ..< (index + 1))
            switch mode {
            case .rich: rich(storage, marks: marks, line: line, index: index, dress: dress, open: open == index)
            case .text: plain(storage, marks: marks, line: line, dress: dress)
            }
        }
    }

    private static func rich(_ storage: NSMutableAttributedString, marks: MarkdownLineMarks, line: NSRange, index: Int, dress: MarkdownDress, open: Bool) {
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = dress.lineSpacing
        var font = dress.words.regular
        var ink = dress.ink
        var level = 0
        var decor: MarkdownDecor.Kind?
        var indent = 0.0
        switch marks.role {
        case .blank:
            let height = open ? font.lineHeight : dress.gap
            lines.minimumLineHeight = height
            lines.maximumLineHeight = height
            lines.lineSpacing = 0
        case let .heading(found):
            level = found
            font = found == 1 ? dress.title : dress.face(found).regular
            let over = found <= 2 ? dress.above.major : dress.above.minor
            lines.paragraphSpacingBefore = index == 0 ? 0 : over
        case .item:
            let item = marks.item
            let depth = Double(min(6, (item?.indent ?? 0) / 2))
            indent = dress.list * depth + dress.list
            lines.headIndent = indent
            lines.firstLineHeadIndent = item?.number == nil ? indent : dress.list * depth
            if item?.number == nil { decor = item?.box.map { _ in .box(ticked: item?.ticked == true) } ?? .bullet }
            if item?.ticked == true { ink = dress.quiet }
        case let .more(columns):
            let depth = Double(min(6, max(0, columns - 1) / 2))
            indent = dress.list * depth + dress.list
            lines.headIndent = indent
            lines.firstLineHeadIndent = indent
        case let .quote(depth):
            let deep = Double(min(6, depth))
            indent = dress.quote * deep
            lines.headIndent = indent
            lines.firstLineHeadIndent = indent
            decor = .quote(depth: depth)
            ink = dress.quiet
        case .fence, .code:
            font = dress.words.code
            ink = marks.role == .fence ? dress.faint : dress.ink
            indent = dress.codeInset
            lines.headIndent = indent
            lines.firstLineHeadIndent = indent
            lines.tailIndent = -indent
            decor = .code
        case .underline:
            lines.minimumLineHeight = Look.hairline
            lines.maximumLineHeight = Look.hairline
            lines.lineSpacing = 0
        case .rule:
            lines.minimumLineHeight = dress.ruleHeight
            lines.maximumLineHeight = dress.ruleHeight
            decor = .rule
        case .opaque:
            font = dress.mono
            ink = dress.quiet
        case .paragraph:
            break
        }
        storage.addAttributes([.font: font, .foregroundColor: ink, .paragraphStyle: lines], range: line)
        if level > 0 { storage.addAttribute(.accessibilityTextHeadingLevel, value: level, range: line) }
        if let decor { storage.addAttribute(MarkdownKey.decor, value: MarkdownDecor(decor, indent: indent), range: line) }
        if case .item = marks.role, let marker = marks.item?.marker, marks.item?.number != nil {
            let end = NSMaxRange(marks.lead)
            storage.addAttribute(.foregroundColor, value: dress.quiet, range: NSRange(location: marker.location, length: end - marker.location))
        }
        inline(storage, marks: marks, level: level, dress: dress)
        for hidden in marks.hidden {
            storage.addAttribute(MarkdownKey.hidden, value: true, range: hidden)
        }
    }

    /// The styles of a line's inline runs: strong, stressed, both; code in a well; struck; a link underlined.
    private static func inline(_ storage: NSMutableAttributedString, marks: MarkdownLineMarks, level: Int, dress: MarkdownDress) {
        guard !marks.spans.isEmpty, level != 1 else { return }
        let face = dress.face(level)
        var strong: [NSRange] = [], stressed: [NSRange] = []
        for span in marks.spans {
            switch span.kind {
            case .strong: strong.append(span.words)
            case .emphasis: stressed.append(span.words)
            case .strike: storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.words)
            case .link, .reference:
                storage.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: dress.underline, MarkdownKey.link: true], range: span.words)
            case .code, .escape:
                break
            }
        }
        for range in strong {
            storage.addAttribute(.font, value: face.strong, range: range)
        }
        for range in stressed {
            let both = strong.contains { NSIntersectionRange($0, range).length > 0 }
            storage.addAttribute(.font, value: both ? face.both : face.stressed, range: range)
        }
        for span in marks.spans where span.kind == .code {
            storage.addAttributes([.font: face.code, MarkdownKey.well: true], range: span.words)
        }
    }

    private static func plain(_ storage: NSMutableAttributedString, marks: MarkdownLineMarks, line: NSRange, dress: MarkdownDress) {
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = dress.lineSpacing * 2
        storage.addAttributes([.font: dress.mono, .foregroundColor: dress.ink, .paragraphStyle: lines], range: line)
        switch marks.role {
        case .fence, .underline, .rule:
            storage.addAttribute(.foregroundColor, value: dress.faint, range: line)
        case .opaque:
            storage.addAttribute(.foregroundColor, value: dress.quiet, range: line)
        default:
            for hidden in marks.hidden {
                storage.addAttribute(.foregroundColor, value: dress.faint, range: hidden)
            }
        }
    }
}

/// The room between a document's blocks, as a message's: the editor paints it, and a page that reads a document draws it the same.
public enum MarkdownGap {
    public static let block = Look.Space.m
}
