import SailAPI
import SailDesign
import SailPhoneSession
import SailTouchChat
import SailTouchLook
import SwiftUI
import UIKit

/// The words of New channel.
enum NewChannelWords {
    static let head = ChannelWords.newChannel
    static let placeholder = "name"
    static let label = "Channel name"
    static let create = "Create channel"
    static let creating = ChannelWords.creating
    static let keepHint = "Puts this name in the field"
}

/// What New channel opens with, where the one who composes the app asks for it: a name typed, and Create pressed as it shows.
public struct NewChannelLaunch: Equatable, Sendable {
    public var typed: String
    public var creates: Bool

    public init(typed: String = "", creates: Bool = false) {
        self.typed = typed
        self.creates = creates
    }
}

/// New channel, up over Home from the plus on its Channels section: under the grabber its head, one field for the name after the
/// channel's sign, focused as it shows; under it, only where the name breaks the wire's rule, what it breaks and the name that would
/// keep it, which a press puts in the field; then Create channel, the primary across the width, busy in place while the create is on
/// its way. A refusal is said under the field in the server's words, the name kept; while the server cannot be asked, the
/// connection's word, and nothing is sent. Return creates. The sheet is as tall as what it holds, over the keyboard, and eases as a
/// line comes or goes. Once the server made the channel the sheet goes and `made` opens it. What it does is ``NewChannelModel``'s.
struct NewChannelSheet: View {
    let session: PhoneSession
    let made: (String) -> Void
    @State private var model: NewChannelModel
    /// Create is pressed as it shows, once: the launch asked for it.
    @State private var creates: Bool
    @FocusState private var focused: Bool
    private let first: Double
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss

    init(session: PhoneSession, launch: NewChannelLaunch = NewChannelLaunch(), made: @escaping (String) -> Void) {
        self.session = session
        self.made = made
        _model = State(initialValue: NewChannelModel(store: session.store, name: launch.typed))
        _creates = State(initialValue: launch.creates)
        first = RenameMeasure.estimate(traits: UITraitCollection.current)
    }

    var body: some View {
        Watching(session, [.me, .connection]) { _ in
            let facts = model.facts
            VStack(alignment: .leading, spacing: RenameMeasure.gap) {
                SheetSectionHead(NewChannelWords.head)
                field(editable: facts.editable)
                under(facts)
                createButton(facts)
            }
            .easesSteps(on: [facts.error, facts.remedy, facts.help])
            .padding(.horizontal, RenameMeasure.side)
            .padding(.top, RenameMeasure.underGrabber)
            .padding(.bottom, RenameMeasure.bottom)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fittedSheet(first: first)
            .onChange(of: model.made) { _, id in
                guard let id else { return }
                dismiss()
                made(id)
            }
            .onChange(of: facts.stage) { _, stage in
                if case .refused = stage { focused = true }
            }
        }
        .background(Color(look.surface))
        .onAppear {
            focused = true
            if creates {
                creates = false
                model.create()
            }
        }
        .onDisappear { model.end() }
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(look.surface))
        .accessibilityIdentifier("new-channel-sheet")
    }

    /// The name after the channel's sign, in a field's box a finger's height.
    private func field(editable: Bool) -> some View {
        HStack(spacing: Look.Space.xs) {
            Text(ChannelRow.sign)
                .sailText(.body)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            TextField(NewChannelWords.placeholder, text: $model.name)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.go)
                .focused($focused)
                .onSubmit(model.create)
                .disabled(!editable)
                .accessibilityLabel(NewChannelWords.label)
                .accessibilityIdentifier("new-channel-name")
        }
        .padding(.horizontal, RenameMeasure.fieldPadding)
        .frame(minHeight: RenameMeasure.field)
        .background(Color(look.field), in: RoundedRectangle(cornerRadius: Look.Corner.control))
        .overlay(RoundedRectangle(cornerRadius: Look.Corner.control).strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline))
        .opacity(editable ? 1 : Look.dim)
    }

    /// What stands under the field, where anything does: what the name breaks and, after it, the name that keeps it, the line a
    /// press that puts that name in the field; the server's refusal or that its answer never came, and what Create then does; or why
    /// nothing can be created now.
    @ViewBuilder
    private func under(_ facts: NewChannelFacts) -> some View {
        if let error = facts.error {
            if let kept = model.kept, let remedy = facts.remedy {
                Button { model.name = kept } label: { said(error, then: remedy) }
                    .buttonStyle(.plain)
                    .accessibilityHint(NewChannelWords.keepHint)
                    .accessibilityIdentifier("new-channel-kept")
            } else {
                said(error, then: facts.remedy)
            }
        } else if let help = facts.help {
            Text(help).sailText(.small).foregroundStyle(Color(look.textSecondary)).transition(.opacity)
        }
    }

    /// `error` in the error ink, then `remedy` in the ink, strong: one paragraph under the field.
    private func said(_ error: String, then remedy: String?) -> some View {
        let wrong = Text(error).foregroundStyle(Color(look.error))
        let next = Text(remedy ?? "").fontWeight(.semibold).foregroundStyle(Color(look.text))
        return Text("\(wrong) \(next)")
            .sailText(.small)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .transition(.opacity)
            .accessibilityIdentifier("new-channel-error")
    }

    private func createButton(_ facts: NewChannelFacts) -> some View {
        Button(action: model.create) {
            BusyLabel(NewChannelWords.create, busy: facts.stage == .creating, saying: NewChannelWords.creating)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(kind: .primary, look: look))
        .disabled(!facts.creates)
        .accessibilityIdentifier("new-channel-create")
    }
}
