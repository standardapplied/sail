import SailDesign
import SwiftUI

/// One row of a menu card: a place or a view to go to, its glyph, its title, a quiet value at its end where there is one (nil draws
/// nothing), filled where it is the one shown now, and a chevron where it opens a page of its own.
public struct TouchMenuItem: Identifiable, Equatable {
    public let id: String
    public let symbol: Symbol
    public let title: String
    /// The quiet words at its end; nil draws nothing.
    public var value: String?
    /// It is the view shown now: its row is filled.
    public var isCurrent: Bool
    /// It opens a page of its own: a chevron ends it.
    public var goes: Bool

    public init(id: String, symbol: Symbol, title: String, value: String? = nil, isCurrent: Bool = false, goes: Bool = false) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.value = value
        self.isCurrent = isCurrent
        self.goes = goes
    }
}

/// One of the bordered buttons under a menu card's head: what is done here, not a place gone to (Add, Search).
public struct TouchMenuAction: Identifiable, Equatable {
    public let id: String
    public let symbol: Symbol
    public let title: String

    public init(id: String, symbol: Symbol, title: String) {
        self.id = id
        self.symbol = symbol
        self.title = title
    }
}

/// The measures of a menu card (owner, 26 Dec, after Slack's channel menu): a raised glass card under the status bar, its corner the
/// phone's card's; a head of the close, the title and its quiet line; the actions in a row of bordered buttons; then groups of rows,
/// a group apart from the next by space alone, never a rule. A row is a finger's height and more, inset in the card so its fill (the
/// view shown now, or a finger down) stands clear of the card's edge with its own corner.
public enum TouchMenu {
    /// The card's corner, continuous: the phone's card's.
    public static let corner = Look.Corner.touchCard
    /// From the screen's edges, and from under the status bar.
    public static let margin = Look.Space.s, top = Look.Space.xs
    /// A row's height, its fill's inset from the card's edge, its corner, and the room before its glyph inside the fill.
    public static let row = Look.Size.touchLine, rowInset = Look.Space.s, rowCorner = Look.Corner.box, rowLead = Look.Space.m
    /// The box a row's glyph stands in, and between it and the words.
    public static let glyphBox = Look.Size.touchGlyphBox, gap = Look.Space.m
    /// The room between one group and the next.
    public static let apart = Look.Space.s
    /// The head's air: above it, and between its close and its words.
    public static let headTop = Look.Space.s
    /// Between the actions' buttons, and the room round their row.
    public static let actionGap = Look.Space.s
}

/// A floating card that switches a place's views and opens what is its own, after Slack's channel menu: its head (the close, the title,
/// a quiet line under it where there is one), its actions as a row of bordered buttons, then its groups of rows. A whole row is its
/// target; the view shown now is filled and said "selected". Choosing an action or a row says so (`act`, `pick`, by id); the one who
/// shows it closes it. Groups stand apart by space, never by a rule; a group may have a quiet head over it (`heads`, by the group's
/// place; nil or missing, none).
public struct TouchMenuCard: View {
    let title: String
    let detail: String?
    let actions: [TouchMenuAction]
    let groups: [[TouchMenuItem]]
    let heads: [String?]
    let close: () -> Void
    let act: (String) -> Void
    let pick: (String) -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(
        title: String, detail: String?, actions: [TouchMenuAction] = [], groups: [[TouchMenuItem]], heads: [String?] = [], close: @escaping () -> Void,
        act: @escaping (String) -> Void, pick: @escaping (String) -> Void
    ) {
        self.title = title
        self.detail = detail
        self.actions = actions
        self.groups = groups
        self.heads = heads
        self.close = close
        self.act = act
        self.pick = pick
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            if !actions.isEmpty { actionRow }
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                VStack(alignment: .leading, spacing: 0) {
                    if index < heads.count, let head = heads[index] { groupHead(head) }
                    ForEach(group) { item in row(item) }
                }
                .padding(.top, index == 0 ? 0 : TouchMenu.apart)
            }
        }
        .padding(.bottom, TouchMenu.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(Color(look.surface)), in: RoundedRectangle(cornerRadius: TouchMenu.corner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: TouchMenu.corner, style: .continuous).stroke(Color(look.separator), lineWidth: Look.hairline)
        }
        .sailDepth(.floating)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("menu-card")
    }

    private var head: some View {
        HStack(spacing: Look.Space.xs) {
            Button(action: close) {
                Image(systemName: Symbol.close.rawValue)
                    .sailSymbol(.l, weight: .medium)
                    .foregroundStyle(Color(look.text))
                    .frame(width: Look.Size.bar, height: Look.Size.bar)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("Close")
            .accessibilityIdentifier("menu-card-close")
            VStack(alignment: .leading, spacing: Look.Size.touchLineGap) {
                Text(title)
                    .sailText(.panelTitle)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.leading, Look.Space.xs)
        .padding(.trailing, Look.Space.l)
        .padding(.top, TouchMenu.headTop)
        .padding(.bottom, Look.Space.s)
    }

    /// A group's quiet head, lined up with its rows' glyphs.
    private func groupHead(_ words: String) -> some View {
        Text(words)
            .sailText(.small.weighted(.semibold))
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, TouchMenu.rowInset + TouchMenu.rowLead)
            .padding(.bottom, Look.Space.xs)
            .accessibilityAddTraits(.isHeader)
    }

    /// The actions side by side, or one over the other at the accessibility type sizes, where their words would be cut beside each
    /// other.
    @ViewBuilder private var actionRow: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: TouchMenu.actionGap) { actionButtons }
            } else {
                HStack(spacing: TouchMenu.actionGap) { actionButtons }
            }
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.bottom, Look.Space.m)
    }

    private var actionButtons: some View {
        ForEach(actions) { action in
            Button { act(action.id) } label: {
                HStack(spacing: Look.Space.s) {
                    Image(systemName: action.symbol.rawValue).sailSymbol(.l, weight: .medium)
                    Text(action.title).lineLimit(1)
                }
                .sailText(.labelStrong)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(kind: .secondary, look: look, outlined: true))
            .accessibilityIdentifier("menu-card-action-" + action.id)
        }
    }

    private func row(_ item: TouchMenuItem) -> some View {
        Button { pick(item.id) } label: {
            TouchMenuRow(item: item)
        }
        .buttonStyle(TouchMenuPress(current: item.isCurrent))
        .padding(.horizontal, TouchMenu.rowInset)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.value ?? "")
        .accessibilityAddTraits(item.isCurrent ? .isSelected : [])
        .accessibilityIdentifier("menu-card-row-" + item.id)
    }
}

/// A menu card's row as it is drawn: its glyph in its box (in ink where it is the view shown now, else the secondary ink), its title,
/// its value and its chevron where it has them; as tall as a row, growing with its words.
private struct TouchMenuRow: View {
    let item: TouchMenuItem
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: TouchMenu.gap) {
            Image(systemName: item.symbol.rawValue)
                .sailSymbol(TouchCard.glyph(item.symbol), weight: .regular)
                .symbolInk(item.symbol, Color(item.isCurrent ? look.text : look.textSecondary))
                .frame(width: TouchMenu.glyphBox, height: TouchMenu.glyphBox)
            Text(item.title)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let value = item.value {
                Text(value)
                    .sailText(.body)
                    .monospacedDigit()
                    .foregroundStyle(Color(look.textSecondary))
                    .lineLimit(1)
            }
            if item.goes {
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(TouchCard.chevron, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
            }
        }
        .padding(.horizontal, TouchMenu.rowLead)
        .frame(minHeight: TouchMenu.row)
        .contentShape(RoundedRectangle(cornerRadius: TouchMenu.rowCorner, style: .continuous))
    }
}

/// A menu card's row under a finger, or the view shown now: filled with its own corner inside the card. Never a tint.
private struct TouchMenuPress: ButtonStyle {
    let current: Bool
    @Environment(\.look) private var look

    func makeBody(configuration: Configuration) -> some View {
        let fill: Tint? = configuration.isPressed ? look.fillPressed : current ? look.fillWell : nil
        configuration.label
            .background(fill.map { Color($0) } ?? .clear, in: RoundedRectangle(cornerRadius: TouchMenu.rowCorner, style: .continuous))
    }
}

public extension View {
    /// Presents the card under the top bar over a scrim; tap outside or X closes; eases in, no motion under Reduce Motion.
    func touchMenuCard<Card: View>(isPresented: Binding<Bool>, @ViewBuilder card: @escaping () -> Card) -> some View {
        touchMenuCard(isPresented: isPresented, onDismiss: nil, card: card)
    }

    /// As ``touchMenuCard(isPresented:card:)``, telling `onDismiss` once the card is gone: what a row opens that presents a sheet of
    /// its own waits for it.
    func touchMenuCard<Card: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)?, @ViewBuilder card: @escaping () -> Card) -> some View {
        modifier(TouchMenuPresenter(isPresented: isPresented, onDismiss: onDismiss, card: card))
    }
}

/// Puts a menu card over everything, the bar too: a cover with no ground of its own, shown with no motion of the system's, over which
/// the scrim fades and the card eases down from under the status bar; put away the same way back before the cover goes. Under Reduce
/// Motion it shows and goes at once.
private struct TouchMenuPresenter<Card: View>: ViewModifier {
    @Binding var isPresented: Bool
    let onDismiss: (() -> Void)?
    let card: () -> Card
    @State private var covered = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { _, up in
                guard up, !covered else { return }
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { covered = true }
            }
            .fullScreenCover(isPresented: $covered, onDismiss: {
                if isPresented { isPresented = false }
                onDismiss?()
            }) {
                TouchMenuStage(isPresented: $isPresented, card: card)
                    .presentationBackground(.clear)
            }
    }
}

/// The cover's content: the scrim, pressed anywhere to close, and the card at the top, each easing in as it shows and out as the card is
/// put away (then the cover goes, with no motion of its own).
private struct TouchMenuStage<Card: View>: View {
    @Binding var isPresented: Bool
    let card: () -> Card
    @State private var shown = false
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .top) {
            Color(look.scrim)
                .opacity(shown ? 1 : 0)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }
                .accessibilityHidden(true)
            card()
                .padding(.horizontal, TouchMenu.margin)
                .padding(.top, TouchMenu.top)
                .opacity(shown ? 1 : 0)
                .scaleEffect(shown || reduced ? 1 : 0.96, anchor: .top)
                .offset(y: shown || reduced ? 0 : -Look.Space.s)
        }
        .onAppear {
            withAnimation(reduced ? nil : .snappy(duration: Look.Timing.menuIn * 2)) { shown = true }
        }
        .onChange(of: isPresented) { _, up in
            guard !up else { return }
            putAway()
        }
    }

    private func putAway() {
        guard !reduced else { return leave() }
        withAnimation(.easeOut(duration: Look.Timing.menuOut * 2)) { shown = false } completion: { leave() }
    }

    private func leave() {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { dismiss() }
    }
}
