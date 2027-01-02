import SailLook
import SwiftUI

extension Kit {
    /// A board's card (DESIGN-SYSTEM.md section 5, Card): on `main` under a 1 px `line` at a box's corner, padded 12, its column's
    /// width; its state's glyph, where it has one, and its title (`label` 500, two lines at most, then cut), `# channel` and its claim under it
    /// (`small` `ink-3`), and its foot (the assignee's 16 avatar and its age) 8 under that. Under the pointer its edge is `line-3`
    /// and its ⋯ (an IconButton 20) shows at its top-trailing corner; pressed, the hover fill; with the keys, the focus ring at the
    /// box's corner and its reach; dragged, a lifted copy over its place left as a dashed `line-3` outline.
    public struct Card: View {
        let glyph: SailDesign.StatusGlyph?
        let said: String
        let title: String
        let claim: String
        let assignee: String?
        let age: String?
        let more: RowAction?
        let lifted: Bool
        let keyed: Bool?
        let off: Bool
        let press: () -> Void
        let tabbed: () -> Void
        @State private var hovering = false
        @State private var pressed = false
        @State private var menuOpen = false
        @FocusState private var focusedCard: Bool
        @Environment(\.look) private var look
        @Environment(\.kitShows) private var shows

        private var hovered: Bool {
            hovering || shows.hovered
        }

        private var focused: Bool {
            shows.focused || keyed ?? focusedCard
        }

        /// `assignee` and `age` nil: its foot says none. `keyed`: where a board walks its cards, whether this one's focus ring is drawn,
        /// the board's word alone; nil: drawn while the card itself holds the keys. `off`: a write of
        /// it is under way, dimmed and offering nothing. `tabbed`: Tab reached it.
        public init(
            glyph: SailDesign.StatusGlyph?, said: String, title: String, claim: String, assignee: String? = nil, age: String? = nil, more: RowAction? = nil,
            lifted: Bool = false, keyed: Bool? = nil, off: Bool = false, press: @escaping () -> Void = {}, tabbed: @escaping () -> Void = {}
        ) {
            self.glyph = glyph
            self.said = said
            self.title = title
            self.claim = claim
            self.assignee = assignee
            self.age = age
            self.more = more
            self.lifted = lifted
            self.keyed = keyed
            self.off = off
            self.press = press
            self.tabbed = tabbed
        }

        public var body: some View {
            let box = RoundedRectangle(cornerRadius: Look.Corner.box)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: ListRowMeasure.glyphGap) {
                    if let glyph {
                        Kit.StatusGlyph(glyph, said: said)
                            .frame(width: ListRowMeasure.glyph, height: ListRowMeasure.glyph)
                            .padding(.top, (TextStyle.label.lineHeight - ListRowMeasure.glyph) / 2)
                    }
                    Text(title).font(.interface(.label)).foregroundStyle(Color(look.text)).lineLimit(2)
                        // As tall as a glyph beside it would make the row, so a card without one keeps the others' rhythm.
                        .frame(minHeight: (TextStyle.label.lineHeight + ListRowMeasure.glyph) / 2, alignment: .top)
                    Spacer(minLength: 0)
                }
                Group {
                    Text(claim).lineLimit(2)
                    if assignee != nil || age != nil {
                        HStack(spacing: Look.Space.s) {
                            if let assignee { Kit.Avatar(assignee, side: AvatarMeasure.small).environment(\.kitShows, KitShows()) }
                            if let age { Text(age).font(.digits(.small)) }
                        }
                        .padding(.top, Look.Space.s)
                    }
                }
                .font(.interface(.small))
                .foregroundStyle(Color(look.textTertiary))
                .padding(.leading, glyph == nil ? 0 : ListRowMeasure.glyph + ListRowMeasure.glyphGap)
            }
            .padding(Look.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(box.fill(Color(Tint(look.surface).over(pressed || shows.pressed ? look.fillHover : nil))).animation(KitMotion.leaving(pressed), value: pressed))
            .overlay(
                box.strokeBorder(Color(hovered || lifted ? look.separatorDashed : look.separator), lineWidth: Look.hairline)
                    .animation(KitMotion.leaving(hovered || lifted), value: hovered || lifted)
            )
            .overlay(alignment: .topTrailing) {
                if let more, !off, hovered || focused || menuOpen {
                    Kit.IconButton(more.icon, tip: more.tip, size: .row, on: menuOpen) { menuOpen.toggle() }
                        .kitMenu(isPresented: $menuOpen, from: .side, items: more.menu ?? []) { more.press($0) }
                        .padding(Look.Space.s)
                        .environment(\.kitShows, KitShows())
                }
            }
            .modifier(Lifted(lifted: lifted))
            .opacity(off ? Look.dim : 1)
            .contentShape(box)
            .onHover { hovering = $0 && !off }
            .onTapGesture { if !off { press() } }
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in pressed = true }.onEnded { _ in pressed = false })
            .focusable(interactions: .activate)
            .focusEffectDisabled()
            .focused($focusedCard)
            .onChange(of: focusedCard) { if focusedCard { tabbed() } }
            .focusRing(focused, radius: Look.Corner.box)
            .kitContextMenu(off ? [] : more?.menu ?? []) { more?.press($0) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if !off { press() } }
            .accessibilityActions {
                if let more, !off { SwiftUI.Button(more.tip) { menuOpen = true } }
            }
        }

        private struct Lifted: ViewModifier {
            let lifted: Bool

            func body(content: Content) -> some View {
                if lifted { content.depth(.floating) } else { content }
            }
        }
    }

    /// Where a dragged card stood: its box as a dashed `line-3` outline and nothing in it.
    public struct CardPlace: View {
        @Environment(\.look) private var look

        public init() {}

        public var body: some View {
            RoundedRectangle(cornerRadius: Look.Corner.box)
                .strokeBorder(Color(look.separatorDashed), style: StrokeStyle(lineWidth: Look.hairline, dash: EmptyTilePaint.dash.map { CGFloat($0) }))
        }
    }

    /// What a region says in place of what it holds (DESIGN-SYSTEM.md section 5, EmptyState): centred, at most 320 wide; an optional
    /// 56 tile (`main` with an 8 pt grid in `line`, its edge solid `line` when only empty, dashed `line-3` when something is
    /// missing), 16 under it the title in `display`, 8 under that one sentence in `body` `ink-2`, 16 under that one button: primary
    /// where it is the view's main action, else a secondary M.
    /// An empty state's one button: its words, primary where it is the view's main action, and while what it asked is under way
    /// the word it says busy, with the spinner.
    public struct EmptyAction {
        public let title: String
        public let primary: Bool
        public let busy: String?
        public let press: @MainActor () -> Void
        /// Its button's accessibility identifier, the same in every empty state: the drive presses it as VoiceOver does.
        public static let identifier = "empty.action"

        public init(_ title: String, primary: Bool = false, busy: String? = nil, press: @escaping @MainActor () -> Void) {
            self.title = title
            self.primary = primary
            self.busy = busy
            self.press = press
        }
    }

    public struct EmptyState: View {
        public enum TileKind {
            case none, empty, missing
        }

        let tile: TileKind
        let title: String
        let sentence: String
        let button: EmptyAction?
        @Environment(\.look) private var look
        @Environment(\.serif) private var serif

        /// `sentence` empty: none, and no room for it.
        public init(tile: TileKind = .empty, title: String, sentence: String, button: EmptyAction? = nil) {
            self.tile = tile
            self.title = title
            self.sentence = sentence
            self.button = button
        }

        public var body: some View {
            VStack(spacing: 0) {
                if tile != .none {
                    GridTile(missing: tile == .missing).padding(.bottom, Look.Space.l)
                }
                Text(title).font(serif.display).foregroundStyle(Color(look.text))
                if !sentence.isEmpty {
                    Text(sentence).font(.interface(.body)).foregroundStyle(Color(look.textSecondary)).padding(.top, Look.Space.s)
                }
                if let button {
                    Kit.Button(button.busy ?? button.title, kind: button.primary ? .primary : .secondary, busy: button.busy != nil) { button.press() }
                        .accessibilityIdentifier(EmptyAction.identifier)
                        .padding(.top, Look.Space.l)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: EmptyStateMeasure.widest)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
        }

        private struct GridTile: View {
            let missing: Bool
            @Environment(\.look) private var look

            var body: some View {
                let paint = EmptyTilePaint(missing: missing, look: look), box = RoundedRectangle(cornerRadius: Look.Corner.box)
                Canvas { context, size in
                    var grid = Path()
                    for step in stride(from: EmptyTilePaint.grid, to: Double(size.width), by: EmptyTilePaint.grid) {
                        grid.addRect(CGRect(x: step - Look.hairline, y: 0, width: Look.hairline, height: Double(size.height)))
                        grid.addRect(CGRect(x: 0, y: step - Look.hairline, width: Double(size.width), height: Look.hairline))
                    }
                    context.fill(grid, with: .color(Color(paint.grid)))
                }
                .frame(width: EmptyTilePaint.size, height: EmptyTilePaint.size)
                .background(Color(paint.fill))
                .clipShape(box)
                .overlay(box.strokeBorder(Color(paint.edge), style: StrokeStyle(lineWidth: Look.hairline, dash: paint.dashed ? EmptyTilePaint.dash.map { CGFloat($0) } : [])))
                .accessibilityHidden(true)
            }
        }
    }
}

/// The empty state's column: at most 320 wide.
public enum EmptyStateMeasure {
    public static let widest = 320.0
}
