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
        @State private var showedAt: Date?
        @State private var seen = true
        @Environment(\.accessibilityReduceMotion) private var reduced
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
                SkeletonRows(rows, since: showedAt, pulses: standing == nil && seen && Loading.pulses(shown: showing != .quiet, reduced: reduced))
                    .opacity(showing == .quiet ? 0 : 1)
                    .animation(standing == nil ? .linear(duration: Look.Timing.fade) : nil, value: showing == .quiet)
                if showing == .slow {
                    Text(waitsOn)
                        .font(.interface(.small))
                        .foregroundStyle(Color(look.textTertiary))
                        .padding(.leading, wordsInset)
                        .frame(height: SkeletonMeasure.slowLine)
                        .transition(.opacity.animation(.linear(duration: Look.Timing.fade)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if !offscreen { WindowSeen { seen = $0 } } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(showing == .slow ? "\(said), \(waitsOn)" : said)
            .accessibilityIdentifier(identifier)
            .onAppear { LoaderLog.shared.stands(identifier, at: showing) }
            .onDisappear { LoaderLog.shared.left(identifier) }
            .task { if standing == nil { await follow() } }
        }

        /// Where its words start: where the first row's words do, a page's or a side panel's.
        private var wordsInset: Double {
            rows.first.flatMap { SkeletonMeasure.bars($0, index: 0).first { $0.shape == .bar }?.x } ?? 0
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
                if now == .slow, stage != .slow {
                    NSAccessibility.post(
                        element: NSApplication.shared, notification: .announcementRequested,
                        userInfo: [.announcement: waitsOn, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
                    )
                }
                stage = now
                LoaderLog.shared.stands(identifier, at: now)
            }
        }
    }

    /// Skeleton rows on their rows' grid (``SkeletonMeasure``): bars, squares and discs in `well-2`, each row pulsing a stagger after
    /// the one above from `since`, or standing still at full strength while `pulses` is false.
    public struct SkeletonRows: View {
        let rows: [SkeletonRow]
        let since: Date?
        let pulses: Bool
        @Environment(\.look) private var look

        public init(_ rows: [SkeletonRow], since: Date? = nil, pulses: Bool = false) {
            self.rows = SkeletonMeasure.rows(rows)
            self.since = since
            self.pulses = pulses
        }

        public var body: some View {
            TimelineView(.animation(paused: !pulses || since == nil)) { context in
                let elapsed = since.map { context.date.timeIntervalSince($0) }
                GeometryReader { room in
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            if index > 0, case .page = row { Hairline(.across) }
                            self.row(row, index: index, width: Double(room.size.width))
                                .opacity(pulses ? elapsed.map { Loading.pulse(elapsed: $0, row: index) } ?? 1 : 1)
                                .padding(.top, index == 0 || row.isPage ? 0 : SkeletonMeasure.gap(row))
                        }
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

    /// How content takes a loader's place (``Loading/arrival(loaderShown:)``): fading in over `fast` on the mechanical curve where
    /// the loader showed, as the loader fades out, in the same place; at once where it never did.
    public static func arrival(_ loaderShown: Bool) -> AnyTransition {
        guard let fade = Loading.arrival(loaderShown: loaderShown) else { return .identity }
        return .asymmetric(insertion: .opacity.animation(KitMotion.mechanical(fade)), removal: .identity)
    }

    /// The compact spinner of a control at work (DESIGN-SYSTEM.md section 3.6, rule 3): what stood in its place (`instead`, a
    /// button's icon, or nothing) for ``Look/Timing/skeletonDelay``, then the spinner, so a fast act shows none. Drawn offscreen (a
    /// sheet's still frame), the spinner.
    public struct BusyMark: View {
        let instead: KitIcon?
        let side: Double
        @State private var late = false
        @Environment(\.drawsOffscreen) private var offscreen

        public init(instead: KitIcon? = nil, side: Double = ButtonSize.mark) {
            self.instead = instead
            self.side = side
        }

        public var body: some View {
            ZStack {
                if late || offscreen {
                    Kit.Spinner(side: side)
                } else if let instead {
                    Kit.Icon(instead, side: side)
                }
            }
            .frame(width: side, height: side)
            .task {
                try? await Task.sleep(for: .seconds(Look.Timing.skeletonDelay))
                if !Task.isCancelled { late = true }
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
