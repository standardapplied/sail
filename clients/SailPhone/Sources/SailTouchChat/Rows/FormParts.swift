import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// A field of a card: its label over what is typed, a secret one's typing hidden (a key, a client secret: write-only, so one already
/// set shows only that it is, as its prompt), and the server's refusal of it under it in the error ink.
public struct FormField: View {
    /// What is typed: an identifier or an address as it stands; a name a person reads, one line with a sentence's capital; or
    /// sentences, which wrap.
    public enum Typing: Sendable {
        case exact, name, prose
    }

    let label: String
    @Binding var text: String
    let prompt: String
    let typing: Typing
    let secret: Bool
    let mono: Bool
    let refusal: FieldProblem?
    let id: String
    /// What the field takes, said under it.
    let help: String?
    @Environment(\.look) private var look
    @Environment(\.isEnabled) private var isEnabled
    /// A name's line, as tall empty (its prompt's line stands taller than what is typed) as filled, so the card keeps its height.
    @ScaledMetric(relativeTo: .body) private var line = Look.Size.touchGlyphBox

    public init(
        label: String, text: Binding<String>, prompt: String, typing: Typing = .exact, secret: Bool = false, mono: Bool = false, refusal: FieldProblem? = nil, id: String,
        help: String? = nil
    ) {
        self.label = label
        _text = text
        self.prompt = prompt
        self.typing = typing
        self.secret = secret
        self.mono = mono
        self.refusal = refusal
        self.id = id
        self.help = help
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: TouchCard.between) {
            Text(label).sailText(.small).foregroundStyle(Color(look.textSecondary))
            Group {
                if secret {
                    SecureField(prompt, text: $text).sailMono(.code)
                } else if mono {
                    TextField(prompt, text: $text, axis: .vertical).sailMono(.code)
                } else if typing == .name {
                    TextField(prompt, text: $text).sailText(.body).submitLabel(.done).frame(minHeight: line)
                } else {
                    TextField(prompt, text: $text, axis: .vertical).sailText(.body)
                }
            }
            .foregroundStyle(Color(look.text))
            .autocorrectionDisabled(typing != .prose)
            .textInputAutocapitalization(typing == .exact ? .never : .sentences)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
            if let help { Text(help).sailText(.small).foregroundStyle(Color(look.textTertiary)).fixedSize(horizontal: false, vertical: true) }
            if let refusal { TouchProblem(refusal.said, remedy: refusal.remedy) }
        }
        .padding(.horizontal, TouchCard.lead)
        .padding(.vertical, Look.Space.m)
        .opacity(isEnabled ? 1 : Look.dim)
        .frame(maxWidth: .infinity, minHeight: TouchCard.row, alignment: .leading)
    }
}

/// A quiet line of a page, under a card, lined up with the card's words: the error ink for a refusal.
public struct PageNote: View {
    let words: String
    let error: Bool
    let remedy: String?
    @Environment(\.look) private var look

    public init(words: String, error: Bool = false, remedy: String? = nil) {
        self.words = words
        self.error = error
        self.remedy = remedy
    }

    public var body: some View {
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

public extension PageNote {
    /// What was refused, over a page.
    init(_ problem: FieldProblem) {
        self.init(words: problem.said, error: true, remedy: problem.remedy)
    }
}

public extension View {
    /// A card's place on a page: inset from its edges, a card's gap above it.
    func onPage(top: Double = Look.Space.s) -> some View {
        padding(.horizontal, TouchCard.side).padding(.top, top)
    }
}

/// A page's primary: ink, the page's width, busy in place.
public struct PagePrimary: View {
    let words: String
    let busy: Bool
    let busyWords: String
    let enabled: Bool
    let id: String
    let action: () -> Void
    @Environment(\.look) private var look

    public init(words: String, busy: Bool, busyWords: String, enabled: Bool = true, id: String, action: @escaping () -> Void) {
        self.words = words
        self.busy = busy
        self.busyWords = busyWords
        self.enabled = enabled
        self.id = id
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            BusyLabel(words, busy: busy, saying: busyWords).sailText(.labelStrong).frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(kind: .primary, look: look))
        .disabled(busy || !enabled)
        .accessibilityIdentifier(id)
    }
}
