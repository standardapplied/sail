import SailAPI
import SailControls
import SailLook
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

/// The lines under the Channels head, walked by the keys: ↑ and ↓ choose, → and ← open and close a channel. A channel's threads
/// being read stand as a skeleton of three thread rows (``Kit/Loader``); the rows that take its place fade in where it showed.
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
                    ThreadRowView(facts: facts, panel: panel).transition(Kit.arrival(arrived.contains(ChannelsPanelModel.noteID(channel))))
                case let .note(note) where note.loading:
                    Kit.Loader(Self.threads, waitsOn: PanelWords.waitingForServer, said: note.words, identifier: note.id) { arrived.insert(note.id) }
                        .onDisappear { DispatchQueue.main.async { arrived.remove(note.id) } }
                case let .note(note):
                    Kit.RowNote(note.words, level: note.level ?? (note.id == ChannelsPanelModel.noticeID ? 0 : 1), failed: note.failed, action: note.action, identifier: note.id, press: note.press == nil ? nil : { panel.press(note) })
                        .transition(Kit.arrival(arrived.contains(note.id)))
                }
            }
        }
        .listKeys(panel.walked, chosen: panel.keyed, asked: panel.keysAsked, titles: panel.titles, leave: panel.onLeave, editing: panel.renaming != nil) {
            panel.choose($0)
        }
        .foldKeys { panel.fold($0) }
        .onKey(Keys.chord(.rename)) { panel.renaming == nil && panel.keyedChannel.map { panel.beginRename($0) } != nil }
        .onKey(Keys.chord(.markAllRead)) { panel.renaming == nil && panel.keyedChannel.map { panel.act(.readAll, on: $0) } != nil }
    }

    /// A channel's threads being read: three thread rows, one level in.
    static let threads = Array(repeating: SkeletonRow.list(level: 1, glyph: true), count: 3)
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

/// A thread's row (level 1) under its channel: its state's glyph, its word on hover; its title, 600 while unread or needing the
/// person; a thread not started says so at its end and offers Ask again or Discard in its ⋯.
private struct ThreadRowView: View {
    let facts: ThreadRowFacts
    let panel: ChannelsPanelModel

    var body: some View {
        let menu = ChannelsPanelModel.menu(facts)
        Kit.ListRow(
            facts.row.title, glyph: glyph, accessory: starting ? .word(facts.row.detail) : .none,
            actions: (starting ? [] : [done]) + (menu.isEmpty ? [] : [.more(menu, tip: PanelWords.threadActions) { chosen in
                if let item = ChannelsPanelModel.ThreadItem(rawValue: chosen) { panel.act(item, on: facts) }
            }]),
            level: 1, selected: panel.keyed == facts.id, emphasised: facts.row.new || facts.rank == 0,
            press: { panel.choose(facts.id) }
        )
            .accessibilityLabel(facts.row.new ? "\(facts.row.said), \(PanelWords.new)" : facts.row.said)
            .accessibilityIdentifier(ShellIDs.thread(facts.id))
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
