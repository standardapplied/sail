import SailAPI
import SailDesign
import SailPanels
import SailTouchChat
import SailTouchLook
import SwiftUI

/// One item of the Inbox: its state glyph where it has one, and where it needs the person "Needs you" in flare at the head of its
/// line (words, never a dot or a glyph), its title in bold while its thread holds
/// something unread, its time, one line under it; a row that settles what its item asks (the Inbox board) says the question, who
/// asks and where, what is asked in up to three lines, and its actions inline, the primary in ink, the rest under its ⋯. Any other
/// row offers the buttons its kind can be settled with; under a write that failed, what became of it.
struct InboxRow: View {
    let row: InboxRowLook
    let selected: Bool
    let act: (InboxAct) -> Void
    let answer: (InboxAnswer) -> Void
    let settle: (InboxAskAction.Does) -> Void
    let resolve: (InboxRowLook.Note) -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var glyph = TouchIcon.inboxGlyph

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.m) {
            mark
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                    Text(row.ask?.question ?? row.title)
                        .sailText(row.unread ? .labelStrong : .label)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(typeSize.isAccessibilitySize ? 4 : 1)
                    Spacer(minLength: Look.Space.s)
                    Text(row.time)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .fixedSize()
                }
                line
                    .sailText(.small)
                    .lineLimit(typeSize.isAccessibilitySize ? 6 : 1)
                if let ask = row.ask {
                    Text(ask.words)
                        .sailText(.body)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(typeSize.isAccessibilitySize ? 8 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                    AskActs(ask: ask, settle: settle)
                        .claimsTouch()
                        .padding(.top, Look.Space.s)
                } else if row.holdsButtons {
                    InlineActs(row: row, act: act, answer: answer)
                        .claimsTouch()
                        .padding(.top, Look.Space.s)
                }
                if let note = row.note {
                    Note(note: note, id: row.id) { resolve(note) }
                        .claimsTouch()
                }
            }
        }
        .padding(.top, Look.Space.m)
        .padding(.bottom, row.ask == nil ? Look.Space.m : Look.Space.l)
        .padding(.horizontal, Look.Space.l)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(selected ? Color(look.fillChosen) : .clear)
        .opacity(row.pending && !row.holdsButtons ? Look.dim : 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.voice)
    }

    /// Its line under the title: led by "Needs you" where it needs the person.
    private var line: Text {
        let words = row.ask?.byline ?? row.detail
        return row.asks ? NeedsYouWords.leading(look, then: words) : Text(words).foregroundStyle(Color(look.textSecondary))
    }

    /// Its state glyph where it has one and does not need the person (whose line says so in words); the slot kept, empty, else.
    private var mark: some View {
        let shown: StatusGlyph? = row.asks ? nil : row.status?.glyph
        return StatusMark(glyph: shown ?? .ready, strong: Color(look.accent), side: glyph)
            .opacity(shown == nil ? 0 : 1)
    }
}

/// The actions of a row that settles what its item asks: the primary in ink and the next outlined, side by side, the rest under a
/// ⋯ at the trailing end; the primary on a line of its own where they do not fit. Each is off while one is on its way, and the one on
/// its way is busy in place, the ⋯ where it is one of those it holds (``AnswerButton``, the thread's card's own).
private struct AskActs: View {
    let ask: InboxRowLook.Ask
    let settle: (InboxAskAction.Does) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Look.Space.s) {
                ForEach(ask.main) { button($0) }
                Spacer(minLength: 0)
                more
            }
            VStack(alignment: .leading, spacing: Look.Space.s) {
                ForEach(ask.main) { button($0) }
                more
            }
        }
    }

    private func button(_ action: InboxAskAction) -> some View {
        AnswerButton(action.title, busy: AnswerWords.busy(action.does, asks: ask.asks), primary: action.primary, sending: ask.sending == action) { settle(action.does) }
            .disabled(!ask.open)
            .accessibilityIdentifier("inbox.ask." + action.title.lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    @ViewBuilder private var more: some View {
        if !ask.more.isEmpty {
            Menu {
                ForEach(ask.more) { action in Button(action.title) { settle(action.does) } }
            } label: {
                MoreAnswersLabel(busy: ask.more.contains { $0 == ask.sending }, edged: false)
            }
            .disabled(!ask.open)
            .tip(InboxWords.more)
            .accessibilityIdentifier("inbox.ask.more")
        }
    }
}

/// The buttons under a row that can be settled there: the answers of its ask, the one to give in ink as its card in the thread has
/// it, then each firm act, outlined, and Snooze with its ways in a menu. While a write of it is on its way they stand where they
/// are, off, and the one on its way is busy in place; refused, they are on again.
private struct InlineActs: View {
    let row: InboxRowLook
    let act: (InboxAct) -> Void
    let answer: (InboxAnswer) -> Void
    @Environment(\.look) private var look

    var body: some View {
        Wrapping(spacing: Look.Space.s) {
            ForEach(row.shownAnswers) { one in
                AnswerButton(one.title, busy: CardButton.busy(one.decision), primary: one.decision == .allow, sending: row.sends(one)) { answer(one) }
                    .accessibilityIdentifier("inbox.answer.\(one.id)")
            }
            ForEach(row.inline, id: \.id) { one in
                AnswerButton(one.title, busy: AnswerWords.busy(one), primary: false, sending: row.sends(one)) { act(one) }
                    .accessibilityIdentifier("inbox.act.\(one.id)")
            }
            if !row.inlineSnoozes.isEmpty {
                Menu {
                    ForEach(row.inlineSnoozes, id: \.id) { way in Button(way.title) { act(way) } }
                } label: {
                    BusyLabel(InboxWords.snooze, busy: row.snoozing, saying: AnswerWords.snoozing)
                        .sailText(.label)
                        .foregroundStyle(Color(look.textSecondary))
                        .tint(Color(look.textSecondary))
                        .padding(.horizontal, Look.Space.m)
                        .frame(minHeight: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("inbox.snooze")
            }
        }
        .disabled(row.pending)
    }
}

/// What became of a write of an item that failed: said under its row, with what to do about it.
private struct Note: View {
    let note: InboxRowLook.Note
    let id: String
    let resolve: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(note.words)
                .sailText(.small)
                .foregroundStyle(note == .unconfirmed ? Color(look.textSecondary) : Color(look.error))
            Button(action: resolve) {
                Text(note.resolution).sailText(.label).frame(minHeight: 36, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("inbox.note.\(id).resolve")
        }
    }
}

/// Children laid in lines from the leading edge, a line broken where the next would not fit: buttons that wrap rather than run off
/// the row.
private struct Wrapping: Layout {
    let spacing: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        lines(in: proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for (index, origin) in lines(in: bounds.width, subviews).origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func lines(in width: Double, _ subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], x = 0.0, y = 0.0, line = 0.0, widest = 0.0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                (x, y, line) = (0, y + line + spacing / 2, 0)
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, CGSize(width: widest, height: y + line))
    }
}
