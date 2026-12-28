import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// Search's field, Home's quiet field come alive: the lens, which turns to the busy ring while a query is read (past the design's
/// 150 ms, so a fast answer shows none: a wait that belongs to a control is drawn in the control, DESIGN-SYSTEM.md 3.6); the channel
/// the search is narrowed to, as a token that lets go when tapped; the words; and a clear button while there are any. A bar high,
/// a capsule of the bar's own glass. It is the page's head: beside it, at its end, the cross that closes the search, a bar's round glass.
public struct SearchField: View {
    @Binding var text: String
    /// A query's read is in flight: the lens turns, and VoiceOver hears it. Not while typing waits out its pause.
    let reading: Bool
    /// The channel the search is narrowed to, by name; nil, every channel.
    let channel: String?
    let focused: FocusState<Bool>.Binding
    let submit: () -> Void
    let everywhere: () -> Void
    /// Leaves the search: the cross at the field's end.
    let close: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var height = Look.Size.bar
    @ScaledMetric(relativeTo: .body) private var lens = SearchFieldMeasure.lens

    /// The field of `text`, its lens busy while `reading`, narrowed to `channel` by name where one is (``everywhere`` lets it go), its
    /// cross `close`; Knowledge's search draws it too.
    public init(
        text: Binding<String>, reading: Bool, channel: String?, focused: FocusState<Bool>.Binding, submit: @escaping () -> Void,
        everywhere: @escaping () -> Void, close: @escaping () -> Void
    ) {
        _text = text
        self.reading = reading
        self.channel = channel
        self.focused = focused
        self.submit = submit
        self.everywhere = everywhere
        self.close = close
    }

    public var body: some View {
        HStack(spacing: Look.Space.s) {
            field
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
        .padding(.horizontal, Look.Space.l)
        .padding(.bottom, Look.Space.xs)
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
            if let channel {
                SearchChip(words: SearchWords.inChannel(channel), said: SearchWords.removeChannel(channel), id: "search-channel", action: everywhere)
            }
            TextField(SearchWords.prompt(.all), text: $text)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .focused(focused)
                .submitLabel(.search)
                .onSubmit(submit)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("search-field")
                .accessibilityValue(reading ? SearchWords.searching : "")
            if !text.isEmpty { SearchClear(text: $text) { focused.wrappedValue = true } }
        }
        .padding(.leading, Look.Space.m)
        .padding(.trailing, text.isEmpty ? Look.Space.m : 0)
        .frame(minHeight: height)
        .contentShape(Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var glass: some View {
        Image(systemName: Symbol.lens.rawValue)
            .sailSymbol(.s, weight: .medium)
            .foregroundStyle(Color(look.textTertiary))
    }

}

/// What a search field is narrowed to, at its leading edge: its words (`# app`, "Threads") and a cross, in a capsule on the field's
/// well, 44 to the finger; tapped, it lets go. To VoiceOver, `said`.
struct SearchChip: View {
    let words: String
    let said: String
    let id: String
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.xs) {
                Text(words).sailText(.small.weighted(.medium)).foregroundStyle(Color(look.text)).lineLimit(1)
                Image(systemName: Symbol.close.rawValue).sailSymbol(.xs, weight: .semibold).foregroundStyle(Color(look.textTertiary))
            }
            .padding(.horizontal, Look.Space.s)
            .padding(.vertical, Look.Space.xs / 2)
            .background(Color(look.fillWellStrong), in: Capsule())
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(said)
        .accessibilityIdentifier(id)
    }
}

/// Clears a search field's words, keeping the keyboard up: the system's look, the tertiary ink's disc with the surface's cross, 44 to
/// the finger.
struct SearchClear: View {
    @Binding var text: String
    /// Keeps the keyboard up.
    let refocus: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button {
            text = ""
            refocus()
        } label: {
            Image(systemName: Symbol.close.rawValue)
                .font(TouchFont.symbol(points: SearchFieldMeasure.cross, weight: .semibold))
                .foregroundStyle(Color(look.surface))
                .frame(width: SearchFieldMeasure.disc, height: SearchFieldMeasure.disc)
                .background(Color(look.textTertiary), in: Circle())
                .frame(width: Look.Size.bar, height: Look.Size.bar)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(SearchWords.clearField)
        .accessibilityLabel(SearchWords.clearField)
        .accessibilityIdentifier("search-clear")
    }
}

/// The field's measures: the lens's box (the busy ring's side), and the clear button's disc and its cross, as the system draws it.
enum SearchFieldMeasure {
    static let lens = 16.0
    static let disc = 16.0
    static let cross = 8.0
}

/// The scopes under the field, All first: the app's chips (a capsule with a hairline edge, small medium words, 32 to the eye and 44 to
/// the finger), the chosen one filled with the strong well. A row that scrolls sideways where they do not fit (large type), never
/// wrapping. To VoiceOver, a group of buttons, the chosen one selected.
struct SearchScopes: View {
    let chosen: SearchModel.Scope
    let choose: (SearchModel.Scope) -> Void
    @Environment(\.look) private var look

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Look.Space.s) {
                ForEach(SearchModel.Scope.allCases, id: \.self) { scope in chip(scope) }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .contentMargins(.horizontal, Look.Space.l, for: .scrollContent)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SearchWords.scopes)
    }

    private func chip(_ scope: SearchModel.Scope) -> some View {
        let on = scope == chosen
        return Button { choose(scope) } label: {
            Text(SearchWords.name(scope))
                .sailText(.small.weighted(.medium))
                .foregroundStyle(Color(on ? look.text : look.textSecondary))
                .lineLimit(1)
                .padding(.horizontal, Look.Space.m)
                .padding(.vertical, Look.Space.xs / 2)
                .frame(minHeight: Look.Size.controlRegular)
                .background(on ? Color(look.fillWellStrong) : .clear, in: Capsule())
                .overlay(Capsule().stroke(Color(on ? look.fillWellStrong : look.separatorStrong), lineWidth: Look.hairline))
                .frame(minHeight: Look.Size.bar)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("search-scope-" + scope.rawValue)
    }
}
