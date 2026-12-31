import SailDesign
import SwiftUI

/// The measures of a card of rows on the phone (owner, 26 Dec: the drawer, Settings and Account as grouped cards, measured on the
/// system's own settings at 402 points wide): a card is the raised ground on the panel's under a hairline, its corner large and
/// continuous; a row leads with a glyph in one optical box, its title a row's gap after the box, and a hairline between rows starts
/// where the titles do and runs to the card's edge, never under a glyph. Dividers stand only here: a pick list has none.
public enum TouchCard {
    /// The card's corner, continuous.
    public static let corner = Look.Corner.touchCard
    /// A row of a glyph and words, at the default type size: it grows with its words.
    public static let row = Look.Size.rowTwoLine
    /// A row of one line of words and no glyph (the drawer's Recent).
    public static let line = Look.Size.touchLine
    /// The room before a row's glyph (or its words, where it has none) and after its last mark.
    public static let lead = Look.Space.l, trail = Look.Space.l
    /// The box a row's glyph or avatar stands in, and the symbol drawn in it: a symbol about as tall as wide at the larger step, a wide
    /// one (an envelope, a server, the way out) a step down, so each reads the same size in the box, as a bar's glyphs do. A symbol
    /// does not follow Dynamic Type (``TouchFont/symbol(_:weight:)``, as the design has it), so neither does its box nor the rule's
    /// inset that the box sets: at every type size the glyph stands centred in the same box and the rule starts where the words do.
    public static let glyphBox = Look.Size.touchGlyphBox
    public static let glyph = TouchFont.SymbolSize.xl, wideGlyph = TouchFont.SymbolSize.l
    static let wide: Set<Symbol> = [.mail, .server, .leave]

    /// The step `symbol` is drawn at in a row's box.
    public static func glyph(_ symbol: Symbol) -> TouchFont.SymbolSize {
        wide.contains(symbol) ? wideGlyph : glyph
    }
    /// The avatar that leads a row (Settings' Account), inside the glyph's box.
    public static let avatar = Look.Size.touchRowAvatar
    /// Between the glyph's box and the words, and between the words and what trails them.
    public static let gap = Look.Space.m
    /// Where a row's words start in a row with a glyph, from the card's edge: where its rule starts too.
    public static let words = lead + glyphBox + gap
    /// Between a row's title and its quiet second line.
    public static let between = Look.Size.touchLineGap
    /// Between one card and the next, and between a card and a page's edge on the phone.
    public static let apart = Look.Space.xxl, side = Look.Space.l
    /// A label over a card ("Recent", "Passkeys"): the air above it and under it to its card.
    public static let headTop = Look.Space.xl, headBottom = Look.Space.s
    /// A chevron that ends a row which opens a page.
    public static let chevron = TouchFont.SymbolSize.s

    /// The card's shape.
    public static var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
    }
}

/// A card of rows: each row of `content` on the card's raised ground, a hairline rule between one row and the next, starting
/// `ruleInset` from the card's leading edge (a row's words; ``TouchCard/words`` where rows lead with a glyph). The card clips what it
/// holds, so a row's pressed fill takes its corners.
public struct TouchCardGroup<Content: View>: View {
    let ruleInset: Double
    let content: Content
    @Environment(\.look) private var look

    public init(ruleInset: Double = TouchCard.words, @ViewBuilder content: () -> Content) {
        self.ruleInset = ruleInset
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { TouchCardRule(inset: ruleInset) }
                    row
                }
            }
        }
        .background(Color(look.surface), in: TouchCard.shape)
        .clipShape(TouchCard.shape)
        .overlay { TouchCard.shape.strokeBorder(Color(look.separator), lineWidth: Look.hairline) }
    }
}

/// The hairline between two rows of a card, from `inset` to the card's trailing edge.
public struct TouchCardRule: View {
    let inset: Double
    @Environment(\.look) private var look

    public init(inset: Double = TouchCard.words) {
        self.inset = inset
    }

    public var body: some View {
        Rectangle()
            .fill(Color(look.separator))
            .frame(height: Look.hairline)
            .padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

/// What a card's row says. A title in the body's ink (the error ink for a row that destroys); under it, where there is one, a quiet
/// line; at its end, where there is one, a value in the secondary ink, which gives way (cut where `cut` says: at its end, or in its
/// middle for an address whose both ends say whose it is) before the title ever does;
/// and a chevron where the row opens a page. At the accessibility type sizes the value goes under the title, wrapped, never cut. In a
/// button that cannot be pressed it is dimmed.
public struct TouchCardRow<Leading: View>: View {
    public enum Tone: Sendable {
        case plain, destructive, quiet
    }

    let title: String
    let detail: String?
    let value: String?
    let valueTone: Tone
    let cut: Text.TruncationMode
    let tone: Tone
    let opens: Bool
    let leading: Leading
    let height: Double
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var isEnabled

    /// A row: `leading` stands in the glyph's box (``TouchCard/glyphBox``).
    public init(
        _ title: String, detail: String? = nil, value: String? = nil, valueTone: Tone = .plain, cut: Text.TruncationMode = .tail, tone: Tone = .plain,
        opens: Bool = false, height: Double = TouchCard.row, @ViewBuilder leading: () -> Leading
    ) {
        self.title = title
        self.cut = cut
        self.detail = detail
        self.value = value
        self.valueTone = valueTone
        self.tone = tone
        self.opens = opens
        self.height = height
        self.leading = leading()
    }

    public var body: some View {
        HStack(spacing: TouchCard.gap) {
            if Leading.self != EmptyView.self {
                leading
                    .foregroundStyle(ink(tone, quiet: look.textSecondary))
                    .frame(width: TouchCard.glyphBox, height: TouchCard.glyphBox)
                    .accessibilityHidden(true)
            }
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: TouchCard.between) {
                    titleAndDetail
                    if let value { valueText(value) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                titleAndDetail.layoutPriority(1)
                Spacer(minLength: 0)
                if let value { valueText(value).lineLimit(1) }
            }
            if opens {
                Image(Symbol.chevronTrailing)
                    .sailSymbol(TouchCard.chevron, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, TouchCard.lead)
        .padding(.trailing, TouchCard.trail)
        .padding(.vertical, Look.Space.s)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        .opacity(isEnabled ? 1 : Look.dim)
        .contentShape(Rectangle())
    }

    private var titleAndDetail: some View {
        VStack(alignment: .leading, spacing: TouchCard.between) {
            Text(title)
                .sailText(.body)
                .foregroundStyle(ink(tone, quiet: look.textTertiary))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            if let detail {
                Text(detail)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textTertiary))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func valueText(_ value: String) -> some View {
        Text(value)
            .sailText(.body)
            .foregroundStyle(ink(valueTone, quiet: look.textTertiary, plain: look.textSecondary))
            .truncationMode(cut)
    }

    private func ink(_ tone: Tone, quiet: Tint, plain: Tint? = nil) -> Color {
        switch tone {
        case .plain: Color(plain ?? look.text)
        case .destructive: Color(look.error)
        case .quiet: Color(quiet)
        }
    }
}

public extension TouchCardRow where Leading == EmptyView {
    /// A row of words alone, no glyph before them.
    init(
        _ title: String, detail: String? = nil, value: String? = nil, valueTone: Tone = .plain, cut: Text.TruncationMode = .tail, tone: Tone = .plain,
        opens: Bool = false, height: Double = TouchCard.row
    ) {
        self.init(title, detail: detail, value: value, valueTone: valueTone, cut: cut, tone: tone, opens: opens, height: height) { EmptyView() }
    }
}

/// A glyph that leads a card's row, drawn in the row's box at the card's symbol size.
public struct TouchCardGlyph: View {
    let symbol: Symbol

    public init(_ symbol: Symbol) {
        self.symbol = symbol
    }

    public var body: some View {
        Image(symbol)
            .sailSymbol(TouchCard.glyph(symbol))
    }
}

/// A label over a card ("Recent", "Passkeys"): the small style, strong, in the secondary ink, lined up with the card's words.
public struct TouchCardHead: View {
    let title: String
    @Environment(\.look) private var look

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .sailText(.small.weighted(.semibold))
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, TouchCard.lead)
            .padding(.top, TouchCard.headTop)
            .padding(.bottom, TouchCard.headBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// What is wrong, as the phone draws it wherever it is said under or over what it is about: the sentence in the error ink, what to
/// do under it in the secondary ink where there is something to do; read aloud as one, the sentence first.
public struct TouchProblem: View {
    let said: String
    let remedy: String?
    @Environment(\.look) private var look

    public init(_ said: String, remedy: String?) {
        self.said = said
        self.remedy = remedy
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(said).sailText(.small).foregroundStyle(Color(look.error))
            if let remedy { Text(remedy).sailText(.small).foregroundStyle(Color(look.textSecondary)) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// What a card's act said back, under its card: the first line in the error ink, the rest in the secondary, lined up with the card's
/// words.
public struct TouchCardLines: View {
    let lines: [String]
    @Environment(\.look) private var look

    public init(_ lines: [String]) {
        self.lines = lines
    }

    public var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: TouchCard.between) {
                ForEach(Array(lines.enumerated()), id: \.offset) { place, words in
                    Text(words)
                        .sailText(.small)
                        .foregroundStyle(place == 0 ? Color(look.error) : Color(look.textSecondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, TouchCard.lead)
            .padding(.top, Look.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// A card row's skeleton while what it will say is read: the glyph's square in its box, a bar for the title and a shorter one for its
/// quiet line, a bar at its end, on the row's own measures, so the row stands where its skeleton stood. It pulses `index` staggers after
/// the first while `since` is set, and stands still at full strength under Reduce Motion. A card whose rows are all being read takes
/// them from the loader (``TouchLoader``, ``TouchSkeletonRow/card``).
public struct TouchCardRowSkeleton: View {
    let index: Int
    let since: Date?

    public init(index: Int, since: Date?) {
        self.index = index
        self.since = since
    }

    public var body: some View {
        CardRowShape(index: index)
            .skeletonPulse(row: index, on: since != nil)
            .accessibilityHidden(true)
    }
}

/// A card row's skeleton as it is drawn, still.
struct CardRowShape: View {
    let index: Int
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: TouchCard.gap) {
            bar(width: SkeletonMeasure.square, height: SkeletonMeasure.square)
                .frame(width: TouchCard.glyphBox, height: TouchCard.glyphBox)
            VStack(alignment: .leading, spacing: TouchCard.between) {
                SkeletonLine(style: .body, part: 0, bar: SkeletonMeasure.bar, width: SkeletonMeasure.titles[index % SkeletonMeasure.titles.count])
                SkeletonLine(style: .small, part: 0, bar: SkeletonMeasure.detail, width: SkeletonMeasure.subHead / 2)
            }
            SkeletonLine(style: .body, part: 0, bar: SkeletonMeasure.bar, width: SkeletonMeasure.pageEnd * 2)
                .frame(width: SkeletonMeasure.pageEnd * 2)
        }
        .padding(.leading, TouchCard.lead)
        .padding(.trailing, TouchCard.trail)
        .padding(.vertical, Look.Space.s)
        .frame(maxWidth: .infinity, minHeight: TouchCard.row, alignment: .leading)
    }

    private func bar(width: Double, height: Double) -> some View {
        RoundedRectangle(cornerRadius: SkeletonMeasure.radius)
            .fill(Color(look.fillWellStrong))
            .frame(width: width, height: height)
    }
}
