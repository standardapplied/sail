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

    /// `text` centred, lines `line` times its size.
    func centred(_ text: String, _ font: NSFont, _ ink: Tint, line: Double) -> NSAttributedString {
        let centred = style(font, line: line).mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        centred.alignment = .center
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(ink), .paragraphStyle: centred])
    }

    /// `markdown`'s inline Markdown in `font`: strong, emphasis, strikethrough, code, and a link only
    /// to `http`, `https` or `mailto`, its address in its tooltip; an image is its link, never
    /// fetched; nothing is read as HTML.
    func inline(_ markdown: String, _ font: NSFont, ink: Tint, line: Double = ChatInk.bodyLine) -> NSAttributedString {
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(ink), .paragraphStyle: style(font, line: line)]
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return NSAttributedString(string: markdown, attributes: base) }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            var attributes = base
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                attributes[.font] = codeFont(Double(font.pointSize) - 1.5)
                attributes[.backgroundColor] = NSColor(look.fillPressed)
            } else {
                attributes[.font] = styled(font, strong: intent.contains(.stronglyEmphasized), emphasis: intent.contains(.emphasized))
            }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let url = (run.link ?? run.imageURL).flatMap(Self.opens) {
                attributes[.link] = url
                attributes[.toolTip] = url.absoluteString
                attributes[.foregroundColor] = NSColor(look.accentText)
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = NSColor(Tint(look.accentText, alpha: 0.35))
            }
            out.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return out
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

    /// Below it, before the next block of the same message.
    var after: Double {
        ChatInk.gap
    }
}

/// Text the person can select and copy, with its links opened on a click, and the arrow cursor.
@MainActor
final class MessageText: NSTextView {
    init(_ text: NSAttributedString) {
        let storage = NSTextStorage(attributedString: text), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        linkTextAttributes = [:]
        delegate = self
    }

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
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

extension MessageText: NSTextViewDelegate {
    func textView(_: NSTextView, clickedOnLink link: Any, at _: Int) -> Bool {
        guard let url = (link as? URL).flatMap(ChatInk.opens) else { return true }
        NSWorkspace.shared.open(url)
        return true
    }
}

/// Blocks of Markdown one under the other: a message's, a list item's, a quote's.
@MainActor
final class BlockStack: Fitted {
    private(set) var views: [Fitted] = []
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
        addSubview(view)
    }

    /// The last `count` blocks shown as `blocks` now: each kept where it is the same kind of block,
    /// so only its text changes, else made again.
    func replaceLast(_ count: Int, with blocks: [MessageBlocks.Block]) {
        let kept = views.count - count
        for (index, block) in blocks.enumerated() {
            let at = kept + index
            if at < views.count, (views[at] as? Paragraph)?.show(block) == true { continue }
            if at < views.count {
                views[at].removeFromSuperview()
                views[at] = Self.view(block, ink: ink)
                addSubview(views[at])
            } else {
                append(block)
            }
        }
        while views.count > kept + blocks.count {
            views.removeLast().removeFromSuperview()
        }
    }

    override func fit(_ width: Double) -> Double {
        var y = 0.0
        for (index, view) in views.enumerated() {
            let height = view.fit(width)
            view.frame = NSRect(x: 0, y: y, width: width, height: height)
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

    /// Shows `block` when it is a paragraph or a heading; false for any other.
    func show(_ block: MessageBlocks.Block) -> Bool {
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
/// scrolling sideways inside its block.
@MainActor
final class CodeBlock: Fitted {
    static let head = 28.0, padding = (x: 12.0, y: 9.0), line = 1.6

    let code: String
    let copy: SailButton
    private let language = NSTextField(labelWithString: "")
    private let text: MessageText
    private let sideways = SidewaysScroll()
    private let ink: ChatInk
    private let lines: Int

    init(language: String, text code: String, ink: ChatInk) {
        self.code = code
        self.ink = ink
        lines = max(1, code.split(separator: "\n", omittingEmptySubsequences: false).count)
        let font = ink.codeFont(12)
        text = MessageText(NSAttributedString(string: code, attributes: [.font: font, .foregroundColor: NSColor(ink.look.text), .paragraphStyle: ink.style(font, line: Self.line)]))
        copy = SailButton("Copy", kind: .quiet, size: .small, look: ink.look, target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.contentRadius
        layer?.borderWidth = Look.hairline
        layer?.backgroundColor = NSColor(ink.look.surface).cgColor
        layer?.borderColor = NSColor(ink.look.separator).cgColor
        self.language.stringValue = language
        self.language.font = ink.codeFont(10.5)
        self.language.textColor = NSColor(ink.look.textTertiary)
        copy.target = self
        copy.action = #selector(copyCode)
        sideways.documentView = text
        for view in [self.language, copy, sideways] as [NSView] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    @objc func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
    }

    override func fit(_ width: Double) -> Double {
        let lineHeight = (12 * Self.line).rounded()
        let body = Double(lines) * lineHeight + 2 * Self.padding.y
        let wide = text.lineWidth + 2 * Self.padding.x
        text.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = NSSize(width: Self.padding.x, height: Self.padding.y)
        text.frame = NSRect(x: 0, y: 0, width: max(width - 2, wide), height: body)
        sideways.frame = NSRect(x: 1, y: Self.head, width: width - 2, height: body)
        let copyWidth = Double(copy.fittingSize.width)
        copy.frame = NSRect(x: width - 6 - copyWidth, y: (Self.head - Double(copy.fittingSize.height)) / 2, width: copyWidth, height: Double(copy.fittingSize.height))
        let languageHeight = Double(language.fittingSize.height)
        language.frame = NSRect(x: 10, y: (Self.head - languageHeight) / 2, width: max(0, width - 26 - copyWidth), height: languageHeight)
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

/// A list: each item's marker, then its blocks 20 pt in.
@MainActor
final class ListBlock: Fitted {
    private let markers: [NSTextField]
    private let items: [BlockStack]

    init(start: Int?, items: [[MessageBlocks.Block]], ink: ChatInk) {
        markers = items.indices.map { index in
            let marker = NSTextField(labelWithString: start.map { "\($0 + index)." } ?? "•")
            marker.font = ink.bodyFont
            marker.textColor = NSColor(ink.look.textSecondary)
            marker.alignment = .right
            return marker
        }
        self.items = items.map { BlockStack($0, ink: ink) }
        super.init(frame: .zero)
        (markers + self.items as [NSView]).forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func fit(_ width: Double) -> Double {
        var y = 0.0
        let line = (ChatInk.body * ChatInk.bodyLine).rounded()
        for (marker, item) in zip(markers, items) {
            let height = item.fit(max(0, width - ChatInk.listIndent))
            item.frame = NSRect(x: ChatInk.listIndent, y: y, width: max(0, width - ChatInk.listIndent), height: height)
            let markerHeight = Double(marker.fittingSize.height)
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

    override func fit(_: Double) -> Double {
        9
    }

    override func draw(_: NSRect) {
        NSColor(ink.look.separator).setFill()
        NSRect(x: 0, y: 4, width: bounds.width, height: Look.hairline).fill()
    }
}

/// A table as aligned columns: its head in mono capitals under a hairline, each row under a grid
/// line, a column as wide as its widest cell; sideways inside its block past the column's width.
@MainActor
final class TableBlock: Fitted {
    static let cell = (x: 8.0, head: 24.0, row: 30.0)

    private let sideways = SidewaysScroll()
    private let grid: TableGrid

    init(_ table: MessageBlocks.Table, ink: ChatInk) {
        grid = TableGrid(table, ink: ink)
        super.init(frame: .zero)
        sideways.documentView = grid
        addSubview(sideways)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func fit(_ width: Double) -> Double {
        let size = grid.size(least: width)
        grid.frame = NSRect(origin: .zero, size: size)
        sideways.frame = NSRect(x: 0, y: 0, width: width, height: size.height)
        return size.height
    }
}

@MainActor
final class TableGrid: NSView {
    /// Its cells, each a label that can be selected and copied, row by row, the head first.
    let cells: [[NSTextField]]
    private let alignments: [MessageBlocks.Table.Alignment]
    private let ink: ChatInk
    private var widths: [Double] = []

    init(_ table: MessageBlocks.Table, ink: ChatInk) {
        self.ink = ink
        alignments = table.alignments
        let head = ink.codeFont(10)
        let body = NSFont.systemFont(ofSize: 12.5)
        let words = [table.header.map { NSAttributedString(string: $0.uppercased(), attributes: [.font: head, .foregroundColor: NSColor(ink.look.textTertiary), .kern: 1.0]) }]
            + table.rows.map { $0.map { ink.inline($0, body, ink: ink.look.text, line: 1.4) } }
        cells = words.map { row in
            row.map { said in
                let cell = Words.wrapping(copyable: true)
                cell.attributedStringValue = said
                cell.maximumNumberOfLines = 1
                return cell
            }
        }
        super.init(frame: .zero)
        cells.joined().forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    /// Its size at least `width` wide, its cells laid out in it: a column as wide as its widest cell.
    func size(least width: Double) -> NSSize {
        let columns = cells.first?.count ?? 0
        widths = (0 ..< columns).map { column in
            (cells.map { Double($0[column].fittingSize.width).rounded(.up) }.max() ?? 0) + 2 * TableBlock.cell.x
        }
        var y = 0.0
        for (index, row) in cells.enumerated() {
            let height = index == 0 ? TableBlock.cell.head : TableBlock.cell.row
            var x = 0.0
            for (column, cell) in row.enumerated() {
                let room = widths[column] - 2 * TableBlock.cell.x, size = cell.fittingSize
                let shift: Double = switch alignments[column] {
                case .right: room - Double(size.width)
                case .center: (room - Double(size.width)) / 2
                case .left, .none: 0
                }
                cell.frame = NSRect(x: x + TableBlock.cell.x + max(0, shift), y: y + (height - Double(size.height)) / 2, width: Double(size.width), height: Double(size.height))
                x += widths[column]
            }
            y += height
        }
        let rows = Double(cells.count - 1) * TableBlock.cell.row
        return NSSize(width: max(width, widths.reduce(0, +)), height: TableBlock.cell.head + rows)
    }

    override func draw(_: NSRect) {
        var y = 0.0
        for index in cells.indices {
            y += index == 0 ? TableBlock.cell.head : TableBlock.cell.row
            NSColor(index == 0 ? ink.look.separator : ink.look.gridLine).setFill()
            NSRect(x: 0, y: y - Look.hairline, width: bounds.width, height: Look.hairline).fill()
        }
    }
}
