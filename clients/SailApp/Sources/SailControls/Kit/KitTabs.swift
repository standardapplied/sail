import SailLook
import SwiftUI

extension Kit {
    /// A strip of underline tabs, for switching views of one place (DESIGN-SYSTEM.md section 5, Tabs): labels in `label` 500, 16
    /// apart, each with an 8 pt hit margin either side; `ink-2` at rest, `ink` under the pointer and chosen (its weight unchanged), an
    /// optional count after the label in `small` `ink-3`; under the chosen one a 2 pt `ink` underline the label's width, flush with
    /// the bar's foot, sliding to a new choice. One tab stop: ← and → move and choose at once, mirrored right to left.
    public struct Tabs: View {
        public struct Tab: Identifiable, Equatable {
            public let id: String
            public let title: String
            public let count: Int?
            public let enabled: Bool
            /// What the drive and VoiceOver find it by.
            public let identifier: String?

            public init(_ id: String, _ title: String, count: Int? = nil, enabled: Bool = true, identifier: String? = nil) {
                self.id = id
                self.title = title
                self.count = count
                self.enabled = enabled
                self.identifier = identifier
            }
        }

        let tabs: [Tab]
        @Binding var chosen: String
        let height: Double
        @Namespace private var underline
        @FocusState private var focused: Bool
        @Environment(\.layoutDirection) private var direction
        @Environment(\.accessibilityReduceMotion) private var reduced

        /// `height`: `TabsMeasure.panel` in a side panel, `TabsMeasure.header` in a header, where the underline lies on its hairline.
        public init(_ tabs: [Tab], chosen: Binding<String>, height: Double = TabsMeasure.panel) {
            self.tabs = tabs
            _chosen = chosen
            self.height = height
        }

        public var body: some View {
            HStack(spacing: TabsMeasure.between - 2 * TabsMeasure.margin) {
                ForEach(tabs) { tab in
                    TabLabel(tab: tab, chosen: tab.id == chosen, focused: focused && tab.id == chosen, underline: underline) { choose(tab.id) }
                }
            }
            .padding(.horizontal, -TabsMeasure.margin)
            .frame(height: height, alignment: .bottom)
            .animation(reduced ? nil : KitMotion.mechanical(Look.Timing.slide), value: chosen)
            .focusable(interactions: .activate)
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.rightArrow) { step(forward: true) }
            .onKeyPress(.leftArrow) { step(forward: false) }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isTabBar)
        }

        private func choose(_ id: String) {
            chosen = id
        }

        private func step(forward: Bool) -> KeyPress.Result {
            chosen = TabsKeys.next(after: chosen, forward: forward, rightToLeft: direction == .rightToLeft, in: tabs.map { ($0.id, $0.enabled) })
            return .handled
        }
    }

    private struct TabLabel: View {
        let tab: Tabs.Tab
        let chosen: Bool
        let focused: Bool
        let underline: Namespace.ID
        let choose: () -> Void
        @State private var hovering = false
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows

        var body: some View {
            SwiftUI.Button(action: choose) {
                HStack(spacing: TabsMeasure.countGap) {
                    Text(tab.title).font(.interface(.label)).foregroundStyle(Color(chosen || (hovering || shows.hovered) && tab.enabled ? look.text : look.textSecondary))
                    if let count = tab.count {
                        Text("\(count)").font(.digits(.small)).foregroundStyle(Color(look.textTertiary))
                    }
                }
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if chosen {
                        RoundedRectangle(cornerRadius: TabsMeasure.underlineCorner)
                            .fill(Color(look.text))
                            .frame(height: TabsMeasure.underline)
                            .matchedGeometryEffect(id: "underline", in: underline)
                    }
                }
                .background {
                    if focused || shows.focused && chosen {
                        Color.clear.frame(height: TabsMeasure.focus).focusRing(true, radius: Look.Corner.control).padding(.horizontal, -Halo.reach)
                    }
                }
                .padding(.horizontal, TabsMeasure.margin)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(!tab.enabled)
            .opacity(tab.enabled ? 1 : Look.dim)
            .onHover { hovering = $0 }
            .accessibilityLabel(tab.count.map { "\(tab.title), \($0)" } ?? tab.title)
            .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : .isButton)
            .accessibilityIdentifier(tab.identifier ?? tab.id)
        }
    }

    /// The segmented control, for a setting's value among 2 to 4 visible options and never to switch views (DESIGN-SYSTEM.md section
    /// 5, Segmented): 28 tall, a `well` track under a `line` edge at a control's corner; the chosen value on a `raised` thumb 2 in,
    /// under a `line-2` edge at the thumb's corner, sliding to a new choice; labels `small` 500, `ink-2`, the chosen one and the one
    /// under the pointer `ink`; every segment the widest label's width and 16. ← and → move the value; the ring is round the track.
    public struct Segmented<Value: Hashable>: View {
        let values: [(value: Value, title: String)]
        @Binding var chosen: Value
        let name: String
        @Namespace private var thumb
        @FocusState private var focused: Bool
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows
        @Environment(\.isEnabled) private var enabled
        @Environment(\.layoutDirection) private var direction
        @Environment(\.accessibilityReduceMotion) private var reduced

        public init(_ name: String, _ values: [(value: Value, title: String)], chosen: Binding<Value>) {
            self.name = name
            self.values = values
            _chosen = chosen
        }

        public var body: some View {
            let track = RoundedRectangle(cornerRadius: Look.Corner.control)
            EqualWidths(spare: SegmentedMeasure.around) {
                ForEach(values, id: \.value) { value, title in
                    Segment(title: title, chosen: value == chosen, thumb: thumb) { chosen = value }
                }
            }
            .padding(SegmentedMeasure.inset)
            .frame(height: SegmentedMeasure.height)
            .background(track.fill(Color(look.fillWell)))
            .overlay(track.strokeBorder(Color(look.separator), lineWidth: Look.hairline))
            .animation(reduced ? nil : KitMotion.mechanical(Look.Timing.slide), value: chosen)
            .opacity(enabled ? 1 : Look.dim)
            .focusable(interactions: .activate)
            .focusEffectDisabled()
            .focused($focused)
            .focusRing(focused || shows.focused, radius: Look.Corner.control)
            .onKeyPress(.rightArrow) { step(direction == .leftToRight ? 1 : -1) }
            .onKeyPress(.leftArrow) { step(direction == .leftToRight ? -1 : 1) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(name)
        }

        private func step(_ by: Int) -> KeyPress.Result {
            guard let at = values.firstIndex(where: { $0.value == chosen }) else { return .ignored }
            chosen = values[min(max(at + by, 0), values.count - 1)].value
            return .handled
        }

        private struct Segment: View {
            let title: String
            let chosen: Bool
            let thumb: Namespace.ID
            let choose: () -> Void
            @State private var hovering = false
            @Environment(\.look) private var look
            @Environment(\.kitShows) private var shows

            var body: some View {
                SwiftUI.Button(action: choose) {
                    Text(title)
                        .font(.interface(TextStyle.small.weighted(.medium)))
                        .foregroundStyle(Color(chosen || hovering || shows.hovered && !chosen ? look.text : look.textSecondary))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if chosen {
                                RoundedRectangle(cornerRadius: Look.Corner.thumb)
                                    .fill(Color(look.surfacePop))
                                    .overlay(RoundedRectangle(cornerRadius: Look.Corner.thumb).strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline))
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .onHover { hovering = $0 }
                .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : .isButton)
            }
        }
    }
}

/// Lays its children side by side, each as wide as the widest of them and `spare`.
struct EqualWidths: Layout {
    let spare: Double

    func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let widest = (sizes.map { Double($0.width) }.max() ?? 0) + spare
        return CGSize(width: widest * Double(subviews.count), height: sizes.map { Double($0.height) }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let width = Double(bounds.width) / Double(max(subviews.count, 1))
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: Double(bounds.minX) + width * Double(index), y: Double(bounds.minY)), proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}
