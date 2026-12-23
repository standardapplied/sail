import SailDesign
import SailTouchLook
import SwiftUI

/// A thread's row on a channel's page (``ChannelThreadLine``): its mark in a slot the width of the design's 20 pt glyph box, a row's gap,
/// its title at full weight where it is unread or needs the person, its sub-threads and its time at the end; and under the title, its
/// one line where it has one. A row of one line stands a bar high; one of two, a little more. No hairline: the groups breathe instead.
/// The whole row is one element to VoiceOver and to a finger. At the accessibility sizes the title wraps rather than being cut short.
/// Equatable: a list of them draws again only the rows that changed.
struct ThreadListRow: View, Equatable {
    let line: ChannelThreadLine
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        VStack(alignment: .leading, spacing: ChannelRowMeasure.between) {
            HStack(alignment: .center, spacing: Look.Space.m) {
                ThreadMarkView(mark: line.mark).frame(width: slot, height: slot)
                Text(line.title)
                    .sailText(line.strong ? .body.weighted(.semibold) : .body)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            if let detail = line.detail {
                Text(detail)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .padding(.leading, slot + Look.Space.m)
            }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.vertical, Look.Space.s)
        .frame(minHeight: Look.Size.bar)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.said)
    }

    private var trailing: some View {
        HStack(spacing: Look.Space.s) {
            if line.facts.children > 0 {
                HStack(spacing: Look.Space.xs / 2) {
                    Image(systemName: Symbol.subThreads.rawValue).sailSymbol(.xs)
                    Text("\(line.facts.children)").sailText(.micro)
                }
            }
            Text(line.facts.row.time).sailText(.micro)
        }
        .foregroundStyle(Color(look.textSecondary))
        .fixedSize()
    }

    nonisolated static func == (lhs: ThreadListRow, rhs: ThreadListRow) -> Bool {
        lhs.line == rhs.line
    }
}

/// A channel page's own measures, from the board: the mark's slot (the design's glyph box at 20 pt, its glyph 16 inside it), and the
/// gap between a title and its line, so a row of two lines stands about 60 pt at the default type size.
enum ChannelRowMeasure {
    static let markSlot = StatusGlyph.side + Look.Space.xs
    static let between = 2.0
}
