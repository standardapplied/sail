import SailDesign
import SailTouchLook
import SwiftUI

/// A thread's row on a list of many channels (Home's Recent, Working and Unread; ``ChannelThreadLine``): its title, at full weight
/// while unread, its sub-threads and its time at the end; and under the title its one line where it has one: its state in words first
/// ("Needs you" in flare, any other in the secondary ink, then " · "), then what the state is about or its newest line, and its channel
/// at the end. No dot or glyph says a state (owner, 27 Dec): the words and their weight do. A row of one line stands a bar high; one
/// of two, a little more. No hairline: the groups breathe instead.
/// The whole row is one element to VoiceOver and to a finger. At the accessibility sizes the title and its line wrap rather than
/// being cut short, and the channel, sub-threads and time stand on a line of their own under them, so neither gives way to them.
/// Equatable: a list of them draws again only the rows that changed.
struct ThreadListRow: View, Equatable {
    let line: ChannelThreadLine
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var channelTag = ChannelRowMeasure.channelTag

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: ChannelRowMeasure.between) {
            HStack(alignment: .firstTextBaseline, spacing: ThreadRowMeasure.markGap) {
                Text(line.title)
                    .sailText(line.facts.row.new ? ThreadRowMeasure.title.weighted(.semibold) : ThreadRowMeasure.title.weighted(.medium))
                    .foregroundStyle(Color(look.text))
                    .lineLimit(stacked ? 3 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !stacked { trailing }
            }
            if let words = lineText {
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.m) {
                    words
                        .sailText(ThreadRowMeasure.detail)
                        .lineLimit(stacked ? 3 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !stacked, let channel = line.channel { tag(channel) }
                }
            }
            if stacked, line.channel != nil || line.facts.children > 0 || !line.facts.row.time.isEmpty {
                HStack(spacing: Look.Space.s) {
                    if let channel = line.channel { tag(channel) }
                    cluster
                }
            }
        }
        .padding(.horizontal, ThreadRowMeasure.inset)
        .padding(.vertical, ThreadRowMeasure.vertical)
        .frame(minHeight: Look.Size.bar)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.said)
    }

    /// Its line: its state's word, then what it is about or its newest line; nil where it says neither.
    private var lineText: Text? {
        let said = line.listLine.map { Text($0).foregroundStyle(Color(look.textSecondary)) }
        guard let state = line.state else { return said }
        let ink = state == .needsYou ? Color(look.accent) : Color(look.textSecondary)
        let word = Text(state.words).fontWeight(.medium).foregroundStyle(ink)
        guard let said else { return word }
        return Text("\(word)\(Text(" · ").foregroundStyle(Color(look.textSecondary)))\(said)")
    }

    /// Its sub-threads and its time, never cut short; on a list of many channels, before them its channel where the row has no line
    /// under its title to stand at the end of, cut short before the title gives way.
    private var trailing: some View {
        HStack(spacing: Look.Space.s) {
            if let channel = line.channel, lineText == nil { tag(channel) }
            if line.facts.children > 0 || !line.facts.row.time.isEmpty { cluster }
        }
        .layoutPriority(line.channel == nil ? 1 : 0)
    }

    /// The channel a row is in, on a list of many channels: quiet, at its own width up to ``ChannelRowMeasure/channelTag``, so what
    /// stands beside it takes every point it leaves.
    private func tag(_ channel: String) -> some View {
        CappedWidth(most: channelTag) {
            Text(ChannelRow.sign + " " + channel)
                .sailText(.micro)
                .foregroundStyle(Color(look.textTertiary))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .layoutPriority(1)
    }

    /// Its sub-threads and its time.
    private var cluster: some View {
        HStack(spacing: Look.Space.s) {
            if line.facts.children > 0 {
                HStack(spacing: Look.Space.xs / 2) {
                    Image(systemName: Symbol.subThreads.rawValue).sailSymbol(.xs)
                    Text("\(line.facts.children)").sailText(.micro)
                }
            }
            if !line.facts.row.time.isEmpty { Text(line.facts.row.time).sailText(ThreadRowMeasure.time) }
        }
        .foregroundStyle(Color(look.textSecondary))
        .fixedSize()
    }

    nonisolated static func == (lhs: ThreadListRow, rhs: ThreadListRow) -> Bool {
        lhs.line == rhs.line
    }
}

/// One view at its own width up to `most`, never wider, whatever it is offered: a longer one is drawn at `most` (a line of text cut at
/// its end). A stack beside it gives it its width first (its layout priority), so what stands beside it takes the rest.
private struct CappedWidth: Layout {
    let most: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let width = min(view.sizeThatFits(.unspecified).width, CGFloat(most), proposal.width ?? .infinity)
        return CGSize(width: width, height: view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// A channel page's own measures, from the board: the mark's slot (the design's glyph box at 20 pt, its glyph 16 inside it), and the
/// gap between a title and its line, so a row of two lines stands about 60 pt at the default type size.
enum ChannelRowMeasure {
    static let markSlot = ThreadRowMeasure.markSlot
    static let between = ThreadRowMeasure.between
    /// The widest a thread's channel stands at its row's end on a list of many channels (Home), at the default type size: a name
    /// longer is cut short.
    static let channelTag = 96.0
}
