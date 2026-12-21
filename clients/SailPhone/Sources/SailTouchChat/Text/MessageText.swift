import SailChat
import SailDesign
import SailTouchLook
import SwiftUI

/// A block with the place it stands in its message: the identity SwiftUI keeps it by. A message only ever grows at its end while it
/// streams, so a block's place never changes and the views of the blocks before it are left as they were drawn.
struct PlacedBlock: Identifiable, Equatable {
    let id: Int
    let block: MessageBlocks.Block

    static func place(_ blocks: [MessageBlocks.Block]) -> [PlacedBlock] {
        blocks.enumerated().map { PlacedBlock(id: $0.offset, block: $0.element) }
    }

    /// Whether the block ends in words a cursor can stand after: a paragraph, a heading, code, or a list or a quote whose last
    /// block does. A rule or a table does not.
    static func endsInWords(_ block: MessageBlocks.Block) -> Bool {
        switch block {
        case .paragraph, .heading, .code: true
        case let .list(_, items): items.last?.last.map(endsInWords) ?? false
        case let .quote(blocks): blocks.last.map(endsInWords) ?? false
        case .rule, .table: false
        }
    }
}

/// A message's words, read as Markdown and drawn: paragraphs, headings, lists, quotes, code, tables and rules, its text selectable
/// and its links tappable. `names` says the members its mention tokens (`<@id>`) name.
public struct MessageText: View, Equatable {
    private let text: String
    private let names: [String: String]

    public init(_ text: String, names: [String: String] = [:]) {
        self.text = text
        self.names = names
    }

    public var body: some View {
        BlockStack(blocks: PlacedBlock.place(MessageBlocks.split(text)), names: names)
            .textSelection(.enabled)
    }
}

/// A message that is still being said: the same words, read as they grow. It keeps what it has read and reads only what was
/// appended (``MessageBlocks`` settles a block once a finished line stands after it), so a long answer costs no more per
/// word at its end than at its start, and the views of the settled blocks are never drawn again.
public struct StreamingMessageText: View {
    private let text: String
    private let names: [String: String]
    @State private var stream = BlockStream()

    public init(_ text: String, names: [String: String] = [:]) {
        self.text = text
        self.names = names
    }

    /// The cursor stands after the last word of the last block, whatever it is (a list item's, a line of code); only after a table or
    /// a rule, or before any word, does it stand on a line of its own.
    public var body: some View {
        let blocks = stream.blocks(for: text)
        VStack(alignment: .leading, spacing: ConversationMeasure.blockGap) {
            BlockStack(blocks: blocks, names: names, cursor: true)
            if !(blocks.last.map { PlacedBlock.endsInWords($0.block) } ?? false) { WorkingCursor() }
        }
        .textSelection(.enabled)
    }
}

/// What a streaming message has read of its text so far. A cache of the view's own, not state anything else reads.
@MainActor
final class BlockStream {
    private var reader = MessageBlocks()
    private var consumed = ""
    private(set) var appended = 0

    /// The blocks of `text`: from what was read when `text` continues it, from the start when it does not.
    func blocks(for text: String) -> [PlacedBlock] {
        if text.utf8.count >= consumed.utf8.count, text.hasPrefix(consumed) {
            let rest = text.dropFirst(consumed.count)
            if !rest.isEmpty {
                reader.append(String(rest))
                appended += 1
            }
        } else {
            reader = MessageBlocks(text)
            appended += 1
        }
        consumed = text
        return PlacedBlock.place(reader.blocks)
    }
}

/// Blocks one under the other, a block's gap apart. Each is an equatable view of its own, so a block drawn is drawn again only if
/// its words changed.
struct BlockStack: View {
    let blocks: [PlacedBlock]
    let names: [String: String]
    var depth = 0
    var quiet = false
    /// A cursor stands after the last block's last word.
    var cursor = false

    var body: some View {
        VStack(alignment: .leading, spacing: ConversationMeasure.blockGap) {
            ForEach(blocks) { placed in
                BlockView(block: placed.block, names: names, depth: depth, quiet: quiet, cursor: cursor && placed.id == blocks.last?.id).equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BlockView: View, Equatable {
    let block: MessageBlocks.Block
    let names: [String: String]
    let depth: Int
    var quiet = false
    var cursor = false

    var body: some View {
        switch block {
        case let .paragraph(text): Paragraph(text: text, names: names, quiet: quiet, cursor: cursor)
        case let .heading(_, text): Paragraph(text: text, names: names, style: Self.heading, quiet: quiet, cursor: cursor)
        case let .code(language, text): CodeBlock(language: language, text: text, cursor: cursor)
        case let .list(start, items): ListBlock(start: start, items: items, names: names, depth: depth, quiet: quiet, cursor: cursor)
        case let .quote(blocks): QuoteBlock(blocks: PlacedBlock.place(blocks), names: names, depth: depth, cursor: cursor)
        case .rule: RuleBlock()
        case let .table(table): TableBlock(table: table, names: names)
        }
    }

    /// A heading at any level: the body's size at the weight of a title in a line, as the Mac's chat sets it.
    static let heading = TextStyle<TextFace.Sans>.body.weighted(.semibold)
}

/// A block cursor that breathes after the last word of a message still being said: `strength` is its alpha now, still under Reduce
/// Motion.
struct CursorClock<Content: View>: View {
    let content: (Double) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(@ViewBuilder content: @escaping (Double) -> Content) {
        self.content = content
    }

    var body: some View {
        if reduceMotion {
            content(0.8)
        } else {
            TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
                content(Int(timeline.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 ? 0.9 : 0.25)
            }
        }
    }
}

/// Inline Markdown in one paragraph's face. Words in a well (inline code, a mention) are drawn by TextKit so the wells are rounded;
/// all others by `Text`.
struct Paragraph: View {
    let text: String
    let names: [String: String]
    let style: TextStyle<TextFace.Sans>
    let quiet: Bool
    let cursor: Bool
    @ScaledMetric private var size: Double
    @Environment(\.look) private var look

    init(text: String, names: [String: String], style: TextStyle<TextFace.Sans> = .body, quiet: Bool = false, cursor: Bool = false) {
        self.text = text
        self.names = names
        self.style = style
        self.quiet = quiet
        self.cursor = cursor
        _size = ScaledMetric(wrappedValue: style.size * TouchScale.growth, relativeTo: .body)
    }

    var body: some View {
        let runs = MessageInline.runs(text, names: names)
        if cursor {
            CursorClock { strength in paragraph(runs, cursor: strength) }
        } else {
            paragraph(runs, cursor: nil)
        }
    }

    @ViewBuilder
    private func paragraph(_ runs: [InlineText.Run], cursor: Double?) -> some View {
        if runs.contains(where: { $0.code || $0.mention }) {
            RichParagraph(runs: runs, style: style, quiet: quiet, cursor: cursor)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(plain(runs, cursor: cursor))
                .foregroundStyle(Color(quiet ? look.textSecondary : look.text))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func plain(_ runs: [InlineText.Run], cursor: Double?) -> AttributedString {
        let faces = TouchWords(style, size: size)
        var words = MessageInline.attributed(runs, look: look, words: faces)
        if let cursor {
            var mark = AttributedString("\u{258D}")
            mark.font = faces.font()
            mark.foregroundColor = Color(look.textTertiary).opacity(cursor)
            words += mark
        }
        return words
    }
}

struct RuleBlock: View {
    @Environment(\.look) private var look

    var body: some View {
        Rectangle()
            .fill(Color(look.separatorStrong))
            .frame(height: Look.hairline)
            .padding(.vertical, ConversationMeasure.rule.drop)
            .accessibilityHidden(true)
    }
}

struct QuoteBlock: View {
    let blocks: [PlacedBlock]
    let names: [String: String]
    let depth: Int
    var cursor = false
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .top, spacing: ConversationMeasure.quoteIndent - ConversationMeasure.quoteBar) {
            Rectangle()
                .fill(Color(look.separatorDashed))
                .frame(width: ConversationMeasure.quoteBar)
            BlockStack(blocks: blocks, names: names, depth: depth + 1, quiet: true, cursor: cursor)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ListBlock: View {
    let start: Int?
    let items: [[MessageBlocks.Block]]
    let names: [String: String]
    let depth: Int
    var quiet = false
    var cursor = false
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var digit = 10.0

    var body: some View {
        VStack(alignment: .leading, spacing: ConversationMeasure.itemGap) {
            ForEach(items.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: ConversationMeasure.markerGap) {
                    marker(index)
                        .frame(width: markerWidth, alignment: .trailing)
                    BlockStack(blocks: PlacedBlock.place(items[index]), names: names, depth: depth + 1, quiet: quiet, cursor: cursor && index == items.count - 1)
                }
            }
        }
    }

    private var markerWidth: Double {
        guard let start else { return ConversationMeasure.listIndent - ConversationMeasure.markerGap }
        return Double(String(start + items.count - 1).count + 1) * digit
    }

    @ViewBuilder
    private func marker(_ index: Int) -> some View {
        if let start {
            Text("\(start + index).").monospacedDigit()
                .foregroundStyle(Color(look.textSecondary))
        } else {
            Text(depth.isMultiple(of: 2) ? "•" : "–")
                .foregroundStyle(Color(look.textSecondary))
        }
    }
}

/// A fenced code block: its language and Copy above the code, the code in the mono face on a well, scrolling sideways where a line
/// is longer than the screen.
struct CodeBlock: View {
    let language: String
    let text: String
    var cursor = false
    @Environment(\.look) private var look
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "Code" : language)
                    .sailMono(.key)
                    .foregroundStyle(Color(look.textTertiary))
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = text
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(Look.Timing.said))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .labelStyle(.titleAndIcon)
                        .sailText(.small.weighted(.medium))
                        .foregroundStyle(Color(look.textSecondary))
                        .frame(minWidth: Look.Size.bar, minHeight: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("code-copy")
            }
            .padding(.leading, ConversationMeasure.codeHead.title + 2)
            .padding(.trailing, ConversationMeasure.codeHead.copyEnd)
            .frame(minHeight: 32)
            ScrollView(.horizontal, showsIndicators: false) {
                code
                    .sailMono(.code)
                    .foregroundStyle(Color(look.text))
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, ConversationMeasure.codePadding.x)
                    .padding(.bottom, ConversationMeasure.codePadding.y + ConversationMeasure.codeAfter)
            }
        }
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separator), lineWidth: Look.hairline))
        .accessibilityElement(children: .contain)
    }
}

extension CodeBlock {
    /// Its code, a cursor after its last character while it is being said.
    @ViewBuilder
    var code: some View {
        if cursor {
            CursorClock { strength in Text(text) + Text("\u{258D}").foregroundColor(Color(look.textTertiary).opacity(strength)) }
        } else {
            Text(text)
        }
    }
}

/// A pipe table: its header over its rows, a hairline between them, scrolling sideways where its columns do not fit.
struct TableBlock: View {
    let table: MessageBlocks.Table
    let names: [String: String]
    @ScaledMetric(relativeTo: .body) private var size = TextStyle<TextFace.Sans>.small.size * TouchScale.growth
    @Environment(\.look) private var look

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                row(table.header, head: true)
                ForEach(table.rows.indices, id: \.self) { index in
                    Divider().overlay(Color(look.separator)).gridCellColumns(max(1, table.header.count))
                    row(table.rows[index], head: false)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: Look.Corner.control).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
            .clipShape(RoundedRectangle(cornerRadius: Look.Corner.control))
        }
    }

    private func row(_ cells: [String], head: Bool) -> some View {
        GridRow {
            ForEach(cells.indices, id: \.self) { column in
                let alignment = column < table.alignments.count ? table.alignments[column] : .none
                Text(MessageInline.attributed(MessageInline.runs(cells[column], names: names), look: look, words: TouchWords(head ? .small.weighted(.semibold) : .small, size: size)))
                    .foregroundStyle(Color(look.text))
                    .multilineTextAlignment(alignment.text)
                    .frame(minWidth: 72, maxWidth: 260, alignment: alignment.frame)
                    .padding(.horizontal, Look.Space.m)
                    .padding(.vertical, Look.Space.s)
                    .background(head ? Color(look.fillWell) : .clear)
            }
        }
    }
}

extension MessageBlocks.Table.Alignment {
    var text: TextAlignment {
        switch self {
        case .none, .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }

    var frame: Alignment {
        switch self {
        case .none, .left: .topLeading
        case .center: .top
        case .right: .topTrailing
        }
    }
}
