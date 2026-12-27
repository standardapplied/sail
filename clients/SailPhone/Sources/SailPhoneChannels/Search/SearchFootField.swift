import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// The Search tab's field, at the page's foot above the tab bar as the reference has it (owner, 27 Dec): a capsule of the bar's glass,
/// the lens leading (the busy ring while a query is read, as ``SearchField``'s), the filter's chip where a tile narrowed the search
/// (the kind's name and a cross that lets it go), the words, and while there are any the clear button. Its placeholder names the
/// kind it is narrowed to. At rest, with no filter, its placeholder stands centred (a space as wide as the lens balances it at the
/// end); focused or filtered, the words start at the lens or the chip. It is not focused when the tab opens: a tap focuses it and the
/// keyboard rises with the field riding on it. A backspace with no words left lets the chip go too (``SearchChipText``). While it
/// is focused the round glass cross beside it puts the keyboard away and empties it, filter and all, as the system's own search does.
struct SearchFootField: View {
    @Binding var text: String
    /// The kind the search is narrowed to; ``SearchModel/Scope/all`` for none.
    let filter: SearchModel.Scope
    let reading: Bool
    let focused: FocusState<Bool>.Binding
    let submit: () -> Void
    /// Lets the filter go, the keyboard kept up.
    let unfilter: () -> Void
    let close: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var height = SearchFootMeasure.height
    @ScaledMetric(relativeTo: .body) private var lens = SearchFootMeasure.lens

    var body: some View {
        HStack(spacing: Look.Space.s) {
            field
            if focused.wrappedValue { closeButton }
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.vertical, Look.Space.s)
    }

    private var chip: Bool {
        filter != .all
    }

    private var resting: Bool {
        text.isEmpty && !focused.wrappedValue && !chip
    }

    /// The words as the field holds them, behind the chip's unseen mark while there is a chip.
    private var words: Binding<String> {
        let chip = chip
        return Binding(
            get: { SearchChipText.shown(text, chip: chip) },
            set: { shown in
                let read = SearchChipText.read(shown, chip: chip)
                if read.text != text { text = read.text }
                if read.letsGo { unfilter() }
            }
        )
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
                SearchChip(words: SearchWords.name(filter), said: SearchWords.removeFilter(filter), id: "search-filter") {
                    unfilter()
                    focused.wrappedValue = true
                }
                .dynamicTypeSize(...SearchFootMeasure.chipType)
            }
            TextField(text: words, prompt: prompt) { Text(SearchWords.prompt(filter)) }
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .multilineTextAlignment(resting ? .center : .leading)
                .overlay(alignment: .leading) {
                    if chip, text.isEmpty { prompt.sailText(.body).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
                }
                .focused(focused)
                .submitLabel(.search)
                .onSubmit(submit)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("search-field")
                .accessibilityValue(reading ? SearchWords.searching : "")
            if !text.isEmpty {
                SearchClear(text: $text, focused: focused)
            } else if !chip {
                Color.clear.frame(width: lens, height: lens).accessibilityHidden(true)
            }
        }
        .padding(.leading, Look.Space.l)
        .padding(.trailing, text.isEmpty ? Look.Space.l : Look.Space.xs)
        .frame(minHeight: height)
        .contentShape(Capsule())
        .onTapGesture { focused.wrappedValue = true }
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// The placeholder, in the quiet ink; drawn over the field while a chip's unseen mark stands in it, where the field's own would not
    /// show.
    private var prompt: Text {
        Text(SearchWords.prompt(filter)).foregroundStyle(Color(look.textTertiary))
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
