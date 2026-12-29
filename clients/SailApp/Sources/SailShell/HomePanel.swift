import SailAPI
import SailControls
import SailLook
import SailPanels
import SailSession
import SwiftUI

/// Home's side panel (DESIGN-SYSTEM.md sections 4 and 6, Home), built from the kit on the panel's ground: the title row, the company's
/// name as plain text (Sail while the server names none) and New thread; for an admin of a company the server names none of, one
/// quiet line under it, Name this company, gone once it is named; then the Channels section, which folds, with New channel on its
/// head, a row a channel and its threads nested under it, or the one line saying they load, there are none or why they could not be
/// read.
struct ChannelsPanel: View {
    let shell: ShellModel
    let panel: ChannelsPanelModel
    let actions: any ShellActions
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Kit.PanelTitleRow(shell.company.name, identifier: ShellIDs.homeTitle) {
                Kit.IconButton(.symbol(.compose), tip: ChannelWords.newThread, shortcut: Keys.said(.newThread), offBecause: panel.newThreadOff) { panel.onNewThread() }
                    .accessibilityIdentifier(ShellIDs.newThread)
            }
            if shell.namesCompany {
                Kit.PanelLine(CompanyWords.nameCompany) { actions.nameCompany() }
                    .accessibilityIdentifier(ShellIDs.nameCompany)
            }
            Scrolls {
                Kit.Section(ShellWords.channels, action: newChannel, folded: Binding(get: { panel.channelsFolded }, set: { panel.channelsFolded = $0 }), identifier: ShellIDs.channelsHead) {
                    ChannelLines(panel: panel)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(look.panel))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.channelsPanel)
    }

    private var newChannel: Kit.RowAction {
        Kit.RowAction(.symbol(.plus), tip: ChannelWords.newChannel, shortcut: Keys.said(.newChannel), offBecause: panel.createsChannels ? nil : PanelWords.notReached) { panel.onNewChannel() }
    }
}

/// The lines under the Channels head, walked by the keys: ↑ and ↓ choose, → and ← open and close a channel, and show and put away
/// a thread's sub-threads. A channel's threads being read stand as a skeleton of three thread rows (``Kit/Loader``), a thread's
/// sub-threads as one of two a level further in; the rows that take its place fade in where it showed. Rows already known fold
/// in under their channel or their thread as it opens, and out as it closes (``Kit/fold``).
private struct ChannelLines: View {
    let panel: ChannelsPanelModel
    /// The notes whose skeleton showed, so the lines that take their place fade in.
    @State private var arrived: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            ForEach(panel.lines) { line in
                switch line {
                case let .channel(id, row, open):
                    ChannelRowView(id: id, row: row, open: open, panel: panel)
                case let .thread(facts, channel):
                    ThreadRowView(facts: facts, level: 1, panel: panel).transition(coming(after: ChannelsPanelModel.noteID(channel)))
                case let .child(facts, _, parent, level):
                    ThreadRowView(facts: facts, level: level, panel: panel).transition(coming(after: ChannelsPanelModel.childrenID(parent)))
                case let .note(note) where note.loading:
                    Kit.Loader(note.level.map(Self.subThreads) ?? Self.threads, waitsOn: PanelWords.waitingForServer, said: note.words, identifier: note.id) { arrived.insert(note.id) }
                        .onDisappear { DispatchQueue.main.async { arrived.remove(note.id) } }
                case let .note(note):
                    Kit.RowNote(note.words, level: note.level ?? (note.id == ChannelsPanelModel.noticeID ? 0 : 1), failed: note.failed, action: note.action, identifier: note.id, press: note.press == nil ? nil : { panel.press(note) })
                        .transition(Kit.arrival(arrived.contains(note.id)))
                }
            }
        }
        .folds(on: unfolded)
        .listKeys(panel.walked, chosen: panel.keyed, asked: panel.keysAsked, titles: panel.titles, leave: panel.onLeave, editing: panel.renaming != nil) {
            panel.choose($0)
        }
        .foldKeys { panel.fold($0) }
        .onKey(Keys.chord(.rename)) { panel.renaming == nil && panel.keyedChannel.map { panel.beginRename($0) } != nil }
        .onKey(Keys.chord(.markAllRead)) { panel.renaming == nil && panel.keyedChannel.map { panel.act(.readAll, on: $0) } != nil }
    }

    /// How a thread's row comes: fading in where the skeleton `note` showed, else folding in under what was opened.
    private func coming(after note: String) -> AnyTransition {
        arrived.contains(note) ? Kit.arrival(true) : Kit.fold
    }

    /// The channels open and the threads whose sub-threads show: what the rows fold on.
    private var unfolded: Set<String> {
        Set(panel.lines.compactMap { line in
            switch line {
            case let .channel(id, _, open): open ? id : nil
            case let .child(_, _, parent, _): parent
            case .thread, .note: nil
            }
        })
    }

    /// A channel's threads being read: three thread rows, one level in.
    static let threads = Array(repeating: SkeletonRow.list(level: 1, glyph: true), count: 3)

    /// A thread's sub-threads being read: two thread rows at `level`.
    static func subThreads(_ level: Int) -> [SkeletonRow] {
        Array(repeating: SkeletonRow.list(level: level, glyph: true), count: 2)
    }
}

/// A channel's row (level 0): its `#` and its name, 600 while unread, the paused glyph after it where its agents are paused; at its
/// end Not confirmed, or the accent's dot while it is folded holding a thread that needs the person; under the pointer New thread in this
/// channel and ⋯, its menu, and the chevron after its name that opens or closes its threads. Dimmed, and not to be chosen, while it
/// is being created. VoiceOver opens and closes it.
private struct ChannelRowView: View {
    let id: String
    let row: ChannelRow
    let open: Bool
    let panel: ChannelsPanelModel

    var body: some View {
        Kit.ListRow(
            row.name, glyph: .icon(.symbol(.hash)), accessory: accessory, actions: row.pending ? [] : actions, selected: panel.keyed == id, emphasised: row.unread, off: row.pending,
            rename: panel.renaming == id ? { panel.endRename(id, $0) } : nil, mark: row.status.map { ($0.glyph, $0.said) }, disclosure: disclosure, press: { panel.choose(id) }
        )
            .accessibilityLabel(row.said)
            .accessibilityValue(row.pending ? "" : open ? PanelWords.expanded : PanelWords.collapsed)
            .accessibilityAction(named: open ? PanelWords.collapse : PanelWords.expand) { panel.setOpen(id, !open) }
            .accessibilityIdentifier(ShellIDs.channel(id))
    }

    /// Its chevron, which opens or closes its threads without choosing it; none while it is being created.
    private var disclosure: Kit.Disclosure? {
        row.pending ? nil : Kit.Disclosure(open: open, said: (PanelWords.expand, PanelWords.collapse), identifier: ShellIDs.channelDisclosure(id)) { panel.setOpen(id, !open) }
    }

    private var accessory: Kit.RowAccessory {
        if let note = row.note { return .word(note) }
        return panel.needing.contains(id) ? .dot : .none
    }

    private var actions: [Kit.RowAction] {
        [
            Kit.RowAction(.symbol(.plus), tip: PanelWords.newThreadIn, offBecause: panel.rowActionOff) { panel.onNewThreadIn(id) },
            .more(panel.menu(id), tip: PanelWords.channelActions) { chosen in
                if let item = ChannelsPanelModel.ChannelItem(rawValue: chosen) { panel.act(item, on: id) }
            },
        ]
    }
}

/// A thread's row under its channel (level 1), or a sub-thread's under the thread it was started from (a level further in): its
/// state's glyph, its word on hover; its title, 600 while unread or needing the person; a thread not started says so at its end
/// and offers Ask again or Discard in its ⋯. One that has sub-threads says how many at its end, then the chevron that shows them
/// under it or puts them away without opening it; put away while one of them held needs the person, the accent's dot in the
/// count's place, as a folded channel's. A sub-thread with none of its own shows its agent's mark at its end.
private struct ThreadRowView: View {
    let facts: ThreadRowFacts
    let level: Int
    let panel: ChannelsPanelModel

    var body: some View {
        let menu = ChannelsPanelModel.menu(facts), shows = panel.isExpanded(facts.id)
        Kit.ListRow(
            facts.row.title, glyph: glyph, accessory: accessory,
            actions: (starting ? [] : [done]) + (menu.isEmpty ? [] : [.more(menu, tip: PanelWords.threadActions) { chosen in
                if let item = ChannelsPanelModel.ThreadItem(rawValue: chosen) { panel.act(item, on: facts) }
            }]),
            level: level, selected: panel.keyed == facts.id, emphasised: facts.row.new || facts.rank == 0, disclosure: disclosure(shows),
            press: { panel.choose(facts.id) }
        )
            .accessibilityLabel(said)
            .accessibilityValue(facts.children > 0 ? (shows ? PanelWords.expanded : PanelWords.collapsed) : "")
            .accessibilityIdentifier(ShellIDs.thread(facts.id))
    }

    /// Its count of sub-threads, or the dot while one of them, put away, needs the person; else a sub-thread's agent's mark.
    private var accessory: Kit.RowAccessory {
        if starting { return .word(facts.row.detail) }
        if panel.needing.contains(facts.id) { return .dot }
        if facts.children > 0 { return .count(facts.children) }
        return facts.agent.map { .mark(.line($0.icon), said: $0.said) } ?? .none
    }

    /// The chevron at its end, where it has sub-threads.
    private func disclosure(_ shows: Bool) -> Kit.Disclosure? {
        guard facts.children > 0 else { return nil }
        return Kit.Disclosure(open: shows, said: (SubThreadWords.show, SubThreadWords.hide), identifier: ShellIDs.threadDisclosure(facts.id), atEnd: true) {
            panel.setExpanded(facts.id, !shows)
        }
    }

    /// Its words for VoiceOver: its title and state, its agent's name, how many sub-threads it has, and that it is new.
    private var said: String {
        let parts = [facts.row.said, facts.agent?.said, facts.children > 0 ? SubThreadWords.count(facts.children) : nil, facts.row.new ? PanelWords.new : nil]
        return parts.compactMap(\.self).joined(separator: ", ")
    }

    private var glyph: Kit.RowGlyph {
        facts.row.status.map { .status($0.glyph, said: $0.said) } ?? .none
    }

    /// Mark done at its end on hover, or Reopen once done: its icon and tooltip change together (section 5, rule 4).
    private var done: Kit.RowAction {
        let item: ChannelsPanelModel.ThreadItem = facts.done ? .reopen : .markDone
        return Kit.RowAction(
            .symbol(facts.done ? .inbox : .archive), tip: facts.done ? PanelWords.reopen : PanelWords.markDone,
            offBecause: facts.marking == .underWay ? PanelWords.writing : nil
        ) { panel.act(item, on: facts) }
    }

    private var starting: Bool {
        if case .starting = facts.key { true } else { false }
    }
}
