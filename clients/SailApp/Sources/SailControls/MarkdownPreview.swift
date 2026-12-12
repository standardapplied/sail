import AppKit
import SailChat
import SailLook

/// A Markdown file read as a page: its blocks as the conversation draws them (``BlockStack``), its
/// first headings in the page's titles, on the canvas in the conversation's column
/// (``ChatColumn``), under the quiet scroller; each block's words selectable, its links opened as
/// a message's are. The main thread copies at most the text's first ``most`` UTF-16 units; they are
/// read into blocks off it, a newer text dropping one still being read, and at most ``mostBlocks``
/// blocks are drawn, a line under them saying where the file was cut: a file of any size or shape
/// costs no more than that to make, to lay out at a width or to draw again at a change of look,
/// which makes its blocks again in it, the person kept where they were. It takes the keys as the
/// image does, and gives them up hidden.
@MainActor
package final class MarkdownPreview: NSView {
    nonisolated package static let most = 256 * 1024
    /// The most blocks drawn, each table row and block in a list or a quote counted, and a list item
    /// twice (its marker and its blocks): as many as are made and laid out, at a width or in a look,
    /// in a few tenths of a second in a debug build.
    nonisolated package static let mostBlocks = 600
    /// What a list item counts for: its marker and its blocks.
    nonisolated static let listItem = 2
    /// Above the first block and below the last.
    package static let margin = Look.Space.xxl

    package var look: Look {
        didSet { if look != oldValue { paint() } }
    }

    /// It took the keys.
    package var onKeys: @MainActor () -> Void = {}
    package let scroll: QuietScrollView
    package private(set) var stack: BlockStack
    /// The line under the blocks when the file was cut at ``most`` units or ``mostBlocks`` blocks.
    package let cut = NSTextField(wrappingLabelWithString: "Preview shows the start of this file. Raw shows the whole file.")
    /// The blocks drawn, as the text last read gave them.
    package private(set) var blocks: [MessageBlocks.Block] = []
    /// How many texts it was given to read.
    package private(set) var reads = 0
    /// The read of the text last given, until its blocks are drawn: what a test waits on.
    package private(set) var reading: Task<Void, Never>?
    private let page = FlippedView()
    private let mono: LabelFont
    private let titles: TitleFont

    package init(look: Look, mono: LabelFont, titles: TitleFont) {
        self.look = look
        self.mono = mono
        self.titles = titles
        scroll = QuietScrollView(look: look)
        stack = BlockStack(ink: ChatInk(look: look, mono: mono, titles: titles))
        super.init(frame: .zero)
        wantsLayer = true
        cut.isHidden = true
        cut.font = .interface(.small)
        page.addSubview(stack)
        page.addSubview(cut)
        scroll.documentView = page
        addSubview(scroll)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Preview")
        colour()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package var acceptsFirstResponder: Bool {
        true
    }

    override package func becomeFirstResponder() -> Bool {
        onKeys()
        return true
    }

    override package func mouseDown(with _: NSEvent) {
        window?.makeFirstResponder(self)
    }

    /// Hidden, it gives up the keys, its own or its words': no one sees what they would do.
    override package func viewDidHide() {
        super.viewDidHide()
        if let holder = window?.firstResponder as? NSView, holder.isDescendant(of: self) { window?.makeFirstResponder(nil) }
    }

    /// Reads `text` into blocks off the main thread and draws them in place of those shown, each
    /// block that is as it was left alone: its first ``most`` units alone copied here.
    package func show(_ text: NSString) {
        let (start, whole) = Self.start(of: text)
        reads += 1
        reading?.cancel()
        reading = Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { Self.read(start, whole: whole) }.value
            guard !Task.isCancelled, let self else { return }
            reading = nil
            show(read.blocks, whole: read.whole)
        }
    }

    /// `blocks` drawn in place of those shown, each that is as it was left alone; `whole` when they
    /// are the whole text's, else the line under them says it was cut.
    package func show(_ blocks: [MessageBlocks.Block], whole: Bool) {
        self.blocks = blocks
        stack.show(blocks)
        cut.isHidden = whole
        needsLayout = true
    }

    /// A copy of `text`'s first ``most`` units, whole characters, and whether that is all of it: all
    /// the main thread reads of a text.
    package static func start(of text: NSString) -> (start: String, whole: Bool) {
        guard text.length > most else { return (text.substring(from: 0), true) }
        return (text.substring(with: text.rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: most))), false)
    }

    /// The blocks drawn of a text's `start` (``start(of:)``), and whether they are all of it: one
    /// cut short ends at its last line's end, when it has one, and at most ``mostBlocks`` are drawn.
    nonisolated package static func read(_ start: String, whole: Bool) -> (blocks: [MessageBlocks.Block], whole: Bool) {
        let lines = whole ? start : start.range(of: "\n", options: .backwards).map { String(start[..<$0.upperBound]) } ?? start
        let blocks = MessageBlocks.split(lines)
        var room = mostBlocks
        let drawn = capped(blocks, room: &room)
        return (drawn, whole && drawn == blocks)
    }

    /// `blocks` up to `room` of them, each table row and block in a list or a quote taking one and
    /// a list item two; `room` what is left.
    nonisolated static func capped(_ blocks: [MessageBlocks.Block], room: inout Int) -> [MessageBlocks.Block] {
        var drawn: [MessageBlocks.Block] = []
        for block in blocks {
            guard room > 0 else { break }
            room -= 1
            switch block {
            case let .list(start, items):
                var kept: [[MessageBlocks.Block]] = []
                for item in items {
                    guard room >= listItem else { break }
                    room -= listItem
                    kept.append(capped(item, room: &room))
                }
                drawn.append(.list(start: start, items: kept))
            case let .quote(inner):
                drawn.append(.quote(capped(inner, room: &room)))
            case let .table(table):
                let rows = Array(table.rows.prefix(room))
                room -= rows.count
                drawn.append(.table(MessageBlocks.Table(alignments: table.alignments, header: table.header, rows: rows)))
            case .paragraph, .heading, .code, .rule:
                drawn.append(block)
            }
        }
        return drawn
    }

    private func colour() {
        layer?.backgroundColor = NSColor(Tint(look.canvas)).cgColor
        scroll.look = look
        cut.textColor = NSColor(look.textTertiary)
    }

    /// The blocks made again in the look, where the person was.
    private func paint() {
        colour()
        let ink = ChatInk(look: look, mono: mono, titles: titles), made = BlockStack(blocks, ink: ink)
        scroll.keepingScroll {
            page.replaceSubview(stack, with: made)
            stack = made
            needsLayout = true
        }
    }

    /// The blocks in the column at the page's width, each laid out once at a width, the line under
    /// them, and the page as tall as they are, or as the view where they are shorter.
    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        if scroll.frame != bounds { scroll.frame = bounds }
        let width = Double(scroll.contentSize.width), column = ChatColumn(pane: width)
        let height = stack.fit(column.width)
        let blocks = NSRect(x: column.start, y: Self.margin, width: column.width, height: height)
        if stack.frame != blocks { stack.frame = blocks }
        var end = Double(blocks.maxY)
        if !cut.isHidden {
            let size = cut.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: column.width, height: .greatestFiniteMagnitude)) ?? .zero
            cut.frame = NSRect(x: column.start, y: end + ConversationMeasure.blockGap, width: column.width, height: Double(size.height))
            end = Double(cut.frame.maxY)
        }
        let size = NSSize(width: width, height: max(end + Self.margin, Double(scroll.contentSize.height)))
        if page.frame.size != size { page.setFrameSize(size) }
    }
}
