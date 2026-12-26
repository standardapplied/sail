import SailChat
import SailTouchLook
import UIKit

/// Draws what stands beside and behind the composer's words: a list's markers, a quote's bar, a code block's ground, and the wells
/// under inline code and mentions. They are drawn here, from the text's own attributes, so no character is put in the text for them
/// and a change of look or of type size edits nothing.
final class ComposerLayoutManager: WellLayoutManager {
    /// What the empty last paragraph is: the kind its marker, bar or ground is drawn for.
    var lastKind = ComposedText.Kind.paragraph
    var dress: ComposerDress?

    override init() {
        super.init()
        wellKeys = [ComposerStyle.code, ComposerStyle.mention]
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Code in a code block stands on the block's ground, not in a well of its own.
    override func draws(_ key: NSAttributedString.Key, at index: Int) -> Bool {
        key != ComposerStyle.code || ComposerStyle.kind(textStorage?.attributes(at: index, effectiveRange: nil) ?? [:]) != .code
    }

    /// A reference's well keeps more room before its glyph than a mention's, and less after its label, so two side by side keep apart.
    override func outset(_ key: NSAttributedString.Key, at index: Int) -> (lead: Double, trail: Double) {
        guard key == ComposerStyle.mention, (textStorage?.attribute(key, at: index, effectiveRange: nil) as? MentionRef)?.reference != nil else { return super.outset(key, at: index) }
        return (3, 1)
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, let container = textContainers.first, let dress else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let paragraphs = self.paragraphs(storage, container: container)
        for run in runs(of: paragraphs) where NSIntersectionRange(run.characters, characters).length > 0 || run.characters.length == 0 {
            switch run.kind {
            case .code: ground(run, container: container, origin: origin, dress: dress)
            case .quote: bar(run, container: container, origin: origin, dress: dress)
            case .bullet, .numbered: markers(run, container: container, origin: origin, dress: dress)
            case .paragraph: break
            }
        }
    }

    /// A paragraph: its characters, and where its first line and its last stand.
    private struct Paragraph {
        let kind: ComposedText.Kind
        let characters: NSRange
        let first: CGRect
        let last: CGRect
    }

    /// Consecutive paragraphs of one kind.
    private struct Run {
        let kind: ComposedText.Kind
        let paragraphs: [Paragraph]

        var characters: NSRange {
            guard let first = paragraphs.first, let last = paragraphs.last else { return NSRange(location: 0, length: 0) }
            return NSRange(location: first.characters.location, length: NSMaxRange(last.characters) - first.characters.location)
        }
    }

    private func paragraphs(_ storage: NSTextStorage, container: NSTextContainer) -> [Paragraph] {
        let string = storage.string as NSString
        var found: [Paragraph] = [], at = 0
        while at < string.length {
            let whole = ComposerStyle.paragraph(of: string, at: at).whole
            let kind = ComposerStyle.kind(storage.attributes(at: whole.location, effectiveRange: nil))
            if kind != .paragraph {
                let glyphs = glyphRange(forCharacterRange: whole, actualCharacterRange: nil)
                if glyphs.length > 0 {
                    var last = CGRect.zero
                    let first = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                    last = lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
                    found.append(Paragraph(kind: kind, characters: whole, first: first, last: last))
                }
            } else {
                found.append(Paragraph(kind: .paragraph, characters: whole, first: .zero, last: .zero))
            }
            at = NSMaxRange(whole)
        }
        if ComposerStyle.endsEmpty(string), lastKind != .paragraph, extraLineFragmentTextContainer != nil {
            found.append(Paragraph(kind: lastKind, characters: NSRange(location: string.length, length: 0), first: extraLineFragmentRect, last: extraLineFragmentRect))
        }
        return found
    }

    private func runs(of paragraphs: [Paragraph]) -> [Run] {
        var runs: [Run] = []
        for paragraph in paragraphs where paragraph.kind != .paragraph {
            if let last = runs.last, last.kind == paragraph.kind, last.paragraphs.last.map({ NSMaxRange($0.characters) == paragraph.characters.location }) ?? false {
                runs[runs.count - 1] = Run(kind: last.kind, paragraphs: last.paragraphs + [paragraph])
            } else {
                runs.append(Run(kind: paragraph.kind, paragraphs: [paragraph]))
            }
        }
        return runs
    }

    private func ground(_ run: Run, container: NSTextContainer, origin: CGPoint, dress: ComposerDress) {
        guard let first = run.paragraphs.first, let last = run.paragraphs.last else { return }
        let rect = CGRect(x: origin.x, y: first.first.minY + origin.y - dress.codeRoom * 0.6, width: container.size.width, height: last.last.maxY - first.first.minY + dress.codeRoom * 1.2)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: Look.Corner.control)
        UIColor(look.fillWell).setFill()
        path.fill()
        UIColor(look.separator).setStroke()
        path.lineWidth = Look.hairline
        path.stroke()
    }

    private func bar(_ run: Run, container _: NSTextContainer, origin: CGPoint, dress _: ComposerDress) {
        guard let first = run.paragraphs.first, let last = run.paragraphs.last else { return }
        let rect = CGRect(x: origin.x, y: first.first.minY + origin.y + 2, width: ConversationMeasure.quoteBar, height: last.last.maxY - first.first.minY - 4)
        UIColor(look.separatorDashed).setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: Look.Corner.full(ConversationMeasure.quoteBar)).fill()
    }

    private func markers(_ run: Run, container _: NSTextContainer, origin: CGPoint, dress: ComposerDress) {
        let attributes: [NSAttributedString.Key: Any] = [.font: dress.body, .foregroundColor: UIColor(look.textSecondary)]
        for (index, paragraph) in run.paragraphs.enumerated() {
            let marker = run.kind == .bullet ? "•" : "\(index + 1)."
            let size = (marker as NSString).size(withAttributes: attributes)
            let x = origin.x + dress.indents.list - ConversationMeasure.markerGap * TouchScale.growth - size.width
            let y = origin.y + paragraph.first.minY + (paragraph.first.height - dress.body.lineHeight) / 2
            (marker as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attributes)
        }
    }
}
