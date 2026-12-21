import SailAPI
import SailDesign
import SailSession
import SailTouchLook
import SwiftUI

/// A thread's row on a channel's page: its state's glyph (the flare dot while it needs the person), its title (at full weight while
/// unread), when it last spoke, and who said what last, under it. Equatable: a list of them draws again only the rows that changed.
struct ThreadListRow: View, Equatable {
    let facts: ThreadRowFacts
    @Environment(\.look) private var look

    var body: some View {
        let mark = ThreadMark(facts)
        let strong = facts.row.new || mark == .needsYou
        HStack(alignment: .top, spacing: Look.Space.m) {
            ThreadMarkView(mark: mark).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                    Text(facts.row.title)
                        .sailText(strong ? .labelStrong : .label)
                        .foregroundStyle(Color(look.text))
                        .lineLimit(1)
                    Spacer(minLength: Look.Space.s)
                    Text(facts.row.time)
                        .sailText(.micro)
                        .foregroundStyle(Color(look.textTertiary))
                }
                Text(facts.row.detail)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .lineLimit(2)
            }
            if facts.children > 0 {
                Label("\(facts.children)", systemImage: Symbol.subThreads.rawValue)
                    .labelStyle(.titleAndIcon)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textTertiary))
            }
        }
        .padding(.horizontal, Look.Space.l)
        .padding(.vertical, Look.Space.m)
        .frame(minHeight: Look.Size.rowTwoLine)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(facts.row.said + (facts.row.new ? ", new" : "") + ", " + facts.row.detail + ", " + facts.row.time)
    }

    nonisolated static func == (lhs: ThreadListRow, rhs: ThreadListRow) -> Bool {
        lhs.facts == rhs.facts
    }
}
