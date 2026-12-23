import SailAPI
import SailDesign
import SailPanels
import SailTouchChat
import SailTouchLook
import SwiftUI

/// One item of the Inbox: a flare dot where it needs the person (else its state glyph), its title in bold while its thread holds
/// something unread, its time, one line under it; a row that settles what its item asks (the Inbox board) says the question, who
/// asks and where, what is asked in up to three lines, and its actions inline, the primary in flare, the rest under its ⋯. Any other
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
                Text(row.ask?.byline ?? row.detail)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .lineLimit(typeSize.isAccessibilitySize ? 6 : 1)
                if let ask = row.ask {
                    Text(ask.words)
                        .sailText(.body)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(typeSize.isAccessibilitySize ? 8 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                    AskActs(ask: ask, settle: settle)
                        .padding(.top, Look.Space.s)
                } else if !row.inline.isEmpty || !row.answers.isEmpty, !row.pending {
                    InlineActs(answers: row.answers, acts: row.inline, snoozes: row.swipe.snoozes, act: act, answer: answer)
                        .padding(.top, Look.Space.xs)
                }
                if let note = row.note {
                    Note(note: note, id: row.id) { resolve(note) }
                }
            }
        }
        .padding(.top, Look.Space.m)
        .padding(.bottom, row.ask == nil ? Look.Space.m : Look.Space.l)
        .padding(.horizontal, Look.Space.l)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(selected ? Color(look.fillChosen) : .clear)
        .opacity(row.pending && row.ask == nil ? Look.dim : 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.voice)
    }

    /// The flare dot where the item needs the person; its state glyph where it does not.
    @ViewBuilder private var mark: some View {
        if row.asks {
            Circle()
                .fill(Color(look.accent))
                .frame(width: glyph / 2, height: glyph / 2)
                .frame(width: glyph, height: glyph)
                .accessibilityHidden(true)
        } else {
            StatusMark(glyph: row.status?.glyph ?? .ready, strong: Color(look.accent), side: glyph)
                .opacity(row.status == nil ? 0 : 1)
        }
    }
}

/// The actions of a row that settles what its item asks: the primary in flare and the next outlined, side by side, the rest under a
/// ⋯ at the trailing end; the primary on a line of its own where they do not fit. Each is off while one is on its way, and the one on
/// its way shows a spinner.
private struct AskActs: View {
    let ask: InboxRowLook.Ask
    let settle: (InboxAskAction.Does) -> Void
    @Environment(\.look) private var look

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
        Button { settle(action.does) } label: {
            HStack(spacing: Look.Space.s) {
                if ask.sending == action {
                    ProgressView().controlSize(.small).tint(Color(action.primary ? Tint(look.onAccent) : look.text))
                }
                Text(action.title).lineLimit(1).fixedSize()
            }
        }
        .buttonStyle(CardButtonStyle(kind: action.primary ? .primary : .quiet, look: look, outlined: !action.primary))
        .disabled(!ask.open)
        .accessibilityIdentifier("inbox.ask." + action.title.lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    @ViewBuilder private var more: some View {
        if !ask.more.isEmpty {
            Menu {
                ForEach(ask.more) { action in Button(action.title) { settle(action.does) } }
            } label: {
                Image(systemName: "ellipsis")
                    .sailSymbol(.l, weight: .semibold)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: Look.Size.bar, height: Look.Size.bar)
                    .contentShape(Rectangle())
            }
            .disabled(!ask.open)
            .tip(InboxWords.more)
            .accessibilityIdentifier("inbox.ask.more")
        }
    }
}

/// The buttons under a row that can be settled there: each firm act, and Snooze with its ways in a menu.
private struct InlineActs: View {
    let answers: [InboxAnswer]
    let acts: [InboxAct]
    let snoozes: [InboxAct]
    let act: (InboxAct) -> Void
    let answer: (InboxAnswer) -> Void
    @Environment(\.look) private var look

    var body: some View {
        buttons
    }

    private var buttons: some View {
        Wrapping(spacing: Look.Space.s) {
            ForEach(answers) { one in
                Button { answer(one) } label: {
                    Text(one.title).sailText(.label).lineLimit(1).fixedSize().foregroundStyle(Color(look.text)).padding(.horizontal, Look.Space.m).frame(minHeight: 36)
                }
                .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
                .buttonStyle(.plain)
                .accessibilityIdentifier("inbox.answer.\(one.id)")
            }
            ForEach(acts, id: \.id) { one in
                Button { act(one) } label: {
                    Text(one.title).sailText(.label).lineLimit(1).fixedSize().foregroundStyle(Color(look.text)).padding(.horizontal, Look.Space.m).frame(minHeight: 36)
                }
                .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).stroke(Color(look.separatorStrong), lineWidth: Look.hairline))
                .buttonStyle(.plain)
                .accessibilityIdentifier("inbox.act.\(one.id)")
            }
            if !snoozes.isEmpty {
                Menu {
                    ForEach(snoozes, id: \.id) { way in Button(way.title) { act(way) } }
                } label: {
                    Text(InboxWords.snooze).sailText(.label).lineLimit(1).fixedSize().foregroundStyle(Color(look.textSecondary)).padding(.horizontal, Look.Space.m).frame(minHeight: 36)
                }
                .accessibilityIdentifier("inbox.snooze")
            }
        }
        .buttonStyle(.borderless)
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
