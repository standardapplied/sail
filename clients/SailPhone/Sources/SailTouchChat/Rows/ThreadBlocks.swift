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
                    .sailSymbol(.m)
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
                    .sailSymbol(.xs, weight: .semibold)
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
