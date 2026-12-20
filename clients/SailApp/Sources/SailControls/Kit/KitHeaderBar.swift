import QuartzCore
import SailLook
import SwiftUI

extension Kit {
    /// The main surface's one header row (DESIGN-SYSTEM.md section 4, item 6): 44 tall on `main` with the hairline along its foot,
    /// `lead` saying the place from the main surface's content inset (20), `trail` its controls ending 8 in from its trailing edge, a
    /// group's 16 between them; the place gives way first. Never a second toolbar under it.
    public struct HeaderBar<Lead: View, Trail: View>: View {
        let lead: Lead
        let trail: Trail
        @Environment(\.look) private var look

        public init(@ViewBuilder lead: () -> Lead, @ViewBuilder trail: () -> Trail) {
            self.lead = lead()
            self.trail = trail()
        }

        @Environment(\.leadGlide) private var glide

        public var body: some View {
            HStack(spacing: HeaderMeasure.gap) {
                lead.frame(maxWidth: .infinity, alignment: .leading).layoutPriority(0)
                    .keyframeAnimator(initialValue: 0.0, trigger: glide?.turn ?? 0) { content, x in
                        content.offset(x: x)
                    } keyframes: { _ in
                        KeyframeTrack {
                            MoveKeyframe(glide?.from ?? 0)
                            LinearKeyframe(0.0, duration: glide?.duration ?? 0, timingCurve: KitMotion.mechanicalCurve)
                        }
                    }
                HStack(spacing: HeaderMeasure.controlGap) { trail }.fixedSize().layoutPriority(1)
            }
            .padding(.leading, HeaderMeasure.leading)
            .padding(.trailing, HeaderMeasure.trailing)
            .frame(maxWidth: .infinity, minHeight: HeaderMeasure.height, maxHeight: HeaderMeasure.height)
            .background(Color(look.surface))
            .overlay(alignment: .bottom) { Hairline(.across) }
        }
    }

    /// A place's name as the header says it (DESIGN-SYSTEM.md section 4, item 6): its state's glyph (its column kept where it has none,
    /// so the title stands where it always does); its channel as a quiet small button that goes to the channel's page, then `›`;
    /// its title in `heading` `ink`; its quiet secondary line in `small` `ink-3`; a mark after them with its words on hover (a
    /// restricted thread's lock). A sub-thread's line names the thread it was started from between its channel and its title, a
    /// quiet small button as the channel's that opens that thread, then `›` (`parent`), never wider than ``HeaderMeasure/parentMost``
    /// and whole on hover. The secondary line gives way first, then the channel and the parent, then the title, each cut at its
    /// end and said whole on hover while cut.
    public struct PlaceLine: View {
        /// The channel's quiet button: its words, what VoiceOver and the drive find it by, and where it goes.
        public struct Crumb {
            let title: String
            let identifier: String
            let press: () -> Void

            public init(_ title: String, identifier: String, press: @escaping () -> Void) {
                self.title = title
                self.identifier = identifier
                self.press = press
            }
        }

        let glyph: RowGlyph
        let crumb: Crumb?
        let parent: Crumb?
        let title: String
        let detail: String
        let mark: (icon: KitIcon, tip: String)?
        let renames: (hint: String, identifier: String, begin: () -> Void)?
        @Environment(\.look) private var look

        /// `renames`: a double-click on its title or its secondary line begins the rename, its `hint` on their tooltip, the title
        /// found by `identifier`.
        public init(
            glyph: RowGlyph = .none, crumb: Crumb? = nil, parent: Crumb? = nil, title: String, detail: String = "", mark: (icon: KitIcon, tip: String)? = nil,
            renames: (hint: String, identifier: String, begin: () -> Void)? = nil
        ) {
            self.glyph = glyph
            self.crumb = crumb
            self.parent = parent
            self.title = title
            self.detail = detail
            self.mark = mark
            self.renames = renames
        }

        public var body: some View {
            HStack(spacing: 0) {
                glyphView.padding(.trailing, HeaderMeasure.glyphGap)
                if let crumb {
                    Kit.Button(crumb.title, kind: .quiet, size: .small, action: crumb.press)
                        .accessibilityIdentifier(crumb.identifier)
                        .layoutPriority(1)
                    between
                }
                if let parent {
                    Kit.Button(parent.title, kind: .quiet, size: .small, action: parent.press)
                        .frame(maxWidth: HeaderMeasure.parentMost, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .tip(parent.title)
                        .accessibilityIdentifier(parent.identifier)
                        .layoutPriority(1)
                    between
                }
                CutText(title, font: .interface(.labelStrong), ink: look.text, fills: false, hint: renames?.hint)
                    .layoutPriority(2)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(renames?.identifier ?? "")
                    .onTapGesture(count: 2) { renames?.begin() }
                if !detail.isEmpty {
                    CutText(detail, font: .interface(.small), ink: look.textTertiary, fills: false, hint: renames?.hint)
                        .padding(.leading, HeaderMeasure.detailGap)
                        .onTapGesture(count: 2) { renames?.begin() }
                }
                if let mark {
                    Kit.Icon(mark.icon, side: ButtonSize.mark)
                        .foregroundStyle(Color(look.textTertiary))
                        .padding(.leading, HeaderMeasure.markGap)
                        .tip(mark.tip)
                        .accessibilityLabel(mark.tip)
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .accessibilityElement(children: .contain)
        }

        /// The `›` between a crumb and what follows it.
        private var between: some View {
            Text(ShellWords.between)
                .font(.interface(.label))
                .foregroundStyle(Color(look.textTertiary))
                .padding(.leading, HeaderMeasure.beforeBetween)
                .padding(.trailing, HeaderMeasure.afterBetween)
                .fixedSize()
                .accessibilityHidden(true)
        }

        @ViewBuilder private var glyphView: some View {
            Group {
                switch glyph {
                case .none: Color.clear
                case let .status(status, said): Kit.StatusGlyph(status, said: said)
                case let .icon(icon): Kit.Icon(icon, side: ListRowMeasure.glyph).foregroundStyle(Color(look.textSecondary))
                case let .mark(icon, said):
                    Kit.Icon(icon, side: ListRowMeasure.glyph).foregroundStyle(Color(look.textSecondary))
                        .accessibilityElement().accessibilityLabel(said ?? "").accessibilityHidden(said == nil).accessibilitySortPriority(-1)
                }
            }
            .frame(width: ListRowMeasure.glyph, height: ListRowMeasure.glyph)
        }
    }
}

/// A header's leading group gliding beside the side panel as it moves (DESIGN-SYSTEM.md section 3.6, "Panels: lay out once, then
/// move"): laid out at its new place, drawn back where it stood and moved to its place on the panel's curve with the main surface's
/// body, its trailing controls standing still. What holds the header plays it (``Kit/HeaderBar`` reads it from the environment); a
/// header with none stands.
@MainActor
@Observable
public final class LeadGlide {
    /// How many glides were played: each a new one, from ``from``.
    public private(set) var turn = 0
    /// How far from its place the lead starts, and over how long it comes to it.
    public private(set) var from = 0.0
    public private(set) var duration = 0.0
    @ObservationIgnored private var began = 0.0

    public init() {}

    /// The lead drawn `distance` back from its place, more where an earlier glide had not yet brought it there, and moved to it
    /// over `leg`'s time; at once with none.
    package func play(_ leg: Leg?, now: Double = CACurrentMediaTime()) {
        let stood = at(now)
        guard let leg, let travel = leg.travel else {
            if stood != 0 { (from, duration, turn) = (0, 0, turn + 1) }
            return
        }
        began = now
        (from, duration) = (travel.from + stood, leg.duration * Motion.shared.pace)
        Motion.busy(for: duration)
        turn += 1
    }

    /// Where the lead stands from its place at `now`, on the mechanical curve.
    package func at(_ now: Double) -> Double {
        guard duration > 0, now < began + duration else { return 0 }
        return from * (1 - Motion.progress(max(0, now - began) / duration))
    }
}

private struct LeadGlideKey: EnvironmentKey {
    static let defaultValue: LeadGlide? = nil
}

public extension EnvironmentValues {
    /// The glide a header's leading group plays as the side panel moves beside it; none where nothing holding it plays one.
    var leadGlide: LeadGlide? {
        get { self[LeadGlideKey.self] }
        set { self[LeadGlideKey.self] = newValue }
    }
}
