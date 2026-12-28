import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// The Search tab's field, at the page's foot above the tab bar as the reference has it (owner, 27 Dec): a capsule of the bar's glass,
/// the lens leading (the busy ring while a query is read, as ``SearchField``'s), the filter's chip where a tile narrowed the search
/// (the kind's name and a cross that lets it go), the words, and while there are any the clear button. Its placeholder names the
/// kind it is narrowed to, but for the accessibility sizes, where the chip names it and the placeholder is just "Search". At rest, with no filter, its placeholder stands centred (a space as wide as the lens balances it at the
/// end); focused or filtered, the words start at the lens or the chip. It is not focused when the tab opens: a tap focuses it and the
/// keyboard rises with the field riding on it. A fresh backspace on the empty field lets the chip go too (``SearchWordsField``). While it
/// is focused the round glass cross beside it puts the keyboard away and empties it, filter and all, as the system's own search does.
struct SearchFootField: View {
    @Binding var text: String
    /// The kind the search is narrowed to; ``SearchModel/Scope/all`` for none.
    let filter: SearchModel.Scope
    let reading: Bool
    @Binding var focused: Bool
    let submit: () -> Void
    /// Lets the filter go, the keyboard kept up.
    let unfilter: () -> Void
    let close: () -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var height = SearchFootMeasure.height
    @ScaledMetric(relativeTo: .body) private var lens = SearchFootMeasure.lens

    var body: some View {
        HStack(spacing: Look.Space.s) {
            field
            if focused { closeButton }
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.vertical, Look.Space.s)
    }

    private var chip: Bool {
        filter != .all
    }

    private var resting: Bool {
        text.isEmpty && !focused && !chip
    }

    private var field: some View {
        HStack(spacing: Look.Space.s) {
            ZStack {
                if reading {
                    TouchBusyMark(side: lens) { glass }
                } else {
                    glass
                }
            }
            .frame(width: lens, height: lens)
            .accessibilityHidden(true)
            if chip {
                SearchChip(words: SearchWords.name(filter), said: SearchWords.removeFilter(filter), id: "search-filter", action: unfilter)
                    .dynamicTypeSize(...SearchFootMeasure.chipType)
            }
            SearchWordsField(
                text: $text, focused: $focused, placeholder: SearchWords.prompt(filter, accessibilitySize: typeSize.isAccessibilitySize), centred: resting, reading: reading, look: look, submit: submit,
                emptyBackspace: chip ? unfilter : nil
            )
            if !text.isEmpty {
                SearchClear(text: $text) { focused = true }
            } else if !chip {
                Color.clear.frame(width: lens, height: lens).accessibilityHidden(true)
            }
        }
        .padding(.leading, Look.Space.l)
        .padding(.trailing, text.isEmpty ? Look.Space.l : Look.Space.xs)
        .frame(minHeight: height)
        .contentShape(Capsule())
        .onTapGesture { focused = true }
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var glass: some View {
        Image(systemName: Symbol.lens.rawValue)
            .sailSymbol(.xl, weight: .medium)
            .foregroundStyle(Color(look.text))
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: Symbol.close.rawValue)
                .sailSymbol(.xl, weight: .medium)
                .foregroundStyle(Color(look.text))
                .frame(width: height, height: height)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .tip(SearchWords.close)
        .accessibilityLabel(SearchWords.close)
        .accessibilityIdentifier("search-close")
    }
}

/// The foot field's measures: a bar high and a step more, as the system's own search at a tab bar's foot; its lens a row's glyph.
enum SearchFootMeasure {
    static let height = Look.Size.bar + Look.Space.xs
    static let lens = 20.0
    /// The largest type the chip takes: past it, at the accessibility sizes, the chip would leave the words no room in the field.
    static let chipType = DynamicTypeSize.xxLarge
}
