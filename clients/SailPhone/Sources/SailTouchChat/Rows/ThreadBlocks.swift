import SailDesign
import SailSession
import SailTouchLook
import SwiftUI

/// The block where an agent started sub-threads, in its message's text column: a small head ("2 sub-threads · 1 working"), then a
/// row for each between hairlines, its state's glyph, its title, its agent's mark, a short state ("6 min" while it works, "Done")
/// and a chevron. A press opens the sub-thread; its menu also takes it over.
public struct SpawnBlockView: View {
    private let facts: SpawnFacts
    private let inspect: (String) -> Void
    private let takeOver: (String) -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var indent = MessageRowMeasure.avatar + MessageRowMeasure.avatarGap

    public init(_ facts: SpawnFacts, inspect: @escaping (String) -> Void = { _ in }, takeOver: @escaping (String) -> Void = { _ in }) {
        self.facts = facts
        self.inspect = inspect
        self.takeOver = takeOver
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.head(facts))
                .sailText(MessageRowMeasure.line.weighted(.semibold))
                .foregroundStyle(Color(look.textSecondary))
                .padding(.bottom, SpawnRowMeasure.headGap)
                .accessibilityAddTraits(.isHeader)
            hairline
            ForEach(facts.rows) { row in
                SpawnRow(row: row, inspect: { inspect(row.id) }, takeOver: { takeOver(row.id) })
                hairline
            }
        }
        .padding(.leading, indent)
        .accessibilityElement(children: .contain)
    }

    private var hairline: some View {
        Rectangle().fill(Color(look.separator)).frame(height: Look.hairline)
    }

    /// The block's head: how many sub-threads it lists and how many of them work, unsaid at none.
    static func head(_ facts: SpawnFacts) -> String {
        SubThreadWords.compactHead(facts.rows.count, working: facts.running)
    }
}

/// A sub-thread's row's measures (the Thread board): 46 tall; its state's glyph 18 and its agent's mark 22, the row's gaps 10 apart;
/// the head a hairline's gap over the rows.
enum SpawnRowMeasure {
    static let height = 46.0, glyph = 18.0, mark = 22.0, gap = 10.0, headGap = 2.0
}

struct SpawnRow: View {
    let row: SpawnFacts.Row
    let inspect: () -> Void
    let takeOver: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: inspect) {
            HStack(spacing: SpawnRowMeasure.gap) {
                if let status = row.status {
                    StatusGlyphView(glyph: status.glyph, side: SpawnRowMeasure.glyph)
                } else {
                    Color.clear.frame(width: SpawnRowMeasure.glyph, height: SpawnRowMeasure.glyph)
                }
                Text(row.title)
                    .sailText(.body.weighted(.medium))
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let agent = row.agent { AgentMark(mark: agent, side: SpawnRowMeasure.mark) }
                if !row.short.isEmpty {
                    Text(row.short)
                        .sailText(MessageRowMeasure.line)
                        .foregroundStyle(Color(look.textTertiary))
                        .lineLimit(1)
                        .fixedSize()
                }
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(.m, weight: .medium)
                    .foregroundStyle(Color(look.textTertiary))
            }
            .frame(minHeight: SpawnRowMeasure.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(SpawnRowStyle())
        .disabled(row.pending)
        .contextMenu {
            if !row.pending {
                Button(SubThreadWords.inspect, action: inspect)
                if row.takesOver { Button(SubThreadWords.takeOver, action: takeOver) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.voiced)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(row.pending ? "" : "Opens the sub-thread")
        .accessibilityActions {
            if row.takesOver { Button(SubThreadWords.takeOver, action: takeOver) }
        }
    }
}

/// A sub-thread's row pressed: the pressed fill under it, edge to edge of its hairlines.
private struct SpawnRowStyle: ButtonStyle {
    @Environment(\.look) private var look

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color(look.fillPressed) : .clear)
    }
}

/// The queued agents above the composer: for each, "Codex is next: “review the change”", in a dashed box, with Run now and Remove
/// where they are offered, and what failed under its words.
public struct QueueBarView: View {
    private let rows: [ThreadQueueRow]
    private let offer: (ThreadQueueRow, QueueOffer) -> Void
    @Environment(\.look) private var look

    public init(_ rows: [ThreadQueueRow], offer: @escaping (ThreadQueueRow, QueueOffer) -> Void = { _, _ in }) {
        self.rows = rows
        self.offer = offer
    }

    public var body: some View {
        VStack(spacing: ThreadQueueMeasure.between) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                QueueRow(row: row, first: index == 0) { offer(row, $0) }
            }
        }
    }
}

private struct QueueRow: View {
    let row: ThreadQueueRow
    let first: Bool
    let offer: (QueueOffer) -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: ThreadQueueMeasure.failedFoot) {
            HStack(spacing: ThreadQueueMeasure.glyphGap) {
                StatusGlyphView(glyph: .waiting, side: ThreadQueueMeasure.glyph)
                AgentMark(name: row.agent, side: 24)
                Text(ThreadWords.queued(row.agent, first: first, answering: row.words))
                    .sailText(.label)
                    .foregroundStyle(Color(look.textSecondary))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, Look.Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let working = row.underWay {
                    Text(working.underWay)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textTertiary))
                } else if !row.offers.isEmpty {
                    Menu {
                        ForEach(row.offers, id: \.self) { item in
                            Button(item.title, role: item == .remove ? .destructive : nil) { offer(item) }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .sailSymbol(.l, weight: .semibold)
                            .foregroundStyle(Color(look.textSecondary))
                            .frame(width: Look.Size.bar, height: Look.Size.bar)
                            .contentShape(Rectangle())
                    }
                    .disabled(!row.free)
                    .tip("Queue actions")
                }
            }
            if let failed = row.failed {
                Text(failed)
                    .sailText(ThreadQueueMeasure.failed)
                    .foregroundStyle(Color(look.error))
            }
        }
        .padding(.leading, ThreadQueueMeasure.padding)
        .padding(.trailing, row.offers.isEmpty || row.underWay != nil ? ThreadQueueMeasure.padding : 0)
        .frame(minHeight: Look.Size.bar)
        .overlay(RoundedRectangle(cornerRadius: ThreadQueueMeasure.radius).stroke(Color(look.separatorDashed), style: StrokeStyle(lineWidth: Look.hairline, dash: [4, 3])))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.said)
    }
}
