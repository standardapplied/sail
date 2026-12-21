import SailDesign
import SailTouchLook
import SwiftUI

/// One message of the conversation as its facts say it: its author's disc or agent's mark, their name, an Agent tag, the time and
/// the words under them; a message that follows one of the same author's stands nearer it, with none of that. Pure: it draws what
/// it is given.
public struct MessageRowView: View, Equatable {
    private let facts: MessageFacts
    private let comment: Bool
    private let names: [String: String]
    private let tryAgain: () -> Void
    private let toggleSteps: () -> Void

    public init(
        _ facts: MessageFacts, comment: Bool = false, names: [String: String] = [:], tryAgain: @escaping () -> Void = {},
        toggleSteps: @escaping () -> Void = {}
    ) {
        self.facts = facts
        self.comment = comment
        self.names = names
        self.tryAgain = tryAgain
        self.toggleSteps = toggleSteps
    }

    nonisolated public static func == (first: Self, second: Self) -> Bool {
        first.facts == second.facts && first.comment == second.comment && first.names == second.names
    }

    public var body: some View {
        switch facts {
        case let .said(author, time, text, grouped):
            Said(name: author.name, agent: author.agent, time: time, grouped: grouped, comment: comment) {
                MessageText(text, names: names)
            }
        case let .mine(name, time, text, sending, grouped):
            Said(name: name, agent: false, time: time, grouped: grouped, comment: comment) {
                VStack(alignment: .leading, spacing: MessageRowMeasure.failedGap) {
                    MessageText(text, names: names)
                    if let why = sending.why { Refusal(why: why, tryAgain: tryAgain) }
                }
            }
            .opacity(sending.dimmed ? 1 - Look.dim / 2 : 1)
        case let .speaking(name, text, grouped):
            Said(name: name, agent: true, time: nil, grouped: grouped, comment: false, working: true) {
                StreamingMessageText(text, names: names)
            }
        case let .steps(steps): StepsRow(steps: steps, toggle: toggleSteps)
        case let .line(words): SystemLine(words)
        case .new: NewDivider()
        }
    }
}

/// The row of a message said: the column of its author's mark and, beside it, its head and its words.
private struct Said<Words: View>: View {
    let name: String
    let agent: Bool
    let time: String?
    let grouped: Bool
    let comment: Bool
    var working = false
    @ViewBuilder let words: Words
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var column = MessageRowMeasure.avatar

    var body: some View {
        HStack(alignment: .top, spacing: MessageRowMeasure.avatarGap) {
            Group {
                if grouped {
                    Color.clear
                } else if agent {
                    AgentMark(name: name)
                } else {
                    PersonDisc(name: name)
                }
            }
            .frame(width: column, height: grouped ? 0 : column)
            VStack(alignment: .leading, spacing: MessageRowMeasure.under) {
                if !grouped { head }
                words
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    private var head: some View {
        HStack(alignment: .firstTextBaseline, spacing: MessageRowMeasure.timeGap) {
            Text(name)
                .sailText(MessageRowMeasure.author)
                .foregroundStyle(Color(look.text))
                .lineLimit(1)
            if agent { Tag(text: "Agent") }
            if comment { Tag(text: "Comment").accessibilityHint(ThreadWords.comment) }
            if working {
                StatusGlyphView(glyph: .working, side: 14)
            } else if let time {
                Text(time)
                    .sailText(MessageRowMeasure.time)
                    .foregroundStyle(Color(look.textTertiary))
            }
        }
    }
}

/// Why the person's own message was not taken, and the button that asks again.
private struct Refusal: View {
    let why: String
    let tryAgain: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: MessageRowMeasure.againGap) {
            Text(why)
                .sailText(MessageRowMeasure.line)
                .foregroundStyle(Color(look.error))
            Button(ThreadWords.askAgain, action: tryAgain)
                .sailText(MessageRowMeasure.line.weighted(.semibold))
                .foregroundStyle(Color(look.text))
                .frame(minHeight: Look.Size.bar)
                .accessibilityIdentifier("ask-again")
        }
    }
}

/// An agent's folded work: one line that opens its steps under it.
private struct StepsRow: View {
    let steps: MessageFacts.Steps
    let toggle: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var indent = MessageRowMeasure.avatar + MessageRowMeasure.avatarGap

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: ConversationMeasure.fold.indent - ConversationMeasure.fold.chevron) {
                    Image(systemName: Symbol.chevronTrailing.rawValue)
                        .font(TouchFont.symbol(points: ConversationMeasure.fold.chevron, weight: .semibold))
                        .rotationEffect(.degrees(steps.open ? 90 : 0))
                        .frame(width: ConversationMeasure.fold.chevron)
                    Text(steps.said)
                        .sailText(MessageRowMeasure.line)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color(look.textTertiary))
                .frame(minHeight: Look.Size.bar)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(steps.open ? "Open" : "Folded")
            if steps.open {
                VStack(alignment: .leading, spacing: Look.Space.s) {
                    ForEach(steps.lines.indices, id: \.self) { index in
                        StepLine(step: steps.lines[index])
                    }
                }
                .padding(.leading, ConversationMeasure.fold.indent)
                .padding(.bottom, Look.Space.s)
            }
        }
        .padding(.leading, indent - ConversationMeasure.fold.indent)
        .animation(.snappy(duration: Look.Timing.fold), value: steps.open)
    }
}

private struct StepLine: View {
    let step: MessageFacts.Step
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
            Text(step.words)
                .sailText(MessageRowMeasure.line)
                .foregroundStyle(step.failed ? Color(look.error) : Color(look.textSecondary))
            if !step.target.isEmpty {
                Text(step.target)
                    .sailMono(.key)
                    .foregroundStyle(Color(look.textTertiary))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if !step.meta.isEmpty {
                Text(step.meta)
                    .sailText(MessageRowMeasure.line)
                    .foregroundStyle(Color(look.textTertiary))
            }
        }
    }
}

/// A quiet line in words: "Woke on schedule, weekdays 08:30", "Ada allowed it".
public struct SystemLine: View {
    private let words: String
    @Environment(\.look) private var look

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        Text(words)
            .sailText(MessageRowMeasure.line)
            .foregroundStyle(Color(look.textTertiary))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Where the person's unread messages begin: a hairline with the word New in the accent, the one place a line says so.
public struct NewDivider: View {
    @Environment(\.look) private var look

    public init() {}

    public var body: some View {
        HStack(spacing: MessageRowMeasure.newGap) {
            Rectangle().fill(Color(look.accent).opacity(Look.dim)).frame(height: Look.hairline)
            Text(ThreadWords.new)
                .sailMono(.eyebrow)
                .foregroundStyle(Color(look.accent))
            Rectangle().fill(Color(look.accent).opacity(Look.dim)).frame(height: Look.hairline)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A day's name between its messages: "Today", "Yesterday", a date; centred between two hairlines.
public struct DateSeparator: View {
    private let words: String
    @Environment(\.look) private var look

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        HStack(spacing: Look.Space.m) {
            Rectangle().fill(Color(look.separator)).frame(height: Look.hairline)
            Text(words)
                .sailText(.small.weighted(.medium))
                .foregroundStyle(Color(look.textTertiary))
            Rectangle().fill(Color(look.separator)).frame(height: Look.hairline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
