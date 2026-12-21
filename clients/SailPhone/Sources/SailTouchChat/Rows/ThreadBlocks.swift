import SailDesign
import SailSession
import SailTouchLook
import SwiftUI

/// The block where an agent started sub-threads: its head, and a row for each with its state, its agent's mark and what it is
/// doing. A press opens the sub-thread; its menu also takes it over.
public struct SpawnBlockView: View {
    private let facts: SpawnFacts
    private let inspect: (String) -> Void
    private let takeOver: (String) -> Void
    @Environment(\.look) private var look

    public init(_ facts: SpawnFacts, inspect: @escaping (String) -> Void = { _ in }, takeOver: @escaping (String) -> Void = { _ in }) {
        self.facts = facts
        self.inspect = inspect
        self.takeOver = takeOver
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: SpawnMeasure.glyphGap) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 14))
                Text(facts.head)
                    .sailText(.label)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, SpawnMeasure.padding)
            .frame(minHeight: Look.Size.bar)
            ForEach(facts.rows) { row in
                Rectangle().fill(Color(look.separator)).frame(height: Look.hairline)
                SpawnRow(row: row, inspect: { inspect(row.id) }, takeOver: { takeOver(row.id) })
            }
        }
        .overlay(RoundedRectangle(cornerRadius: SpawnMeasure.radius).stroke(Color(look.separator), lineWidth: Look.hairline))
        .clipShape(RoundedRectangle(cornerRadius: SpawnMeasure.radius))
        .accessibilityElement(children: .contain)
    }
}

private struct SpawnRow: View {
    let row: SpawnFacts.Row
    let inspect: () -> Void
    let takeOver: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: inspect) {
            HStack(spacing: SpawnMeasure.glyphGap + Look.Space.xs) {
                if let status = row.status {
                    StatusGlyphView(glyph: status.glyph, side: SpawnMeasure.glyph)
                } else {
                    Color.clear.frame(width: SpawnMeasure.glyph, height: SpawnMeasure.glyph)
                }
                Text(row.title)
                    .sailText(.label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(1)
                Spacer(minLength: Look.Space.s)
                if let agent = row.agent { AgentMark(mark: agent, side: 24) }
                if !row.said.isEmpty {
                    Text(row.said)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .lineLimit(1)
                }
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(look.textTertiary))
            }
            .padding(.horizontal, SpawnMeasure.padding)
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(row.pending)
        .contextMenu {
            Button(SubThreadWords.inspect, action: inspect)
            if row.takesOver { Button(SubThreadWords.takeOver, action: takeOver) }
        }
        .accessibilityLabel(row.voiced)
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
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(look.textSecondary))
                            .frame(width: Look.Size.bar, height: Look.Size.bar)
                            .contentShape(Rectangle())
                    }
                    .disabled(!row.free)
                    .accessibilityLabel("Queue actions")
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
