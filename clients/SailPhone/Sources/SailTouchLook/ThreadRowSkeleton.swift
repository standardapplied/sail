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
    /// A list's section head that opens or folds what it heads (Home's, Terminals' sandboxes): a bar and a step tall at the least.
    public static let sectionHead = 52.0

    /// Where a row's title and line start, its mark's slot `slot` wide (as Dynamic Type has grown it).
    public static func words(slot: Double) -> Double {
        inset + slot + markGap
    }
}

/// The measures of a thread's row on a channel's page (owner, 27 Dec): its last author's mark, 36 pt, from the screen's edge by the
/// page's inset; the title a row's gap after it; a row's air above and under; and between its title and its line, so a row of two
/// lines stands about 62 pt at the default type size and one of one line, the mark's height and its air.
public enum AuthoredRowMeasure {
    public static let mark = 36.0
    public static let inset = Look.Space.l, gap = Look.Space.m, vertical = Look.Space.m, between = Look.Space.xs
    public static let title = TextStyle<TextFace.Sans>.body, line = TextStyle<TextFace.Sans>.small, time = TextStyle<TextFace.Sans>.small

    /// Where a row's words start, its mark `mark` wide (as Dynamic Type has grown it).
    public static func words(mark: Double) -> Double {
        inset + mark + gap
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
    /// A list's section head (Terminals' sandbox), its words on the rows' words' line (``ThreadRowMeasure/sectionHead``).
    case sectionHead
    /// A thread's row on a channel's page, led by its last author's mark (``AuthoredRowMeasure``).
    case authored
    /// A thread's row on a list of many channels, led by nothing: its state is in its words.
    case unmarked

    /// Where its words start, at the default type size: what a slow wait's line under it lines up with.
    public var words: Double {
        switch self {
        case let .design(row): SkeletonMeasure.bars(row, index: 0).first { $0.shape == .bar }?.x ?? 0
        case .thread: ThreadRowMeasure.words(slot: ThreadRowMeasure.markSlot)
        case .head: ThreadRowMeasure.inset
        case .sectionHead: ThreadRowMeasure.words(slot: ThreadRowMeasure.markSlot)
        case .authored: AuthoredRowMeasure.words(mark: AuthoredRowMeasure.mark)
        case .unmarked: ThreadRowMeasure.inset
        }
    }
}

/// A thread row's skeleton: the row's own layout, its words' lines kept at their fonts' heights by text that is not drawn, with the
/// mark's square, the title's bar, the time's and the line's in their places.
struct ThreadRowSkeleton: View {
    let index: Int
    /// The mark's square leads it (a row led by a state's glyph); none on a row whose state is in its words.
    var marked = true
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var slot = ThreadRowMeasure.markSlot

    var body: some View {
        VStack(alignment: .leading, spacing: ThreadRowMeasure.between) {
            HStack(alignment: .center, spacing: ThreadRowMeasure.markGap) {
                if marked {
                    RoundedRectangle(cornerRadius: SkeletonMeasure.radius)
                        .fill(Color(look.fillWellStrong))
                        .frame(width: SkeletonMeasure.square, height: SkeletonMeasure.square)
                        .frame(width: slot, height: slot)
                }
                SkeletonLine(style: ThreadRowMeasure.title, part: SkeletonMeasure.parts[index % SkeletonMeasure.parts.count], bar: SkeletonMeasure.bar)
                SkeletonLine(style: ThreadRowMeasure.time, part: 1, bar: SkeletonMeasure.bar)
                    .frame(width: SkeletonMeasure.pageEnd * 2 / 3)
            }
            SkeletonLine(style: ThreadRowMeasure.detail, part: SkeletonMeasure.twoLineDetail, bar: SkeletonMeasure.detail)
                .padding(.leading, marked ? slot + ThreadRowMeasure.markGap : 0)
        }
        .padding(.horizontal, ThreadRowMeasure.inset)
        .padding(.vertical, ThreadRowMeasure.vertical)
        .frame(minHeight: Look.Size.bar)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A channel page row's skeleton: the mark's disc, the title's and the time's bars, and the line's under them, on the row's own
/// measures.
struct AuthoredRowSkeleton: View {
    let index: Int
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var mark = AuthoredRowMeasure.mark

    var body: some View {
        HStack(alignment: .center, spacing: AuthoredRowMeasure.gap) {
            Circle()
                .fill(Color(look.fillWellStrong))
                .frame(width: mark, height: mark)
            VStack(alignment: .leading, spacing: AuthoredRowMeasure.between) {
                HStack(spacing: Look.Space.m) {
                    SkeletonLine(style: AuthoredRowMeasure.title, part: SkeletonMeasure.parts[index % SkeletonMeasure.parts.count], bar: SkeletonMeasure.bar)
                    SkeletonLine(style: AuthoredRowMeasure.time, part: 1, bar: SkeletonMeasure.bar)
                        .frame(width: SkeletonMeasure.pageEnd * 2 / 3)
                }
                SkeletonLine(style: AuthoredRowMeasure.line, part: SkeletonMeasure.twoLineDetail, bar: SkeletonMeasure.detail)
            }
        }
        .padding(.horizontal, AuthoredRowMeasure.inset)
        .padding(.vertical, AuthoredRowMeasure.vertical)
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

/// A section head's skeleton: one bar where its strong words stand, on the rows' words' line, a section head tall.
struct SectionHeadSkeleton: View {
    @ScaledMetric(relativeTo: .body) private var slot = ThreadRowMeasure.markSlot
    @ScaledMetric(relativeTo: .body) private var height = ThreadRowMeasure.sectionHead

    var body: some View {
        SkeletonLine(style: TextStyle<TextFace.Sans>.labelStrong, part: 0, bar: SkeletonMeasure.bar, width: SkeletonMeasure.titles[1])
            .padding(.leading, ThreadRowMeasure.words(slot: slot))
            .padding(.trailing, ThreadRowMeasure.inset)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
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
