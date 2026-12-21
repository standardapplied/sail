import SailAPI
import SailDesign
import SailPanels
import SailTouchLook
import SwiftUI

/// One item of the Inbox: its state glyph, its title in bold while its thread holds something unread, one line under it (its
/// channel and words), its time; the buttons its kind can be settled with under that, and, under a write that failed, what became of it.
struct InboxRow: View {
    let row: InboxRowLook
    let selected: Bool
    let act: (InboxAct) -> Void
    let answer: (InboxAnswer) -> Void
    let resolve: (InboxRowLook.Note) -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var glyph = StatusGlyph.side * 1.25

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.m) {
                StatusMark(glyph: row.status?.glyph ?? .ready, strong: Color(look.accent), flare: row.asks, side: glyph)
                    .opacity(row.status == nil ? 0 : 1)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                        Text(row.title)
                            .sailText(row.unread ? .labelStrong : .label)
                            .foregroundStyle(Color(look.text))
                            .lineLimit(typeSize.isAccessibilitySize ? 4 : 1)
                        Spacer(minLength: Look.Space.s)
                        Text(row.time)
                            .sailText(.small)
                            .foregroundStyle(Color(look.textSecondary))
                            .fixedSize()
                    }
                    Text(row.detail)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(typeSize.isAccessibilitySize ? 6 : 1)
                }
            }
            if !row.inline.isEmpty || !row.answers.isEmpty, !row.pending {
                InlineActs(answers: row.answers, acts: row.inline, snoozes: row.swipe.snoozes, act: act, answer: answer)
                    .padding(.leading, glyph + Look.Space.m)
            }
            if let note = row.note {
                Note(note: note, id: row.id) { resolve(note) }
                    .padding(.leading, glyph + Look.Space.m)
            }
        }
        .padding(.vertical, Look.Space.m)
        .padding(.horizontal, Look.Space.l)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(selected ? Color(look.fillChosen) : .clear)
        .opacity(row.pending ? Look.dim + 0.25 : 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.voice)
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
