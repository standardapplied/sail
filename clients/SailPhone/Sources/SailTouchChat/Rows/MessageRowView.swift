import SailDesign
import SailTouchLook
import SwiftUI

/// One message of the conversation as its facts say it: its author's disc or agent's mark (the outlined square says agent, so no tag
/// does), their name, the time and the words under them; a message that follows one of the same author's stands nearer it, with none of that. Pure: it draws what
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
            if comment { Tag(text: "Comment") }
            if working {
                StatusGlyphView(glyph: .working, side: 14)
            } else if let time {
                Text(time)
                    .sailText(MessageRowMeasure.time)
                    .foregroundStyle(Color(look.textTertiary))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(HeadSpeech.said(name: name, agent: agent, comment: comment, time: time, working: working))
        .accessibilityHint(comment ? ThreadWords.comment : "")
        .accessibilityAddTraits(.isHeader)
    }
}

/// What VoiceOver says of a message's head, as one: its author, that it is an agent (the mark says so to the eye), that it is a
/// comment, and when it was said or that the agent is working: "Claude Code, agent, 12 min ago".
enum HeadSpeech {
    static let agent = "agent", working = "working", comment = "Comment"

    static func said(name: String, agent: Bool, comment: Bool, time: String?, working: Bool = false) -> String {
        let when = working ? Self.working : time.map(ago)
        return [name, agent ? Self.agent : nil, comment ? Self.comment : nil, when].compactMap(\.self).joined(separator: ", ")
    }

    /// A short age ("12 min", "40 s") said as one ("12 min ago"); "now" and a clock's time as they are.
    private static func ago(_ time: String) -> String {
        guard let unit = time.split(separator: " ").last, ["s", "min", "h", "d"].contains(unit) else { return time }
        return time + " ago"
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

/// An agent's folded work: one quiet line in its message's text column, "› 14 steps · 2 min", that opens its steps under it in place
/// and folds them again, indented under the line with a quiet rule down their leading edge (owner, 27 Dec). Folded, it lays out
/// nothing more than that line; open, at most ``shown`` steps, and says how many more.
struct StepsRow: View {
    /// The most steps an open fold lays out: past them it says how many it leaves out.
    static let shown = 100
    /// The rule down the open steps' leading edge: its width.
    static let rule = 1.5

    let steps: MessageFacts.Steps
    let toggle: () -> Void
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var indent = MessageRowMeasure.avatar + MessageRowMeasure.avatarGap

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: ConversationMeasure.markerGap) {
                    Image(systemName: Symbol.chevronTrailing.rawValue)
                        .sailSymbol(.xs, weight: .medium)
                        .rotationEffect(.degrees(steps.open ? 90 : 0))
                    Text(ThreadWords.folded(steps: steps.count, seconds: steps.worked))
                        .sailText(MessageRowMeasure.line)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color(look.textTertiary))
                .frame(minHeight: Look.Size.bar)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ThreadWords.folded(steps: steps.count, seconds: steps.worked))
            .accessibilityValue(steps.open ? "Open" : "Folded")
            .accessibilityHint(steps.open ? "Folds its steps" : "Shows its steps")
            .accessibilityIdentifier("steps-fold")
            if Self.laidOut(steps) > 0 {
                VStack(alignment: .leading, spacing: Look.Space.s) {
                    ForEach(0 ..< Self.laidOut(steps), id: \.self) { index in
                        StepLine(step: steps.lines[index])
                    }
                    if steps.lines.count > Self.shown {
                        Text(Self.more(steps.lines.count - Self.shown))
                            .sailText(MessageRowMeasure.line)
                            .foregroundStyle(Color(look.textTertiary))
                    }
                }
                .padding(.vertical, Look.Space.xs)
                .padding(.leading, ConversationMeasure.fold.indent + ConversationMeasure.markerGap)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color(look.separator)).frame(width: Self.rule).accessibilityHidden(true)
                }
                .padding(.bottom, Look.Space.s)
                .transition(.opacity)
            }
        }
        .padding(.leading, indent)
        .animation(reduceMotion ? .easeInOut(duration: Look.Timing.fold) : .snappy(duration: Look.Timing.fold), value: steps.open)
        .animation(reduceMotion ? nil : .snappy(duration: Look.Timing.fold), value: steps.lines.count)
    }

    /// How many steps a fold lays out: none folded, at most ``shown`` open.
    static func laidOut(_ steps: MessageFacts.Steps) -> Int {
        steps.open ? min(steps.lines.count, shown) : 0
    }

    /// The steps an open fold leaves out: "and 40 more".
    static func more(_ count: Int) -> String {
        "and \(count) more"
    }
}

/// One step of an open fold on one line: its words first, then what it acted on, cut at its tail to the room left, and its meta
/// ("Failed"), which is never cut.
private struct StepLine: View {
    let step: MessageFacts.Step
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
            Text(step.words)
                .sailText(MessageRowMeasure.line)
                .foregroundStyle(step.failed ? Color(look.error) : Color(look.textSecondary))
                .lineLimit(1)
                .layoutPriority(2)
            if !step.target.isEmpty {
                Text(step.target)
                    .sailMono(.key)
                    .foregroundStyle(Color(look.textTertiary))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if !step.meta.isEmpty {
                Text(step.meta)
                    .sailText(MessageRowMeasure.line)
                    .foregroundStyle(Color(look.textTertiary))
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(3)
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

/// Where the person's unread messages begin, as the Mac draws it: a hairline in `line` across to the word New at the trailing end,
/// in the mono eyebrow in `ink-2`. Quiet ink, never flare (owner, 24 Dec: flare is left to what needs you). It is told from a day's
/// separator by its shape and its type: one hairline running to a word at the end, in mono, where a day's name is centred between
/// two hairlines in the sans in `ink-3`.
public struct NewDivider: View {
    @Environment(\.look) private var look

    public init() {}

    public var body: some View {
        HStack(spacing: MessageRowMeasure.newGap) {
            Rectangle().fill(Color(look.separator)).frame(height: Look.hairline)
            Text(ThreadWords.new)
                .sailMono(.eyebrow)
                .foregroundStyle(Color(look.textSecondary))
        }
        .accessibilityElement(children: .combine)
    }
}

/// A day's name between its messages: "Today", "Yesterday", a date, or a wake joined with it; centred between two hairlines on one
/// line always, the hairlines giving way to the words and the words cut at their tail where they still do not fit.
public struct DateSeparator: View {
    private let words: String
    @Environment(\.look) private var look

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        HStack(spacing: Look.Space.m) {
            Rectangle().fill(Color(look.separator)).frame(minWidth: Look.Space.l, maxWidth: .infinity).frame(height: Look.hairline)
            Text(words)
                .sailText(.small.weighted(.medium))
                .foregroundStyle(Color(look.textTertiary))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            Rectangle().fill(Color(look.separator)).frame(minWidth: Look.Space.l, maxWidth: .infinity).frame(height: Look.hairline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
