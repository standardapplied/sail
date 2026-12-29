import SailDesign
import SailTouchLook
import SwiftUI

/// The bar's head of a page of a thread's: the page's title and, under it, the thread's, each one line, the second's room held from the
/// first frame so nothing moves when the thread arrives. A header to VoiceOver.
struct PageHead: ToolbarContent {
    let title: String
    let thread: String?

    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            PageHeadWords(title: title, thread: thread)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

private struct PageHeadWords: View {
    let title: String
    let thread: String?
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 0) {
            BarTitle(title)
            Text(thread ?? " ")
                .sailText(.small)
                .foregroundStyle(Color(look.textSecondary))
                .lineLimit(1)
        }
        .frame(minHeight: Look.Size.bar)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// The page's title and its thread's under it in the bar, the title kept as the page's navigation title for VoiceOver and the
    /// Back button's long-press menu.
    func pageHead(_ title: String, thread: String?) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { PageHead(title: title, thread: thread) }
    }

    /// These words while what they will say is `reading`: their own room held, so nothing beside them moves as they come, and in it
    /// the kit's one line of a skeleton, no wider than they are.
    func wordsSkeleton(_ reading: Bool) -> some View {
        opacity(reading ? 0 : 1)
            .overlay(alignment: .leading) {
                if reading { TouchSkeletonRows(rows: [.words], pulses: true).clipped() }
            }
    }
}

/// A section's head on a page: small and strong in the secondary ink, a count after it where one is said (as a number, or in words
/// such as "12+" for a count that is a floor); a heading to VoiceOver.
public struct SectionHead: View {
    let title: String
    var count: Int?
    var counted: String?
    @Environment(\.look) private var look

    public init(title: String, count: Int? = nil, counted: String? = nil) {
        self.title = title
        self.count = count
        self.counted = counted
    }

    public var body: some View {
        let said = counted ?? count?.formatted()
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
            Text(title).sailText(.small.weighted(.semibold))
            if let said { Text(said).sailText(.small).monospacedDigit() }
        }
        .foregroundStyle(Color(look.textSecondary))
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xl)
        .padding(.bottom, Look.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(said.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A row of a page: a glyph in its column, a title and the line under it, and what stands at its end; no hairline, a finger's height
/// at the least. Drawn as a button by whoever presses it.
public struct PageRow<Trail: View>: View {
    let symbol: Symbol
    let title: String
    var detail: String?
    var dimmed = false
    @ViewBuilder let trail: () -> Trail
    @Environment(\.look) private var look

    public init(symbol: Symbol, title: String, detail: String? = nil, dimmed: Bool = false, @ViewBuilder trail: @escaping () -> Trail) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.dimmed = dimmed
        self.trail = trail
    }

    public var body: some View {
        HStack(spacing: Look.Space.m) {
            Image(systemName: symbol.rawValue)
                .sailSymbol(.m)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: PageMeasure.glyph)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .sailText(.label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trail()
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.vertical, Look.Space.xs)
        .frame(minHeight: detail == nil ? Look.Size.bar : Look.Size.rowTwoLine)
        .opacity(dimmed ? Look.dim : 1)
        .contentShape(Rectangle())
    }
}

/// What stands at a row's end where it opens a page: the trailing chevron, small, in the tertiary ink.
public struct Chevron: View {
    @Environment(\.look) private var look

    public init() {}

    public var body: some View {
        Image(systemName: Symbol.chevronTrailing.rawValue)
            .sailSymbol(.xs, weight: .semibold)
            .foregroundStyle(Color(look.textTertiary))
            .accessibilityHidden(true)
    }
}

/// A quiet word at a row's end: a count, a state.
struct RowWord: View {
    let words: String
    @Environment(\.look) private var look

    var body: some View {
        Text(words)
            .sailText(.small)
            .monospacedDigit()
            .foregroundStyle(Color(look.textTertiary))
            .lineLimit(1)
            .fixedSize()
    }
}

/// A quiet line of a page: a refusal in the error's ink, or what something means in the secondary ink.
public struct PageLine: View {
    let words: String
    var error = false
    @Environment(\.look) private var look

    public init(words: String, error: Bool = false) {
        self.words = words
        self.error = error
    }

    public var body: some View {
        Text(words)
            .sailText(.small)
            .foregroundStyle(error ? Color(look.error) : Color(look.textSecondary))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.m)
    }
}

/// The pages' measures: a row's glyph column; a card's inset from the page's sides, and the state card's padding.
enum PageMeasure {
    static let glyph = 20.0
    static let cardInset = Look.Space.l, cardPadding = Look.Space.l
}
