import SailDesign
import SailPhoneSession
import SailTouchLook
import SwiftUI

/// Search, pushed over Home from its field: the field at the top, focused as the page comes, and under it the one hint of what it
/// finds. The search itself (`GET /v1/search`, WIRE.md section 4x) is its own slice; this page is where it lands, and Home only pushes
/// it (``PhoneDestination/search``).
public struct SearchScreen: View {
    let session: PhoneSession
    @State private var query = ""
    @FocusState private var focused: Bool
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var height = Look.Size.controlLarge

    public init(session: PhoneSession) {
        self.session = session
    }

    public var body: some View {
        VStack(spacing: 0) {
            field
            Spacer(minLength: 0)
            hint
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
        .background(Color(look.surface).ignoresSafeArea())
        .barTitle(SearchWords.title)
        .onAppear { focused = true }
        .accessibilityIdentifier("search-screen")
    }

    private var field: some View {
        HStack(spacing: Look.Space.s) {
            Image(systemName: Symbol.lens.rawValue)
                .sailSymbol(.s, weight: .medium)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            TextField(SearchWords.prompt, text: $query)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityIdentifier("search-field")
        }
        .padding(.horizontal, Look.Space.m)
        .frame(minHeight: height)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.panel))
        .padding(.horizontal, Look.Space.l)
        .padding(.vertical, (Look.Size.bar - Look.Size.controlLarge) / 2)
    }

    private var hint: some View {
        VStack(spacing: Look.Space.s) {
            Text(SearchWords.hintTitle).sailTitle(.heading).foregroundStyle(Color(look.text))
            Text(SearchWords.hint).sailText(.small).foregroundStyle(Color(look.textSecondary)).multilineTextAlignment(.center)
        }
        .padding(.horizontal, Look.Space.xxl)
        .accessibilityElement(children: .combine)
    }
}

/// What Search says.
enum SearchWords {
    static let title = "Search"
    static let prompt = "Search"
    static let hintTitle = "Search your company"
    static let hint = "Threads, messages and people in your channels."
}
