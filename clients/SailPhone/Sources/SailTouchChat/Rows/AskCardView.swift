import SailAPI
import SailChat
import SailDesign
import SailTouchLook
import SwiftUI

/// An agent's ask of the person, in its message's text column: a mark of what it asks and its question in the strong line; then what
/// it asks, the threads a plan would start, the whole words a post would send, or the ask's own words or questions; then its answers
/// side by side, the one to do in the primary's fill and the rest after it, anything more in a menu. Answered or withdrawn, it is one
/// quiet line. It holds only the choices made so far; the answer leaves by closure, and Edit first asks its screen for the sheet
/// (`editFirst`, given the question and the post's words), which a lazy list's row could not keep up.
public struct AskCardView: View {
    private let facts: AskFacts
    private let answer: (ChatAnswer) -> Void
    private let editFirst: (_ question: String, _ draft: String) -> Void
    @State private var draft = QuestionDraft()
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var indent = MessageRowMeasure.avatar + MessageRowMeasure.avatarGap

    public init(_ facts: AskFacts, answer: @escaping (ChatAnswer) -> Void = { _ in }, editFirst: @escaping (_ question: String, _ draft: String) -> Void = { _, _ in }) {
        self.facts = facts
        self.answer = answer
        self.editFirst = editFirst
    }

    public var body: some View {
        Group {
            if facts.state.open {
                card
            } else {
                Text(AskCardContent.closed(facts))
                    .sailText(AskCardMeasure.said)
                    .foregroundStyle(Color(look.textTertiary))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("ask-closed")
            }
        }
        .padding(.leading, indent)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: AskCardLook.headGap) {
                StatusGlyphView(glyph: AskCardContent.glyph(facts), side: StatusGlyph.side)
                Text(AskCardContent.title(facts))
                    .sailText(AskCardMeasure.question)
                    .foregroundStyle(Color(look.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.bottom, AskCardLook.headBelow)
            content
            if let refused = facts.refused {
                Text(refused)
                    .sailText(AskCardMeasure.said)
                    .foregroundStyle(Color(look.error))
                    .padding(.top, Look.Space.s)
            }
            let actions = AskActions.of(facts)
            if !actions.isEmpty {
                if listed { hairline }
                actionRow(actions)
                    .padding(.top, Look.Space.m)
            }
        }
        .padding(.horizontal, AskCardLook.side)
        .padding(.top, Look.Space.m)
        .padding(.bottom, AskCardLook.side)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Look.Corner.chatBox).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask-card")
    }

    /// The words a post would send, which Edit first opens; none for any other ask.
    private var post: String? {
        if case let .post(text)? = facts.approval?.asks { text } else { nil }
    }

    /// Whether what it asks is a list of rows, which the answers stand under a hairline from.
    private var listed: Bool {
        if case .plan? = facts.approval?.asks { true } else { false }
    }

    private var hairline: some View {
        Rectangle().fill(Color(look.separator)).frame(height: Look.hairline)
    }

    @ViewBuilder
    private var content: some View {
        switch facts.approval?.asks {
        case let .plan(planned)?:
            ForEach(planned.indices, id: \.self) { index in
                hairline
                PlannedRow(planned: planned[index])
            }
        case let .post(text)?:
            well(text)
        case nil:
            switch facts.body {
            case let .words(words):
                well(words)
            case let .questions(questions):
                VStack(alignment: .leading, spacing: AskCardMeasure.questionGap) {
                    ForEach(questions.indices, id: \.self) { index in
                        QuestionView(asked: questions[index], index: index, draft: $draft, enabled: enabled)
                    }
                }
            }
        }
    }

    private func well(_ words: String) -> some View {
        Text(words)
            .sailText(MessageRowMeasure.words)
            .foregroundStyle(Color(look.text))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AskCardMeasure.padding)
            .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.panel))
            .textSelection(.enabled)
    }

    private var enabled: Bool {
        facts.answerable && facts.state == .open
    }

    private var questions: [ChatItem.Asked] {
        if case let .questions(questions) = facts.body { questions } else { [] }
    }

    /// The answers side by side, of one width each, where they fit on one line; else the one to do on a line of its own over the rest.
    private func actionRow(_ actions: AskActions) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AskCardMeasure.buttonGap) { answers(actions.main[...], more: actions.more) }
            VStack(spacing: AskCardMeasure.buttonGap) {
                answers(actions.main.prefix(1), more: nil)
                HStack(spacing: AskCardMeasure.buttonGap) { answers(actions.main.dropFirst(), more: actions.more) }
            }
        }
    }

    /// The answers `main` side by side, then the menu of `more` and Edit first where it has either; none where `more` is nil.
    @ViewBuilder
    private func answers(_ main: ArraySlice<AskActions.Action>, more: [AskActions.Action]?) -> some View {
        ForEach(main, id: \.decision) { action in
            button(action)
        }
        if let more, !more.isEmpty || post != nil {
            Menu {
                if let post { Button(ApprovalWords.editFirst) { editFirst(AskCardContent.title(facts), post) }.disabled(!enabled) }
                ForEach(more, id: \.decision) { action in
                    Button(action.title) { send(action.decision) }
                        .disabled(!enabled)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .sailSymbol(.l, weight: .semibold)
                    .foregroundStyle(Color(look.text))
                    .frame(width: Look.Size.bar, height: Look.Size.bar)
                    .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
                    .contentShape(Rectangle())
            }
            .disabled(!enabled)
            .tip("More answers")
            .accessibilityIdentifier("ask-more")
        }
    }

    private func button(_ action: AskActions.Action) -> some View {
        let sending: Bool = if case let .sending(decision) = facts.state { decision == action.decision } else { false }
        let ready = enabled && (action.decision != .answer || draft.answer(questions) != nil)
        return Button {
            send(action.decision)
        } label: {
            HStack(spacing: Look.Space.s) {
                if sending { ProgressView().controlSize(.small).tint(Color(action.primary ? Tint(look.onInverse) : look.text)) }
                Text(action.title).lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(kind: action.primary ? .inkPrimary : .quiet, look: look, outlined: !action.primary))
        .disabled(!ready && !sending)
        .accessibilityIdentifier("ask-" + action.title.lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    private func send(_ decision: ChatDecision) {
        guard let given = given(decision) else { return }
        answer(given)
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

/// The card's own measures (the Agent-thread board): its words 14 in from its sides and 14 over its foot, the mark a group's gap
/// before the question, which stands 10 over what is asked; a planned thread's row 44 tall, its open ring 18 and its agent's mark 22.
enum AskCardLook {
    static let side = 14.0, headGap = Look.Space.s, headBelow = 10.0
    static let row = Look.Size.bar, ring = 18.0, mark = 22.0, rowGap = 10.0
}

/// What a card says, apart from how it is drawn: its question, its mark, and its one quiet line once closed.
enum AskCardContent {
    /// The question: the approval's own ("Start 3 sub-threads?"), else who asks for whom and what for.
    static func title(_ facts: AskFacts) -> String {
        facts.approval?.question ?? facts.about
    }

    /// The mark before it: a question's, or leave asked for.
    static func glyph(_ facts: AskFacts) -> StatusGlyph {
        if facts.approval == nil, case .questions = facts.body { .question } else { .approval }
    }

    /// The one quiet line an answered or withdrawn ask is: its question, then what became of it ("Start 3 sub-threads? Ada allowed
    /// it."); nothing while it is open.
    static func closed(_ facts: AskFacts) -> String {
        let said: String
        switch facts.state {
        case let .answered(sentence), let .withdrawn(sentence): said = sentence
        case .open, .sending: return ""
        }
        let title = title(facts)
        return title.hasSuffix("?") ? title + " " + said : title + " · " + said
    }
}

/// The answers a card offers, side by side and in its menu: none but to whom it asks. A company agent's ask for leave answers in
/// its own words (Start and Not now; Approve and send and Deny, with Edit first in the menu, the card's own, and Always allow in
/// # channel where both the approval and the ask's options offer it); any other ask, its own buttons, the primary and the refusal side
/// by side and the rest in the menu.
struct AskActions: Equatable {
    struct Action: Equatable {
        let title: String
        let decision: ChatDecision
        let primary: Bool
    }

    let main: [Action]
    let more: [Action]

    var isEmpty: Bool {
        main.isEmpty && more.isEmpty
    }

    static func of(_ facts: AskFacts) -> AskActions {
        guard !facts.buttons.isEmpty else { return AskActions(main: [], more: []) }
        if let approval = facts.approval {
            let always = approval.alwaysAllow.flatMap { title in
                facts.buttons.contains { $0.decision == .allowAlways } ? Action(title: title, decision: .allowAlways, primary: false) : nil
            }
            return AskActions(
                main: [Action(title: approval.allow, decision: .allow, primary: true), Action(title: approval.deny, decision: .deny, primary: false)],
                more: always.map { [$0] } ?? []
            )
        }
        let lead = facts.buttons.first { $0.kind == .inkPrimary } ?? facts.buttons[0]
        let refuse = facts.buttons.first { $0.decision == .deny && $0 != lead }
        let main = [lead] + (refuse.map { [$0] } ?? [])
        let rest = facts.buttons.filter { !main.contains($0) }
        return AskActions(
            main: main.map { Action(title: $0.title, decision: $0.decision, primary: $0 == lead) },
            more: rest.map { Action(title: $0.title, decision: $0.decision, primary: false) }
        )
    }
}

/// A thread a plan would start: its open ring, its title with its channel under it where it is another one (the row grows, the
/// title keeps its width), and its agent's mark.
private struct PlannedRow: View {
    let planned: ApprovalFacts.Planned
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: AskCardLook.rowGap) {
            StatusGlyphView(glyph: .ready, side: AskCardLook.ring)
            VStack(alignment: .leading, spacing: 0) {
                Text(planned.title)
                    .sailText(.body.weighted(.medium))
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let channel = planned.channel {
                    Text(ApprovalWords.channel(channel))
                        .sailText(MessageRowMeasure.line)
                        .foregroundStyle(Color(look.textTertiary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, planned.channel == nil ? 0 : Look.Space.xs)
            if let agent = planned.agent { AgentMark(mark: agent, side: AskCardLook.mark) }
        }
        .frame(minHeight: AskCardLook.row)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([planned.title, planned.channel.map(ApprovalWords.channel), planned.agent?.said].compactMap(\.self).joined(separator: ", "))
    }
}

/// A card's button: 44 tall, its fill by how much it weighs; an outlined one has no fill at rest, a hairline edge and ink words. The
/// Inbox's rows answer with the same buttons. A card's lead is the ink primary, turned over to ink and pressed in `inverse-pressed`,
/// never flare (owner, 23 Dec): cards and rows stack, and a pane holds one flare fill. Each kind means here what it means on the
/// Mac, so the primary is flare and pressed in `accent-pressed`, which no card passes.
public struct CardButtonStyle: ButtonStyle {
    let kind: ButtonKind
    let look: Look
    var outlined = false
    @Environment(\.isEnabled) private var isEnabled

    public init(kind: ButtonKind, look: Look, outlined: Bool = false) {
        self.kind = kind
        self.look = look
        self.outlined = outlined
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fill = fill(pressed: configuration.isPressed)
        configuration.label
            .sailText(.label)
            .foregroundStyle(Color(ink))
            .padding(.horizontal, Look.Space.m)
            .frame(minHeight: Look.Size.bar)
            .background(fill.map { Color($0) } ?? .clear, in: RoundedRectangle(cornerRadius: Look.Corner.box))
            .overlay {
                if edged { RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separatorStrong), lineWidth: Look.hairline) }
            }
            .opacity(isEnabled ? 1 : Look.dim)
            .contentShape(RoundedRectangle(cornerRadius: Look.Corner.box))
    }

    private var edged: Bool {
        outlined || kind == .secondary || kind == .destructive
    }

    private var ink: Tint {
        if outlined { return look.text }
        return switch kind {
        case .inkPrimary: Tint(look.onInverse)
        case .primary: Tint(look.onAccent)
        case .destructivePrimary: Tint(look.onError)
        case .destructive: Tint(look.error)
        case .secondary, .quiet: look.text
        }
    }

    private func fill(pressed: Bool) -> Tint? {
        if outlined { return pressed ? look.fillPressed : nil }
        return switch kind {
        case .inkPrimary: pressed ? look.inversePressed : Tint(look.inverse)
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
                    .sailSymbol(.xxl)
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
