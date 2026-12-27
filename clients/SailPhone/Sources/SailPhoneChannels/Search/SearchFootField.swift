import SailDesign
import SailTouchLook
import SwiftUI

/// The Search tab's field, at the page's foot above the tab bar as the reference has it (owner, 27 Dec): a capsule of the bar's glass,
/// the lens leading (the busy ring while a query is read, as ``SearchField``'s), the words, and while there are any the clear button.
/// At rest its placeholder stands centred (a space as wide as the lens balances it at the end); focused, the words start at
/// the lens. It is not focused when the tab opens: a tap focuses
/// it and the keyboard rises with the field riding on it. While it is focused the round glass cross beside it puts the keyboard
/// away and empties it, as the system's own search does.
struct SearchFootField: View {
    @Binding var text: String
    let reading: Bool
    let focused: FocusState<Bool>.Binding
    let submit: () -> Void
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

    private var resting: Bool {
        text.isEmpty && !focused.wrappedValue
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
            TextField(SearchWords.prompt, text: $text)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .multilineTextAlignment(resting ? .center : .leading)
                .focused(focused)
                .submitLabel(.search)
                .onSubmit(submit)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("search-field")
                .accessibilityValue(reading ? SearchWords.searching : "")
            if text.isEmpty {
                Color.clear.frame(width: lens, height: lens).accessibilityHidden(true)
            } else {
                SearchClear(text: $text, focused: focused)
            }
        }
        .padding(.leading, Look.Space.l)
        .padding(.trailing, text.isEmpty ? Look.Space.l : Look.Space.xs)
        .frame(minHeight: height)
        .contentShape(Capsule())
        .onTapGesture { focused.wrappedValue = true }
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
}
