import SailDesign
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The rows of what a search found, in the family of Home's: a 20 pt slot in front (a thread's state mark or quiet ring, a writer's or
/// a person's face, a recent search's clock), a page row's insets, no hairline. The query's words are marked in a stronger weight; in a snippet
/// they are also in the text's ink, the rest in the secondary ink. At the accessibility sizes lines wrap and the age stands under
/// them, so nothing is cut that matters. Each row is one element to VoiceOver and to a finger. Equatable: a list draws again only the
/// rows that changed.
struct SearchThreadRow: View, Equatable {
    let line: SearchLines.Thread
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: ChannelRowMeasure.between) {
            HStack(alignment: .center, spacing: Look.Space.m) {
                Group {
                    if let mark = line.mark { ThreadMarkView(mark: mark) } else { Color.clear }
                }
                .frame(width: slot, height: slot)
                SearchMarkedText(line.title, style: .body, ink: look.text, marking: look.text)
                    .lineLimit(stacked ? 3 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if line.needsYou, !stacked { NeedsYouWords() }
                if !stacked { SearchAge(age: line.age) }
            }
            if line.needsYou, stacked { NeedsYouWords().padding(.leading, slot + Look.Space.m) }
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                if let snippet = line.snippet {
                    SearchMarkedText(snippet, style: .small, ink: look.textSecondary, marking: look.text)
                        .lineLimit(stacked ? 4 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                SearchPlace(channel: line.channel.text, restricted: line.restricted, leads: line.snippet == nil)
                if stacked { SearchAge(age: line.age) }
            }
            .padding(.leading, slot + Look.Space.m)
        }
        .searchRow()
        .accessibilityLabel(line.said)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line
    }
}

/// A message found, led by its writer's face where the store knows who wrote it, else by nothing, its words on the same column as
/// every other row's: who wrote it and when, the server's snippet of it (two lines, four at the accessibility sizes), and where it
/// was said, quiet.
struct SearchMessageRow: View, Equatable {
    let line: SearchLines.Message
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        HStack(alignment: .top, spacing: Look.Space.m) {
            Group {
                if let face = line.face { PeopleFaceView(face: face, side: slot) } else { Color.clear }
            }
            .frame(width: slot, height: slot)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ChannelRowMeasure.between) {
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                    Text(line.by?.text ?? line.place)
                        .sailText(line.by == nil ? .small : .small.weighted(.semibold))
                        .foregroundStyle(Color(line.by == nil ? look.textSecondary : look.text))
                        .lineLimit(stacked ? 3 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !stacked { SearchAge(age: line.age) }
                }
                SearchMarkedText(line.snippet, style: .body, ink: look.textSecondary, marking: look.text)
                    .lineLimit(stacked ? 6 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                if line.by != nil || stacked {
                    HStack(spacing: Look.Space.s) {
                        if line.by != nil {
                            Text(line.place).sailText(.micro).foregroundStyle(Color(look.textTertiary)).lineLimit(stacked ? 3 : 1)
                        }
                        if stacked { SearchAge(age: line.age) }
                    }
                }
            }
        }
        .searchRow()
        .accessibilityLabel(line.said)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line
    }
}

/// A person found: their face, their name with the query marked, and their handle, quiet; "(you)" for the person.
struct SearchPersonRow: View, Equatable {
    let line: SearchLines.Person
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        HStack(spacing: Look.Space.m) {
            PeopleFaceView(face: .person(line.name.text), side: slot).frame(width: slot, height: slot)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) { name; handle }
                VStack(alignment: .leading, spacing: ChannelRowMeasure.between) { name; handle }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .searchRow()
        .accessibilityLabel([line.name.text, line.you ? SearchWords.you : nil, line.handle.text].compactMap(\.self).joined(separator: ", "))
    }

    private var name: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.xs) {
            SearchMarkedText(line.name, style: .body, ink: look.text, marking: look.text)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            if line.you { Text(SearchWords.youMark).sailText(.body).foregroundStyle(Color(look.textSecondary)).fixedSize() }
        }
    }

    @ViewBuilder private var handle: some View {
        if !line.handle.text.isEmpty {
            Text(line.handle.text).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(1)
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line
    }
}

/// A knowledge file found: its kind's glyph in the slot, its name with the query marked and, beside it, quiet, whose it is and its
/// folder, its age at the end; under them the server's snippet of its words, the query marked (one line, four at the accessibility
/// sizes, where whose it is stands under the name).
struct SearchKnowledgeRow: View, Equatable {
    let line: SearchLines.Knowledge
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: ChannelRowMeasure.between) {
            HStack(alignment: .firstTextBaseline, spacing: Look.Space.m) {
                Image(systemName: line.symbol.rawValue)
                    .sailSymbol(.m)
                    .foregroundStyle(Color(look.textSecondary))
                    .frame(width: slot)
                HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
                    SearchMarkedText(line.name, style: .body, ink: look.text, marking: look.text)
                        .lineLimit(stacked ? 3 : 1)
                        .layoutPriority(1)
                    if !stacked { place }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !stacked { SearchAge(age: line.age) }
            }
            VStack(alignment: .leading, spacing: ChannelRowMeasure.between) {
                if let snippet = line.snippet {
                    SearchMarkedText(snippet, style: .small, ink: look.textSecondary, marking: look.text)
                        .lineLimit(stacked ? 4 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if stacked {
                    HStack(spacing: Look.Space.s) {
                        place
                        SearchAge(age: line.age)
                    }
                }
            }
            .padding(.leading, slot + Look.Space.m)
        }
        .searchRow()
        .accessibilityLabel(line.said)
    }

    private var place: some View {
        Text(line.place).sailText(.micro).foregroundStyle(Color(look.textTertiary)).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line
    }
}

/// A search the person made before: the clock in the slot, the words, one line a bar high. Tapped, it is searched again.
struct SearchRecentRow: View {
    let query: String
    let search: () -> Void
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var slot = ChannelRowMeasure.markSlot

    var body: some View {
        Button(action: search) {
            HStack(spacing: Look.Space.m) {
                Image(systemName: Symbol.clock.rawValue)
                    .sailSymbol(.s, weight: .medium)
                    .foregroundStyle(Color(look.textTertiary))
                    .frame(width: slot)
                Text(Shown(query).text).sailText(.body).foregroundStyle(Color(look.text)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .searchRow()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Shown(query).text)
        .accessibilityHint(SearchWords.searchAgain)
        .accessibilityIdentifier("search-recent")
    }
}

/// The head of the recent searches: Recent, and Clear at its end.
struct SearchRecentHead: View {
    let clear: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            ChannelGroupHead(title: SearchWords.recent, count: nil).equatable()
            Button(action: clear) {
                Text(SearchWords.clear)
                    .sailText(.small.weighted(.medium))
                    .foregroundStyle(Color(look.textSecondary))
                    .padding(.horizontal, Look.Space.xl)
                    .padding(.top, Look.Space.l)
                    .padding(.bottom, Look.Space.xs)
                    .frame(minHeight: Look.Size.bar, alignment: .bottom)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(SearchWords.clearSaid)
            .accessibilityIdentifier("search-recents-clear")
        }
    }
}

/// A row's age at its end: quiet, its digits tabular, never cut.
private struct SearchAge: View {
    let age: String
    @Environment(\.look) private var look

    var body: some View {
        if !age.isEmpty {
            Text(age).sailText(.micro).monospacedDigit().foregroundStyle(Color(look.textSecondary)).fixedSize()
        }
    }
}

/// Where a thread found is: its channel, and a lock where it is restricted. Leading its line where the line has nothing else, else at
/// its end, at its own width.
private struct SearchPlace: View {
    let channel: String
    let restricted: Bool
    let leads: Bool
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.xs) {
            if restricted { Image(systemName: Symbol.lock.rawValue).sailSymbol(.xs, weight: .medium) }
            Text(ChannelRow.sign + " " + channel).sailText(.micro).lineLimit(1)
        }
        .foregroundStyle(Color(look.textTertiary))
        .frame(maxWidth: leads ? .infinity : nil, alignment: .leading)
        .layoutPriority(leads ? 0 : -1)
    }
}

/// Words found, set in `style` and `ink`, the query's words in them in the style's semibold and the `marking` ink (``MarkedWords``).
struct SearchMarkedText: View {
    let marked: SearchLines.Marked
    let style: TextStyle<TextFace.Sans>
    let ink: Tint
    let marking: Tint

    init(_ marked: SearchLines.Marked, style: TextStyle<TextFace.Sans>, ink: Tint, marking: Tint) {
        self.marked = marked
        self.style = style
        self.ink = ink
        self.marking = marking
    }

    var body: some View {
        MarkedWords(text: marked.text, marks: marked.marks, style: style, ink: ink, marking: marking)
    }
}

extension View {
    /// A search row's insets and least height, and its one element.
    func searchRow() -> some View {
        padding(.horizontal, Look.Space.xl)
            .padding(.vertical, Look.Space.s)
            .frame(minHeight: Look.Size.bar)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
    }
}
