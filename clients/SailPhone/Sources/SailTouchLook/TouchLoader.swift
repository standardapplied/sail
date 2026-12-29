import SailDesign
import SwiftUI

/// Skeleton rows, each on the grid of the row it stands for: the design's on their measures (``SkeletonMeasure``), as the Mac draws
/// them, bars, squares and discs in `well-2`; the phone's own on their rows' layout (``TouchSkeletonRow``). While `pulses`, each row
/// pulses a stagger after the one above (``Loading/pulse(elapsed:row:)``), only on screen with the app in front; it stands still at
/// full strength otherwise, and always under Reduce Motion: the rows at a paged list's foot do not pulse. At most
/// ``SkeletonMeasure/most``.
public struct TouchSkeletonRows: View {
    let rows: [TouchSkeletonRow]
    let pulses: Bool
    @Environment(\.look) private var look

    public init(_ rows: [SkeletonRow], pulses: Bool = false) {
        self.init(rows: rows.map(TouchSkeletonRow.design), pulses: pulses)
    }

    public init(rows: [TouchSkeletonRow], pulses: Bool = false) {
        self.rows = Array(rows.prefix(SkeletonMeasure.most))
        self.pulses = pulses
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                self.row(row, index: index)
                    .skeletonPulse(row: index, on: pulses)
                    .padding(.top, index == 0 ? 0 : Self.gap(above: row))
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func row(_ row: TouchSkeletonRow, index: Int) -> some View {
        switch row {
        case let .design(design):
            GeometryReader { room in self.design(design, index: index, width: Double(room.size.width)) }
                .frame(height: SkeletonMeasure.height(design))
        case .thread: ThreadRowSkeleton(index: index)
        case .head: HeadSkeleton()
        case .sectionHead: SectionHeadSkeleton()
        case .authored: AuthoredRowSkeleton(index: index)
        case .unmarked: ThreadRowSkeleton(index: index, marked: false)
        case .line: LineRowSkeleton(index: index)
        case .inbox: InboxRowSkeleton(index: index)
        case .led: LedRowSkeleton(index: index)
        case .words: WordsRowSkeleton(index: index)
        case .card: CardRowShape(index: index)
        }
    }

    /// The room over `row` from the one above: a design row's gap; none between the phone's own, which hold their room themselves.
    private static func gap(above row: TouchSkeletonRow) -> Double {
        if case let .design(design) = row { SkeletonMeasure.gap(design) } else { 0 }
    }

    private func design(_ row: SkeletonRow, index: Int, width: Double) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(SkeletonMeasure.bars(row, index: index).enumerated()), id: \.offset) { _, bar in
                RoundedRectangle(cornerRadius: bar.radius)
                    .fill(Color(look.fillWellStrong))
                    .frame(width: bar.width(in: width), height: bar.height)
                    .padding(bar.trailing ? .trailing : .leading, bar.x)
                    .padding(.top, bar.y)
                    .frame(maxWidth: .infinity, alignment: bar.trailing ? .topTrailing : .topLeading)
            }
        }
        .frame(height: SkeletonMeasure.height(row))
    }
}

extension View {
    /// A skeleton row's pulse: down to ``SkeletonMeasure/low`` and back each ``Look/Timing/pulse`` on the breathe curve, beginning
    /// its row's stagger after the first; one animation the system carries, running only while it may (``TouchLoop``).
    func skeletonPulse(row: Int, on: Bool) -> some View {
        modifier(SkeletonPulse(row: row, on: on))
    }
}

private struct SkeletonPulse: ViewModifier {
    let row: Int
    let on: Bool
    @State private var faint = false

    func body(content: Content) -> some View {
        content
            .animation(faint ? TouchMotion.loop(reduced: false)?.delay(SkeletonMeasure.delay(row)) : nil) { $0.opacity(faint ? SkeletonMeasure.low : 1) }
            .loops(on) { faint = $0 }
    }
}

/// A region's wait as the Mac's loader makes it (DESIGN-SYSTEM.md sections 3.6 and 3.7, Loading; ``Loading``): nothing for
/// ``Look/Timing/skeletonDelay``, its room kept; then skeleton rows in the shape of the rows that will take their place, fading in
/// over `fast`; from ``Look/Timing/slowSaid`` one line under them saying what it waits on. Its pulse stands still at full strength
/// under Reduce Motion. It leaves at once, the content taking its place fading in: ``SwiftUI/View/touchLoader(reading:rows:waitsOn:said:inset:)``
/// does both, and a screen whose loader and content stand apart tells them itself (`shown`, ``TouchLoader/arrival(_:)``). One loader
/// a region; no screen draws a skeleton of its own. VoiceOver hears `said`.
public struct TouchLoader: View {
    let rows: [TouchSkeletonRow]
    let waitsOn: String
    let said: String
    let shown: (() -> Void)?
    @State private var stage = LoadingStage.quiet
    @Environment(\.look) private var look

    /// `shown`: told once, as its skeleton first shows, so the content after it knows to fade in.
    public init(_ rows: [SkeletonRow], waitsOn: String, said: String, shown: (() -> Void)? = nil) {
        self.init(rows: rows.map(TouchSkeletonRow.design), waitsOn: waitsOn, said: said, shown: shown)
    }

    /// The same, over the phone's own rows as well as the design's.
    public init(rows: [TouchSkeletonRow], waitsOn: String, said: String, shown: (() -> Void)? = nil) {
        self.rows = Array(rows.prefix(SkeletonMeasure.most))
        self.waitsOn = waitsOn
        self.said = said
        self.shown = shown
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TouchSkeletonRows(rows: rows, pulses: stage != .quiet)
                .opacity(stage == .quiet ? 0 : 1)
                .fades(on: stage == .quiet)
            if stage == .slow {
                Text(waitsOn)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textTertiary))
                    .padding(.leading, rows.first?.words ?? 0)
                    .frame(height: SkeletonMeasure.slowLine)
                    .transition(.opacity.animation(TouchMotion.leave()))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stage == .slow ? "\(said), \(waitsOn)" : said)
        .task {
            await TouchWait.follow { now in
                if TouchLoader.firstShows(from: stage, to: now) { shown?() }
                stage = now
            }
        }
    }

    /// Whether the skeleton first shows as its wait goes from one stage to the next: the moment `shown` is told.
    static func firstShows(from stage: LoadingStage, to next: LoadingStage) -> Bool {
        stage == .quiet && next != .quiet
    }

    /// How content takes a loader's place (``Loading/arrival(loaderShown:)``): fading in over `fast` on the mechanical curve where
    /// the loader showed, in the same place; at once where it never did.
    public static func arrival(_ loaderShown: Bool) -> AnyTransition {
        guard let fade = Loading.arrival(loaderShown: loaderShown) else { return .identity }
        return .asymmetric(insertion: .opacity.animation(TouchMotion.mechanical(fade)), removal: .identity)
    }
}

public extension View {
    /// This content with its wait: while `reading`, the loader (``TouchLoader``) of `rows` stands in its place, `inset` from its
    /// room's edges; once read, this arrives by the design's cross-fade where the loader showed, and at once where the read was fast.
    /// The one call a region's first read needs: no flag to keep, no transition to name. It puts nothing round either: in a lazy
    /// stack this content's rows stay lazy, and what is laid on the result is laid on whichever of the two stands.
    func touchLoader(reading: Bool, rows: [TouchSkeletonRow], waitsOn: String, said: String, inset: EdgeInsets = EdgeInsets()) -> some View {
        Loaded(reading: reading, rows: rows, waitsOn: waitsOn, said: said, inset: inset) { self }
    }

    /// The same, over the design's rows.
    func touchLoader(reading: Bool, rows: [SkeletonRow], waitsOn: String, said: String, inset: EdgeInsets = EdgeInsets()) -> some View {
        touchLoader(reading: reading, rows: rows.map(TouchSkeletonRow.design), waitsOn: waitsOn, said: said, inset: inset)
    }

    /// These words while what they will say is `reading`: their own room held, so nothing beside them moves as they come, and in it
    /// one line of a skeleton, no wider than they are. For words that stand in a room of their own on a page that is already read.
    func wordsSkeleton(_ reading: Bool) -> some View {
        opacity(reading ? 0 : 1)
            .overlay(alignment: .leading) {
                if reading { TouchSkeletonRows(rows: [.words], pulses: true).clipped() }
            }
    }
}

private struct Loaded<Content: View>: View {
    let reading: Bool
    let rows: [TouchSkeletonRow]
    let waitsOn: String
    let said: String
    let inset: EdgeInsets
    @ViewBuilder let content: () -> Content
    @State private var loaderShown = false

    var body: some View {
        if reading {
            TouchLoader(rows: rows, waitsOn: waitsOn, said: said) { loaderShown = true }
                .padding(inset)
                .onAppear { loaderShown = false }
        } else {
            content().transition(TouchLoader.arrival(loaderShown))
        }
    }
}
