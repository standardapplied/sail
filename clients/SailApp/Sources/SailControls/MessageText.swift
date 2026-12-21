import AppKit
import SailChat
import SailLook

/// The conversation's type, from the approved chat (4a): `body` for the agent's text, its inline
/// code in `code` on the hover fill, links in the link's ink; headings in the body's size;
/// code blocks in `code`. Every line is as tall as its style says. A document read in it (a
/// Markdown file's preview) has `titles`, for its first headings.
@MainActor
package struct ChatInk {
    package let look: Look
    package let mono: LabelFont
    package let titles: TitleFont?
    /// The members the words it sets may name by id (``MentionTokens``), each id's name; none, no token is read.
    package let names: [String: String]
    /// The edge its paragraphs' words are set from: the reading direction's start for a person's message, natural otherwise.
    package let alignment: NSTextAlignment

    package init(look: Look, mono: LabelFont, titles: TitleFont? = nil, names: [String: String] = [:], alignment: NSTextAlignment = .natural) {
        self.look = look
        self.mono = mono
        self.titles = titles
        self.names = names
        self.alignment = alignment
    }

    /// It setting its words from `alignment`'s edge.
    package func aligned(_ alignment: NSTextAlignment) -> ChatInk {
        ChatInk(look: look, mono: mono, titles: titles, names: names, alignment: alignment)
    }

    package var bodyFont: NSFont {
        .interface(.body)
    }

    package var codeFont: NSFont {
        mono.font(.code) as NSFont
    }

    /// A heading of `level` in what the agent says, at any level: the body's size at the weight of
    /// a title in a line, since the conversation's sizes are `body`, `label`, `small` and `code`
    /// alone. In a document its first two levels are a page's titles: a sheet's, then a section's.
    package func heading(_ level: Int) -> TextSetting {
        switch (titles, level) {
        case let (titles?, 1): .title(.title, titles)
        case let (titles?, 2): .title(.heading, titles)
        default: .interface(.body.weighted(.semibold))
        }
    }

    /// Code as a block sets it.
    package var code: TextSetting {
        .mono(.code, mono)
    }

    /// The ink a line in `tone` is said in.
    package func tint(_ tone: ChatWords.Tone) -> Tint {
        switch tone {
        case .error, .needsYou: Tint(look.error)
        case .secondary: look.textSecondary
        case .tertiary: look.textTertiary
        }
    }

    /// `markdown`'s inline Markdown in `text`'s font and lines: strong, emphasis, strikethrough,
    /// code, and a link only to `http`, `https` or `mailto`, its address in its tooltip; an image is
    /// its link, never fetched; nothing is read as HTML. Code is on its wash, or plain mono in
    /// `code` where given. A mention of one of ``names`` is `@` and their name in the medium weight.
    package func inline(_ markdown: String, _ text: TextSetting, ink: Tint, code plain: Tint? = nil) -> NSAttributedString {
        let font = text.font, base = text.attributes(ink, alignment: alignment)
        let out = NSMutableAttributedString()
        for run in InlineText.runs(markdown, name: names.isEmpty ? nil : { names[$0] }) {
            var attributes = base
            if run.code, let plain {
                attributes[.font] = codeFont
                attributes[.foregroundColor] = NSColor(plain)
            } else if run.code {
                attributes.merge(InlineCode.attributes(font, mono: mono, look: look)) { $1 }
                InlineCode.pad(out, at: out.length - 1)
            } else {
                attributes[.font] = (run.mention ? font.mentioning : font).stressed(strong: run.strong, emphasis: run.emphasis)
            }
            if run.struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let url = run.link {
                attributes[.link] = url
                attributes[.foregroundColor] = NSColor(look.text)
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = NSColor(ConversationPaint.linkUnderline(look))
            }
            out.append(NSAttributedString(string: run.text, attributes: attributes))
            if run.code, plain == nil { InlineCode.pad(out, at: out.length - 1) }
        }
        if out.length > 0, out.attribute(InlineCode.wash, at: 0, effectiveRange: nil) != nil {
            let indented = text.lines(alignment)
            indented.firstLineHeadIndent = InlineCode.padding
            out.addAttribute(.paragraphStyle, value: indented, range: NSRange(location: 0, length: out.length))
        }
        return out
    }
}

/// A view of the conversation laid out at a width: it lays its parts out and says how tall it is.
@MainActor
open class Fitted: NSView {
    override open var isFlipped: Bool {
        true
    }

    /// Lays it out `width` wide; its height.
    open func fit(_ width: Double) -> Double {
        0
    }

    /// Shows `block` in place as it streams, false when it is not a block this view draws.
    open func show(_ block: MessageBlocks.Block) -> Bool {
        false
    }

    /// Below it, before the next block of the same message.
    open var after: Double {
        ConversationMeasure.blockGap
    }
}

/// A text view on the conversation's ground: its own text system, no padding, no background, and
/// the arrow cursor over it as over the rest of the pane.
@MainActor
open class ArrowTextView: NSTextView {
    public init(_ text: NSAttributedString, tracksWidth: Bool) {
        let storage = NSTextStorage(attributedString: text), layout = SelectionLayout(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = tracksWidth
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        drawsBackground = false
        textContainerInset = .zero
    }

    override public init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        nil
    }

    override open func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override open func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        NSCursor.arrow.set()
    }

    override open func cursorUpdate(with _: NSEvent) {
        NSCursor.arrow.set()
    }
}

/// Text the person can select and copy, with its links opened on a click, and inline code on its
/// wash.
@MainActor
package final class MessageText: ArrowTextView {
    /// What a copy of the selected range gives, where it is not the text as it stands.
    package var copying: ((NSRange) -> String)?
    package var pasteboard = NSPasteboard.general

    package convenience init(_ text: NSAttributedString, look: Look) {
        self.init(text, tracksWidth: false)
        paintSelection(look)
        isEditable = false
        isSelectable = true
        isVerticallyResizable = false
        isHorizontallyResizable = false
        linkTextAttributes = [:]
        delegate = self
        tip(parts: { [weak self] point in self?.link(at: point) })
    }

    /// The address of the link under `point`, in the view, and its words' box on that line: what
    /// its tooltip says over it.
    package func link(at point: NSPoint) -> (words: String, box: NSRect)? {
        guard let storage = textStorage, storage.length > 0, let layout = layoutManager, let container = textContainer else { return nil }
        let origin = textContainerOrigin, at = NSPoint(x: Double(point.x) - Double(origin.x), y: Double(point.y) - Double(origin.y))
        let glyph = layout.glyphIndex(for: at, in: container)
        guard layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(at) else { return nil }
        var range = NSRange()
        guard let url = storage.attribute(.link, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: &range) as? URL else { return nil }
        var line = NSRange()
        _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        let words = NSIntersectionRange(layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), line)
        return (url.absoluteString, layout.boundingRect(forGlyphRange: words, in: container).offsetBy(dx: origin.x, dy: origin.y))
    }

    package func show(_ text: NSAttributedString) {
        guard textStorage?.isEqual(to: text) != true else { return }
        textStorage?.setAttributedString(text)
    }

    /// Its height at `width`, lines wrapping.
    package func fit(_ width: Double) -> Double {
        textContainer?.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        guard let layout = layoutManager, let container = textContainer else { return 0 }
        layout.ensureLayout(for: container)
        let height = Double(layout.usedRect(for: container).height).rounded(.up)
        frame.size = NSSize(width: width, height: height)
        return height
    }

    /// Nothing selected in any text under `view`.
    package static func unselect(in view: NSView) {
        if let text = view as? MessageText, text.selectedRange().length > 0 { text.setSelectedRange(NSRange(location: 0, length: 0)) }
        view.subviews.forEach { unselect(in: $0) }
    }

    /// Its one line's width, unwrapped.
    package var lineWidth: Double {
        Double(textStorage?.size().width ?? 0).rounded(.up)
    }

    /// The width its text is laid out to, as the layout has it: grown by what was appended alone.
    package var laidWidth: Double {
        guard let layout = layoutManager, let container = textContainer else { return 0 }
        layout.ensureLayout(for: container)
        return Double(layout.usedRect(for: container).width).rounded(.up)
    }

    override package func copy(_ sender: Any?) {
        guard let copying else { return super.copy(sender) }
        pasteboard.clearContents()
        pasteboard.setString(copying(selectedRange()), forType: .string)
    }

    override package func draw(_ dirtyRect: NSRect) {
        InlineCode.drawWashes(in: self)
        super.draw(dirtyRect)
    }
}

extension MessageText: NSTextViewDelegate {
    package func textView(_: NSTextView, clickedOnLink link: Any, at _: Int) -> Bool {
        guard let url = (link as? URL).flatMap(InlineText.opens) else { return true }
        NSWorkspace.shared.open(url)
        return true
    }
}

/// Blocks of Markdown one under the other: a message's, a list item's, a quote's. It owns their
/// frames and remembers each block's height at the width last fitted, so a block shown again as
/// it was is neither set nor laid out again, and every block takes the width it is given.
@MainActor
package final class BlockStack: Fitted {
    package private(set) var views: [Fitted] = []
    private var shown: [MessageBlocks.Block] = []
    private var heights: [Double?] = []
    private var fittedWidth = 0.0
    /// How many times a block was laid out: once at each width, and again only once it changed.
    package private(set) var layouts = 0
    private let ink: ChatInk

    package init(_ blocks: [MessageBlocks.Block] = [], ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
        blocks.forEach { append($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    package func append(_ block: MessageBlocks.Block) {
        let view = Self.view(block, ink: ink)
        views.append(view)
        shown.append(block)
        heights.append(nil)
        addSubview(view)
    }

    /// The last `count` blocks shown as `blocks` now: one as it was left alone; one changed kept
    /// where its view shows the block in place, so a block streaming in grows by what came, else
    /// made again.
    package func replaceLast(_ count: Int, with blocks: [MessageBlocks.Block]) {
        let kept = views.count - count
        for (index, block) in blocks.enumerated() {
            let at = kept + index
            guard at < views.count else {
                append(block)
                continue
            }
            guard block != shown[at] else { continue }
            shown[at] = block
            heights[at] = nil
            guard !views[at].show(block) else { continue }
            views[at].removeFromSuperview()
            views[at] = Self.view(block, ink: ink)
            addSubview(views[at])
        }
        while views.count > kept + blocks.count {
            views.removeLast().removeFromSuperview()
            shown.removeLast()
            heights.removeLast()
        }
    }

    /// Every block shown as `blocks` now, each in place where it can be.
    package func show(_ blocks: [MessageBlocks.Block]) {
        replaceLast(views.count, with: blocks)
    }

    override package func fit(_ width: Double) -> Double {
        if width != fittedWidth {
            fittedWidth = width
            heights = heights.map { _ in nil }
        }
        var y = 0.0
        for (index, view) in views.enumerated() {
            let height: Double
            if let known = heights[index] {
                height = known
            } else {
                height = view.fit(width)
                heights[index] = height
                layouts += 1
            }
            let frame = NSRect(x: 0, y: y, width: width, height: height)
            if view.frame != frame { view.frame = frame }
            y += height + (index == views.count - 1 ? 0 : view.after)
        }
        return y
    }

    /// Its words as they are drawn, block by block, a line each: what its text views hold, in their order.
    package var said: String {
        func words(in view: NSView) -> [String] {
            (view as? NSTextView).map { [$0.string] } ?? view.subviews.flatMap(words)
        }
        return words(in: self).joined(separator: "\n")
    }

    package static func view(_ block: MessageBlocks.Block, ink: ChatInk) -> Fitted {
        switch block {
        case .paragraph, .heading: Paragraph(block, ink: ink)
        case let .code(language, text): CodeBlock(language: language, text: text, ink: ink)
        case let .list(start, items): ListBlock(start: start, items: items, ink: ink)
        case let .quote(blocks): QuoteBlock(blocks, ink: ink)
        case .rule: RuleBlock(ink: ink)
        case let .table(table): TableBlock(table, ink: ink)
        }
    }
}

/// A paragraph or a heading: its inline Markdown, wrapping.
@MainActor
package final class Paragraph: Fitted {
    package let text: MessageText
    private let ink: ChatInk
    private var level = 0

    package init(_ block: MessageBlocks.Block, ink: ChatInk) {
        self.ink = ink
        text = MessageText(NSAttributedString(), look: ink.look)
        super.init(frame: .zero)
        addSubview(text)
        _ = show(block)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package func show(_ block: MessageBlocks.Block) -> Bool {
        switch block {
        case let .paragraph(words):
            level = 0
            text.show(ink.inline(words, .interface(.body), ink: ink.look.text))
        case let .heading(level, words):
            self.level = level
            text.show(ink.inline(words, ink.heading(level), ink: ink.look.text))
        default:
            return false
        }
        return true
    }

    override package var after: Double {
        level > 0 ? 4 : ConversationMeasure.blockGap
    }

    override package func fit(_ width: Double) -> Double {
        let top = level > 0 ? Look.Space.xs : 0
        let height = text.fit(width)
        text.frame.origin = NSPoint(x: 0, y: top)
        return height + top
    }
}

/// Code in mono on a quiet surface: its language and Copy over it, the code exactly, never wrapped,
/// scrolling sideways inside its block. As it streams, what came is appended: the code before it is
/// never set or laid out again.
@MainActor
package final class CodeBlock: Fitted {
    package static let head = Look.Size.controlSmall, padding = ConversationMeasure.codePadding

    package private(set) var code = ""
    package let copy: SailButton
    package var pasteboard = NSPasteboard.general
    /// How many times its whole code was set: once, however long it streams.
    package private(set) var typeset = 0
    private let language: String
    private let title = NSTextField(labelWithString: "")
    private let text: MessageText
    private let sideways = SidewaysScroll()
    private let ink: ChatInk
    private var lines = 1

    package init(language: String, text code: String, ink: ChatInk) {
        self.language = language
        self.ink = ink
        text = MessageText(NSAttributedString(), look: ink.look)
        copy = SailButton(ChatWords.copy, kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.Corner.box
        layer?.borderWidth = Look.hairline
        layer?.backgroundColor = NSColor(ink.look.fillWell).cgColor
        layer?.borderColor = NSColor(ink.look.separator).cgColor
        title.attributedStringValue = Draw.eyebrow(language, mono: ink.mono, ink: ink.look.textTertiary)
        copy.target = self
        copy.action = #selector(copyCode)
        text.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = NSSize(width: Self.padding.x, height: Self.padding.y)
        sideways.documentView = text
        for view in [title, copy, sideways] as [NSView] {
            addSubview(view)
        }
        set(code)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package func show(_ block: MessageBlocks.Block) -> Bool {
        guard case let .code(language, code) = block, language == self.language else { return false }
        guard code.utf8.starts(with: self.code.utf8) else {
            set(code)
            return true
        }
        let tail = String(decoding: code.utf8.dropFirst(self.code.utf8.count), as: UTF8.self)
        guard !tail.isEmpty else { return true }
        self.code = code
        lines += Self.breaks(tail)
        text.textStorage?.append(said(tail))
        return true
    }

    /// The line breaks in `code`, counted in its bytes, so a tail costs what it holds.
    private static func breaks(_ code: String) -> Int {
        code.utf8.count { $0 == UInt8(ascii: "\n") }
    }

    private func set(_ code: String) {
        self.code = code
        lines = 1 + Self.breaks(code)
        text.show(said(code))
        typeset += 1
    }

    private func said(_ code: String) -> NSAttributedString {
        ink.code.said(code, ink.look.text)
    }

    @objc package func copyCode() {
        pasteboard.clearContents()
        pasteboard.setString(code, forType: .string)
    }

    override package func fit(_ width: Double) -> Double {
        let body = Double(lines) * TextStyle.code.lineHeight + 2 * Self.padding.y
        text.frame = NSRect(x: 0, y: 0, width: max(width - 2 * Look.hairline, text.laidWidth + 2 * Self.padding.x), height: body)
        sideways.frame = NSRect(x: Look.hairline, y: Self.head, width: width - 2 * Look.hairline, height: body)
        let copyWidth = Double(copy.fittingSize.width)
        copy.frame = NSRect(x: width - ConversationMeasure.codeHead.copyEnd - copyWidth, y: (Self.head - Double(copy.fittingSize.height)) / 2, width: copyWidth, height: Double(copy.fittingSize.height))
        let titleHeight = Double(title.fittingSize.height)
        title.frame = NSRect(x: ConversationMeasure.codeHead.title, y: (Self.head - titleHeight) / 2, width: max(0, width - 2 * ConversationMeasure.codeHead.title - ConversationMeasure.codeHead.copyEnd - copyWidth), height: titleHeight)
        return Self.head + body + Look.hairline
    }

    override package func draw(_: NSRect) {
        NSColor(ink.look.separator).setFill()
        NSRect(x: 0, y: Self.head, width: bounds.width, height: Look.hairline).fill()
    }

    override package var after: Double {
        ConversationMeasure.blockGap + ConversationMeasure.codeAfter
    }
}

/// A scroll view that scrolls only sideways and hands every upright scroll on to the conversation.
@MainActor
package final class SidewaysScroll: NSScrollView {
    package init() {
        super.init(frame: .zero)
        hasHorizontalScroller = true
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        drawsBackground = false
        verticalScrollElasticity = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return nextResponder?.scrollWheel(with: event) ?? () }
        super.scrollWheel(with: event)
    }
}

/// A list: each item's marker, then its blocks 20 pt in; items streaming in shown in place.
@MainActor
package final class ListBlock: Fitted {
    private var markers: [NSTextField] = []
    package private(set) var items: [BlockStack] = []
    /// A marker's height, the same for every one in the body font.
    private var markerHeight = 0.0
    private let start: Int?
    private let ink: ChatInk

    package init(start: Int?, items: [[MessageBlocks.Block]], ink: ChatInk) {
        self.start = start
        self.ink = ink
        super.init(frame: .zero)
        _ = show(.list(start: start, items: items))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package func show(_ block: MessageBlocks.Block) -> Bool {
        guard case let .list(start, shown) = block, start == self.start else { return false }
        for (index, blocks) in shown.enumerated() {
            guard index < items.count else {
                let marker = NSTextField(labelWithString: start.map { "\($0 + index)." } ?? "•")
                marker.font = ink.bodyFont
                marker.textColor = NSColor(ink.look.textSecondary)
                marker.alignment = .right
                if markers.isEmpty { markerHeight = Double(marker.fittingSize.height) }
                markers.append(marker)
                items.append(BlockStack(blocks, ink: ink))
                addSubview(marker)
                addSubview(items[index])
                continue
            }
            items[index].show(blocks)
        }
        while items.count > shown.count {
            items.removeLast().removeFromSuperview()
            markers.removeLast().removeFromSuperview()
        }
        return true
    }

    override package func fit(_ width: Double) -> Double {
        var y = 0.0
        let line = TextStyle.body.lineHeight
        for (marker, item) in zip(markers, items) {
            let height = item.fit(max(0, width - ConversationMeasure.listIndent))
            item.frame = NSRect(x: ConversationMeasure.listIndent, y: y, width: max(0, width - ConversationMeasure.listIndent), height: height)
            marker.frame = NSRect(x: 0, y: y + (line - markerHeight) / 2, width: ConversationMeasure.listIndent - ConversationMeasure.markerGap, height: markerHeight)
            y += max(height, line) + ConversationMeasure.itemLead
        }
        return max(0, y - ConversationMeasure.itemLead)
    }
}

/// A block quote: its blocks after a 2 pt rule, in the secondary ink's place.
@MainActor
package final class QuoteBlock: Fitted {
    private let blocks: BlockStack
    private let ink: ChatInk

    package init(_ blocks: [MessageBlocks.Block], ink: ChatInk) {
        self.ink = ink
        self.blocks = BlockStack(blocks, ink: ink)
        super.init(frame: .zero)
        addSubview(self.blocks)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package func show(_ block: MessageBlocks.Block) -> Bool {
        guard case let .quote(shown) = block else { return false }
        blocks.show(shown)
        return true
    }

    override package func fit(_ width: Double) -> Double {
        let height = blocks.fit(max(0, width - ConversationMeasure.quoteIndent))
        blocks.frame = NSRect(x: ConversationMeasure.quoteIndent, y: 0, width: max(0, width - ConversationMeasure.quoteIndent), height: height)
        return height
    }

    override package func draw(_: NSRect) {
        NSColor(ink.look.separatorStrong).setFill()
        NSRect(x: 0, y: 0, width: ConversationMeasure.quoteBar, height: bounds.height).fill()
    }
}

/// A thematic break: one hairline.
@MainActor
package final class RuleBlock: Fitted {
    private let ink: ChatInk

    package init(ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package func show(_ block: MessageBlocks.Block) -> Bool {
        block == .rule
    }

    override package func fit(_: Double) -> Double {
        ConversationMeasure.rule.height
    }

    override package func draw(_: NSRect) {
        NSColor(ink.look.separator).setFill()
        NSRect(x: 0, y: ConversationMeasure.rule.drop, width: bounds.width, height: Look.hairline).fill()
    }
}

/// A table as aligned columns in one text, selected and copied across its cells as tab-separated
/// rows: its head in mono capitals under a hairline, each row under a grid line, a column as wide
/// as its widest cell, sideways inside its block past the column's width. Rows streaming in are
/// appended; only the last one shown is set again, and only its line styled again unless a column
/// widened.
@MainActor
package final class TableBlock: Fitted {
    package static let cell = (x: Look.Space.s, head: ConversationMeasure.tableRow.head, row: ConversationMeasure.tableRow.body), lines = (head: TextStyle.eyebrow.lineHeight, row: TextStyle.label.lineHeight)
    /// A head cell's words as written, under the capitals it is drawn in.
    package static let written = NSAttributedString.Key("SailTableWritten")

    package let text: MessageText
    /// How many times every line was styled: once, and again only when a column widened.
    package private(set) var restyled = 0
    package let grid: TableGrid
    private let sideways = SidewaysScroll()
    private let ink: ChatInk
    private let table: (header: [String], alignments: [MessageBlocks.Table.Alignment])
    private var rows: [[String]] = []
    private var widths: [Double]
    /// Where the last row shown starts in the text, the one that may still grow.
    private var last = 0

    package init(_ table: MessageBlocks.Table, ink: ChatInk) {
        self.ink = ink
        text = MessageText(NSAttributedString(), look: ink.look)
        self.table = (table.header, table.alignments)
        grid = TableGrid(ink: ink)
        let head = table.header.map(Self.oneLine).map {
            let cell = NSMutableAttributedString(attributedString: Draw.eyebrow($0, mono: ink.mono, ink: ink.look.textTertiary))
            cell.addAttribute(Self.written, value: $0, range: NSRange(location: 0, length: cell.length))
            return cell
        }
        widths = table.header.map { _ in 0 }
        super.init(frame: .zero)
        text.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = NSSize(width: 0, height: (Self.cell.head - Self.lines.head) / 2)
        var widened = false
        text.textStorage?.setAttributedString(line(head, first: true, widened: &widened))
        last = text.textStorage?.length ?? 0
        text.copying = { [weak self] range in self?.copied(range) ?? "" }
        grid.addSubview(text)
        sideways.documentView = grid
        addSubview(sideways)
        set(table.rows, from: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// A cell's words on one line of the text: a tab in them would start another column.
    private static func oneLine(_ words: String) -> String {
        words.replacingOccurrences(of: "\t", with: " ")
    }

    /// The same table with rows added or its last row grown, in place; one with fewer rows is
    /// made again.
    override package func show(_ block: MessageBlocks.Block) -> Bool {
        guard case let .table(shown) = block, shown.header == table.header, shown.alignments == table.alignments, shown.rows.count >= rows.count else { return false }
        let from = max(0, rows.count - 1)
        guard shown.rows.prefix(from).elementsEqual(rows.prefix(from)) else { return false }
        if !shown.rows.dropFirst(from).elementsEqual(rows.dropFirst(from)) { set(shown.rows, from: from) }
        return true
    }

    /// `all` shown, row `from` on set anew after the rows kept, its lines on the columns' stops.
    private func set(_ all: [[String]], from: Int) {
        guard let storage = text.textStorage else { return }
        let at = from < rows.count ? last : storage.length, tail = NSMutableAttributedString()
        var widened = false
        for row in all.dropFirst(from) {
            last = at + tail.length
            tail.append(line(row.map { ink.inline(Self.oneLine($0), .interface(.label), ink: ink.look.text) }, first: false, widened: &widened))
        }
        storage.replaceCharacters(in: NSRange(location: at, length: storage.length - at), with: tail)
        rows = all
        style(from: at, every: widened)
        grid.rows = rows.count
    }

    /// The lines from `from` on their columns' stops, or every line when the columns changed or
    /// the head is among them.
    private func style(from: Int, every: Bool) {
        guard let storage = text.textStorage else { return }
        let body = min(storage.mutableString.range(of: "\n").location, storage.length), start = every || from <= body ? 0 : from
        if start == 0 {
            restyled += 1
            storage.addAttribute(.paragraphStyle, value: style(Self.lines.head, in: Self.cell.head), range: NSRange(location: 0, length: body))
        }
        let firstRow = max(start, body)
        if firstRow < storage.length { storage.addAttribute(.paragraphStyle, value: style(Self.lines.row, in: Self.cell.row), range: NSRange(location: firstRow, length: storage.length - firstRow)) }
    }

    /// `cells` as one line, each after a tab; the columns widened to hold them, `widened` set when
    /// one was.
    private func line(_ cells: [NSAttributedString], first: Bool, widened: inout Bool) -> NSAttributedString {
        let font: [NSAttributedString.Key: Any] = (cells.first { $0.length > 0 }?.attribute(.font, at: 0, effectiveRange: nil)).map { [.font: $0] } ?? [:]
        let line = NSMutableAttributedString(string: first ? "" : "\n", attributes: font)
        for (index, cell) in cells.enumerated() where index < widths.count {
            let width = Double(cell.size().width).rounded(.up) + 2 * Self.cell.x
            if width > widths[index] {
                widths[index] = width
                widened = true
            }
            line.append(NSAttributedString(string: "\t", attributes: font))
            line.append(cell)
        }
        return line
    }

    /// `range` of the text as tab-separated rows: no tab before a line's first cell, a head cell
    /// copied whole as written.
    package func copied(_ range: NSRange) -> String {
        guard let storage = text.textStorage else { return "" }
        let whole = NSRange(location: 0, length: storage.length), copied = NSMutableString()
        storage.enumerateAttribute(Self.written, in: NSIntersectionRange(range, whole)) { written, run, _ in
            var cell = NSRange()
            _ = storage.attribute(Self.written, at: run.location, longestEffectiveRange: &cell, in: whole)
            copied.append((written as? String).flatMap { NSEqualRanges(cell, run) ? $0 : nil } ?? storage.attributedSubstring(from: run).string)
        }
        return (copied as String).components(separatedBy: "\n").map { $0.hasPrefix("\t") ? String($0.dropFirst()) : $0 }.joined(separator: "\n")
    }

    /// A line `line` tall, centred in a row `height` tall, the next row's line as far below as
    /// centres it; its tabs on the columns.
    private func style(_ line: Double, in height: Double) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = line
        style.maximumLineHeight = line
        style.paragraphSpacing = (height - line) / 2 + (Self.cell.row - Self.lines.row) / 2
        var x = 0.0
        style.tabStops = zip(widths, table.alignments).map { width, alignment in
            defer { x += width }
            return switch alignment {
            case .right: NSTextTab(textAlignment: .right, location: x + width - Self.cell.x)
            case .center: NSTextTab(textAlignment: .center, location: x + width / 2)
            case .left, .none: NSTextTab(textAlignment: .left, location: x + Self.cell.x)
            }
        }
        return style
    }

    override package func fit(_ width: Double) -> Double {
        let height = Self.cell.head + Double(rows.count) * Self.cell.row
        grid.frame = NSRect(x: 0, y: 0, width: max(width, widths.reduce(0, +)), height: height)
        text.frame = grid.bounds
        sideways.frame = NSRect(x: 0, y: 0, width: width, height: height)
        return height
    }
}

/// A table's ground: a hairline under its head and a grid line under each row.
@MainActor
package final class TableGrid: NSView {
    package var rows = 0 {
        didSet { needsDisplay = true }
    }

    private let ink: ChatInk

    package init(ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The lines that cross `dirty`, the head's hairline first: what a repaint of it draws.
    package func lines(crossing dirty: NSRect) -> Range<Int> {
        let first = max(0, Int(((Double(dirty.minY) - TableBlock.cell.head) / TableBlock.cell.row).rounded(.down)))
        let end = min(rows + 1, Int(((Double(dirty.maxY) - TableBlock.cell.head + Look.hairline) / TableBlock.cell.row).rounded(.up)))
        return first ..< max(first, end)
    }

    override package func draw(_ dirty: NSRect) {
        for index in lines(crossing: dirty) {
            let y = TableBlock.cell.head + Double(index) * TableBlock.cell.row
            NSColor(index == 0 ? ink.look.separator : ink.look.gridLine).setFill()
            NSRect(x: 0, y: y - Look.hairline, width: bounds.width, height: Look.hairline).fill()
        }
    }
}
