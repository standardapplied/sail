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
        let stepKeys: (previous: String, next: String)?
        @Namespace private var underline
        @FocusState private var focused: Bool
        @Environment(\.layoutDirection) private var direction
        @Environment(\.accessibilityReduceMotion) private var reduced

        /// `height`: `TabsMeasure.panel` in a side panel, `TabsMeasure.header` in a header, where the underline lies on its hairline.
        /// `stepKeys`: the keys of the window's previous and next sibling views, where they step these tabs: the tab each reaches
        /// from the chosen one names it in its tooltip.
        public init(_ tabs: [Tab], chosen: Binding<String>, height: Double = TabsMeasure.panel, stepKeys: (previous: String, next: String)? = nil) {
            self.tabs = tabs
            _chosen = chosen
            self.height = height
            self.stepKeys = stepKeys
        }

        public var body: some View {
            HStack(spacing: TabsMeasure.between - 2 * TabsMeasure.margin) {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                    TabLabel(tab: tab, chosen: tab.id == chosen, focused: focused && tab.id == chosen, key: key(reaching: index), underline: underline) { choose(tab.id) }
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

        /// The sibling views' key that reaches the tab at `index` from the chosen one, if the tabs are stepped by them.
        private func key(reaching index: Int) -> String? {
            guard let stepKeys, let at = tabs.firstIndex(where: { $0.id == chosen }) else { return nil }
            return TabsKeys.step(to: index, from: at, of: tabs.count).map { $0 == .next ? stepKeys.next : stepKeys.previous }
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
        let key: String?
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
            .tip(key == nil ? nil : tab.title, key: key)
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
        let fills: Bool
        @FocusState private var focused: Bool
        /// The chosen place as the keys last left it or the choice last changed it: the keys step from here, never from the value
        /// the key's handler was made with (a handler kept from an earlier pass read the old choice, and → stepped from it again).
        @State private var at: Int?
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.layoutDirection) private var direction

        /// `fills`: as wide as it is given (a menu's width), its segments sharing it equally; else as wide as its widest value
        /// needs, each segment that wide.
        public init(_ name: String, _ values: [(value: Value, title: String)], chosen: Binding<Value>, fills: Bool = false) {
            self.name = name
            self.values = values
            self.fills = fills
            _chosen = chosen
        }

        private var index: Int {
            values.firstIndex { $0.value == chosen } ?? 0
        }

        /// The track (`well`, a control's corner, its `line` edge), its segments of equal width, and one thumb that fills the
        /// chosen segment inside the track's inset on every side and slides to the next chosen over `Look.Timing.slide` on the
        /// mechanical curve, however the choice changes (a click, the keys, the app's own setting), at once under Reduce Motion.
        public var body: some View {
            let track = RoundedRectangle(cornerRadius: Look.Corner.control)
            segments
                .padding(SegmentedMeasure.inset)
                .frame(height: SegmentedMeasure.height)
                .frame(maxWidth: fills ? .infinity : nil)
                .background(track.fill(Color(look.fillWell)))
                .overlay(track.strokeBorder(Color(look.separator), lineWidth: Look.hairline))
                .animation(reduced ? nil : KitMotion.mechanical(Look.Timing.slide), value: index)
                .opacity(enabled ? 1 : Look.dim)
                .focusable(interactions: .activate)
                .focusEffectDisabled()
                .focused($focused)
                .focusRing(focused || shows.focused, radius: Look.Corner.control)
                .onKeyPress(.rightArrow) { step(direction == .leftToRight ? 1 : -1) }
                .onKeyPress(.leftArrow) { step(direction == .leftToRight ? -1 : 1) }
                .onChange(of: index, initial: true) { _, now in at = now }
                .accessibilityRepresentation { radios }
        }

        /// The segments side by side over the one thumb.
        private var segments: some View {
            EqualWidths(spare: SegmentedMeasure.around, fills: fills) {
                ForEach(values, id: \.value) { value, title in
                    Segment(title: title, chosen: value == chosen) { chosen = value }
                }
            }
            .background { GeometryReader { room in thumb(in: room.size) } }
        }

        /// The thumb, the chosen segment's width and the track's height inside its inset, at the chosen segment's place.
        private func thumb(in room: CGSize) -> some View {
            let shape = RoundedRectangle(cornerRadius: Look.Corner.thumb)
            let width = Double(room.width) / Double(max(values.count, 1))
            return shape.fill(Color(look.surfacePop))
                .overlay(shape.strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline))
                .frame(width: width, height: Double(room.height))
                .padding(.leading, width * Double(index))
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        /// What VoiceOver reads it as: a radio group named `name`, one radio a value, as large as the control so its frame is the
        /// control's (macOS 27 gives the stand-in its own size, a small box under the track, where a click finds no segment).
        private var radios: some View {
            SwiftUI.Picker(name, selection: $chosen) {
                ForEach(values, id: \.value) { value, title in Text(title).tag(value) }
            }
            .pickerStyle(.radioGroup)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        /// ← and → step the choice (mirrored right to left), holding at either end.
        private func step(_ by: Int) -> KeyPress.Result {
            guard !values.isEmpty else { return .ignored }
            let next = min(max((at ?? index) + by, 0), values.count - 1)
            at = next
            chosen = values[next].value
            return .handled
        }

        /// A segment's words over the thumb, in ink while chosen or under the pointer, else the secondary ink; a radio's one choice
        /// to VoiceOver, selected while chosen.
        private struct Segment: View {
            let title: String
            let chosen: Bool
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
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .onHover { hovering = $0 }
                .accessibilityRemoveTraits(.isButton)
                .accessibilityAddTraits(chosen ? [.isSelected] : [])
            }
        }
    }
}

/// Lays its children side by side, each as wide as the widest of them and `spare`, or, where it `fills`, sharing the width it is
/// given equally; as tall as it is given (a segmented control's track less its inset), so a child fills that height.
struct EqualWidths: Layout {
    let spare: Double
    var fills = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let widest = (sizes.map { Double($0.width) }.max() ?? 0) + spare, needed = widest * Double(subviews.count)
        let width = fills ? max(needed, Double(proposal.width ?? needed)) : needed
        return CGSize(width: width, height: Double(proposal.height ?? sizes.map(\.height).max() ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let width = Double(bounds.width) / Double(max(subviews.count, 1))
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: Double(bounds.minX) + width * Double(index), y: Double(bounds.minY)), proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}
