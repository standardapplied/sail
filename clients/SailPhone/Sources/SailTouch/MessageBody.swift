import SailChat
import SailDesign
import UIKit

/// What the agent says, block under block on the canvas: paragraphs and headings whose words can
/// be selected and whose links open, lists, quotes, rules, tables and code blocks. Shown again as
/// the text streams, the blocks that are as they were keep their views, and the paragraph, the
/// code block or the table that grows takes its words in place: a selection in it and its sideways
/// scroll stay.
@MainActor
public final class MessageBody: UIStackView {
    public private(set) var blocks: [MessageBlocks.Block] = []
    private let type: TouchType

    public init(_ blocks: [MessageBlocks.Block] = [], type: TouchType) {
        self.type = type
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        axis = .vertical
        spacing = ConversationMeasure.blockGap
        show(blocks)
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("MessageBody is made in code")
    }

    public func show(_ blocks: [MessageBlocks.Block]) {
        let had = arrangedSubviews
        var kept = zip(self.blocks, blocks).prefix { $0 == $1 }.count
        if had.indices.contains(kept), blocks.indices.contains(kept), grew(had[kept], into: blocks[kept]) { kept += 1 }
        for view in had.dropFirst(kept) {
            view.removeFromSuperview()
        }
        for block in blocks.dropFirst(kept) {
            addArrangedSubview(view(block))
        }
        self.blocks = blocks
    }

    /// Whether `view` took `block` in place: words into the words it shows, code into a block of
    /// the same language, a table's rows into the table.
    private func grew(_ view: UIView, into block: MessageBlocks.Block) -> Bool {
        switch (block, view) {
        case let (.paragraph(text), words as MessageWords): words.show(inline(text, strong: false))
        case let (.heading(_, text), words as MessageWords): words.show(inline(text, strong: true))
        case let (.code(language, text), code as CodeBlock) where code.language == language: code.show(text)
        case let (.table(table), rows as MessageTable): rows.show(table)
        default: return false
        }
        return true
    }

    /// Every code block it shows, in order.
    public var code: [CodeBlock] {
        arrangedSubviews.flatMap { view -> [CodeBlock] in
            if let block = view as? CodeBlock { return [block] }
            return Self.bodies(in: view).flatMap(\.code)
        }
    }

    private static func bodies(in view: UIView) -> [MessageBody] {
        view.subviews.flatMap { ($0 as? MessageBody).map { [$0] } ?? bodies(in: $0) }
    }

    private func view(_ block: MessageBlocks.Block) -> UIView {
        switch block {
        case let .paragraph(text): return MessageWords(inline(text, strong: false))
        case let .heading(_, text): return MessageWords(inline(text, strong: true))
        case let .code(language, text): return CodeBlock(language: language, code: text, type: type)
        case let .list(start, items): return list(start, items)
        case let .quote(blocks): return quote(blocks)
        case .rule: return Self.hairline({ $0.separator }, \.heightAnchor)
        case let .table(table): return MessageTable(table, type: type)
        }
    }

    /// How `markdown`'s inline Markdown is set in the body's style at a text size, all of it
    /// `strong` in a heading: strong words in the title's weight, stressed ones slanted, code in
    /// mono on the hover fill, a link in the accent's text ink on the conversation's underline.
    private func inline(_ markdown: String, strong: Bool) -> MessageWords.Maker {
        let runs = InlineText.runs(markdown)
        return { [type] traits in
            let out = NSMutableAttributedString()
            for run in runs {
                let font = run.code ? type.font(.code, in: traits) : type.font(strong || run.strong ? .body.weighted(.semibold) : .body, slanted: run.emphasis, in: traits)
                let said = type.said(run.text, font, { $0.text }, line: ConversationMeasure.bodyLine)
                let whole = NSRange(location: 0, length: said.length)
                if run.code { said.addAttribute(.backgroundColor, value: UIColor.ink { $0.fillHover }, range: whole) }
                if run.struck { said.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: whole) }
                if let link = run.link {
                    said.addAttributes([.link: link, .foregroundColor: UIColor.ground { $0.accentText }, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: UIColor.ink(ConversationPaint.linkUnderline)], range: whole)
                }
                out.append(said)
            }
            return out
        }
    }

    private func list(_ start: Int?, _ items: [[MessageBlocks.Block]]) -> UIView {
        let rows = items.enumerated().map { index, blocks -> UIView in
            let marker = type.words(start.map { "\($0 + index)." } ?? "•", .body) { $0.textSecondary }
            marker.attributedText = type.said(marker.text ?? "", type.font(.body), { $0.textSecondary }, line: ConversationMeasure.bodyLine)
            marker.adjustsFontForContentSizeCategory = true
            marker.numberOfLines = 1
            marker.widthAnchor.constraint(greaterThanOrEqualToConstant: ConversationMeasure.listIndent - Look.Space.s).isActive = true
            marker.setContentHuggingPriority(.required, for: .horizontal)
            marker.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [marker, MessageBody(blocks, type: type)])
            row.spacing = Look.Space.s
            row.alignment = .top
            return row
        }
        let list = UIStackView(arrangedSubviews: rows)
        list.axis = .vertical
        list.spacing = ConversationMeasure.itemGap
        return list
    }

    private func quote(_ blocks: [MessageBlocks.Block]) -> UIView {
        let bar = Self.hairline({ $0.separatorStrong }, \.widthAnchor)
        let row = UIStackView(arrangedSubviews: [bar, MessageBody(blocks, type: type)])
        row.spacing = Look.Space.m
        return row
    }

    /// A hairline, thin along `side` and as long as what it stands beside: a rule lying by its
    /// height, a quote's bar standing by its width.
    private static func hairline(_ ink: @escaping @Sendable (Look) -> Tint, _ side: KeyPath<UIView, NSLayoutDimension>) -> UIView {
        let rule = UIView()
        rule.backgroundColor = .ink(ink)
        rule.translatesAutoresizingMaskIntoConstraints = false
        rule[keyPath: side].constraint(equalToConstant: Look.hairline).isActive = true
        return rule
    }
}

/// Words of the agent's that a person can select, and whose links open: a text view that never
/// scrolls or edits, as tall as its words. A text view rescales no font of attributed words, so it
/// keeps how its words are made and makes them again at the text size of where it stands: when it
/// comes into a window and when the person changes the size.
@MainActor
public final class MessageWords: UITextView {
    /// The words at the text size of the traits given.
    public typealias Maker = @MainActor (UITraitCollection) -> NSAttributedString

    private var make: Maker
    private var size = UIContentSizeCategory.unspecified

    public init(_ make: @escaping Maker) {
        self.make = make
        super.init(frame: .zero, textContainer: nil)
        translatesAutoresizingMaskIntoConstraints = false
        isEditable = false
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        linkTextAttributes = [:]
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (words: MessageWords, _) in words.setWords() }
        setWords()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("MessageWords is made in code")
    }

    /// Other words in its place, what the person selected in it still selected.
    public func show(_ make: @escaping Maker) {
        self.make = make
        let chosen = selectedRange
        setWords()
        if chosen.length > 0, NSMaxRange(chosen) <= attributedText.length { selectedRange = chosen }
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, size != traitCollection.preferredContentSizeCategory { setWords() }
    }

    private func setWords() {
        size = traitCollection.preferredContentSizeCategory
        attributedText = make(traitCollection)
    }
}

/// What scrolls sideways and never wraps: a code block's lines, a table. As tall as what it holds,
/// and what it holds at least as wide as it: a narrow table's lines run the column's width.
@MainActor
public final class Sideways: UIScrollView {
    public init(_ content: UIView, inset: (x: Double, y: Double) = (0, 0)) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        showsVerticalScrollIndicator = false
        alwaysBounceVertical = false
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor, constant: inset.x), content.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor, constant: -inset.x),
            content.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor, constant: inset.y), content.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor, constant: -inset.y),
            contentLayoutGuide.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor), contentLayoutGuide.widthAnchor.constraint(greaterThanOrEqualTo: frameLayoutGuide.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("Sideways is made in code")
    }

    /// Whether what it holds is wider than it: a finger can pull the rest into sight.
    public var scrolls: Bool {
        contentSize.width > bounds.width + Look.hairline
    }
}

/// A fenced block of code: its language and Copy, the kit's quiet button, on a head, its lines in
/// mono under a hairline, never wrapped; a line too long scrolls sideways.
@MainActor
public final class CodeBlock: UIView {
    public let language: String
    public private(set) var code = ""
    public let copy: TouchButton
    public let lines: Sideways
    /// Where Copy puts the code.
    public var pasteboard = UIPasteboard.general
    private let said = UILabel()
    private let type: TouchType

    public init(language: String, code: String, type: TouchType) {
        self.language = language
        self.type = type
        said.numberOfLines = 0
        said.lineBreakMode = .byClipping
        said.adjustsFontForContentSizeCategory = true
        lines = Sideways(said, inset: ConversationMeasure.saidPadding)
        copy = TouchButton(ChatWords.copy, .quiet, size: .small, type: type)
        super.init(frame: .zero)
        show(code)
        copy.addAction(UIAction { [unowned self] _ in copyCode() }, for: .touchUpInside)
        translatesAutoresizingMaskIntoConstraints = false
        let box = Box(corner: Look.Corner.panel)
        box.fill = { Tint($0.surface) }
        box.edge = { $0.separator }
        let name = type.code(language) { $0.textTertiary }
        name.numberOfLines = 1
        let head = UIStackView(arrangedSubviews: [name, copy])
        head.distribution = .equalSpacing
        head.alignment = .center
        head.isLayoutMarginsRelativeArrangement = true
        head.directionalLayoutMargins = NSDirectionalEdgeInsets(top: Look.hairline, leading: ConversationMeasure.saidPadding.x, bottom: Look.hairline, trailing: Look.hairline)
        let rule = UIView()
        rule.backgroundColor = .ink { $0.separator }
        rule.heightAnchor.constraint(equalToConstant: Look.hairline).isActive = true
        let column = UIStackView(arrangedSubviews: [head, rule, lines])
        column.axis = .vertical
        addSubview(box)
        addSubview(column)
        box.fill(self)
        column.fill(self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("CodeBlock is made in code")
    }

    /// Other code in its place, as the block streams: where the person scrolled it stays.
    public func show(_ code: String) {
        self.code = code
        said.attributedText = type.said(code, type.font(.code, in: traitCollection), { $0.text }, line: ConversationMeasure.codeLine)
    }

    private func copyCode() {
        pasteboard.string = code
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

/// A table: its head in the strong small face over a hairline, a grid line between rows, each
/// column as wide as its widest cell, on one line a cell; wider than the column, it scrolls
/// sideways, and narrower, its last column takes the room left, so its lines run the column's width.
@MainActor
public final class MessageTable: UIView {
    public let grid: Sideways
    public private(set) var table: MessageBlocks.Table
    private let column = UIStackView()
    private let type: TouchType

    public init(_ table: MessageBlocks.Table, type: TouchType) {
        self.table = table
        self.type = type
        column.axis = .vertical
        grid = Sideways(column)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        grid.fill(self)
        show(table)
    }

    /// Other rows in its place, as the table streams: where the person scrolled it stays.
    public func show(_ table: MessageBlocks.Table) {
        self.table = table
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var widths: [UILabel] = [], columns: [NSLayoutConstraint] = []
        for (index, cells) in ([table.header] + table.rows).enumerated() {
            let labels = cells.enumerated().map { place, words in
                let cell = type.words(words.replacingOccurrences(of: "\n", with: " "), index == 0 ? .small.weighted(.semibold) : .small) { $0.text }
                cell.numberOfLines = 1
                cell.textAlignment = MessageTable.alignment(table.alignments.indices.contains(place) ? table.alignments[place] : .none)
                if place == cells.count - 1 { cell.setContentHuggingPriority(UILayoutPriority(UILayoutPriority.defaultLow.rawValue - 1), for: .horizontal) }
                return cell
            }
            if index == 0 { widths = labels }
            columns += zip(labels, widths).filter { $0 !== $1 }.map { $0.widthAnchor.constraint(equalTo: $1.widthAnchor) }
            let row = UIStackView(arrangedSubviews: labels)
            row.spacing = Look.Space.l
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: Look.Space.s, leading: 0, bottom: Look.Space.s, trailing: 0)
            let line = UIView()
            line.backgroundColor = .ink { index == 0 ? $0.separator : $0.gridLine }
            line.heightAnchor.constraint(equalToConstant: Look.hairline).isActive = true
            column.addArrangedSubview(row)
            column.addArrangedSubview(line)
        }
        NSLayoutConstraint.activate(columns)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("MessageTable is made in code")
    }

    private static func alignment(_ alignment: MessageBlocks.Table.Alignment) -> NSTextAlignment {
        switch alignment {
        case .none, .left: .natural
        case .center: .center
        case .right: .right
        }
    }
}
