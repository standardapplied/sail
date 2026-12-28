import SailDesign
import SwiftUI

/// Skeleton rows, each on the grid of the row it stands for: the design's on their measures (``SkeletonMeasure``), as the Mac draws
/// them, bars, squares and discs in `well-2`; the phone's own on their rows' layout (``TouchSkeletonRow``). Each row pulses a stagger
/// after the one above from `since`, or stands still at full strength while `pulses` is false. At most ``SkeletonMeasure/most``.
public struct TouchSkeletonRows: View {
    let rows: [TouchSkeletonRow]
    let since: Date?
    let pulses: Bool
    @Environment(\.look) private var look

    public init(_ rows: [SkeletonRow], since: Date? = nil, pulses: Bool = false) {
        self.init(rows: rows.map(TouchSkeletonRow.design), since: since, pulses: pulses)
    }

    public init(rows: [TouchSkeletonRow], since: Date? = nil, pulses: Bool = false) {
        self.rows = Array(rows.prefix(SkeletonMeasure.most))
        self.since = since
        self.pulses = pulses
    }

    public var body: some View {
        TimelineView(.animation(paused: !pulses || since == nil)) { context in
            let elapsed = since.map { context.date.timeIntervalSince($0) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    self.row(row, index: index)
                        .opacity(pulses ? elapsed.map { Loading.pulse(elapsed: $0, row: index) } ?? 1 : 1)
                        .padding(.top, index == 0 ? 0 : Self.gap(above: row))
                }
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

/// A region's wait as the Mac's loader makes it (DESIGN-SYSTEM.md section 3.6, Loading; ``Loading``): nothing for
/// ``Look/Timing/skeletonDelay``, its room kept; then skeleton rows in the shape of the rows that will take their place, fading in
/// over `fast`; from ``Look/Timing/slowSaid`` one line under them saying what it waits on. Its pulse stands still under Reduce
/// Motion. It leaves at once, the content taking its place fading in (``TouchLoader/arrival(_:)``). VoiceOver hears `said`.
public struct TouchLoader: View {
    let rows: [TouchSkeletonRow]
    let waitsOn: String
    let said: String
    let shown: (() -> Void)?
    @State private var stage = LoadingStage.quiet
    @State private var showedAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduced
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
            TouchSkeletonRows(rows: rows, since: showedAt, pulses: Loading.pulses(shown: stage != .quiet, reduced: reduced))
                .opacity(stage == .quiet ? 0 : 1)
                .animation(.linear(duration: Look.Timing.fade), value: stage == .quiet)
            if stage == .slow {
                Text(waitsOn)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textTertiary))
                    .padding(.leading, rows.first?.words ?? 0)
                    .frame(height: SkeletonMeasure.slowLine)
                    .transition(.opacity.animation(.linear(duration: Look.Timing.fade)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stage == .slow ? "\(said), \(waitsOn)" : said)
        .task { await follow() }
    }

    /// Its stages on the clock from when it appeared, until it leaves: its content coming ends the view, and the task with it.
    private func follow() async {
        let began = Date()
        while let next = Loading.next(waited: Date().timeIntervalSince(began)) {
            try? await Task.sleep(for: .seconds(next + Look.Timing.past))
            guard !Task.isCancelled else { return }
            let now = Loading.stage(waited: Date().timeIntervalSince(began))
            if now != .quiet, stage == .quiet {
                showedAt = Date()
                shown?()
            }
            stage = now
        }
    }

    /// How content takes a loader's place (``Loading/arrival(loaderShown:)``): fading in over `fast` on the mechanical curve where
    /// the loader showed, in the same place; at once where it never did.
    public static func arrival(_ loaderShown: Bool) -> AnyTransition {
        guard let fade = Loading.arrival(loaderShown: loaderShown) else { return .identity }
        let curve = Look.Ease.mechanical
        return .asymmetric(insertion: .opacity.animation(.timingCurve(curve.x1, curve.y1, curve.x2, curve.y2, duration: fade)), removal: .identity)
    }
}

/// Work under way in a control, as the Mac draws it (DESIGN-SYSTEM.md section 3.6, rule 3): a ring and an arc turning once in
/// ``Look/Timing/turn`` in the working ink, still where motion is reduced; what stood in its place (`instead`, an icon, or nothing)
/// for ``Look/Timing/skeletonDelay`` first, so a fast act shows none.
public struct TouchBusyMark: View {
    let instead: LineIcon?
    let side: Double
    /// What stands in its place until it shows, where that is not one of the design's line icons (a field's symbol).
    private var standIn: AnyView?
    @State private var late = false
    @State private var turned = false
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduced

    public init(instead: LineIcon? = nil, side: Double = ButtonSize.mark) {
        self.instead = instead
        self.side = side
    }

    /// A mark of `side` standing as `instead` until it shows: a field's lens, say.
    public init(side: Double, @ViewBuilder standingAs instead: () -> some View) {
        self.instead = nil
        self.side = side
        standIn = AnyView(instead())
    }

    public var body: some View {
        ZStack {
            if late {
                let width = LineIcon.width * side / LineIcon.side
                Circle().stroke(Color(look.separatorStrong), lineWidth: width)
                Circle()
                    .trim(from: 0, to: 1 / 4)
                    .stroke(Color(look.text), style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(turned ? 360 : 0))
                    .animation(reduced ? nil : .linear(duration: Look.Timing.turn).repeatForever(autoreverses: false), value: turned)
                    .onAppear { turned = !reduced }
            } else if let instead {
                LineIconView(icon: instead, size: side)
            } else if let standIn {
                standIn
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
        .task {
            try? await Task.sleep(for: .seconds(Look.Timing.skeletonDelay))
            if !Task.isCancelled { late = true }
        }
    }
}
