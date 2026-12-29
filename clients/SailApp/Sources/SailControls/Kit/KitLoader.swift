import AppKit
import SailLook
import SwiftUI

extension Kit {
    /// A region's wait (DESIGN-SYSTEM.md section 3.6, Loading; ``Loading``): nothing for ``Look/Timing/skeletonDelay``, its room
    /// kept; then skeleton rows in the shape of the rows that will take their place (``SkeletonRow``), fading in over `fast`; from
    /// ``Look/Timing/slowSaid`` one line under them saying what it waits on (`waitsOn`), announced once. Its pulse runs only while
    /// it shows in a window seen and motion is not reduced. It leaves at once, its room with it, the content taking its place fading
    /// in (``Kit/arrival(_:)``), so nothing below it moves twice. VoiceOver hears it as `said`
    /// (the word Loading, never drawn). `standing`: the stage a kit sheet shows it at, its clock stopped; the app never sets it.
    public struct Loader: View {
        let rows: [SkeletonRow]
        let waitsOn: String
        let said: String
        let identifier: String
        let standing: LoadingStage?
        let shown: (() -> Void)?
        @State private var stage = LoadingStage.quiet
        @State private var seen = true
        @Environment(\.drawsOffscreen) private var offscreen
        @Environment(\.look) private var look

        /// `shown`: told once, as its skeleton first shows, so the content after it knows to fade in (``Kit/arrival(_:)``).
        public init(_ rows: [SkeletonRow], waitsOn: String, said: String, identifier: String, standing: LoadingStage? = nil, shown: (() -> Void)? = nil) {
            self.rows = SkeletonMeasure.rows(rows)
            self.waitsOn = waitsOn
            self.said = said
            self.identifier = identifier
            self.standing = standing
            self.shown = shown
        }

        private var showing: LoadingStage {
            standing ?? stage
        }

        public var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                SkeletonRows(rows, pulses: standing == nil && seen && Loading.pulses(shown: showing != .quiet, reduced: KitMotion.reduced))
                    .opacity(showing == .quiet ? 0 : 1)
                    .animation(standing == nil ? KitMotion.leave(Look.Timing.fade) : nil, value: showing == .quiet)
                if showing == .slow { SlowWords(waitsOn).padding(.leading, wordsInset) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if !offscreen { WindowSeen { seen = $0 } } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(showing == .slow ? "\(said), \(waitsOn)" : said)
            .accessibilityIdentifier(identifier)
            .waits(identifier, standing: standing, stage: $stage, waitsOn: waitsOn, shown: shown)
        }

        /// Where its words start: where the first row's words do, a page's or a side panel's.
        private var wordsInset: Double {
            rows.first.flatMap { SkeletonMeasure.bars($0, index: 0).first { $0.shape == .bar }?.x } ?? 0
        }
    }

    /// The one line a slow wait adds (DESIGN-SYSTEM.md section 3.6, Loading, rule 4): what it waits on in `small` `ink-3`, in the
    /// room ``SkeletonMeasure/slowLine`` keeps, fading in over `fast`.
    struct SlowWords: View {
        let waitsOn: String
        @Environment(\.look) private var look

        init(_ waitsOn: String) {
            self.waitsOn = waitsOn
        }

        var body: some View {
            Text(waitsOn)
                .font(.interface(.small))
                .foregroundStyle(Color(look.textTertiary))
                .lineLimit(1)
                .frame(height: SkeletonMeasure.slowLine)
                .transition(.opacity.animation(KitMotion.leave(Look.Timing.fade)))
        }
    }

    /// Skeleton rows on their rows' grid (``SkeletonMeasure``): bars, squares and discs in `well-2`, each row pulsing down to
    /// ``SkeletonMeasure/low`` and back on the breathe curve (``KitMotion/loop(_:)``), a stagger after the one above, or standing
    /// still at full strength while `pulses` is false. The rows are laid out once; the pulse is each row's opacity alone,
    /// animated and never drawn again frame by frame.
    public struct SkeletonRows: View {
        let rows: [SkeletonRow]
        let pulses: Bool
        @Environment(\.look) private var look

        public init(_ rows: [SkeletonRow], pulses: Bool = false) {
            self.rows = SkeletonMeasure.rows(rows)
            self.pulses = pulses
        }

        public var body: some View {
            GeometryReader { room in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0, case .page = row { Hairline(.across) }
                        self.row(row, index: index, width: Double(room.size.width))
                            .modifier(Pulse(on: pulses, row: index))
                            .padding(.top, index == 0 || row.isPage ? 0 : SkeletonMeasure.gap(row))
                    }
                }
            }
            .frame(height: SkeletonMeasure.height(of: rows))
            .accessibilityHidden(true)
        }

        private func row(_ row: SkeletonRow, index: Int, width: Double) -> some View {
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

    /// A skeleton row's pulse while `on`: its opacity down to ``SkeletonMeasure/low`` and back each ``Look/Timing/pulse``, begun
    /// ``SkeletonMeasure/delay(_:)`` after the first row's; off, or with motion reduced, at full strength at once.
    private struct Pulse: ViewModifier {
        let on: Bool
        let row: Int
        @State private var low = false

        func body(content: Content) -> some View {
            let pulses = on && !KitMotion.reduced
            content
                .opacity(low ? SkeletonMeasure.low : 1)
                .animation(low ? KitMotion.loop(Look.Timing.pulse)?.delay(SkeletonMeasure.delay(row)) : nil, value: low)
                .onChange(of: pulses, initial: true) { _, pulses in low = pulses }
        }
    }

    /// How content takes a loader's place (``Loading/arrival(loaderShown:)``): fading in over `fast` on the mechanical curve where
    /// the loader showed, as the loader fades out, in the same place; at once where it never did.
    @MainActor
    public static func arrival(_ loaderShown: Bool) -> AnyTransition {
        guard let fade = Loading.arrival(loaderShown: loaderShown) else { return .identity }
        return .asymmetric(insertion: .opacity.animation(KitMotion.enter(fade)), removal: .identity)
    }

    /// The compact spinner of a control at work (DESIGN-SYSTEM.md section 3.6, rule 3): what stood in its place (`instead`, a
    /// button's icon, or nothing) for ``Look/Timing/skeletonDelay``, then the spinner (``Kit/Spinner``), so a fast act shows none.
    public struct BusyMark: View {
        let instead: KitIcon?
        let side: Double

        public init(instead: KitIcon? = nil, side: Double = ButtonSize.mark) {
            self.instead = instead
            self.side = side
        }

        public var body: some View {
            Kit.Spinner(side: side, instead: instead)
        }
    }
}

extension View {
    /// A loader's wait followed on the clock from when it appears until it leaves (``Loading``), its content coming ending the
    /// view and the wait with it: `stage` set as it changes, `shown` told once as it first shows past quiet, `waitsOn` said to
    /// VoiceOver once as it turns slow, and ``LoaderLog`` told where loader `identifier` stands. `standing` (a kit sheet's still
    /// stage) follows no clock.
    func waits(_ identifier: String, standing: LoadingStage?, stage: Binding<LoadingStage>, waitsOn: String, shown: (() -> Void)?) -> some View {
        onAppear { LoaderLog.shared.stands(identifier, at: standing ?? stage.wrappedValue) }
            .onDisappear { LoaderLog.shared.left(identifier) }
            .task {
                guard standing == nil else { return }
                let began = Date()
                while let next = Loading.next(waited: Date().timeIntervalSince(began)) {
                    try? await Task.sleep(for: .seconds(next + Look.Timing.past))
                    guard !Task.isCancelled else { return }
                    let now = Loading.stage(waited: Date().timeIntervalSince(began))
                    if now != .quiet, stage.wrappedValue == .quiet { shown?() }
                    if now == .slow, stage.wrappedValue != .slow { WaitClock.announce(waitsOn) }
                    stage.wrappedValue = now
                    LoaderLog.shared.stands(identifier, at: now)
                }
            }
    }
}

private extension SkeletonRow {
    var isPage: Bool {
        if case .page = self { true } else { false }
    }
}

/// Which loaders stand where, and how often each showed its skeleton: what the drive reads to prove a held answer shows one and
/// a fast answer never did. Kept by the loaders themselves; nothing in the app reads it.
@MainActor
package final class LoaderLog {
    package static let shared = LoaderLog()
    /// Each loader on screen now and its stage.
    package private(set) var standing: [String: LoadingStage] = [:]
    /// How many times each loader showed past `quiet` since it was last watched.
    package private(set) var shown: [String: Int] = [:]

    func stands(_ id: String, at stage: LoadingStage) {
        if stage != .quiet, standing[id] == .quiet || standing[id] == nil { shown[id, default: 0] += 1 }
        standing[id] = stage
    }

    func left(_ id: String) {
        standing[id] = nil
    }

    /// Counts loader `id`'s showings from now on.
    package func watch(_ id: String) {
        shown[id] = 0
    }
}

/// Whether the window it stands in is on screen and not covered whole: told as it moves to a window and as the window's occlusion
/// changes, so a loop runs only while it can be seen.
struct WindowSeen: NSViewRepresentable {
    let seen: (Bool) -> Void

    func makeNSView(context _: Context) -> Probe {
        Probe(seen: seen)
    }

    func updateNSView(_ view: Probe, context _: Context) {
        view.seen = seen
    }

    final class Probe: NSView {
        var seen: (Bool) -> Void
        private var told: Bool?

        init(seen: @escaping (Bool) -> Void) {
            self.seen = seen
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            changed()
        }

        @objc private func changed() {
            let now = window.map { $0.occlusionState.contains(.visible) } ?? false
            guard now != told else { return }
            told = now
            let seen = seen
            DispatchQueue.main.async { seen(now) }
        }
    }
}
