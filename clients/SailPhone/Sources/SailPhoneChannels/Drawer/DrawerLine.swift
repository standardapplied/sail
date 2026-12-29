import SailAPI
import SailDesign
import SailPanels
import SailSession
import SailTouchLook
import SwiftUI

/// One line of the section: a channel, a thread, or a quiet note. Equatable on its row and on which panel it
/// acts on, so a redraw of the section draws again only the lines whose row changed, and every line when the panel is another.
struct DrawerLine: View, Equatable {
    let row: DrawerRow
    let panel: ChannelsPanelModel

    nonisolated static func == (lhs: DrawerLine, rhs: DrawerLine) -> Bool {
        // The panel is part of what a line is: it carries the line's taps, and a line kept from a panel no longer shown taps nothing.
        lhs.row == rhs.row && lhs.panel === rhs.panel
    }

    var body: some View {
        switch row.kind {
        case let .channel(name, open, unread, needsYou, paused, pending):
            ChannelLine(id: row.id, name: name, open: open, unread: unread, needsYou: needsYou, paused: paused, pending: pending, selected: row.selected, panel: panel)
        case let .thread(facts, level, _, expanded, needsYouBelow):
            ThreadLine(facts: facts, level: level, expanded: expanded, needsYouBelow: needsYouBelow, selected: row.selected, panel: panel)
        case let .note(note):
            NoteLine(note: note, panel: panel)
        }
    }
}

/// The measures a line of the drawer keeps: a line is at least 44 points tall, and each level of nesting steps in by one.
private enum Measure {
    static let step = 20.0
    static func leading(_ level: Int) -> Double {
        Look.Space.m + Double(level) * step
    }
}

/// How many lines a title may take: one, until the type is as large as the accessibility sizes, where a title wraps in place of
/// being cut to a few letters.
private extension DynamicTypeSize {
    var titleLines: Int {
        isAccessibilitySize ? 3 : 1
    }
}

private struct ChannelLine: View {
    let id: String
    let name: String
    let open: Bool
    let unread: Bool
    let needsYou: Bool
    let paused: Bool
    let pending: Bool
    let selected: Bool
    let panel: ChannelsPanelModel
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(spacing: 0) {
            Button { panel.setOpen(id, !open) } label: {
                Text("#")
                    .sailMono(.code.weighted(.medium))
                    .foregroundStyle(Color(look.textTertiary))
                    .frame(width: Look.Size.bar - Look.Space.m, height: Look.Size.bar)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.dim)
            .accessibilityLabel(open ? PanelWords.hideThreads : PanelWords.showThreads)
            .accessibilityHint(name)
            HStack(spacing: Look.Space.s) {
                Text(name)
                    .sailText(needsYou || (unread && !open) ? .labelStrong : .label)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(type.titleLines)
                if paused {
                    Image(systemName: "pause.circle")
                        .sailSymbol(.s)
                        .foregroundStyle(Color(look.textTertiary))
                        .accessibilityLabel("Agents paused")
                }
                Spacer(minLength: Look.Space.s)
                if needsYou { NeedsYouWords() }
            }
            .padding(.trailing, Look.Space.m)
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
            .opacity(pending ? Look.dim : 1)
            .onTapGesture { choose() }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { choose() }
            .accessibilityValue(unread && !open && !needsYou ? NeedsYouWords.unread : "")
        }
        .padding(.leading, Look.Space.xs)
        .rowPress(.inPlace, rest: selected ? .chosen : .bare, id: "side-channel-" + name, opens: !pending)
        .contextMenu {
            Button("New thread", systemImage: "square.and.pencil") { panel.act(.newThread, on: id) }
            Button(open ? PanelWords.hideThreads : PanelWords.showThreads, systemImage: open ? "chevron.up" : "chevron.down") { panel.setOpen(id, !open) }
            Button(PanelWords.markAllRead, systemImage: "checkmark.circle") { panel.act(.readAll, on: id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("side-channel-" + name)
    }

    /// The row pressed: its channel chosen, unless it is still being made.
    private func choose() {
        if !pending { panel.choose(id) }
    }
}

private struct ThreadLine: View {
    let facts: ThreadRowFacts
    let level: Int
    let expanded: Bool
    let needsYouBelow: Bool
    let selected: Bool
    let panel: ChannelsPanelModel
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let mark = ThreadMark(facts)
        let strong = facts.row.new || mark == .needsYou
        HStack(spacing: 0) {
            HStack(alignment: .top, spacing: Look.Space.m) {
                ThreadMarkView(mark: mark).padding(.top, 14)
                VStack(alignment: .leading, spacing: 0) {
                    Text(facts.row.title)
                        .sailText(strong ? .labelStrong : .label)
                        .foregroundStyle(Color(strong ? look.text : look.textSecondary))
                        .lineLimit(type.titleLines)
                        .frame(minHeight: Look.Size.bar, alignment: .leading)
                    if mark == .needsYou, type.isAccessibilitySize { NeedsYouWords().padding(.bottom, Look.Space.s) }
                }
                Spacer(minLength: Look.Space.s)
                if mark == .needsYou, !type.isAccessibilitySize { NeedsYouWords().frame(minHeight: Look.Size.bar) }
                if let letters = AgentTag.letters(facts.agent) { AgentTagView(letters: letters).frame(minHeight: Look.Size.bar) }
            }
            .padding(.leading, Measure.leading(level) - Look.Space.xs)
            .padding(.trailing, facts.children > 0 ? 0 : Look.Space.m)
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
            .onTapGesture { panel.choose(facts.id) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { panel.choose(facts.id) }
            if facts.children > 0, level < ChannelsPanelModel.deepest { fold }
        }
        .rowPress(.inPlace, rest: selected ? .chosen : .bare, id: "side-thread-" + facts.row.title)
        .contextMenu {
            if facts.offer == nil {
                let item: ChannelsPanelModel.ThreadItem = facts.done ? .reopen : .markDone
                Button(facts.done ? PanelWords.reopen : PanelWords.markDone, systemImage: facts.done ? "arrow.uturn.backward" : "checkmark") {
                    panel.act(item, on: facts)
                }
            } else if facts.offer == .askAgain {
                Button("Ask again", systemImage: "arrow.clockwise") { panel.act(.askAgain, on: facts) }
                Button("Discard", systemImage: "trash", role: .destructive) { panel.act(.discard, on: facts) }
            } else {
                Button("Discard", systemImage: "trash", role: .destructive) { panel.act(.discard, on: facts) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(facts.row.said + (facts.row.new ? ", " + PanelWords.new : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("side-thread-" + facts.row.title)
    }

    /// The sub-threads' count and the chevron that shows or puts them away.
    private var fold: some View {
        Button { panel.setExpanded(facts.id, !expanded) } label: {
            HStack(spacing: Look.Space.xs) {
                Text(facts.children.formatted())
                    .sailText(needsYouBelow ? .small.weighted(.medium) : .small)
                    .monospacedDigit()
                    .foregroundStyle(needsYouBelow ? Color(look.accent) : Color(look.textTertiary))
                Image(systemName: "chevron.down")
                    .sailSymbol(.xs, weight: .medium)
                    .foregroundStyle(Color(look.textTertiary))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .enters(on: expanded, over: Look.Timing.chevron)
            }
            .padding(.horizontal, Look.Space.m)
            .touchTarget()
        }
        .buttonStyle(.dim)
        .accessibilityLabel(expanded ? PanelWords.collapse : PanelWords.expand)
        .accessibilityValue(needsYouBelow ? "\(facts.children) sub-threads, \(NeedsYouWords.said)" : "\(facts.children) sub-threads")
    }
}

private struct NoteLine: View {
    let note: ChannelsPanelModel.Note
    let panel: ChannelsPanelModel
    @Environment(\.look) private var look

    var body: some View {
        let level = note.level ?? (note.id == ChannelsPanelModel.noticeID ? 0 : 1)
        Group {
            if note.loading {
                TouchSkeletonRows(rows: [.words, .words, .words], pulses: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(note.words)
            } else if note.press != nil {
                Button { panel.press(note) } label: { words }
                    .buttonStyle(.row(.inPlace))
            } else {
                words
            }
        }
        .padding(.leading, Measure.leading(level) + Look.Space.xs)
        .padding(.trailing, Look.Space.m)
    }

    private var words: some View {
        HStack(spacing: Look.Space.s) {
            Text(note.words)
                .sailText(.small)
                .foregroundStyle(note.failed ? Color(look.error) : Color(look.textTertiary))
                .multilineTextAlignment(.leading)
            if let action = note.action {
                Text(action)
                    .sailText(.small.weighted(.semibold))
                    .foregroundStyle(Color(look.text))
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: Look.Size.bar)
        .contentShape(Rectangle())
        .accessibilityAddTraits(note.press == nil ? [] : .isButton)
    }
}
