import SailAPI
import SailChat
import SailDesign
import SailTouchLook
import SwiftUI

/// An agent's ask of the person: who asks and for what, the words of what is asked or its questions with their choices, and the
/// buttons that answer, the one to do in the flare accent. It holds only the choices made so far; the answer leaves by closure.
public struct AskCardView: View {
    private let facts: AskFacts
    private let answer: (ChatAnswer) -> Void
    @State private var draft = QuestionDraft()
    @Environment(\.look) private var look

    public init(_ facts: AskFacts, answer: @escaping (ChatAnswer) -> Void = { _ in }) {
        self.facts = facts
        self.answer = answer
    }

    public var body: some View {
        let paint = AskCardPaint(facts.state, look: look)
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Text(facts.about)
                .sailText(AskCardMeasure.head)
                .foregroundStyle(Color(paint.head))
                .fixedSize(horizontal: false, vertical: true)
            if facts.state.open {
                open
            } else {
                closed
            }
        }
        .padding(AskCardMeasure.padding + Look.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: AskCardMeasure.radius).stroke(Color(paint.edge), lineWidth: Look.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask-card")
    }

    @ViewBuilder
    private var open: some View {
        switch facts.body {
        case let .words(words):
            Text(words)
                .sailText(MessageRowMeasure.words)
                .foregroundStyle(Color(look.text))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AskCardMeasure.padding)
                .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.panel))
        case let .questions(questions):
            VStack(alignment: .leading, spacing: AskCardMeasure.questionGap) {
                ForEach(questions.indices, id: \.self) { index in
                    QuestionView(asked: questions[index], index: index, draft: $draft, enabled: enabled)
                }
            }
        }
        if let refused = facts.refused {
            Text(refused)
                .sailText(AskCardMeasure.said)
                .foregroundStyle(Color(look.error))
        }
        FlowLayout(spacing: AskCardMeasure.buttonGap) {
            ForEach(facts.buttons.indices, id: \.self) { index in
                button(facts.buttons[index])
            }
        }
    }

    private var closed: some View {
        Text(sentence)
            .sailText(AskCardMeasure.said)
            .foregroundStyle(Color(look.textSecondary))
    }

    private var sentence: String {
        switch facts.state {
        case let .answered(said), let .withdrawn(said): said
        case .open, .sending: ""
        }
    }

    private var enabled: Bool {
        facts.answerable && facts.state == .open
    }

    private var questions: [ChatItem.Asked] {
        if case let .questions(questions) = facts.body { questions } else { [] }
    }

    private func button(_ button: CardButton) -> some View {
        let sending: Bool = if case let .sending(decision) = facts.state { decision == button.decision } else { false }
        let ready = enabled && (button.decision != .answer || draft.answer(questions) != nil)
        return Button {
            guard let given = given(button.decision) else { return }
            answer(given)
        } label: {
            HStack(spacing: Look.Space.s) {
                if sending { ProgressView().controlSize(.small) }
                Text(button.title)
            }
        }
        .buttonStyle(CardButtonStyle(kind: button.kind, look: look))
        .disabled(!ready && !sending)
        .accessibilityIdentifier("ask-" + button.title.lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    private func given(_ decision: ChatDecision) -> ChatAnswer? {
        switch decision {
        case .allow: .allow
        case .allowAlways: .allowAlways
        case .deny: .deny(nil)
        case .answer: draft.answer(questions)
        }
    }
}

/// A card's button: 44 tall, its fill by how much it weighs.
struct CardButtonStyle: ButtonStyle {
    let kind: ButtonKind
    let look: Look
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = fill(pressed: configuration.isPressed)
        configuration.label
            .sailText(.label)
            .foregroundStyle(Color(ink))
            .padding(.horizontal, Look.Space.l)
            .frame(minHeight: Look.Size.bar)
            .background(fill.map { Color($0) } ?? .clear, in: RoundedRectangle(cornerRadius: Look.Corner.control + 1))
            .overlay {
                if edged { RoundedRectangle(cornerRadius: Look.Corner.control + 1).stroke(Color(look.separatorStrong), lineWidth: Look.hairline) }
            }
            .opacity(isEnabled ? 1 : Look.dim + 0.2)
            .contentShape(RoundedRectangle(cornerRadius: Look.Corner.control + 1))
    }

    private var edged: Bool {
        kind == .secondary || kind == .destructive
    }

    private var ink: Tint {
        switch kind {
        case .primary: Tint(look.onAccent)
        case .destructivePrimary: Tint(look.onError)
        case .destructive: Tint(look.error)
        case .secondary, .quiet: look.text
        }
    }

    private func fill(pressed: Bool) -> Tint? {
        switch kind {
        case .primary: Tint(pressed ? look.accentPressed : look.accent)
        case .destructivePrimary: Tint(pressed ? look.errorPressed : look.error)
        case .secondary: pressed ? look.fillPressed : look.fillWell
        case .quiet, .destructive: pressed ? look.fillPressed : nil
        }
    }
}

/// One question of a card: its header and words, and its choices to choose from, one or several, or the person's own words.
private struct QuestionView: View {
    let asked: ChatItem.Asked
    let index: Int
    @Binding var draft: QuestionDraft
    let enabled: Bool
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: AskCardMeasure.choicesGap) {
            if let header = asked.header {
                Text(header)
                    .sailText(AskCardMeasure.header)
                    .foregroundStyle(Color(look.textSecondary))
            }
            if let question = asked.question {
                Text(question)
                    .sailText(AskCardMeasure.question)
                    .foregroundStyle(Color(look.text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(asked.choices.indices, id: \.self) { choice in
                let label = asked.choices[choice].label
                if let label { choiceRow(label, about: asked.choices[choice].about, chosen: draft.chose(label, in: index)) { draft.choose(label, in: index, multiple: asked.multiSelect) } }
            }
            choiceRow("Other", about: nil, chosen: draft.chose(nil, in: index)) { draft.choose(nil, in: index, multiple: asked.multiSelect) }
            if draft.chose(nil, in: index) {
                TextField("Your own words", text: Binding(get: { draft.words(in: index) }, set: { draft.write($0, in: index, multiple: asked.multiSelect) }), axis: .vertical)
                    .sailText(.body)
                    .padding(Look.Space.m)
                    .background(Color(look.field), in: RoundedRectangle(cornerRadius: Look.Corner.panel))
                    .overlay(RoundedRectangle(cornerRadius: Look.Corner.panel).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
            }
        }
    }

    private func choiceRow(_ label: String, about: String?, chosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Look.Space.m) {
                Image(systemName: asked.multiSelect ? (chosen ? "checkmark.square.fill" : "square") : (chosen ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: 18))
                    .foregroundStyle(Color(chosen ? look.text : look.textTertiary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).sailText(.label).foregroundStyle(Color(look.text))
                    if let about {
                        Text(about).sailText(.small).foregroundStyle(Color(look.textSecondary))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: Look.Size.bar, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
