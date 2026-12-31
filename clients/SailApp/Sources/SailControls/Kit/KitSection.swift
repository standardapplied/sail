import SailLook
import SwiftUI

extension Kit {
    /// A side panel's section (DESIGN-SYSTEM.md section 6, SectionHead): its head and its rows, which fold under it. The head is 28
    /// tall, its words `small` 500 `ink-3` in sentence case at the content inset (12), `ink-2` under the pointer with no fill; a 10
    /// chevron 4 after the words, shown on hover, on keyboard focus and always while folded, pointing trailing folded and down open,
    /// turning over `Look.Timing.chevron`; at its end an optional count, then the action's 20 slot, always kept so nothing shifts,
    /// its action shown on hover or keyboard focus anywhere in the section and while its menu is open, a click on the slot reaching
    /// it even where it is not drawn. An action that carries a menu opens the app's own menu beside it, as a row's ⋯ does. A click
    /// on the head but the action folds it; the rows' height and opacity follow over `Look.Timing.fold`. VoiceOver hears a header
    /// with its expanded state, and its action as one of the head's, under the action's words, a menu's said as one ("New terminal
    /// menu") (DESIGN-SYSTEM.md section 5, "Actions are context-aware", 5).
    public struct Section<Rows: View>: View {
        let title: String
        let count: Int?
        let action: RowAction?
        @Binding var folded: Bool
        let identifier: String?
        let tip: String?
        let rows: Rows
        @State private var hovering = false
        @State private var menuOpen = false
        @FocusState private var focusedHead: Bool
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows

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
                    VStack(spacing: 0) { rows }.transition(Kit.fold)
                }
            }
            .clipped()
            .folds(on: folded)
            .onHover { hovering = $0 }
        }

        private var head: some View {
            HStack(spacing: Look.Space.xs) {
                HStack(spacing: SectionMeasure.chevronGap) {
                    Text(title).font(.interface(TextStyle.small.weighted(.medium)))
                    Kit.Icon(.symbol(.chevronTrailing), side: SectionMeasure.chevron)
                        .rotationEffect(.degrees(folded ? 0 : 90))
                        .animation(KitMotion.move(Look.Timing.chevron), value: folded)
                        .opacity(folded || hovered || focused ? 1 : 0)
                }
                .foregroundStyle(Color(hovered ? look.textSecondary : look.textTertiary))
                Spacer(minLength: 0)
                if let count { Kit.Count(count) }
                if let action { slot(action) }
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
                    if action.menu != nil {
                        SwiftUI.Button(KitWords.menu(action.tip)) { menuOpen = true }
                    } else {
                        SwiftUI.Button(action.tip) { action.press("") }
                    }
                }
            }
            .accessibilityIdentifier(identifier ?? title)
        }

        /// The action's 20 slot, always kept: the action drawn on hover, on keyboard focus and while its menu is open, and a click
        /// on the slot reaching it even where it is not drawn, as a channel row's chevron does. One that carries a menu (a row's
        /// ⋯'s kind, ``RowAction/menu(_:tip:items:choose:)``) opens the app's own menu beside it, its trigger On while it shows.
        private func slot(_ action: RowAction) -> some View {
            ZStack {
                if hovered || focused || menuOpen {
                    action.button(on: menuOpen) { act(action) }.environment(\.kitShows, KitShows()).environment(\.kitInRow, true)
                } else {
                    Color.clear.contentShape(Rectangle()).onTapGesture { if action.offBecause == nil { act(action) } }
                }
            }
            .frame(width: SectionMeasure.slot, height: SectionMeasure.slot)
            .kitMenu(isPresented: $menuOpen, from: .side, items: action.menu ?? []) { action.press($0) }
            .accessibilityHidden(true)
        }

        private func act(_ action: RowAction) {
            if action.menu != nil { menuOpen.toggle() } else { action.press("") }
        }
    }

    /// The head of a short group of rows that never folds (Settings' company and You): a section head's words at a section head's
    /// place, with no chevron and no action, whole on its tooltip where they are cut.
    public struct GroupHead: View {
        let title: String
        @Environment(\.look) private var look

        public init(_ title: String) {
            self.title = title
        }

        public var body: some View {
            CutText(title, font: .interface(TextStyle.small.weighted(.medium)), ink: look.textTertiary)
                .padding(.horizontal, SectionMeasure.inset)
                .frame(height: SectionMeasure.head)
                .accessibilityAddTraits(.isHeader)
        }
    }

    /// How rows come and go under what folds (DESIGN-SYSTEM.md section 3.6, "Disclosure chevron, section fold"): fading in on the
    /// mechanical curve and out linear over ``Look/Timing/fold``, while the rows after them glide to their new place
    /// (``SwiftUICore/View/folds(on:)``); where motion is reduced, the fade alone.
    @MainActor public static var fold: AnyTransition {
        .asymmetric(insertion: .opacity.animation(KitMotion.enter(Look.Timing.fold)), removal: .opacity.animation(KitMotion.leave(Look.Timing.fold)))
    }

    /// A group inside a section (DESIGN-SYSTEM.md section 6, Sub-head): a label over its rows, not a row; it cannot be chosen. Its
    /// words start at the level-0 glyph's edge (the content inset, 12), where a section's rows start, so its rows one level in
    /// stand under it: `# channel ›` in `ink-3`, then its title in `ink-2`, all in `body` (13, 400) under the rows' `label` 500;
    /// where the line cannot hold them whole, `# channel ›` gives way first, dropped whole rather than cut to an ellipsis, and the
    /// title is cut at its end, the whole on its tooltip. Its state's glyph (`mark`) 6 after its words in `ink-3`, needs you in its
    /// own flare (section 3.2), as a channel row's paused mark. Its words `ink` under the pointer with no fill, and its action shown,
    /// taking its room only then: what fits is decided at rest, so the action cuts the title and never takes the channel away.
    /// 4 over every sub-head but its section's first (``SectionMeasure/subHeadAbove``), which the list it stands in puts there.
    /// How the group stands (`word`: `Stopped`) is said at its end in `small` `ink-3`, never cut, `# channel ›` giving way to it, then
    /// the title; its action takes the word's place under the pointer, one in words (`button`: `Start`) a quiet button of a row's
    /// size. Its right-click menu is `context`. `more`: what else it is (what it was made from), its tooltip alone while its words
    /// stand whole, else after them.
    public struct SubHead: View {
        let mark: (glyph: SailDesign.StatusGlyph, said: String)?
        let lead: String?
        let title: String
        let word: String?
        let more: String?
        let action: RowAction?
        let button: RowButton?
        let context: (items: [MenuItem], choose: (String) -> Void)?
        @State private var over = false
        @State private var whole = true
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows

        private var hovering: Bool {
            over || shows.hovered
        }

        /// `lead` nil: no `# channel` and no `›`, the title alone. `mark`: the group's state, nil for none.
        public init(
            mark: (glyph: SailDesign.StatusGlyph, said: String)? = nil, lead: String?, title: String, word: String? = nil, more: String? = nil, action: RowAction? = nil,
            button: RowButton? = nil, context: (items: [MenuItem], choose: (String) -> Void)? = nil
        ) {
            self.mark = mark
            self.lead = lead
            self.title = title
            self.word = word
            self.more = more
            self.action = action
            self.button = button
            self.context = context
        }

        private var words: String {
            lead.map { "\($0) \(ShellWords.between) \(title)" } ?? title
        }

        public var body: some View {
            HStack(spacing: ListRowMeasure.glyphGap) {
                HStack(spacing: ButtonSize.markGap) {
                    HStack(spacing: 0) {
                        if let lead, whole {
                            Text("\(lead) \(ShellWords.between) ").foregroundStyle(Color(hovering ? look.text : look.textTertiary)).fixedSize()
                        }
                        Text(title).foregroundStyle(Color(hovering ? look.text : look.textSecondary)).truncationMode(.tail)
                    }
                    .font(.interface(.body))
                    .lineLimit(1)
                    if let mark {
                        Kit.StatusGlyph(mark.glyph, said: mark.said, ink: mark.glyph == .needsYou ? nil : look.textTertiary)
                    }
                }
                Spacer(minLength: 0)
                if let word, !hovering || action == nil && button == nil { said(word) }
                if hovering { offered.environment(\.kitShows, KitShows()).environment(\.kitInRow, true) }
            }
            .background { fit.accessibilityHidden(true) }
            .padding(.horizontal, ListRowMeasure.contentInset)
            .frame(height: ListRowMeasure.oneLine)
            .padding(.horizontal, ListRowMeasure.tileInset)
            .contentShape(Rectangle())
            .onHover { over = $0 }
            .tip(whole ? more ?? words : [words, more].compactMap(\.self).joined(separator: "\n"))
            .kitContextMenu(context?.items ?? []) { context?.choose($0) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(words)
            .accessibilityValue([mark?.said, word].compactMap(\.self).joined(separator: ", "))
            .accessibilityAddTraits(.isHeader)
        }

        private func said(_ word: String) -> some View {
            Text(word).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).lineLimit(1).fixedSize()
        }

        @ViewBuilder private var offered: some View {
            if let button {
                Kit.Button(button.title, kind: .quiet, size: .row, busy: button.busy) { button.press() }.disabled(button.off).fixedSize()
                    .accessibilityIdentifier(button.identifier)
            } else if let action {
                action.button { action.press("") }
            }
        }

        /// Whether `# channel ›` and the title fit whole at rest, beside its state's glyph and its word: decided on the line's whole
        /// width, so the action shown under the pointer cuts the title and never takes the channel away.
        private var fit: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ListRowMeasure.glyphGap) {
                    HStack(spacing: ButtonSize.markGap) {
                        Text(words).font(.interface(.body)).fixedSize()
                        if mark != nil { Color.clear.frame(width: SailDesign.StatusGlyph.side) }
                    }
                    Spacer(minLength: 0)
                    if let word { said(word) }
                }
                .hidden()
                .onAppear { whole = true }
                Color.clear.onAppear { whole = false }
            }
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

    /// What VoiceOver calls an action that opens a menu: "New terminal menu".
    static func menu(_ action: String) -> String {
        "\(action) menu"
    }
}

public extension View {
    /// The rows here fold as `value` changes (a section folded, a channel opened): those that come or go take ``Kit/fold``, and the
    /// rows after them glide to their place over ``Look/Timing/fold`` on the mechanical curve; they stand there at once where
    /// motion is reduced.
    func folds(on value: some Equatable) -> some View {
        animation(KitMotion.move(Look.Timing.fold), value: value)
    }
}
