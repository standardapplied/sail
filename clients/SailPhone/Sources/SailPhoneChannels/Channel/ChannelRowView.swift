import SailDesign
import SailTouchLook
import SwiftUI

/// A thread's row on its channel's page (owner, 27 Dec): its last author's mark (a person's disc, an agent's square), then its title,
/// at full weight while unread, and its time at the end; under them one line, cut at its end: its state where it has one ("Needs you"
/// in flare; "Working", "Waits on Ada", "Paused" or a task's stage in the secondary ink; then " · "), and what that state is about,
/// else who wrote last and the first line of what. No dot says anything: the
/// words and their weight do. A row with no line stands on one line, the mark's height. The whole row is one element to VoiceOver
/// and to a finger; at the accessibility sizes its title and line wrap rather than being cut. Equatable: a list of them draws again
/// only the rows that changed.
struct ChannelRowView: View, Equatable {
    let line: ChannelThreadLine
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var mark = AuthoredRowMeasure.mark

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        HStack(alignment: stacked ? .top : .center, spacing: AuthoredRowMeasure.gap) {
            Group {
                if let author = line.author {
                    // The face grows with Dynamic Type itself: it is given the mark's side at the default size.
                    PeopleFaceView(face: author, side: AuthoredRowMeasure.mark)
                } else {
                    Circle().fill(Color(look.fillWell))
                }
            }
            .frame(width: mark, height: mark)
            VStack(alignment: .leading, spacing: AuthoredRowMeasure.between) {
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.m) {
                    Text(line.title)
                        .sailText(line.facts.row.new ? AuthoredRowMeasure.title.weighted(.semibold) : AuthoredRowMeasure.title.weighted(.medium))
                        .foregroundStyle(Color(look.text))
                        .lineLimit(stacked ? 3 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    trailing
                }
                if let words = lineText {
                    words
                        .sailText(AuthoredRowMeasure.line)
                        .lineLimit(stacked ? 3 : 1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, AuthoredRowMeasure.inset)
        .padding(.vertical, AuthoredRowMeasure.vertical)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.saidOnPage)
    }

    /// Its line: its state's word, then who wrote last and what; nil where it says neither.
    private var lineText: Text? {
        let said = line.pageLine.map { Text($0).foregroundStyle(Color(look.textSecondary)) }
        guard let state = line.state else { return said }
        let ink = state == .needsYou ? Color(look.accent) : Color(look.textSecondary)
        let word = Text(state.words).fontWeight(.medium).foregroundStyle(ink)
        guard let said else { return word }
        return Text("\(word)\(Text(" · ").foregroundStyle(Color(look.textSecondary)))\(said)")
    }

    /// Its sub-threads and its time, never cut short.
    private var trailing: some View {
        HStack(spacing: Look.Space.s) {
            if line.facts.children > 0 {
                HStack(spacing: Look.Space.xs / 2) {
                    Image(systemName: Symbol.subThreads.rawValue).sailSymbol(.xs)
                    Text("\(line.facts.children)").sailText(.micro)
                }
            }
            if !line.facts.row.time.isEmpty { Text(line.facts.row.time).sailText(AuthoredRowMeasure.time).monospacedDigit() }
        }
        .foregroundStyle(Color(look.textSecondary))
        .fixedSize()
    }

    nonisolated static func == (lhs: ChannelRowView, rhs: ChannelRowView) -> Bool {
        lhs.line == rhs.line
    }
}
