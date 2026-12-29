import SailDesign
import SwiftUI

/// Sail's mark as the loader (DESIGN-SYSTEM.md section 3.7, "when the mark is the loader"): for a wait that owns a whole surface and
/// has no shape to draw (the app's own launch; a computer, sandbox or template that is starting, opening or being built). The mark
/// drawing itself (``DrawingMark``), ``side`` across, alone at the middle of its room whatever stands under it; nothing for
/// ``Look/Timing/skeletonDelay``, then the mark and under it one quiet line saying what is starting (`said`; none where `line` is
/// false, the launch, which stands with no word), and from ``Look/Timing/slowSaid`` the line saying what it waits on. It fades out
/// as what it waited for takes its place.
///
/// A wait that `failed` holds the mark still and whole where it stood, and `under` it stand the words and the actions of the
/// failure. `held` holds the mark at that part of its cycle, shown at once: a frame of it. Never for a list, a page or a button, and
/// never two on screen. The ground is the caller's. VoiceOver hears `said` as work under way, and what it waits on once it is slow.
public struct TouchMarkLoader<Under: View>: View {
    /// The mark's side: larger than the still tile mark (``BrandGlyph/side``), since it stands alone with no tile round it. The same
    /// in the wait and the failed wait, so the mark neither moves nor changes size as the wait fails.
    public static var side: Double {
        56
    }

    let said: String
    let line: Bool
    let waitsOn: String
    let held: Double?
    let failed: Bool
    let under: Under
    @State private var stage = LoadingStage.quiet
    @Environment(\.look) private var look

    public init(_ said: String, line: Bool = true, waitsOn: String, held: Double? = nil, failed: Bool = false, @ViewBuilder under: () -> Under) {
        self.said = said
        self.line = line
        self.waitsOn = waitsOn
        self.held = held
        self.failed = failed
        self.under = under()
    }

    public var body: some View {
        let shows = TouchMarkLoader.shows(stage: stage, held: held != nil, failed: failed)
        ZStack(alignment: Alignment(horizontal: .center, vertical: .loaderMark)) {
            Color.clear
            VStack(spacing: Look.Space.l) {
                DrawingMark(side: Self.side, label: stage == .slow ? "\(said), \(waitsOn)" : said, held: held, still: failed)
                    .alignmentGuide(.loaderMark) { $0[VerticalAlignment.center] }
                    .accessibilityHidden(failed)
                if failed {
                    under
                } else if line || stage == .slow {
                    lines
                }
            }
            .padding(.horizontal, Look.Space.xxl)
            .frame(maxWidth: Look.readableWidth)
            .opacity(shows ? 1 : 0)
            .fades(on: shows)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .transition(.opacity.animation(TouchMotion.leave()))
        .task { await TouchWait.follow { stage = $0 } }
    }

    /// What is starting, and under it what the wait is on once it is slow: the mark's label says both to VoiceOver.
    private var lines: some View {
        VStack(spacing: Look.Space.xs) {
            if line { quiet(said) }
            if stage == .slow { quiet(waitsOn).transition(.opacity.animation(TouchMotion.leave())) }
        }
        .accessibilityHidden(true)
    }

    private func quiet(_ words: String) -> some View {
        Text(words)
            .sailText(.small)
            .foregroundStyle(Color(look.textTertiary))
            .multilineTextAlignment(.center)
    }

    /// Whether the mark shows: past the wait's quiet; at once where the wait failed (the mark stays where it stood) or a frame
    /// holds it.
    static func shows(stage: LoadingStage, held: Bool, failed: Bool) -> Bool {
        failed || held || stage != .quiet
    }
}

public extension TouchMarkLoader where Under == EmptyView {
    /// A wait that cannot fail where it stands: the mark and its lines alone.
    init(_ said: String, line: Bool = true, waitsOn: String, held: Double? = nil) {
        self.init(said, line: line, waitsOn: waitsOn, held: held, failed: false) { EmptyView() }
    }
}

extension VerticalAlignment {
    /// The middle of a loader's mark, which stands at the middle of its room whatever is said under it.
    private enum LoaderMark: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    static let loaderMark = VerticalAlignment(LoaderMark.self)
}
