import AppKit
import SailChat
import SailControls
import SailLook

/// The conversation's type, from the approved chat (4a): SF 14 on 1.6 for the agent's text, its
/// inline code in mono 12.5 on the hover fill, links in the accent's text ink; headings in three
/// sizes; code blocks in mono 12 on 1.6.
@MainActor
struct ChatInk {
    let look: Look
    let mono: LabelFont

    static let body = 14.0, bodyLine = 1.6, said = 1.55, gap = 8.0, listIndent = 20.0
    /// How far past its frame's edge a label's cell draws its first glyph, and short of its far edge
    /// its last: its padding.
    static let labelPadding = 2.0
    /// Inline code's wash, drawn by ``MessageText`` around its glyphs, as the `code` rule's 3 pt
    /// corners on 1 by 4 pt of padding, rather than a line-tall background.
    static let code = NSAttributedString.Key("SailChatCode"), codePadding = 4.0

    var bodyFont: NSFont {
        .systemFont(ofSize: Self.body)
    }

    func codeFont(_ points: Double = 12.5) -> NSFont {
        mono.font(points, .regular) as NSFont
    }

    func heading(_ level: Int) -> NSFont {
        .systemFont(ofSize: level == 1 ? Look.Step.title3.points : level == 2 ? Look.Step.headline.points : Self.body, weight: .semibold)
    }

    /// Lines `font` tall at `line` times its size.
    func style(_ font: NSFont, line: Double) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = (Double(font.pointSize) * line).rounded()
        style.maximumLineHeight = style.minimumLineHeight
        return style
    }

    /// The ink a line in `tone` is said in.
    func tint(_ tone: ChatWords.Tone) -> Tint {
        switch tone {
        case .error: Tint(look.error)
        case .secondary: look.textSecondary
        case .tertiary: look.textTertiary
        }
    }

    /// `text` centred, lines `line` times its size.
    func centred(_ text: String, _ font: NSFont, _ ink: Tint, line: Double) -> NSAttributedString {
        let centred = style(font, line: line).mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        centred.alignment = .center
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(ink), .paragraphStyle: centred])
    }

    /// `markdown`'s inline Markdown in `font`: strong, emphasis, strikethrough, code, and a link only
    /// to `http`, `https` or `mailto`, its address in its tooltip; an image is its link, never
    /// fetched; nothing is read as HTML. Code is on its wash, or plain mono in `code` where given.
    func inline(_ markdown: String, _ font: NSFont, ink: Tint, line: Double = ChatInk.bodyLine, code plain: Tint? = nil) -> NSAttributedString {
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(ink), .paragraphStyle: style(font, line: line)]
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return NSAttributedString(string: markdown, attributes: base) }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            var attributes = base
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code), let plain {
                attributes[.font] = codeFont(Double(font.pointSize) - 0.5)
                attributes[.foregroundColor] = NSColor(plain)
            } else if intent.contains(.code) {
                attributes[.font] = codeFont(Double(font.pointSize) - 1.5)
                attributes[Self.code] = NSColor(look.fillPressed)
                padAfterTheLast(out)
            } else {
                attributes[.font] = styled(font, strong: intent.contains(.stronglyEmphasized), emphasis: intent.contains(.emphasized))
            }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let url = (run.link ?? run.imageURL).flatMap(Self.opens) {
                attributes[.link] = url
                attributes[.foregroundColor] = NSColor(look.accentText)
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = NSColor(Tint(look.accentText, alpha: 0.35))
            }
            out.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
            if intent.contains(.code), plain == nil { padAfterTheLast(out) }
        }
        if out.length > 0, out.attribute(Self.code, at: 0, effectiveRange: nil) != nil {
            let indented = style(font, line: line).mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            indented.firstLineHeadIndent = Self.codePadding
            out.addAttribute(.paragraphStyle, value: indented, range: NSRange(location: 0, length: out.length))
        }
        return out
    }

    /// Inline code's padding, as room after the character before it and after its own last; at the
    /// start of the text its first line is indented instead.
    private func padAfterTheLast(_ out: NSMutableAttributedString) {
        guard out.length > 0 else { return }
        out.addAttribute(.kern, value: Self.codePadding, range: NSRange(location: out.length - 1, length: 1))
    }

    /// A link the conversation opens: `http`, `https` or `mailto` alone.
    static func opens(_ url: URL) -> URL? {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? url : nil
    }

    private func styled(_ font: NSFont, strong: Bool, emphasis: Bool) -> NSFont {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if strong { traits.insert(.bold) }
        if emphasis { traits.insert(.italic) }
        guard !traits.isEmpty else { return font }
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits)), size: font.pointSize) ?? font
    }
}

/// A view of the conversation laid out at a width: it lays its parts out and says how tall it is.
@MainActor
class Fitted: NSView {
    override var isFlipped: Bool {
        true
    }

    /// Lays it out `width` wide; its height.
    func fit(_ width: Double) -> Double {
        0
    }

    /// Shows `block` in place as it streams, false when it is not a block this view draws.
    func show(_ block: MessageBlocks.Block) -> Bool {
        false
    }

    /// Below it, before the next block of the same message.
    var after: Double {
        ChatInk.gap
    }
}

/// A text view on the conversation's ground: its own text system, no padding, no background, and
/// the arrow cursor over it as over the rest of the pane.
@MainActor
class ArrowTextView: NSTextView {
    init(_ text: NSAttributedString, tracksWidth: Bool) {
        let storage = NSTextStorage(attributedString: text), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = tracksWidth
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        drawsBackground = false
        textContainerInset = .zero
    }

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        NSCursor.arrow.set()
    }

    override func cursorUpdate(with _: NSEvent) {
        NSCursor.arrow.set()
    }
}

/// Text the person can select and copy, with its links opened on a click, and inline code on its
/// wash.
@MainActor
final class MessageText: ArrowTextView {
    /// What a copy of the selected range gives, where it is not the text as it stands.
    var copying: ((NSRange) -> String)?
    var pasteboard = NSPasteboard.general

    convenience init(_ text: NSAttributedString) {
        self.init(text, tracksWidth: false)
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
    func link(at point: NSPoint) -> (words: String, box: NSRect)? {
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

    func show(_ text: NSAttributedString) {
        guard textStorage?.isEqual(to: text) != true else { return }
        textStorage?.setAttributedString(text)
    }

    /// Its height at `width`, lines wrapping.
    func fit(_ width: Double) -> Double {
        textContainer?.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        guard let layout = layoutManager, let container = textContainer else { return 0 }
        layout.ensureLayout(for: container)
        let height = Double(layout.usedRect(for: container).height).rounded(.up)
        frame.size = NSSize(width: width, height: height)
        return height
    }

    /// Its one line's width, unwrapped.
    var lineWidth: Double {
        Double(textStorage?.size().width ?? 0).rounded(.up)
    }

    /// The width its text is laid out to, as the layout has it: grown by what was appended alone.
    var laidWidth: Double {
        guard let layout = layoutManager, let container = textContainer else { return 0 }
        layout.ensureLayout(for: container)
        return Double(layout.usedRect(for: container).width).rounded(.up)
    }

    override func copy(_ sender: Any?) {
        guard let copying else { return super.copy(sender) }
        pasteboard.clearContents()
        pasteboard.setString(copying(selectedRange()), forType: .string)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (box, wash) in codeWashes {
            wash.setFill()
            NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
        }
        super.draw(dirtyRect)
    }

    /// Each run of inline code's wash, line by line: its glyphs and their padding, as tall as its
    /// font and a point more each way, never the line's height.
    var codeWashes: [(box: NSRect, wash: NSColor)] {
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer else { return [] }
        var washes: [(box: NSRect, wash: NSColor)] = []
        let origin = textContainerOrigin
        storage.enumerateAttribute(ChatInk.code, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let wash = value as? NSColor, let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, line, _ in
                let part = NSIntersectionRange(glyphs, line)
                guard part.length > 0 else { return }
                let box = layout.boundingRect(forGlyphRange: part, in: container), baseline = Double(fragment.minY) + Double(layout.location(forGlyphAt: part.location).y)
                washes.append((NSRect(
                    x: Double(box.minX) - ChatInk.codePadding + Double(origin.x), y: baseline - Double(font.ascender) - 1 + Double(origin.y),
                    width: Double(box.width) + ChatInk.codePadding, height: Double(font.ascender - font.descender) + 2
                ), wash))
            }
        }
        return washes
    }
}

extension MessageText: NSTextViewDelegate {
    func textView(_: NSTextView, clickedOnLink link: Any, at _: Int) -> Bool {
        guard let url = (link as? URL).flatMap(ChatInk.opens) else { return true }
        NSWorkspace.shared.open(url)
        return true
    }
}

/// Blocks of Markdown one under the other: a message's, a list item's, a quote's. It owns their
/// frames and remembers each block's height at the width last fitted, so a block shown again as
/// it was is neither set nor laid out again, and every block takes the width it is given.
@MainActor
final class BlockStack: Fitted {
    private(set) var views: [Fitted] = []
    private var shown: [MessageBlocks.Block] = []
    private var heights: [Double?] = []
    private var fittedWidth = 0.0
    /// How many times a block was laid out: once at each width, and again only once it changed.
    private(set) var layouts = 0
    private let ink: ChatInk

    init(_ blocks: [MessageBlocks.Block] = [], ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
        blocks.forEach { append($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func append(_ block: MessageBlocks.Block) {
        let view = Self.view(block, ink: ink)
        views.append(view)
        shown.append(block)
        heights.append(nil)
        addSubview(view)
    }

    /// The last `count` blocks shown as `blocks` now: one as it was left alone; one changed kept
    /// where its view shows the block in place, so a block streaming in grows by what came, else
    /// made again.
    func replaceLast(_ count: Int, with blocks: [MessageBlocks.Block]) {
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
    func show(_ blocks: [MessageBlocks.Block]) {
        replaceLast(views.count, with: blocks)
    }

    override func fit(_ width: Double) -> Double {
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

    static func view(_ block: MessageBlocks.Block, ink: ChatInk) -> Fitted {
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
final class Paragraph: Fitted {
    let text: MessageText
    private let ink: ChatInk
    private var level = 0

    init(_ block: MessageBlocks.Block, ink: ChatInk) {
        self.ink = ink
        text = MessageText(NSAttributedString())
        super.init(frame: .zero)
        addSubview(text)
        _ = show(block)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ block: MessageBlocks.Block) -> Bool {
        switch block {
        case let .paragraph(words):
            level = 0
            text.show(ink.inline(words, ink.bodyFont, ink: ink.look.text))
        case let .heading(level, words):
            self.level = level
            text.show(ink.inline(words, ink.heading(level), ink: ink.look.text, line: 1.4))
        default:
            return false
        }
        return true
    }

    override var after: Double {
        level > 0 ? 4 : ChatInk.gap
    }

    override func fit(_ width: Double) -> Double {
        let top = level > 0 ? 4.0 : 0
        let height = text.fit(width)
        text.frame.origin = NSPoint(x: 0, y: top)
        return height + top
    }
}

/// Code in mono on a quiet surface: its language and Copy over it, the code exactly, never wrapped,
/// scrolling sideways inside its block. As it streams, what came is appended: the code before it is
/// never set or laid out again.
@MainActor
final class CodeBlock: Fitted {
    static let head = 28.0, padding = (x: 12.0, y: 9.0), line = 1.6

    private(set) var code = ""
    let copy: SailButton
    var pasteboard = NSPasteboard.general
    /// How many times its whole code was set: once, however long it streams.
    private(set) var typeset = 0
    private let language: String
    private let title = NSTextField(labelWithString: "")
    private let text = MessageText(NSAttributedString())
    private let sideways = SidewaysScroll()
    private let ink: ChatInk
    private var lines = 1

    init(language: String, text code: String, ink: ChatInk) {
        self.language = language
        self.ink = ink
        copy = SailButton("Copy", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.contentRadius
        layer?.borderWidth = Look.hairline
        layer?.backgroundColor = NSColor(ink.look.surface).cgColor
        layer?.borderColor = NSColor(ink.look.separator).cgColor
        title.stringValue = language
        title.font = ink.codeFont(10.5)
        title.textColor = NSColor(ink.look.textTertiary)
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

    override func show(_ block: MessageBlocks.Block) -> Bool {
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
        let font = ink.codeFont(12)
        return NSAttributedString(string: code, attributes: [.font: font, .foregroundColor: NSColor(ink.look.text), .paragraphStyle: ink.style(font, line: Self.line)])
    }

    @objc func copyCode() {
        pasteboard.clearContents()
        pasteboard.setString(code, forType: .string)
    }

    override func fit(_ width: Double) -> Double {
        let body = Double(lines) * (12 * Self.line).rounded() + 2 * Self.padding.y
        text.frame = NSRect(x: 0, y: 0, width: max(width - 2, text.laidWidth + 2 * Self.padding.x), height: body)
        sideways.frame = NSRect(x: 1, y: Self.head, width: width - 2, height: body)
        let copyWidth = Double(copy.fittingSize.width)
        copy.frame = NSRect(x: width - 6 - copyWidth, y: (Self.head - Double(copy.fittingSize.height)) / 2, width: copyWidth, height: Double(copy.fittingSize.height))
        let titleHeight = Double(title.fittingSize.height)
        title.frame = NSRect(x: 10, y: (Self.head - titleHeight) / 2, width: max(0, width - 26 - copyWidth), height: titleHeight)
        return Self.head + body + 1
    }

    override func draw(_: NSRect) {
        NSColor(ink.look.separator).setFill()
        NSRect(x: 0, y: Self.head, width: bounds.width, height: Look.hairline).fill()
    }

    override var after: Double {
        ChatInk.gap + 4
    }
}

/// A scroll view that scrolls only sideways and hands every upright scroll on to the conversation.
@MainActor
final class SidewaysScroll: NSScrollView {
    init() {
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

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return nextResponder?.scrollWheel(with: event) ?? () }
        super.scrollWheel(with: event)
    }
}

/// A list: each item's marker, then its blocks 20 pt in; items streaming in shown in place.
@MainActor
final class ListBlock: Fitted {
    private var markers: [NSTextField] = []
    private(set) var items: [BlockStack] = []
    /// A marker's height, the same for every one in the body font.
    private var markerHeight = 0.0
    private let start: Int?
    private let ink: ChatInk

    init(start: Int?, items: [[MessageBlocks.Block]], ink: ChatInk) {
        self.start = start
        self.ink = ink
        super.init(frame: .zero)
        _ = show(.list(start: start, items: items))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ block: MessageBlocks.Block) -> Bool {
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

    override func fit(_ width: Double) -> Double {
        var y = 0.0
        let line = (ChatInk.body * ChatInk.bodyLine).rounded()
        for (marker, item) in zip(markers, items) {
            let height = item.fit(max(0, width - ChatInk.listIndent))
            item.frame = NSRect(x: ChatInk.listIndent, y: y, width: max(0, width - ChatInk.listIndent), height: height)
            marker.frame = NSRect(x: 0, y: y + (line - markerHeight) / 2, width: ChatInk.listIndent - 6, height: markerHeight)
            y += max(height, line) + 2
        }
        return max(0, y - 2)
    }
}

/// A block quote: its blocks after a 2 pt rule, in the secondary ink's place.
@MainActor
final class QuoteBlock: Fitted {
    private let blocks: BlockStack
    private let ink: ChatInk

    init(_ blocks: [MessageBlocks.Block], ink: ChatInk) {
        self.ink = ink
        self.blocks = BlockStack(blocks, ink: ink)
        super.init(frame: .zero)
        addSubview(self.blocks)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ block: MessageBlocks.Block) -> Bool {
        guard case let .quote(shown) = block else { return false }
        blocks.show(shown)
        return true
    }

    override func fit(_ width: Double) -> Double {
        let height = blocks.fit(max(0, width - 14))
        blocks.frame = NSRect(x: 14, y: 0, width: max(0, width - 14), height: height)
        return height
    }

    override func draw(_: NSRect) {
        NSColor(ink.look.separatorStrong).setFill()
        NSRect(x: 0, y: 0, width: 2, height: bounds.height).fill()
    }
}

/// A thematic break: one hairline.
@MainActor
final class RuleBlock: Fitted {
    private let ink: ChatInk

    init(ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func show(_ block: MessageBlocks.Block) -> Bool {
        block == .rule
    }

    override func fit(_: Double) -> Double {
        9
    }

    override func draw(_: NSRect) {
        NSColor(ink.look.separator).setFill()
        NSRect(x: 0, y: 4, width: bounds.width, height: Look.hairline).fill()
    }
}

/// A table as aligned columns in one text, selected and copied across its cells as tab-separated
/// rows: its head in mono capitals under a hairline, each row under a grid line, a column as wide
/// as its widest cell, sideways inside its block past the column's width. Rows streaming in are
/// appended; only the last one shown is set again, and only its line styled again unless a column
/// widened.
@MainActor
final class TableBlock: Fitted {
    static let cell = (x: 8.0, head: 24.0, row: 30.0), lines = (head: 13.0, row: 16.0)
    /// A head cell's words as written, under the capitals it is drawn in.
    static let written = NSAttributedString.Key("SailTableWritten")

    let text = MessageText(NSAttributedString())
    /// How many times every line was styled: once, and again only when a column widened.
    private(set) var restyled = 0
    let grid: TableGrid
    private let sideways = SidewaysScroll()
    private let ink: ChatInk
    private let table: (header: [String], alignments: [MessageBlocks.Table.Alignment])
    private var rows: [[String]] = []
    private var widths: [Double]
    /// Where the last row shown starts in the text, the one that may still grow.
    private var last = 0

    init(_ table: MessageBlocks.Table, ink: ChatInk) {
        self.ink = ink
        self.table = (table.header, table.alignments)
        grid = TableGrid(ink: ink)
        let head = table.header.map(Self.oneLine).map {
            NSAttributedString(string: $0.uppercased(), attributes: [.font: ink.codeFont(10), .foregroundColor: NSColor(ink.look.textTertiary), .kern: 1.0, Self.written: $0])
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
    override func show(_ block: MessageBlocks.Block) -> Bool {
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
            tail.append(line(row.map { ink.inline(Self.oneLine($0), .systemFont(ofSize: 12.5), ink: ink.look.text, line: 1) }, first: false, widened: &widened))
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
    func copied(_ range: NSRange) -> String {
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

    override func fit(_ width: Double) -> Double {
        let height = Self.cell.head + Double(rows.count) * Self.cell.row
        grid.frame = NSRect(x: 0, y: 0, width: max(width, widths.reduce(0, +)), height: height)
        text.frame = grid.bounds
        sideways.frame = NSRect(x: 0, y: 0, width: width, height: height)
        return height
    }
}

/// A table's ground: a hairline under its head and a grid line under each row.
@MainActor
final class TableGrid: NSView {
    var rows = 0 {
        didSet { needsDisplay = true }
    }

    private let ink: ChatInk

    init(ink: ChatInk) {
        self.ink = ink
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// The lines that cross `dirty`, the head's hairline first: what a repaint of it draws.
    func lines(crossing dirty: NSRect) -> Range<Int> {
        let first = max(0, Int(((Double(dirty.minY) - TableBlock.cell.head) / TableBlock.cell.row).rounded(.down)))
        let end = min(rows + 1, Int(((Double(dirty.maxY) - TableBlock.cell.head + Look.hairline) / TableBlock.cell.row).rounded(.up)))
        return first ..< max(first, end)
    }

    override func draw(_ dirty: NSRect) {
        for index in lines(crossing: dirty) {
            let y = TableBlock.cell.head + Double(index) * TableBlock.cell.row
            NSColor(index == 0 ? ink.look.separator : ink.look.gridLine).setFill()
            NSRect(x: 0, y: y - Look.hairline, width: bounds.width, height: Look.hairline).fill()
        }
    }
}
