import SailLook
import SwiftUI

extension Kit {
    /// A row's glyph column, 16 pt: a state's glyph, an icon, a mark of what the row runs (a terminal's program, said after its
    /// title, nil saying nothing), or nothing, its column kept so titles align.
    public enum RowGlyph: Equatable {
        case none
        case status(SailDesign.StatusGlyph, said: String)
        case icon(KitIcon)
        case mark(KitIcon, said: String?)
    }

    /// What a row says at its trailing end: a count, a state word, or the 6 pt dot (the accent for a folded channel that holds a
    /// thread needing you, or a thread that holds a sub-thread needing you), never cut; a mark of what works in the row (a
    /// sub-thread's agent), its name on hover; or a folder, which gives way to the title, cut from its head (``PathCut``). `needsYou`:
    /// its words ("Needs you") in flare at medium weight, the one state said in the accent, never a dot.
    public enum RowAccessory: Equatable {
        case none
        case count(Int)
        case word(String)
        case needsYou(String)
        case dot
        case mark(KitIcon, said: String?)
        case path(String)
    }

    /// A row's disclosure (a channel's, whose threads nest under it; a thread's, whose sub-threads do): whether what it holds
    /// shows, what VoiceOver calls opening and closing it, what the drive finds its chevron by, and what a click on the chevron
    /// does, which chooses nothing. `atEnd`: its chevron stands at the row's end, after its accessory, always drawn (a thread's,
    /// after its count of sub-threads); else after its title, drawn under the pointer and while folded (a channel's).
    public struct Disclosure {
        let open: Bool
        let said: (open: String, close: String)
        let identifier: String?
        let atEnd: Bool
        let toggle: () -> Void

        public init(open: Bool, said: (open: String, close: String), identifier: String? = nil, atEnd: Bool = false, toggle: @escaping () -> Void) {
            self.open = open
            self.said = said
            self.identifier = identifier
            self.atEnd = atEnd
            self.toggle = toggle
        }
    }

    /// A row's own action at its trailing end, shown on hover or with the keys in place of its accessory: an IconButton 20 named by
    /// its tooltip; ⋯ is one whose menu is `menu`. One that applies but not now is off, its reason its tooltip.
    public struct RowAction {
        let icon: KitIcon
        let tip: String
        let shortcut: String?
        let offBecause: String?
        let menu: [MenuItem]?
        let press: (String) -> Void

        public init(_ icon: KitIcon, tip: String, shortcut: String? = nil, offBecause: String? = nil, press: @escaping () -> Void) {
            self.icon = icon
            self.tip = tip
            self.shortcut = shortcut
            self.offBecause = offBecause
            menu = nil
            self.press = { _ in press() }
        }

        /// The row's ⋯: its menu, and what a choice of it does.
        public static func more(_ menu: [MenuItem], tip: String = KitWords.more, choose: @escaping (String) -> Void) -> RowAction {
            RowAction(icon: .symbol(.more), tip: tip, menu: menu, press: choose)
        }

        /// An action that opens its own menu beside the row under its icon (an inbox item's Snooze, its ways to snooze).
        public static func menu(_ icon: KitIcon, tip: String, items: [MenuItem], choose: @escaping (String) -> Void) -> RowAction {
            RowAction(icon: icon, tip: tip, menu: items, press: choose)
        }

        private init(icon: KitIcon, tip: String, menu: [MenuItem], press: @escaping (String) -> Void) {
            self.icon = icon
            self.tip = tip
            shortcut = nil
            offBecause = nil
            self.menu = menu
            self.press = press
        }

        /// The action as the kit's IconButton 20.
        @MainActor func button(on: Bool = false, press: @escaping () -> Void) -> Kit.IconButton {
            Kit.IconButton(icon, tip: tip, shortcut: shortcut, size: .row, on: on, offBecause: offBecause, action: press)
        }
    }

    /// What a row of the main surface offers in words at its end, in its accessory's place and always drawn (a skill's Detach): a
    /// quiet S button, busy in place while what it asked is on its way, off while it may not be pressed.
    public struct RowButton {
        let title: String
        let busy: Bool
        let off: Bool
        let identifier: String
        let press: () -> Void

        public init(_ title: String, busy: Bool = false, off: Bool = false, identifier: String, press: @escaping () -> Void) {
            self.title = title
            self.busy = busy
            self.off = off
            self.identifier = identifier
            self.press = press
        }
    }

    /// A list row (DESIGN-SYSTEM.md section 6, ListRow): its tile 6 in from the panel's sides at a control's corner (the hover, the
    /// chosen and the pressed fills, the hover fill when chosen in a window in the back); its content 6 inside the tile; the glyph
    /// column 16 and 8 after it, each level 24 further in; its title cut at its end with the whole on its tooltip only while cut;
    /// one line 28 or two lines 52, the detail in `small` `ink-3` (`ink-2` chosen); the accessory never cut, replaced on hover by
    /// up to two actions and ⋯, 2 apart. In the main surface a row with no glyph keeps no glyph column. Its title is `ink-2` at rest and `ink` lit or by its data (600 then, never by hover or
    /// choice). Off or pending it is dimmed with no hover actions. Renaming, its title is the row's field. Its ⋯ menu is its
    /// right-click menu too. In the main surface (`main`) it is 32 or 52 tall, its content 20 in and no tile inset. A row that
    /// discloses (`disclosure`) has the section head's chevron 4 after its title, 10 in `ink-3`, pointing trailing closed and down
    /// open, turning over `Look.Timing.chevron`, drawn under the pointer and always where a click reaches it: a click on it opens or
    /// closes the row and chooses nothing. A row whose disclosure stands at its end (a thread with sub-threads) has that chevron
    /// after its accessory, a row's gap apart, always drawn; its hover actions take the accessory's place, never the chevron's. What it
    /// says past its detail (`more`: an agent's other triggers) stands under it a line each, the row that much taller.
    public struct ListRow: View {
        let title: String
        let detail: String?
        let more: [String]
        let glyph: RowGlyph
        let accessory: RowAccessory
        let actions: [RowAction]
        let button: RowButton?
        let level: Int
        let selected: Bool
        let emphasised: Bool
        let off: Bool
        let main: Bool
        let block: RowBlock
        let rename: ((String?) -> Void)?
        let mark: (glyph: SailDesign.StatusGlyph, said: String)?
        let disclosure: Disclosure?
        let context: (items: [MenuItem], choose: (String) -> Void)?
        let again: (() -> Void)?
        /// What a click, Return or VoiceOver's action does; nil for a row that opens nothing, which takes no hover, no press and no
        /// action and is no button.
        let press: (() -> Void)?
        @State private var hovering = false
        @State private var pressed = false
        @State private var menuOpen = false
        @Environment(\.look) private var look
        @Environment(\.controlActiveState) private var active
        @Environment(\.kitShows) private var shows

        /// `rename`, while the row is being renamed: told what was typed, or nil when it was reverted. `mark`: a state's glyph right
        /// after the title (a channel whose agents are paused), its word its tooltip; hover actions never take its place. `context`: its
        /// right-click menu where it is more than its ⋯ (each hover action, as DESIGN-SYSTEM.md section 5 asks). `again`: what a
        /// double-click does after its first click pressed it (a terminal's rename).
        public init(
            _ title: String, detail: String? = nil, more: [String] = [], glyph: RowGlyph = .none, accessory: RowAccessory = .none, actions: [RowAction] = [],
            button: RowButton? = nil, level: Int = 0,
            selected: Bool = false, emphasised: Bool = false, off: Bool = false, main: Bool = false, block: RowBlock = .alone, rename: ((String?) -> Void)? = nil,
            mark: (glyph: SailDesign.StatusGlyph, said: String)? = nil, disclosure: Disclosure? = nil, context: (items: [MenuItem], choose: (String) -> Void)? = nil, again: (() -> Void)? = nil,
            press: (() -> Void)? = {}
        ) {
            self.title = title
            self.detail = detail
            self.more = more
            self.glyph = glyph
            self.accessory = accessory
            self.actions = actions
            self.button = button
            self.level = min(level, ListRowMeasure.levels)
            self.selected = selected
            self.emphasised = emphasised
            self.off = off
            self.main = main
            self.block = block
            self.rename = rename
            self.mark = mark
            self.disclosure = disclosure
            self.context = context
            self.again = again
            self.press = press
        }

        private var state: ListRowState {
            ListRowState(
                selected: selected, hovered: hovering || menuOpen || shows.hovered, pressed: pressed || shows.pressed, windowActive: active != .inactive, emphasised: emphasised, off: off
            )
        }

        public var body: some View {
            let paint = RowLook(state, look: look)
            HStack(spacing: 0) {
                content(paint)
                if let button { rowButton(button) }
            }
            .background(tile(paint))
            .padding(.horizontal, main ? 0 : ListRowMeasure.tileInset)
            .opacity(paint.opacity)
            .contentShape(Rectangle())
            .onHover { hovering = $0 && !off && press != nil }
            .onTapGesture { if !off, rename == nil { press?() } }
            .simultaneousGesture(TapGesture(count: 2).onEnded { if !off, rename == nil { again?() } }, including: again == nil ? .subviews : .all)
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in pressed = !off && press != nil }.onEnded { _ in pressed = false })
            .kitContextMenu(off ? [] : contextMenu) { id in
                if let context { context.choose(id) } else { actions.last { $0.menu != nil }?.press(id) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(([title, glyphSaid, detail].compactMap(\.self) + more).joined(separator: ", "))
            .accessibilityAddTraits(Self.traits(selected: selected, presses: press != nil))
            .modifier(PressAction(press: off ? nil : press))
            .accessibilityActions {
                ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                    if !off, action.offBecause == nil {
                        SwiftUI.Button(action.tip) { if action.menu != nil { menuOpen = true } else { action.press("") } }
                    }
                }
            }
        }

        /// Its glyph, its words and what stands at their end, as tall as its lines.
        private func content(_ paint: RowLook) -> some View {
            HStack(alignment: detail == nil ? .center : .top, spacing: ListRowMeasure.glyphGap) {
                if !(main && glyph == .none) {
                    glyphView(paint).padding(.top, detail == nil ? 0 : ListRowMeasure.twoLineTop / 2)
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: ListRowMeasure.glyphGap) {
                        titleView(paint).layoutPriority(yields ? 1 : 0)
                        trailing(paint)
                    }
                    .frame(height: TextStyle.label.lineHeight)
                    ForEach(Array(([detail].compactMap(\.self) + more).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.interface(.small)).foregroundStyle(Color(paint.detail)).lineLimit(1)
                            .frame(height: more.isEmpty ? nil : TextStyle.small.lineHeight)
                    }
                }
            }
            .padding(.leading, (main ? ListRowMeasure.mainInset : ListRowMeasure.contentInset) + Double(level) * ListRowMeasure.level)
            .padding(.trailing, main ? ListRowMeasure.mainInset : ListRowMeasure.contentInset)
            .padding(.top, detail == nil ? 0 : ListRowMeasure.twoLineTop)
            .frame(height: height, alignment: detail == nil ? .center : .top)
        }

        private var height: Double {
            guard detail != nil else { return main ? ListRowMeasure.mainOneLine : ListRowMeasure.oneLine }
            return ListRowMeasure.twoLine + Double(more.count) * TextStyle.small.lineHeight
        }

        private func rowButton(_ button: RowButton) -> some View {
            Kit.Button(button.title, kind: .quiet, size: .small, busy: button.busy) { if !button.busy { button.press() } }
                .disabled(button.off && !button.busy)
                .accessibilityIdentifier(button.identifier)
                .padding(.trailing, RowStyle.list.trailing)
        }

        /// A row is a button only where it does something; chosen, it says so.
        static func traits(selected: Bool, presses: Bool) -> AccessibilityTraits {
            switch (selected, presses) {
            case (true, true): [.isSelected, .isButton]
            case (true, false): .isSelected
            case (false, true): .isButton
            case (false, false): []
            }
        }

        /// VoiceOver's action of a row that does something; none for one that does nothing.
        private struct PressAction: ViewModifier {
            let press: (() -> Void)?

            func body(content: Content) -> some View {
                if let press { content.accessibilityAction { press() } } else { content }
            }
        }

        /// Its accessory gives way to its title (a folder): the title takes its whole width first.
        private var yields: Bool {
            if case .path = accessory { true } else { false }
        }

        /// What its mark says after its title, unless the title says it already.
        private var glyphSaid: String? {
            guard case let .mark(_, said?) = glyph, said != title else { return nil }
            return said
        }

        /// Its right-click menu: `context` where given (every one of its actions), else its ⋯'s.
        private var contextMenu: [MenuItem] {
            context?.items ?? actions.last { $0.menu != nil }?.menu ?? []
        }

        /// Its tile: the hover and pressed fills there at once and leaving over `fast`; the chosen fill comes and goes at once,
        /// whatever else is moving (DESIGN-SYSTEM.md section 3.6: selection between rows never animates).
        private func tile(_ paint: RowLook) -> some View {
            UnevenRoundedRectangle(cornerRadii: block.radii(main ? 0 : Look.Corner.control))
                .fill(paint.fill.map { Color($0) } ?? .clear)
                .animation(nil, value: [selected, active != .inactive])
                .animation(KitMotion.leaving(hovering || pressed), value: hovering || pressed)
        }

        @ViewBuilder private func glyphView(_ paint: RowLook) -> some View {
            Group {
                switch glyph {
                case .none: Color.clear
                case let .status(status, said): Kit.StatusGlyph(status, said: said)
                case let .icon(icon), let .mark(icon, _): Kit.Icon(icon, side: ListRowMeasure.glyph, even: true).foregroundStyle(Color(paint.glyph))
                }
            }
            .frame(width: ListRowMeasure.glyph, height: ListRowMeasure.glyph)
        }

        @ViewBuilder private func titleView(_ paint: RowLook) -> some View {
            if let rename {
                Kit.RenameField(title, end: rename).padding(.leading, -FieldSize.row.inset)
            } else if mark != nil || disclosure?.atEnd == false {
                HStack(spacing: ButtonSize.markGap) {
                    HStack(spacing: SectionMeasure.chevronGap) {
                        CutText(title, font: .interface(TextStyle.label.weighted(paint.weight)), ink: paint.title, fills: false)
                        if let disclosure, !disclosure.atEnd { chevron(disclosure, shown: state.hovered || !disclosure.open) }
                    }
                    if let mark { Kit.StatusGlyph(mark.glyph, said: mark.said, ink: paint.detail) }
                    if !yields { Spacer(minLength: 0) }
                }
            } else {
                CutText(title, font: .interface(TextStyle.label.weighted(paint.weight)), ink: paint.title, fills: !yields)
            }
        }

        /// The disclosure's chevron, `shown` under the pointer and always while folded (as a section head's); its slot always kept
        /// and always reached by a click.
        private func chevron(_ disclosure: Disclosure, shown: Bool) -> some View {
            Kit.Icon(.symbol(.chevronTrailing), side: SectionMeasure.chevron)
                .rotationEffect(.degrees(disclosure.open ? 90 : 0))
                .animation(KitMotion.move(Look.Timing.chevron), value: disclosure.open)
                .foregroundStyle(shown ? Color(look.textTertiary) : .clear)
                .frame(width: SectionMeasure.chevron, height: ListRowMeasure.glyph)
                .contentShape(Rectangle())
                .onTapGesture { if !off { disclosure.toggle() } }
                .accessibilityElement()
                .accessibilityLabel(disclosure.open ? disclosure.said.close : disclosure.said.open)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { if !off { disclosure.toggle() } }
                .accessibilityIdentifier(disclosure.identifier ?? "")
        }

        @ViewBuilder private func trailing(_ paint: RowLook) -> some View {
            if rename == nil {
                let acts = (paint.actions || menuOpen) && !actions.isEmpty
                let held = ZStack(alignment: .trailing) {
                    accessoryView(paint).opacity(paint.actions && !actions.isEmpty ? 0 : 1)
                    if acts {
                        HStack(spacing: ListRowMeasure.actionGap) {
                            ForEach(Array(actions.enumerated()), id: \.offset) { _, action in actionButton(action) }
                        }
                        .fixedSize()
                        .environment(\.kitShows, KitShows())
                        .environment(\.kitInRow, true)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    }
                }
                .animation(acts ? nil : KitMotion.leave(Look.Timing.actionsOut), value: acts)
                if yields {
                    held.frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    held.fixedSize()
                }
                if let disclosure, disclosure.atEnd { chevron(disclosure, shown: true) }
            }
        }

        @ViewBuilder private func actionButton(_ action: RowAction) -> some View {
            if let menu = action.menu {
                action.button(on: menuOpen) { menuOpen.toggle() }
                    .kitMenu(isPresented: $menuOpen, from: .side, items: menu) { action.press($0) }
            } else {
                action.button { action.press("") }
            }
        }

        @ViewBuilder private func accessoryView(_ paint: RowLook) -> some View {
            switch accessory {
            case .none: EmptyView()
            case let .count(count): Kit.Count(count, selected: selected)
            case let .word(word): Text(word).font(.interface(.small)).foregroundStyle(Color(paint.detail)).lineLimit(1)
            case let .needsYou(words): Text(words).font(.interface(.small)).fontWeight(.medium).foregroundStyle(Color(look.accent)).lineLimit(1)
            case .dot: Circle().fill(Color(look.accent)).frame(width: ListRowMeasure.dot, height: ListRowMeasure.dot)
            case let .mark(icon, said):
                Kit.Icon(icon, side: ListRowMeasure.glyph, even: true).foregroundStyle(Color(paint.detail)).tip(said).accessibilityHidden(true)
            case let .path(path): Kit.CutPath(path, ink: paint.detail)
            }
        }
    }

    /// A folder at a row's end, giving way to what stands before it (``PathCut``): the first of its ways that fits, whole on its
    /// tooltip while cut; where even its last part does not fit, nothing, never an ellipsis alone.
    struct CutPath: View {
        let path: String
        let ink: Tint

        init(_ path: String, ink: Tint) {
            self.path = path
            self.ink = ink
        }

        var body: some View {
            let ways = PathCut.ways(path)
            ViewThatFits(in: .horizontal) {
                ForEach(Array(ways.enumerated()), id: \.offset) { index, way in
                    words(way).fixedSize().tip(index == 0 ? nil : path)
                }
                Color.clear.frame(width: 0)
            }
        }

        private func words(_ words: String) -> some View {
            Text(words).font(.interface(.small)).foregroundStyle(Color(ink)).lineLimit(1)
        }
    }

    /// Words on one line cut at their end, said whole on their tooltip only while they are cut.
    struct CutText: View {
        let words: String
        let font: Font
        let ink: Tint
        let fills: Bool
        let hint: String?
        @State private var cut = false

        /// `fills`: it takes all the room its line offers, else only what its words need. `hint`: what a double-click on it does,
        /// said on its tooltip, after the whole words while they are cut.
        init(_ words: String, font: Font, ink: Tint, fills: Bool = true, hint: String? = nil) {
            self.words = words
            self.font = font
            self.ink = ink
            self.fills = fills
            self.hint = hint
        }

        var body: some View {
            Text(words)
                .font(font)
                .foregroundStyle(Color(ink))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
                .background {
                    ViewThatFits(in: .horizontal) {
                        Text(words).font(font).fixedSize().hidden().onAppear { cut = false }
                        Color.clear.onAppear { cut = true }
                    }
                }
                .tip(cut ? [words, hint].compactMap(\.self).joined(separator: " · ") : hint)
        }
    }
}

extension RowBlock {
    /// The corners of a row's tile in its block: the first rounds its top, the last its bottom, those between none.
    func radii(_ radius: Double) -> RectangleCornerRadii {
        switch self {
        case .alone: RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
        case .first: RectangleCornerRadii(topLeading: radius, topTrailing: radius)
        case .middle: RectangleCornerRadii()
        case .last: RectangleCornerRadii(bottomLeading: radius, bottomTrailing: radius)
        }
    }
}
