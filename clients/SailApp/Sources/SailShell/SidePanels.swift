import Observation
import SailAPI
import SailControls
import SailLook
import SailSession
import SwiftUI

/// Home's side panel's rows and what its actions offer, fed from the store's change path (``ChannelsView``): each channel as the
/// server lists them, the one shown chosen, and whether New thread and New channel can act. A stream's event that changes none of
/// them re-evaluates none of its rows.
@Observable
@MainActor
package final class ChannelsPanelModel {
    package struct Row: Equatable, Identifiable, Sendable {
        package let id: String
        package let row: ChannelRow
    }

    package private(set) var rows: [Row] = []
    package private(set) var chosen: String?
    /// Why New thread does nothing now; nil while it writes one.
    package private(set) var newThreadOff: String? = PanelWords.chooseAChannel
    /// Whether New channel asks for one: while the store asks the server.
    package private(set) var createsChannels = false

    @ObservationIgnored var onChoose: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onNewThread: @MainActor () -> Void = {}
    @ObservationIgnored var onNewChannel: @MainActor () -> Void = {}

    package init() {}

    /// Its rows as `entries` say them, the row `chosen` chosen.
    package func show(_ entries: [SidebarEntry], chosen: String?) {
        let rows = entries.map { entry in
            switch entry {
            case let .channel(channel): Row(id: channel.id, row: ChannelRow(name: channel.name, unread: channel.unread, agentsPaused: channel.agentsPaused))
            case let .creating(clientID, name, unconfirmed): Row(id: clientID.rawValue, row: ChannelRow(name: name, pending: true, unconfirmed: unconfirmed))
            }
        }
        self.rows = rows
        self.chosen = chosen
    }

    /// What New thread and New channel offer now.
    package func offer(newThreadOff: String?, createsChannels: Bool) {
        self.newThreadOff = newThreadOff
        self.createsChannels = createsChannels
    }

    /// Whether a channel being created is listed, which a change of the connection may settle.
    package var listsACreation: Bool {
        rows.contains { $0.row.pending }
    }

    /// A row chosen: a channel being created cannot be.
    package func choose(_ id: String) {
        guard rows.first(where: { $0.id == id })?.row.pending == false else { return }
        onChoose(id)
    }
}

/// Terminals' side panel's rows, fed from this Mac's terminals' change path (``TerminalsView``): this Mac's name and its terminals,
/// the one shown chosen.
@Observable
@MainActor
package final class TerminalsPanelModel {
    package private(set) var mac = ""
    package private(set) var rows: [LocalTerminals.Row] = []
    package private(set) var chosen: String?

    /// A terminal's row chosen, and whether by the arrow keys, which leave the keys with the list.
    @ObservationIgnored var onChoose: @MainActor (String, _ byKeys: Bool) -> Void = { _, _ in }
    @ObservationIgnored var onClose: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onNewTerminal: @MainActor () -> Void = {}

    package init() {}

    package func show(mac: String, _ rows: [LocalTerminals.Row], chosen: String?) {
        self.mac = mac
        self.rows = rows
        self.chosen = chosen
    }
}

extension LocalTerminals.Row: Identifiable {
    package var id: String {
        session
    }
}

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

/// A group head in a side panel: its words in the eyebrow style, and an action at its end.
struct PanelHead<Action: View>: View {
    let words: String
    let action: Action
    @Environment(\.look) private var look
    @Environment(\.mono) private var mono

    init(_ words: String, @ViewBuilder action: () -> Action) {
        self.words = words
        self.action = action()
    }

    var body: some View {
        HStack(spacing: Look.Space.s) {
            Text(words)
                .font(mono.eyebrow)
                .kerning(mono.eyebrowKern)
                .textCase(.uppercase)
                .foregroundStyle(Color(look.textTertiary))
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            action
        }
        .padding(.leading, RowStyle.sidebar.leading + RowStyle.disclosureInk)
        .frame(height: RowStyle.sidebar.head)
    }
}

/// Channels' side panel: the company's name and New thread; Name this company in the title's place for an admin of a company the
/// server names none of; then the Channels head with New channel, and a row a channel.
struct ChannelsPanel: View {
    let shell: ShellModel
    let panel: ChannelsPanelModel
    let actions: any ShellActions

    var body: some View {
        SidePanelFrame {
            CompanyTitle(shell: shell, actions: actions)
        } action: {
            NewThreadButton(panel: panel)
        } rows: {
            ChannelRows(panel: panel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.channelsPanel)
    }
}

/// The panel's title: the company's name, or Name this company where the person may name it.
private struct CompanyTitle: View {
    let shell: ShellModel
    let actions: any ShellActions
    @Environment(\.look) private var look

    var body: some View {
        if shell.namesCompany {
            Button(CompanyWords.nameCompany) { actions.nameCompany() }
                .buttonStyle(.link)
                .font(.interface(.label))
                .accessibilityIdentifier(ShellIDs.nameCompany)
        } else {
            Text(shell.company.name)
                .font(.interface(.panelTitle))
                .foregroundStyle(Color(look.text))
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

private struct NewThreadButton: View {
    let panel: ChannelsPanelModel

    var body: some View {
        IconButton(.compose, label: ChannelWords.newThread, why: panel.newThreadOff) { panel.onNewThread() }
            .accessibilityIdentifier(ShellIDs.newThread)
    }
}

private struct ChannelRows: View {
    let panel: ChannelsPanelModel

    var body: some View {
        PanelHead(ShellWords.channels) {
            IconButton(.plus, label: ChannelWords.newChannel, side: Look.Size.controlRow, why: panel.createsChannels ? nil : PanelWords.notReached) { panel.onNewChannel() }
                .accessibilityIdentifier(ShellIDs.newChannel)
        }
        VStack(spacing: 0) {
            ForEach(panel.rows) { row in
                ChannelRowView(row: row.row, chosen: row.id == panel.chosen) { panel.choose(row.id) }
                    .accessibilityIdentifier(ShellIDs.channel(row.id))
            }
        }
        .listKeys(panel.rows.filter { !$0.row.pending }.map(\.id), chosen: panel.chosen) { panel.choose($0) }
    }
}

/// A channel's row: its sign and its name, in full ink and semibold while unread or chosen, the name before anything at its end:
/// Not confirmed, or its agents paused as the paused glyph, its words on hover and to VoiceOver; dimmed, and not to be chosen,
/// while it is being created.
private struct ChannelRowView: View {
    let row: ChannelRow
    let chosen: Bool
    let choose: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: choose) {
            HStack(spacing: Look.Space.s) {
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
                    StatusGlyphView(status.glyph, side: ButtonSize.mark)
                        .foregroundStyle(Color(look.textSecondary))
                        .help(status.said)
                }
            }
            .padding(.horizontal, RowStyle.sidebar.leading)
            .frame(height: RowStyle.sidebar.height)
        }
        .buttonStyle(TileStyle(chosen: chosen))
        .disabled(row.pending)
        .accessibilityLabel(row.said)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Terminals' side panel: Terminals and New terminal; then this Mac's name as a head and a two-line row a terminal.
struct TerminalsPanel: View {
    let panel: TerminalsPanelModel
    @Environment(\.look) private var look

    var body: some View {
        SidePanelFrame {
            Text(TerminalsWords.terminals)
                .font(.interface(.panelTitle))
                .foregroundStyle(Color(look.text))
                .accessibilityAddTraits(.isHeader)
        } action: {
            IconButton(.plus, label: TerminalsWords.newTerminal) { panel.onNewTerminal() }
                .accessibilityIdentifier(ShellIDs.newTerminal)
        } rows: {
            PanelHead(panel.mac) { EmptyView() }
            VStack(spacing: 0) {
                ForEach(panel.rows) { row in
                    TerminalRowView(row: row, chosen: row.session == panel.chosen, panel: panel)
                        .accessibilityIdentifier(ShellIDs.terminal(row.session))
                }
            }
            .listKeys(panel.rows.map(\.session), chosen: panel.chosen) { panel.onChoose($0, true) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.terminalsPanel)
    }
}

/// A terminal's row: its title over where it is and how it ended, its Close at its end under the pointer and in its menu.
private struct TerminalRowView: View {
    let row: LocalTerminals.Row
    let chosen: Bool
    let panel: TerminalsPanelModel
    @Environment(\.look) private var look
    @State private var hovering = false

    var body: some View {
        Button { panel.onChoose(row.session, false) } label: {
            HStack(spacing: Look.Space.s) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.title)
                        .font(.interface(chosen ? .labelStrong : .label))
                        .foregroundStyle(Color(look.text))
                    Text(row.detail)
                        .font(.interface(.small))
                        .foregroundStyle(Color(look.textSecondary))
                }
                .lineLimit(1)
                .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, RowStyle.sidebar.leading)
            .frame(height: ShellMeasure.terminalRow)
        }
        .buttonStyle(TileStyle(chosen: chosen))
        .overlay(alignment: .trailing) {
            if hovering {
                IconButton(.close, label: TerminalsWords.close, side: Look.Size.controlRow) { panel.onClose(row.session) }
                    .padding(.trailing, RowStyle.sidebar.leading)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu { Button(TerminalsWords.close) { panel.onClose(row.session) } }
        .accessibilityLabel("\(row.title), \(row.detail)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityAction(named: TerminalsWords.close) { panel.onClose(row.session) }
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

/// Why a side panel's action does nothing now, each once.
package enum PanelWords {
    package static let chooseAChannel = "Choose a channel first.", notReached = "Sail is not reaching your control plane."
}
