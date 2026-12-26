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
/// channel's sign, focused as it shows, mended as it is typed (lowercase, a space a dash); under it, only where the name breaks what
/// typing cannot mend of the wire's rule, what it breaks; then Create channel, the primary across the width, busy in place while the create is on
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
            .easesSteps(on: [facts.error, facts.help])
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
            TextField(NewChannelWords.placeholder, text: Binding(get: { model.name }, set: { model.type($0) }))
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

    /// What stands under the field, where anything does, as one quiet line in the error ink: what the name breaks of the rule that
    /// typing could not mend, the server's refusal, or that its answer never came and what Create then does; else why nothing can
    /// be created now, in the secondary ink.
    @ViewBuilder
    private func under(_ facts: NewChannelFacts) -> some View {
        if let error = facts.error {
            let words = facts.stage == .unconfirmed ? [error, facts.remedy].compactMap(\.self).joined(separator: " ") : error
            Text(words)
                .sailText(.small)
                .foregroundStyle(Color(look.error))
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
                .accessibilityIdentifier("new-channel-error")
        } else if let help = facts.help {
            Text(help).sailText(.small).foregroundStyle(Color(look.textSecondary)).transition(.opacity)
        }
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
