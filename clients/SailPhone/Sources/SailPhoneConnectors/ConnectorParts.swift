import SailDesign
import SailPanels
import SailPhoneShell
import SailTouchLook
import SwiftUI
import UIKit

/// A form page's save, at the bar's end, as the Knowledge editor's: a filled ink circle with a check, a finger's size; busy, the
/// spinner in place of the check; quiet (dimmed, and not pressable) until there is something to save.
struct SaveCheck: View {
    let busy: Bool
    let ready: Bool
    let id: String
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color(look.inverse))
                if busy {
                    ProgressView().controlSize(.small).tint(Color(look.onInverse))
                } else {
                    Image(systemName: Symbol.check.rawValue)
                        .sailSymbol(.l, weight: .semibold)
                        .foregroundStyle(Color(look.onInverse))
                }
            }
            .frame(width: Look.Size.bar, height: Look.Size.bar)
            .opacity(ready || busy ? 1 : Look.dim)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(ready && !busy)
        .tip(ConnectorWords.save)
        .accessibilityAddTraits(ready && !busy ? [] : .isStaticText)
        .accessibilityLabel(busy ? ConnectorWords.saving : ConnectorWords.save)
        .accessibilityIdentifier(id)
    }
}

/// A field of a card: its label over what is typed, a secret one's typing hidden (a key, a client secret: write-only, so one already
/// set shows only that it is, as its prompt), and the server's refusal of it under it in the error ink.
struct FormField: View {
    let label: String
    @Binding var text: String
    let prompt: String
    var secret = false
    var mono = false
    var refusal: String?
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
            if let refusal {
                Text(refusal).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
            }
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
    @Environment(\.look) private var look

    var body: some View {
        Text(words)
            .sailText(.small)
            .foregroundStyle(error ? Color(look.error) : Color(look.textTertiary))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, TouchCard.side + TouchCard.lead)
            .padding(.top, Look.Space.s)
    }
}

/// A card's place on a page: inset from its edges, a card's gap above it.
extension View {
    func onPage(top: Double = Look.Space.s) -> some View {
        padding(.horizontal, TouchCard.side).padding(.top, top)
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

/// A short list to choose one from, on a sheet as tall as it is: its title, then each choice with its words, a quiet line under it
/// where it has one, and a check on the one chosen. No rules between rows.
struct ChoiceSheet<Choice: Hashable>: View {
    struct Option: Identifiable {
        let choice: Choice
        let title: String
        var detail: String?

        var id: Choice {
            choice
        }
    }

    let title: String
    let options: [Option]
    let chosen: Choice?
    let id: String
    let pick: (Choice) -> Void
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .sailTitle(.heading)
                .foregroundStyle(Color(look.text))
                .padding(.horizontal, Look.Space.xl)
                .padding(.bottom, Look.Space.m)
                .accessibilityAddTraits(.isHeader)
            ForEach(options) { option in
                Button {
                    dismiss()
                    pick(option.choice)
                } label: {
                    HStack(spacing: Look.Space.m) {
                        VStack(alignment: .leading, spacing: TouchCard.between) {
                            Text(option.title).sailText(.body).foregroundStyle(Color(look.text))
                            if let detail = option.detail {
                                Text(detail).sailText(.small).foregroundStyle(Color(look.textTertiary)).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                        if option.choice == chosen {
                            Image(systemName: Symbol.check.rawValue).sailSymbol(.m, weight: .semibold).foregroundStyle(Color(look.text))
                        }
                    }
                    .padding(.horizontal, Look.Space.l)
                    .padding(.vertical, Look.Space.s)
                    .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                    .background(option.choice == chosen ? Color(look.fillWell) : .clear, in: RoundedRectangle(cornerRadius: Look.Corner.box))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, Look.Space.s)
                .accessibilityAddTraits(option.choice == chosen ? .isSelected : [])
                .accessibilityIdentifier(id + "-" + option.title)
            }
        }
        .padding(.top, Look.Space.xxl)
        .padding(.bottom, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .fittedSheet(first: Look.Size.bar * Double(options.count + 2))
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier(id)
    }
}

/// What the shell asks a form page before anything takes it off its path while it holds what was typed (``UnsavedWork``).
@MainActor
final class FormWatcher: UnsavedWork {
    var page = PhoneDestination.home
    var holds: @MainActor () -> Bool = { false }
    var ask: @MainActor (_ leave: @escaping @MainActor () -> Void) -> Void = { _ in }
    var leave: (@MainActor () -> Void)?

    var holdsUnsaved: Bool {
        holds()
    }

    func askToLeave(_ leave: @escaping @MainActor () -> Void) {
        ask(leave)
    }
}

/// A credential copied for the person to paste: on this phone alone (never Universal Clipboard, as the guided sign-in copies its code),
/// gone from the pasteboard after ten minutes, and marked concealed and transient (the nspasteboard.org types) so clipboard managers
/// neither show nor keep it.
enum CredentialCopy {
    static let lasts: TimeInterval = 600

    @MainActor
    static func copy(_ words: String, now: Date = Date()) {
        UIPasteboard.general.setItems([item(words)], options: options(now: now))
    }

    static func item(_ words: String) -> [String: Any] {
        [UIPasteboard.typeAutomatic: words, "org.nspasteboard.ConcealedType": Data(), "org.nspasteboard.TransientType": Data()]
    }

    static func options(now: Date) -> [UIPasteboard.OptionsKey: Any] {
        [.localOnly: true, .expirationDate: now.addingTimeInterval(lasts)]
    }
}
