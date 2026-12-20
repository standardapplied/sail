import AppKit
import SailChat
import SailControls
import SailLook

/// What the composer's field draws beside its words, as a message draws the same Markdown: a bulleted item's dot and a numbered
/// item's number in the line's indent, ending a marker's gap before the words, in the secondary ink; a quote's bar down its lines;
/// a code block's ground, the well in the hairline with a box's corners, round its lines and their padding; inline code's wash.
/// All from the look as it is drawn, for the lines in the part being drawn alone: a change of look draws them again and touches
/// neither the text nor its layout.
extension ComposerField {
    /// A line's decorations: where its paragraph stands and what it is.
    struct Decoration: Equatable {
        let kind: ComposedText.Kind
        /// From the top of its first line to the foot of its last, in the field.
        let top: Double, bottom: Double
        /// The baseline of its first line.
        let baseline: Double
        /// A numbered item's number, from 1 in its list.
        let ordinal: Int?
        /// Whether it starts and ends its run of lines of one kind.
        let first: Bool, last: Bool
    }

    /// The decorations of the paragraphs that stand in `area` of the field, a kind's alone that draws something.
    func decorations(in area: NSRect) -> [Decoration] {
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer else { return [] }
        let string = storage.mutableString, origin = textContainerOrigin
        var found: [Decoration] = []
        var before: ComposedText.Kind?, ordinal = 0
        func add(_ kind: ComposedText.Kind, top: Double, bottom: Double, baseline: Double, next: ComposedText.Kind?) {
            ordinal = kind == .numbered ? ordinal + 1 : 0
            defer { before = kind }
            guard kind != .paragraph else { return }
            found.append(Decoration(
                kind: kind, top: top + Double(origin.y), bottom: bottom + Double(origin.y), baseline: baseline + Double(origin.y), ordinal: kind == .numbered ? ordinal : nil,
                first: before != kind, last: next != kind
            ))
        }
        if string.length > 0 {
            let glyphs = layout.glyphRange(forBoundingRect: area.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
            let shown = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            var at = ComposerStyle.paragraph(of: string, at: min(shown.location, string.length - 1)).whole.location
            before = at > 0 ? kind(at: at - 1) : nil
            ordinal = before == .numbered ? numbered(before: at) : 0
            while at < string.length, at <= NSMaxRange(shown) {
                let paragraph = ComposerStyle.paragraph(of: string, at: at), kind = kind(at: at), end = NSMaxRange(paragraph.whole)
                let range = layout.glyphRange(forCharacterRange: paragraph.whole, actualCharacterRange: nil)
                let first = layout.lineFragmentUsedRect(forGlyphAt: range.location, effectiveRange: nil), line = layout.lineFragmentRect(forGlyphAt: range.location, effectiveRange: nil)
                let last = layout.lineFragmentUsedRect(forGlyphAt: max(range.location, NSMaxRange(range) - 1), effectiveRange: nil)
                let next: ComposedText.Kind? = end < string.length ? self.kind(at: end) : ComposerStyle.endsEmpty(string) ? lastKind : nil
                add(kind, top: Double(first.minY), bottom: Double(last.maxY), baseline: Double(line.minY) + Double(layout.location(forGlyphAt: range.location).y), next: next)
                at = end
            }
            guard at >= string.length else { return found }
        }
        guard ComposerStyle.endsEmpty(string), layout.extraLineFragmentTextContainer != nil else { return found }
        let used = layout.extraLineFragmentUsedRect, font = dress?.base(lastKind) ?? NSFont.interface(.body)
        add(lastKind, top: Double(used.minY), bottom: Double(used.maxY), baseline: (Double(used.maxY) + Double(font.descender)).rounded() - (dress?.rise(lastKind) ?? 0), next: nil)
        return found
    }

    /// How many numbered items stand in a row right before the paragraph at `start`.
    private func numbered(before start: Int) -> Int {
        guard let string = textStorage?.mutableString else { return 0 }
        var count = 0, at = start
        while at > 0, kind(at: at - 1) == .numbered {
            count += 1
            at = ComposerStyle.paragraph(of: string, at: at - 1).whole.location
        }
        return count
    }

    /// The boxes of the inline code's washes in `area` of the field.
    func washes(in area: NSRect) -> [NSRect] {
        guard let storage = textStorage, storage.length > 0, let layout = layoutManager, let container = textContainer else { return [] }
        let origin = textContainerOrigin
        let shown = layout.characterRange(forGlyphRange: layout.glyphRange(forBoundingRect: area.offsetBy(dx: -origin.x, dy: -origin.y), in: container), actualGlyphRange: nil)
        var boxes: [NSRect] = []
        storage.enumerateAttribute(ComposerStyle.code, in: shown) { value, range, _ in
            guard value != nil, kind(at: range.location) != .code else { return }
            var whole = NSRange()
            _ = storage.attribute(ComposerStyle.code, at: range.location, longestEffectiveRange: &whole, in: ComposerStyle.paragraph(of: storage.mutableString, at: range.location).words)
            boxes += InlineCode.boxes(of: whole, in: self)
        }
        return boxes
    }

    /// What stands beside the words in `area`, drawn under them.
    func drawDecorations(in area: NSRect) {
        let width = Double(textContainer?.size.width ?? bounds.width), room = ComposerDress.codeRoom.y
        for decoration in decorations(in: area) {
            switch decoration.kind {
            case .paragraph:
                break
            case .bullet, .numbered:
                let marker = NSAttributedString(string: decoration.ordinal.map { "\($0)." } ?? "•", attributes: [.font: NSFont.interface(.body), .foregroundColor: NSColor(look.textSecondary)])
                let end = ConversationMeasure.listIndent - ConversationMeasure.markerGap
                marker.draw(at: NSPoint(x: end - Double(marker.size().width), y: decoration.baseline - Double(NSFont.interface(.body).ascender)))
            case .quote:
                NSColor(look.separatorStrong).setFill()
                NSRect(x: 0, y: decoration.top, width: ConversationMeasure.quoteBar, height: decoration.bottom - decoration.top).fill()
            case .code:
                let top = decoration.top - (decoration.first ? room : 0), bottom = decoration.bottom + (decoration.last ? room : 0)
                Self.ground(NSRect(x: 0, y: top, width: width, height: bottom - top), top: decoration.first, bottom: decoration.last, look: look)
            }
        }
        NSColor(look.fillHover).setFill()
        for box in washes(in: area) {
            NSBezierPath(roundedRect: box, xRadius: Look.Corner.mark, yRadius: Look.Corner.mark).fill()
        }
    }

    /// One paragraph's part of a code block's ground at `box`: the well, its sides in the hairline, and its top or bottom edge
    /// with a box's corners where the block starts or ends there.
    private static func ground(_ box: NSRect, top: Bool, bottom: Bool, look: Look) {
        let radius = Look.Corner.box, edge = box.insetBy(dx: Look.hairline / 2, dy: 0)
        let high = Double(edge.minY) + (top ? Look.hairline / 2 : 0), low = Double(edge.maxY) - (bottom ? Look.hairline / 2 : 0)
        let left = Double(edge.minX), right = Double(edge.maxX)
        func outline(closed: Bool) -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: left, y: low - (bottom ? radius : 0)))
            if top {
                path.appendArc(from: NSPoint(x: left, y: high), to: NSPoint(x: right, y: high), radius: radius)
                path.appendArc(from: NSPoint(x: right, y: high), to: NSPoint(x: right, y: low), radius: radius)
            } else {
                path.line(to: NSPoint(x: left, y: high))
                if closed { path.line(to: NSPoint(x: right, y: high)) } else { path.move(to: NSPoint(x: right, y: high)) }
            }
            if bottom {
                path.appendArc(from: NSPoint(x: right, y: low), to: NSPoint(x: left, y: low), radius: radius)
                path.appendArc(from: NSPoint(x: left, y: low), to: NSPoint(x: left, y: high), radius: radius)
            } else {
                path.line(to: NSPoint(x: right, y: low))
                if closed { path.line(to: NSPoint(x: left, y: low)) }
            }
            if closed { path.close() }
            return path
        }
        NSColor(look.fillWell).setFill()
        outline(closed: true).fill()
        NSColor(look.separator).setStroke()
        let line = outline(closed: false)
        line.lineWidth = Look.hairline
        line.stroke()
    }
}

extension ComposerField: NSLayoutManagerDelegate {
    /// The words drawn in the look's ink and a link's underline in the conversation's, whatever the storage holds: a colour is
    /// never one of its attributes, so a change of look is a redraw and no edit.
    nonisolated func layoutManager(
        _: NSLayoutManager, shouldUseTemporaryAttributes attributes: [NSAttributedString.Key: Any] = [:], forDrawingToScreen _: Bool, atCharacterIndex index: Int,
        effectiveRange: NSRangePointer?
    ) -> [NSAttributedString.Key: Any]? {
        nonisolated(unsafe) let field = self
        let inks = MainActor.assumeIsolated { () -> (text: NSColor, underline: NSColor?, range: NSRange?) in
            var range = NSRange()
            let length = field.textStorage?.length ?? 0, look = field.look
            let linked = index < length && field.textStorage?.attribute(ComposerStyle.link, at: index, effectiveRange: &range) != nil
            return (NSColor(look.text), linked ? NSColor(ConversationPaint.linkUnderline(look)) : nil, index < length ? range : nil)
        }
        var drawn = attributes
        if drawn[.foregroundColor] == nil { drawn[.foregroundColor] = inks.text }
        if let underline = inks.underline { drawn[.underlineColor] = underline }
        if let range = inks.range, let effectiveRange {
            effectiveRange.pointee = effectiveRange.pointee.length > 0 ? NSIntersectionRange(effectiveRange.pointee, range) : range
        }
        return drawn
    }
}
