import AppKit
import Observation
import SailAPI
import SailControls
import SailLook
import SailSession
import SwiftUI

/// A destination's side panel (DESIGN-SYSTEM.md section 4) on the panel's ground: a title row, the destination's title and its
/// one quiet action at the row's end, and under it the destination's rows, which scroll.
struct SidePanelFrame<Title: View, Action: View, Rows: View>: View {
    let title: Title
    let action: Action
    let rows: Rows
    @Environment(\.look) private var look

    init(@ViewBuilder title: () -> Title, @ViewBuilder action: () -> Action, @ViewBuilder rows: () -> Rows) {
        self.title = title()
        self.action = action()
        self.rows = rows()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Look.Space.s) {
                title
                Spacer(minLength: 0)
                action
            }
            .padding(.leading, RowStyle.sidebarHead)
            .padding(.trailing, RowStyle.sidebar.margin)
            .frame(height: Look.Size.bar)
            Scrolls { rows }
                .padding(.horizontal, RowStyle.sidebar.margin)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(look.panel))
    }
}

/// A side panel's title: the destination's name in the panel title's style.
struct PanelTitle: View {
    let words: String
    @Environment(\.look) private var look

    init(_ words: String) {
        self.words = words
    }

    var body: some View {
        Text(words)
            .font(.interface(.panelTitle))
            .foregroundStyle(Color(look.text))
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A group head in a side panel: its words in the eyebrow style, and an action at its end.
struct PanelHead<Action: View>: View {
    let words: String
    let action: Action

    init(_ words: String, @ViewBuilder action: () -> Action) {
        self.words = words
        self.action = action()
    }

    var body: some View {
        HStack(spacing: Look.Space.s) {
            Eyebrow(words)
            Spacer(minLength: 0)
            action
        }
        .padding(.leading, RowStyle.sidebar.leading + RowStyle.disclosureInk)
        .frame(height: RowStyle.sidebar.head)
    }
}

/// Channels' side panel: the company's name, Sail while the server names none, as plain title text, and New thread; for an admin of
/// a company the server names none of, one quiet line under it, Name this company, gone once it is named; then the Channels head
/// with New channel, and a row a channel.
struct ChannelsPanel: View {
    let shell: ShellModel
    let panel: ChannelsPanelModel
    let actions: any ShellActions

    var body: some View {
        SidePanelFrame {
            PanelTitle(shell.company.name)
                .accessibilityIdentifier(ShellIDs.homeTitle)
        } action: {
            NewThreadButton(panel: panel)
        } rows: {
            if shell.namesCompany { NameCompanyLine(actions: actions) }
            ChannelRows(panel: panel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.channelsPanel)
    }
}

/// Name this company, under the title for an admin while the company has no name: its words in the small style and the secondary
/// ink, a chevron after them, opening Configure ▸ Company with its name typed over.
private struct NameCompanyLine: View {
    let actions: any ShellActions
    @Environment(\.look) private var look

    var body: some View {
        Button { actions.nameCompany() } label: {
            HStack(spacing: Look.Space.xs) {
                Text(CompanyWords.nameCompany)
                LineIconView(.right, side: RowStyle.disclosure)
                Spacer(minLength: 0)
            }
            .font(.interface(.small))
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, RowStyle.sidebar.leading)
            .frame(height: RowStyle.sidebar.head)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CompanyWords.nameCompany)
        .accessibilityIdentifier(ShellIDs.nameCompany)
    }
}

private struct NewThreadButton: View {
    let panel: ChannelsPanelModel

    var body: some View {
        Kit.IconButton(.line(.compose), tip: ChannelWords.newThread, offBecause: panel.newThreadOff) { panel.onNewThread() }
            .accessibilityIdentifier(ShellIDs.newThread)
    }
}

private struct ChannelRows: View {
    let panel: ChannelsPanelModel

    var body: some View {
        PanelHead(ShellWords.channels) {
            Kit.IconButton(.line(.plus), tip: ChannelWords.newChannel, size: .row, offBecause: panel.createsChannels ? nil : PanelWords.notReached) { panel.onNewChannel() }
                .accessibilityIdentifier(ShellIDs.newChannel)
        }
        VStack(spacing: 0) {
            ForEach(panel.lines) { line in
                switch line {
                case let .channel(id, row, open):
                    ChannelRowView(row: row, open: open, chosen: id == panel.keyed, toggle: { panel.setOpen(id, !open) }) { panel.choose(id) }
                        .accessibilityIdentifier(ShellIDs.channel(id))
                case let .thread(facts, _):
                    ThreadRowView(facts: facts, chosen: facts.id == panel.keyed, panel: panel)
                        .accessibilityIdentifier(ShellIDs.thread(facts.id))
                case let .note(note):
                    NoteRowView(note: note) { panel.press(note) }
                }
            }
        }
        .listKeys(panel.walked, chosen: panel.keyed, asked: panel.keysAsked) { panel.choose($0) }
        .foldKeys { panel.fold($0) }
    }
}

/// A channel's row: its disclosure, its sign and its name, in full ink and semibold while unread or chosen, the name before anything
/// at its end: Not confirmed, or its agents paused as the paused glyph, its words on hover and to VoiceOver; dimmed, and not to be
/// chosen, while it is being created, when it has no disclosure.
private struct ChannelRowView: View {
    let row: ChannelRow
    let open: Bool
    let chosen: Bool
    let toggle: () -> Void
    let choose: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: choose) {
            HStack(spacing: RowStyle.gap) {
                Disclosure(open: open, shown: !row.pending, toggle: toggle)
                LineIconView(.channel, side: ButtonSize.mark)
                    .foregroundStyle(Color(look.textSecondary))
                Text(row.name)
                    .font(.interface(row.style(strong: chosen)))
                    .foregroundStyle(Color(row.ink(strong: chosen, look: look)))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if let note = row.note {
                    Text(note).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).lineLimit(1)
                } else if let status = row.status {
                    GlyphView(status.glyph, side: ButtonSize.mark)
                        .tip(status.said)
                }
            }
            .padding(.horizontal, RowStyle.sidebar.leading)
            .frame(height: RowStyle.sidebar.height)
        }
        .buttonStyle(TileStyle(chosen: chosen))
        .disabled(row.pending)
        .accessibilityLabel(row.said)
        .accessibilityValue(row.pending ? "" : open ? PanelWords.expanded : PanelWords.collapsed)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityAction(named: open ? PanelWords.collapse : PanelWords.expand, toggle)
    }
}

/// A channel's chevron in the disclosure's slot: down while its threads show, toward the reading direction while they do not (the
/// icon mirrors right to left); a
/// click on it opens or closes them, and chooses nothing. A row with none keeps its slot.
private struct Disclosure: View {
    let open: Bool
    let shown: Bool
    let toggle: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        if shown {
            LineIconView(open ? .down : .right, side: RowStyle.disclosure)
                .foregroundStyle(Color(look.textTertiary))
                .frame(width: RowStyle.disclosure, height: RowStyle.sidebar.height)
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
                .accessibilityHidden(true)
        } else {
            Color.clear.frame(width: RowStyle.disclosure, height: RowStyle.disclosure)
        }
    }
}

/// A thread's row under its channel, in from the channel's name: its state's glyph, its slot kept, and its title, at full weight while
/// unread or chosen; its state's word on hover and to VoiceOver. A thread not started says so at its end and offers Ask again or
/// Discard in its menu.
private struct ThreadRowView: View {
    let facts: ThreadRowFacts
    let chosen: Bool
    let panel: ChannelsPanelModel
    @Environment(\.look) private var look

    var body: some View {
        Button { panel.choose(facts.id) } label: {
            HStack(spacing: RowStyle.gap) {
                Group {
                    if let status = facts.row.status {
                        GlyphView(status.glyph, side: StatusGlyph.side)
                            .tip(status.said)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: StatusGlyph.side, height: StatusGlyph.side)
                Text(facts.row.title)
                    .font(.interface(facts.row.new || chosen ? .labelStrong : .label))
                    .foregroundStyle(Color(facts.row.new || chosen ? look.text : look.textSecondary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if case .starting = facts.key {
                    Text(facts.row.detail).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).lineLimit(1)
                }
            }
            .padding(.leading, RowStyle.sidebar.leading + RowStyle.disclosure + RowStyle.gap)
            .padding(.trailing, RowStyle.sidebar.leading)
            .frame(height: RowStyle.sidebar.height)
        }
        .buttonStyle(TileStyle(chosen: chosen))
        .contextMenu {
            if let offer = facts.offer, case let .starting(sent) = facts.key {
                Button(offer == .askAgain ? ThreadWords.askAgain : ThreadWords.discard) { panel.onOffer(sent, offer) }
            }
        }
        .accessibilityLabel(facts.row.new ? "\(facts.row.said), \(PanelWords.new)" : facts.row.said)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// A quiet line under a channel, or in place of every channel's threads (``PanelNote``), in from the channel's name.
private struct NoteRowView: View {
    let note: ChannelsPanelModel.Note
    let press: () -> Void

    var body: some View {
        PanelNote(words: note.words, failed: note.failed, action: note.action, id: note.id, press: note.press == nil ? nil : press)
            .padding(.leading, RowStyle.sidebar.leading + RowStyle.disclosure + RowStyle.gap)
            .padding(.trailing, RowStyle.sidebar.leading)
    }
}

/// A side panel's quiet line: its words in the detail's style, in the error's ink where something failed, a row's height at least;
/// one that acts is a link, its words where it names no action, else its action after them.
struct PanelNote: View {
    let words: String
    let failed: Bool
    let action: String?
    let id: String
    let press: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let press, action == nil {
                NoteLink(words: words, id: id, press: press)
            } else {
                Text(words)
                    .font(.interface(.small))
                    .foregroundStyle(failed ? Color(look.error) : Color(look.textTertiary))
                if let action, let press {
                    NoteLink(words: action, id: id, press: press)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: RowStyle.sidebar.height, alignment: .leading)
    }
}

/// A note's action: its words in the link's ink.
private struct NoteLink: View {
    let words: String
    let id: String
    let press: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: press) {
            Text(words)
                .font(.interface(.small))
                .foregroundStyle(Color(look.text))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .accessibilityIdentifier(id)
    }
}

/// Terminals' side panel: Terminals and New terminal; then two sections, each under a head that folds it: This Mac (its name on the
/// head's hover) and a row a terminal; then, signed in, the Cloud: each running thread computer under a quiet head that is no row,
/// `# channel › thread`, and its sessions under it, in from it with a terminal's glyph; or the one line that says they load, there
/// are none, or why they could not be read with Try again. The one row chosen is the one the main surface shows; F2 renames it.
struct TerminalsPanel: View {
    let panel: TerminalsPanelModel

    var body: some View {
        SidePanelFrame {
            PanelTitle(TerminalsWords.terminals)
        } action: {
            Kit.IconButton(.line(.plus), tip: TerminalsWords.newTerminal) { panel.onNewTerminal() }
                .accessibilityIdentifier(ShellIDs.newTerminal)
        } rows: {
            VStack(alignment: .leading, spacing: 0) {
                FoldHead(words: TerminalsWords.thisMac, tip: panel.mac, section: .mac, panel: panel)
                if !panel.folded.contains(.mac) {
                    ForEach(panel.rows) { row in
                        TerminalRowView(row: row, chosen: panel.isChosen(row.session), panel: panel)
                            .accessibilityIdentifier(ShellIDs.terminal(row.session))
                    }
                }
                CloudSection(panel: panel)
            }
            .listKeys(panel.walked, chosen: panel.chosen, asked: panel.keysAsked) { panel.walk(to: $0) }
            .onKeyPress(renameKey) {
                guard let chosen = panel.chosen else { return .ignored }
                panel.beginRename(chosen)
                return .handled
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.terminalsPanel)
    }
}

/// F2, which renames the row chosen, as the Finder's Return does.
private let renameKey = KeyEquivalent("\u{F705}")

/// A section's head: its words in the eyebrow style and the chevron after them, down while its rows show; a click folds or opens it.
/// Its whole name, where it has one apart from its words (this Mac's), on hover.
private struct FoldHead: View {
    let words: String
    let tip: String?
    let section: TerminalsPanelModel.Section
    let panel: TerminalsPanelModel
    @Environment(\.look) private var look

    var body: some View {
        let open = !panel.folded.contains(section)
        Button { panel.fold(section) } label: {
            HStack(spacing: Look.Space.xs) {
                Eyebrow(words)
                LineIconView(open ? .down : .right, side: RowStyle.disclosure)
                    .foregroundStyle(Color(look.textTertiary))
                Spacer(minLength: 0)
            }
            .padding(.leading, RowStyle.sidebar.leading + RowStyle.disclosureInk)
            .frame(height: RowStyle.sidebar.head)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(tip)
        .accessibilityLabel(words)
        .accessibilityValue(open ? PanelWords.expanded : PanelWords.collapsed)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(ShellIDs.terminalsSection(section.rawValue))
    }
}

/// A row's two lines where the second informs, else its title alone on a one-line row: the title strong while chosen, a field while
/// it is renamed; leading `glyph` where it has one.
private struct RowWords: View {
    let id: String
    let title: String
    let detail: String?
    let chosen: Bool
    let panel: TerminalsPanelModel
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RenamedTitle(id: id, title: title, style: chosen ? .labelStrong : .label, panel: panel)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textSecondary))
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// How tall its row stands: two lines where the second shows.
    static func height(_ detail: String?) -> Double {
        (detail ?? "").isEmpty ? RowStyle.sidebar.height : ShellMeasure.twoLineRow
    }
}

/// Every terminal row's content, this Mac's and the Cloud's alike: a terminal's glyph, in from its head, then its words.
private struct TerminalLine: View {
    let id: String
    let title: String
    let detail: String?
    let chosen: Bool
    let panel: TerminalsPanelModel
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: RowStyle.gap) {
            LineIconView(.terminal, side: ButtonSize.mark)
                .foregroundStyle(Color(look.textTertiary))
            RowWords(id: id, title: title, detail: detail, chosen: chosen, panel: panel)
                .layoutPriority(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, RowStyle.sidebar.leading + RowStyle.disclosure)
        .padding(.trailing, RowStyle.sidebar.leading)
        .frame(height: RowWords.height(detail))
    }
}

/// A terminal's row: its title, over its folder where that is not the home and how it ended, its Close at its end under the pointer
/// and in its menu; its title a field while it is renamed.
private struct TerminalRowView: View {
    let row: LocalTerminals.Row
    let chosen: Bool
    let panel: TerminalsPanelModel
    @State private var hovering = false

    var body: some View {
        RowPress(id: row.session, chosen: chosen, panel: panel) {
            TerminalLine(id: row.session, title: row.title, detail: row.detail, chosen: chosen, panel: panel)
        }
        .overlay(alignment: .trailing) {
            if hovering, panel.renaming != row.session {
                Kit.IconButton(.line(.close), tip: TerminalsWords.close, size: .row) { panel.onClose(row.session) }
                    .padding(.trailing, RowStyle.sidebar.leading)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button(TerminalsWords.rename) { panel.beginRename(row.session) }
            Button(TerminalsWords.close) { panel.onClose(row.session) }
        }
        .accessibilityLabel(row.detail.isEmpty ? row.title : "\(row.title), \(row.detail)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityAction(named: TerminalsWords.rename) { panel.beginRename(row.session) }
        .accessibilityAction(named: TerminalsWords.close) { panel.onClose(row.session) }
    }
}

/// A row pressed on its tile: each click acts at once, and a double-click then renames the row its first click chose
/// (``TerminalsPanelModel/clicked(_:count:)``). While its title is renamed, its content alone, which a click in the field does not
/// press.
private struct RowPress<Content: View>: View {
    let id: String
    let chosen: Bool
    let panel: TerminalsPanelModel
    @ViewBuilder let content: Content

    var body: some View {
        if panel.renaming == id {
            content
        } else {
            Button { panel.clicked(id, count: 1) } label: { content }
                .buttonStyle(TileStyle(chosen: chosen))
                .simultaneousGesture(TapGesture(count: 2).onEnded { panel.clicked(id, count: 2) })
        }
    }
}

/// A row's title, or, while its row is renamed, the field holding it.
private struct RenamedTitle: View {
    let id: String
    let title: String
    let style: NSFont.InterfaceStyle
    let panel: TerminalsPanelModel
    @Environment(\.look) private var look

    var body: some View {
        if panel.renaming == id {
            Kit.RenameField(title) { panel.endRename(id, typed: $0) }
        } else {
            Text(title)
                .font(.interface(style))
                .foregroundStyle(Color(look.text))
        }
    }
}

/// The Cloud's section, signed in: its head, then, open, each computer under its quiet head and a row a session; or the one line
/// saying they load, there are none, or, in the error's ink, why they could not be read, with Try again.
private struct CloudSection: View {
    let panel: TerminalsPanelModel

    var body: some View {
        if panel.cloud != .signedOut {
            FoldHead(words: TerminalsWords.cloud, tip: nil, section: .cloud, panel: panel)
            if !panel.folded.contains(.cloud) { rows }
        }
    }

    @ViewBuilder private var rows: some View {
        switch panel.cloud {
        case .signedOut:
            EmptyView()
        case .loading:
            note(TerminalsWords.loading)
        case let .failed(why):
            PanelNote(words: why, failed: true, action: Said.tryAgain, id: ShellIDs.cloudNote, press: { panel.refresh() })
                .padding(.horizontal, RowStyle.sidebar.leading)
        case let .listed(groups) where groups.isEmpty:
            note(TerminalsWords.noneInTheCloud)
        case let .listed(groups):
            ForEach(groups) { group in
                CloudHead(group: group)
                ForEach(group.rows) { row in
                    CloudRowView(row: row, panel: panel)
                        .accessibilityIdentifier(ShellIDs.cloudTerminal(row.id))
                }
            }
        }
    }

    private func note(_ words: String) -> some View {
        PanelNote(words: words, failed: false, action: nil, id: ShellIDs.cloudNote, press: nil)
            .padding(.horizontal, RowStyle.sidebar.leading)
    }
}

/// A Cloud computer's head, which is no row: `# channel › thread` in the small style and the tertiary ink, cut at its end, the
/// whole of it on hover and to VoiceOver; it takes no click and lights under no pointer.
private struct CloudHead: View {
    let group: TerminalsPanelModel.CloudGroup
    @Environment(\.look) private var look

    var body: some View {
        Text(group.said)
            .font(.interface(.small))
            .foregroundStyle(Color(look.textTertiary))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, RowStyle.sidebar.leading)
            .frame(height: RowStyle.sidebar.head)
            .tip(group.said)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(group.said)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A Cloud session's row (``TerminalLine``): its title, over what it runs or Open elsewhere
/// where that informs, and why the server refused its rename under it. A click shows its session in the main surface; a
/// double-click, F2 or its menu renames it.
private struct CloudRowView: View {
    let row: TerminalsPanelModel.CloudRow
    let panel: TerminalsPanelModel
    @Environment(\.look) private var look

    var body: some View {
        let chosen = panel.isChosen(row.id)
        VStack(alignment: .leading, spacing: 0) {
            RowPress(id: row.id, chosen: chosen, panel: panel) {
                TerminalLine(id: row.id, title: row.title, detail: row.detail, chosen: chosen, panel: panel)
            }
            if let refused = panel.refused, refused.row == row.id {
                Text(refused.why)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.error))
                    .padding(.horizontal, RowStyle.sidebar.leading)
            }
        }
        .contextMenu { Button(TerminalsWords.rename) { panel.beginRename(row.id) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.detail.map { "\(row.title), \($0)" } ?? row.title)
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { panel.clicked(row.id, count: 1) }
        .accessibilityAction(named: TerminalsWords.rename) { panel.beginRename(row.id) }
    }
}

/// The side panel's trailing edge as its divider (DESIGN.md, "Dividers"): an invisible strip centred on the hairline that takes
/// the pointer with the left-right resize cursor; a drag resizes the panel from where it began, in whole points, between its least
/// and most, the width kept once it ends, and a click that moves nothing keeps nothing; a double-click puts its standard back;
/// VoiceOver nudges it.
struct SidePanelDivider: View {
    let shell: ShellModel
    @Environment(\.layoutDirection) private var direction
    @State private var began: Double?

    var body: some View {
        Color.clear
            .frame(width: DividerMeasure.hit)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: .trailing))
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { drag in
                        guard began != nil || drag.translation.width != 0 else { return }
                        let from = began ?? shell.sidePanelWidth
                        began = from
                        shell.dragSidePanel(from: from, by: Double(drag.translation.width), rightToLeft: direction == .rightToLeft)
                    }
                    .onEnded { _ in
                        if began != nil { shell.keepSidePanelWidth() }
                        began = nil
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { shell.resetSidePanel() })
            .offset(x: DividerMeasure.hit / 2)
            .accessibilityElement()
            .accessibilityLabel(ShellWords.sidePanelWidth)
            .accessibilityValue("\(Int(shell.sidePanelWidth))")
            .accessibilityAdjustableAction { step in shell.nudgeSidePanel(step == .increment ? 1 : -1) }
            .accessibilityIdentifier(ShellIDs.sidePanelDivider)
    }
}

/// What the side panels say, each once.
package enum PanelWords {
    package static let chooseAChannel = "Choose a channel first.", notReached = "Sail is not reaching your control plane."
    package static let loading = "Loading…", noThreads = "No threads yet", cannotList = "Sail can’t list the threads"
    package static let readFailed = "Threads could not be read. Try again.", showMore = "Show more", new = "new"
    package static let expand = "Expand", collapse = "Collapse", expanded = "Expanded", collapsed = "Collapsed"
}
