import SailAPI
import SailDesign
import SailPanels
import SailPhoneShell
import SailTouchLook
import SwiftUI

/// A field of a card: its label over what is typed, a secret one's typing hidden (a key, a client secret: write-only, so one already
/// set shows only that it is, as its prompt), and the server's refusal of it under it in the error ink.
struct FormField: View {
    let label: String
    @Binding var text: String
    let prompt: String
    var secret = false
    var mono = false
    var refusal: FieldProblem?
    var id: String
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: TouchCard.between) {
            Text(label).sailText(.small).foregroundStyle(Color(look.textSecondary))
            Group {
                if secret {
                    SecureField(prompt, text: $text).sailMono(.code)
                } else if mono {
                    TextField(prompt, text: $text, axis: .vertical).sailMono(.code)
                } else {
                    TextField(prompt, text: $text, axis: .vertical).sailText(.body)
                }
            }
            .foregroundStyle(Color(look.text))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
            if let refusal { TouchProblem(refusal.said, remedy: refusal.remedy) }
        }
        .padding(.horizontal, TouchCard.lead)
        .padding(.vertical, Look.Space.m)
        .frame(maxWidth: .infinity, minHeight: TouchCard.row, alignment: .leading)
    }
}

/// A quiet line of a page, under a card, lined up with the card's words: the error ink for a refusal.
struct PageNote: View {
    let words: String
    var error = false
    var remedy: String?
    @Environment(\.look) private var look

    var body: some View {
        Group {
            if error {
                TouchProblem(words, remedy: remedy)
            } else {
                Text(words).sailText(.small).foregroundStyle(Color(look.textTertiary)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, TouchCard.side + TouchCard.lead)
        .padding(.top, Look.Space.s)
    }
}

extension PageNote {
    /// What was refused, over a page.
    init(_ problem: FieldProblem) {
        self.init(words: problem.said, error: true, remedy: problem.remedy)
    }
}

/// A card's place on a page: inset from its edges, a card's gap above it.
extension View {
    func onPage(top: Double = Look.Space.s) -> some View {
        padding(.horizontal, TouchCard.side).padding(.top, top)
    }

    /// A connector's sign-in as it is felt (DESIGN-SYSTEM.md section 3.7, Haptics): done as it signs in, refused as its words appear.
    func feels(_ stage: ConnectorSignIn.Stage) -> some View {
        haptic(.done, trigger: stage) { _, now in
            if case .done = now { true } else { false }
        }
        .haptic(.refused, trigger: stage) { _, now in
            if case .refused = now { true } else { false }
        }
    }
}

/// A page's primary: ink, the page's width, busy in place.
struct PagePrimary: View {
    let words: String
    let busy: Bool
    let busyWords: String
    var enabled = true
    let id: String
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            BusyLabel(words, busy: busy, saying: busyWords).sailText(.labelStrong).frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(kind: .primary, look: look))
        .disabled(busy || !enabled)
        .accessibilityIdentifier(id)
    }
}
