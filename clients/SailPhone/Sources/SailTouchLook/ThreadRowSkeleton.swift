import SailDesign
import SwiftUI

/// A thread's row on the phone (a channel's page, Working, Unread), as the row and its skeleton both lay it out: the list's inset
/// at its sides and a cluster's gap over and under it; its mark in a slot the width of the design's glyph box, a row's gap before
/// the title; the title in the body over its line in the small style, a hair apart, the line under the title; the time in the micro
/// style at its end; at least a finger's height. A group's head over such rows: the small style, strong, a section's air above it.
public enum ThreadRowMeasure {
    public static let inset = Look.Space.xl, vertical = Look.Space.s
    public static let markSlot = StatusGlyph.side + Look.Space.xs, markGap = Look.Space.m, between = 2.0
    public static let title = TextStyle<TextFace.Sans>.body, detail = TextStyle<TextFace.Sans>.small, time = TextStyle<TextFace.Sans>.micro
    public static let headStyle = TextStyle<TextFace.Sans>.small.weighted(.semibold), headTop = Look.Space.l, headBottom = Look.Space.xs

    /// Where a row's title and line start, its mark's slot `slot` wide (as Dynamic Type has grown it).
    public static func words(slot: Double) -> Double {
        inset + slot + markGap
    }
}

/// A row of a phone skeleton: one of the design's (``SkeletonRow``), drawn on the design's measures; or one of the phone's own rows,
/// drawn on the measures its row is laid out on, so it stands exactly where the row will, at every type size.
public enum TouchSkeletonRow: Equatable, Sendable {
    case design(SkeletonRow)
    /// A thread's row (``ThreadRowMeasure``).
    case thread
    /// A group's head over thread rows.
    case head

    /// Where its words start, at the default type size: what a slow wait's line under it lines up with.
    public var words: Double {
        switch self {
        case let .design(row): SkeletonMeasure.bars(row, index: 0).first { $0.shape == .bar }?.x ?? 0
        case .thread: ThreadRowMeasure.words(slot: ThreadRowMeasure.markSlot)
        case .head: ThreadRowMeasure.inset
        }
    }
}

/// A thread row's skeleton: the row's own layout, its words' lines kept at their fonts' heights by text that is not drawn, with the
/// mark's square, the title's bar, the time's and the line's in their places.
struct ThreadRowSkeleton: View {
    let index: Int
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var slot = ThreadRowMeasure.markSlot

    var body: some View {
        VStack(alignment: .leading, spacing: ThreadRowMeasure.between) {
            HStack(alignment: .center, spacing: ThreadRowMeasure.markGap) {
                RoundedRectangle(cornerRadius: SkeletonMeasure.radius)
                    .fill(Color(look.fillWellStrong))
                    .frame(width: SkeletonMeasure.square, height: SkeletonMeasure.square)
                    .frame(width: slot, height: slot)
                SkeletonLine(style: ThreadRowMeasure.title, part: SkeletonMeasure.parts[index % SkeletonMeasure.parts.count], bar: SkeletonMeasure.bar)
                SkeletonLine(style: ThreadRowMeasure.time, part: 1, bar: SkeletonMeasure.bar)
                    .frame(width: SkeletonMeasure.pageEnd * 2 / 3)
            }
            SkeletonLine(style: ThreadRowMeasure.detail, part: SkeletonMeasure.twoLineDetail, bar: SkeletonMeasure.detail)
                .padding(.leading, slot + ThreadRowMeasure.markGap)
        }
        .padding(.horizontal, ThreadRowMeasure.inset)
        .padding(.vertical, ThreadRowMeasure.vertical)
        .frame(minHeight: Look.Size.bar)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A group head's skeleton: its one bar where its words stand, on the head's own room.
struct HeadSkeleton: View {
    var body: some View {
        SkeletonLine(style: ThreadRowMeasure.headStyle, part: 0, bar: SkeletonMeasure.bar, width: SkeletonMeasure.titles[0])
            .padding(.horizontal, ThreadRowMeasure.inset)
            .padding(.top, ThreadRowMeasure.headTop)
            .padding(.bottom, ThreadRowMeasure.headBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One line of words not yet read: as tall as a line in `style`, as the words will be, its bar `bar` tall at its leading edge,
/// `part` of its width or `width` points.
private struct SkeletonLine: View {
    let style: TextStyle<TextFace.Sans>
    let part: Double
    let bar: Double
    var width: Double?
    @Environment(\.look) private var look

    var body: some View {
        Text(verbatim: " ")
            .sailText(style)
            .opacity(0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                GeometryReader { room in
                    RoundedRectangle(cornerRadius: SkeletonMeasure.radius)
                        .fill(Color(look.fillWellStrong))
                        .frame(width: width ?? (Double(room.size.width) * part).rounded(), height: bar)
                        .frame(maxHeight: .infinity)
                }
            }
    }
}
