import SailLook
import SwiftUI

extension Kit {
    /// A side panel's section (DESIGN-SYSTEM.md section 6, SectionHead): its head and its rows, which fold under it. The head is 28
    /// tall, its words `small` 500 `ink-3` in sentence case at the content inset (12), `ink-2` under the pointer with no fill; a 10
    /// chevron 4 after the words, shown on hover, on keyboard focus and always while folded, pointing trailing folded and down open,
    /// turning over `Look.Timing.chevron`; at its end an optional count, then the action's 20 slot, always kept so nothing shifts,
    /// its action shown on hover or keyboard focus anywhere in the section. A click on the head but the action folds it; the rows'
    /// height and opacity follow over `Look.Timing.fold`. VoiceOver hears a header with its expanded state, and its action as one of
    /// the head's, under the action's words (DESIGN-SYSTEM.md section 5, "Actions are context-aware", 5).
    public struct Section<Rows: View>: View {
        let title: String
        let count: Int?
        let action: RowAction?
        @Binding var folded: Bool
        let identifier: String?
        let tip: String?
        let rows: Rows
        @State private var hovering = false
        @FocusState private var focusedHead: Bool
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows
        @Environment(\.accessibilityReduceMotion) private var reduced

        private var hovered: Bool {
            hovering || shows.hovered
        }

        private var focused: Bool {
            focusedHead || shows.focused
        }

        /// `identifier`: what the drive and VoiceOver find its head by; `tip`: its head's tooltip, where its words are short of the
        /// whole (This Mac's name).
        public init(
            _ title: String, count: Int? = nil, action: RowAction? = nil, folded: Binding<Bool>, identifier: String? = nil, tip: String? = nil, @ViewBuilder rows: () -> Rows
        ) {
            self.title = title
            self.count = count
            self.action = action
            _folded = folded
            self.identifier = identifier
            self.tip = tip
            self.rows = rows()
        }

        public var body: some View {
            VStack(spacing: 0) {
                head
                if !folded {
                    VStack(spacing: 0) { rows }.transition(.opacity)
                }
            }
            .clipped()
            .animation(reduced ? nil : KitMotion.mechanical(Look.Timing.fold), value: folded)
            .onHover { hovering = $0 }
        }

        private var head: some View {
            HStack(spacing: Look.Space.xs) {
                HStack(spacing: SectionMeasure.chevronGap) {
                    Text(title).font(.interface(TextStyle.small.weighted(.medium)))
                    Kit.Icon(.symbol(.chevronTrailing), side: SectionMeasure.chevron)
                        .rotationEffect(.degrees(folded ? 0 : 90))
                        .animation(reduced ? nil : KitMotion.mechanical(Look.Timing.chevron), value: folded)
                        .opacity(folded || hovered || focused ? 1 : 0)
                }
                .foregroundStyle(Color(hovered ? look.textSecondary : look.textTertiary))
                Spacer(minLength: 0)
                if let count { Kit.Count(count) }
                ZStack {
                    if let action, hovered || focused {
                        action.button { action.press("") }.environment(\.kitShows, KitShows()).environment(\.kitInRow, true)
                    }
                }
                .frame(width: SectionMeasure.slot, height: SectionMeasure.slot)
            }
            .padding(.leading, SectionMeasure.inset)
            .padding(.trailing, SectionMeasure.inset - Look.Space.xs)
            .frame(height: SectionMeasure.head)
            .contentShape(Rectangle())
            .tip(tip)
            .onTapGesture { folded.toggle() }
            .focusable(interactions: .activate)
            .focusEffectDisabled()
            .focused($focusedHead)
            .focusRing(focused, radius: Look.Corner.control)
            .onKeyPress(.return) {
                folded.toggle()
                return .handled
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(folded ? KitWords.folded : KitWords.open)
            .accessibilityActions {
                if let action, action.offBecause == nil {
                    SwiftUI.Button(action.tip) { action.press("") }
                }
            }
            .accessibilityIdentifier(identifier ?? title)
        }
    }

    /// A group inside a section (DESIGN-SYSTEM.md section 6, Sub-head): a level-0 row that cannot be chosen, its state's glyph in
    /// `ink-3`; `# channel` in `ink-3`, which gives way first, ` › `, then its title in `ink-2`; its words `ink` under the pointer
    /// with no fill, and its action shown.
    public struct SubHead: View {
        let glyph: RowGlyph
        let lead: String?
        let title: String
        let action: RowAction?
        @State private var over = false
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows

        private var hovering: Bool {
            over || shows.hovered
        }

        /// `lead` nil: no `# channel` and no `›`, the title alone.
        public init(glyph: RowGlyph = .none, lead: String?, title: String, action: RowAction? = nil) {
            self.glyph = glyph
            self.lead = lead
            self.title = title
            self.action = action
        }

        public var body: some View {
            HStack(spacing: ListRowMeasure.glyphGap) {
                Group {
                    switch glyph {
                    case .none: Color.clear
                    case let .status(status, said): Kit.StatusGlyph(status, said: said, ink: look.textTertiary)
                    case let .icon(icon): Kit.Icon(icon, side: ListRowMeasure.glyph)
                    }
                }
                .frame(width: ListRowMeasure.glyph, height: ListRowMeasure.glyph)
                .foregroundStyle(Color(look.textTertiary))
                HStack(spacing: 0) {
                    if let lead {
                        Text(lead).foregroundStyle(Color(hovering ? look.text : look.textTertiary)).layoutPriority(0)
                        Text(" \(ShellWords.between) ").foregroundStyle(Color(look.textTertiary))
                    }
                    Text(title).foregroundStyle(Color(hovering ? look.text : look.textSecondary)).layoutPriority(1)
                }
                .font(.interface(.label))
                .lineLimit(1)
                Spacer(minLength: 0)
                ZStack {
                    if let action, hovering {
                        action.button { action.press("") }.environment(\.kitShows, KitShows()).environment(\.kitInRow, true)
                    }
                }
                .frame(width: SectionMeasure.slot, height: SectionMeasure.slot)
            }
            .padding(.horizontal, ListRowMeasure.contentInset)
            .frame(height: ListRowMeasure.oneLine)
            .padding(.horizontal, ListRowMeasure.tileInset)
            .contentShape(Rectangle())
            .onHover { over = $0 }
            .tip(lead.map { "\($0) \(ShellWords.between) \(title)" } ?? title)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    /// A side panel's title row (DESIGN-SYSTEM.md section 6, Panel title row): 44 tall, its title in `title` at the content inset
    /// (12), the destination's one action (an IconButton 28) 6 in from its end, or none; no line under it.
    public struct PanelTitleRow<Action: View>: View {
        let title: String
        let identifier: String?
        let action: Action
        @Environment(\.look) private var look

        /// `identifier`: what the drive and VoiceOver find its title by.
        public init(_ title: String, identifier: String? = nil, @ViewBuilder action: () -> Action) {
            self.title = title
            self.identifier = identifier
            self.action = action()
        }

        public var body: some View {
            HStack(spacing: Look.Space.s) {
                Text(title).font(.interface(.panelTitle)).foregroundStyle(Color(look.text)).lineLimit(1).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(identifier ?? title)
                Spacer(minLength: 0)
                action
            }
            .padding(.leading, SectionMeasure.inset)
            .padding(.trailing, SectionMeasure.titleAction)
            .frame(height: SectionMeasure.titleRow)
        }
    }
}

public extension Kit.PanelTitleRow where Action == EmptyView {
    init(_ title: String, identifier: String? = nil) {
        self.init(title, identifier: identifier) { EmptyView() }
    }
}

public extension KitWords {
    static let folded = "Folded", open = "Open"
}
