import SailAPI
import SailControls
import SailLook
import SailPanels
import SwiftUI

/// Terminals' side panel (DESIGN-SYSTEM.md section 6, Terminals), built from the kit on the panel's ground: its title row, with no
/// action; This Mac, folding, the Mac's name on its tooltip, its head's `+` a menu (New terminal, New terminal in folder…), a
/// one-line row a terminal, and under them why a folder chosen made none; then, signed in,
/// the Cloud, folding, its head's `+` New workspace, each thread sandbox of the person's the kit lists (``SailPanels/CloudTerminalsModel/sandboxes``) under its sub-head
/// (``CloudHead``) and its sessions one line each one level in under it, or the one line that says they load, there are none, or why
/// they could not be read with Try again. The one row chosen is the terminal the main surface shows; a click shows it there, a double-click, F2 or its menu
/// renames it.
struct TerminalsPanel: View {
    let panel: TerminalsPanelModel
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Kit.PanelTitleRow(TerminalsWords.terminals)
            Scrolls {
                VStack(spacing: 0) {
                    Kit.Section(
                        TerminalsWords.thisMac, action: newTerminal, folded: folded(.mac), identifier: ShellIDs.terminalsSection(TerminalsPanelModel.Section.mac.rawValue),
                        tip: panel.mac.isEmpty ? nil : panel.mac
                    ) {
                        ForEach(panel.rows) { row in LocalRowView(row: row, panel: panel) }
                        if let note = panel.macNote {
                            Kit.RowNote(note, level: 0, failed: true, identifier: ShellIDs.macNote)
                        }
                    }
                    if panel.cloud.state != .signedOut {
                        Kit.Section(TerminalsWords.cloud, action: newWorkspace, folded: folded(.cloud), identifier: ShellIDs.terminalsSection(TerminalsPanelModel.Section.cloud.rawValue)) {
                            CloudLines(panel: panel)
                        }
                        .padding(.top, SectionMeasure.above)
                    }
                }
                .listKeys(panel.walked, chosen: panel.chosen, asked: panel.keysAsked, titles: panel.titles, leave: panel.onLeave, editing: panel.renaming != nil) { panel.walk(to: $0) }
                .onKeyPress(renameKey) {
                    guard let chosen = panel.chosen else { return .ignored }
                    panel.beginRename(chosen)
                    return .handled
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(look.panel))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.terminalsPanel)
    }

    /// This Mac's `+`: its menu, New terminal (⌘T) and New terminal in folder…, beside it.
    private var newTerminal: Kit.RowAction {
        .menu(.symbol(.plus), tip: TerminalsWords.newTerminal, items: panel.newMenu) { id in TerminalsPanelModel.NewItem(rawValue: id).map(panel.new) }
    }

    /// The Cloud's `+`: New workspace, for who may write; off, saying why, while the server is not reached.
    private var newWorkspace: Kit.RowAction? {
        guard panel.offersWorkspaces else { return nil }
        return Kit.RowAction(.symbol(.plus), tip: NewWorkspaceWords.newWorkspace, offBecause: panel.newWorkspaceOff) { panel.onNewWorkspace() }
    }

    private func folded(_ section: TerminalsPanelModel.Section) -> Binding<Bool> {
        Binding(get: { panel.folded.contains(section) }, set: { if $0 != panel.folded.contains(section) { panel.fold(section) } })
    }
}

extension LocalTerminals.Row {
    /// What its glyph column shows (DESIGN-SYSTEM.md section 6, Terminals): ended, the stopped glyph; else the program running in
    /// it, the shell's the terminal's.
    var glyph: Kit.RowGlyph {
        ended ? .status(.stopped, said: TerminalsWords.ended) : .mark(.line(program.icon), said: program.said)
    }
}

extension TerminalAttention {
    /// The glyph a row whose terminal wants the person leads with, over the mark of what runs in it (DESIGN-SYSTEM.md section 6,
    /// Terminals): `Needs you`, or `Failed` for work that failed.
    var glyph: Kit.RowGlyph {
        .status(status.glyph, said: status.said)
    }
}

extension LocalTerminals.Row {
    /// Its glyph where its terminal wants the person for `wanted`: ended, the stopped glyph still; else what wants them, else the
    /// program's mark.
    func glyph(wanted: TerminalAttention?) -> Kit.RowGlyph {
        ended ? glyph : wanted?.glyph ?? glyph
    }

    /// What it says at its end: Ended; else what its terminal wants the person for, in its folder's place; else its folder, which
    /// gives way to the title.
    func accessory(wanted: TerminalAttention?) -> Kit.RowAccessory {
        if ended { return .word(mark) }
        if let wanted { return .word(wanted.said) }
        return mark.isEmpty ? .none : .path(mark)
    }
}

extension CloudTerminalsModel.Row {
    /// Its glyph: what its terminal wants the person for, else the mark of what runs in it.
    func glyph(wanted: TerminalAttention?) -> Kit.RowGlyph {
        wanted?.glyph ?? .mark(.line(program.icon), said: program.said)
    }

    /// What it says at its end: Open elsewhere while another client holds it; else what its terminal wants the person for.
    func accessory(wanted: TerminalAttention?) -> Kit.RowAccessory {
        (listedDetail ?? wanted?.said).map { .word($0) } ?? .none
    }
}

/// F2, which renames the row chosen.
private let renameKey = KeyEquivalent(Character(Keys.chord(.rename).key))

/// One of this Mac's terminals (one line): the program running in it (``ProgramMark``), or, ended, the stopped glyph; its title; at
/// its end its folder (`~/a/b`, none for the home), giving way to the title from its head, or Ended; under the pointer Close alone.
/// While its terminal wants the person (``TerminalAlerts``): the `Needs you` glyph (`Failed` for work that failed) over its program's
/// mark, its title strong, and what it wants in its folder's place, said to VoiceOver after its title.
/// A double-click on its title renames it, its right-click menu offers Rename, Split Right, Split Down and Close. Its title is a field
/// while it is renamed.
private struct LocalRowView: View {
    let row: LocalTerminals.Row
    let panel: TerminalsPanelModel

    var body: some View {
        let wanted = row.ended ? nil : panel.wants(row.session)
        Kit.ListRow(
            row.title, glyph: row.glyph(wanted: wanted), accessory: row.accessory(wanted: wanted),
            actions: panel.renaming == row.session ? [] : [Kit.RowAction(.symbol(.close), tip: TerminalsWords.close) { panel.onClose(row.session) }],
            selected: panel.isChosen(row.session), emphasised: wanted != nil, rename: renaming, context: (panel.menu(row.session), { id in TerminalsPanelModel.RowItem(rawValue: id).map { panel.act($0, on: row.session) } }),
            again: { panel.clicked(row.session, count: 2) }, press: { panel.clicked(row.session, count: 1) }
        )
        .accessibilityAction(named: TerminalsWords.rename) { panel.beginRename(row.session) }
        .accessibilityAction(named: TerminalsWords.splitRight) { panel.act(.splitRight, on: row.session) }
        .accessibilityAction(named: TerminalsWords.splitDown) { panel.act(.splitDown, on: row.session) }
        .accessibilityValue(wanted?.said ?? "")
        .accessibilityIdentifier(ShellIDs.terminal(row.session))
    }

    private var renaming: ((String?) -> Void)? {
        panel.renaming == row.session ? { panel.endRename(row.session, typed: $0) } : nil
    }
}

/// The Cloud section's lines: each sandbox's sub-head at the section's rows' edge, 4 over each but the first, and its sessions one
/// level in under it, or one quiet line.
private struct CloudLines: View {
    let panel: TerminalsPanelModel
    /// The skeleton of its read showed, so what takes its place fades in.
    @State private var arrived = false

    var body: some View {
        switch panel.cloud.state {
        case .signedOut:
            EmptyView()
        case .loading:
            Kit.Loader(Self.reading, waitsOn: PanelWords.waitingForServer, said: TerminalsWords.loading, identifier: ShellIDs.cloudNote) { arrived = true }
                .onDisappear { DispatchQueue.main.async { arrived = false } }
        case let .failed(why):
            Kit.RowNote(why, level: 0, failed: true, action: Said.tryAgain, identifier: ShellIDs.cloudNote) { panel.refresh() }.transition(Kit.arrival(arrived))
        case let .listed(groups) where groups.isEmpty:
            Kit.RowNote(TerminalsWords.noneInTheCloud, level: 0, identifier: ShellIDs.cloudNote).transition(Kit.arrival(arrived))
        case let .listed(groups):
            ForEach(groups) { group in
                CloudHead(group: group, panel: panel)
                    .padding(.top, group.id == groups.first?.id ? 0 : SectionMeasure.subHeadAbove)
                    .transition(Kit.arrival(arrived))
                ForEach(group.rows) { row in CloudRowView(row: row, panel: panel).transition(Kit.arrival(arrived)) }
            }
        }
    }

    /// The Cloud being read: a sub-head and two sessions one level in.
    static let reading: [SkeletonRow] = [.subHead, .list(level: 1, glyph: true), .list(level: 1, glyph: true)]
}

/// A thread sandbox's sub-head (`# channel › thread`, a label at the rows' edge): its thread's state after its words; at its end how
/// it stands (`Kept`, `Stopped`, `Kept · Stopped`, `Starting…`; nothing for one that only runs), and in its place under the pointer
/// Start while it is stopped, `+` while it runs; what it was made from and where it is on its tooltip; its menu, whose items VoiceOver
/// hears as its actions. Why the last thing asked of it did not take stands under it, in the server's words, until it is dismissed.
private struct CloudHead: View {
    let group: CloudTerminalsModel.Group
    let panel: TerminalsPanelModel

    var body: some View {
        let offered = panel.action(of: group), menu = panel.menu(of: group)
        VStack(spacing: 0) {
            Kit.SubHead(
                mark: group.status.map { ($0.glyph, $0.said) }, lead: group.channelSaid, title: group.title, word: group.stands, more: group.place,
                action: offered == .newSession ? Kit.RowAction(.symbol(.plus), tip: TerminalsWords.newSession) { panel.act(.newSession, on: group) } : nil,
                button: offered == .start ? Kit.RowButton(CloudTerminalsWords.start, identifier: ShellIDs.cloudStart(group.id)) { panel.act(.start, on: group) } : nil,
                context: (menu, { id in TerminalsPanelModel.HeadItem(rawValue: id).map { panel.act($0, on: group) } })
            )
            .accessibilityActions {
                ForEach(menu.compactMap(\.choice).filter(\.enabled)) { choice in
                    SwiftUI.Button(choice.title) { TerminalsPanelModel.HeadItem(rawValue: choice.id).map { panel.act($0, on: group) } }
                }
            }
            .accessibilityIdentifier(ShellIDs.cloudThread(group.id))
            if let refusal = group.refusal {
                Kit.RowNote(refused: refusal.problem.said, remedy: refusal.problem.remedy, level: 0, identifier: ShellIDs.cloudRefusal(group.id)) {
                    panel.cloud.dismissRefusal(thread: group.id)
                }
            }
        }
    }
}

/// A Cloud session's row (level 1, one line): the mark of what runs in it (its host's report, else its harness's, else the terminal's), its title, at its end Open elsewhere while another client holds it
/// (``SailPanels/CloudTerminalsModel/Row/listedDetail``), as a terminal of this Mac's says its folder;
/// no hover actions: a double-click on its title or its right-click menu renames it; why the server refused its rename under it. A
/// click shows it in place in the main surface. While its terminal wants the person, as one of this Mac's: the glyph over its mark, its
/// title strong, and what it wants at its end where it does not say Open elsewhere.
private struct CloudRowView: View {
    let row: CloudTerminalsModel.Row
    let panel: TerminalsPanelModel

    var body: some View {
        let wanted = panel.wants(row.id)
        Kit.ListRow(
            row.listedTitle, glyph: row.glyph(wanted: wanted), accessory: row.accessory(wanted: wanted),
            level: 1, selected: panel.isChosen(row.id), emphasised: wanted != nil, rename: renaming, context: (panel.menu(row.id), { id in TerminalsPanelModel.RowItem(rawValue: id).map { panel.act($0, on: row.id) } }),
            again: { panel.clicked(row.id, count: 2) }, press: { panel.clicked(row.id, count: 1) }
        )
        .accessibilityAction(named: TerminalsWords.rename) { panel.beginRename(row.id) }
        .accessibilityValue(wanted?.said ?? "")
        .accessibilityIdentifier(ShellIDs.cloudTerminal(row.id))
        if let refused = panel.cloud.refused, refused.row == row.id {
            Kit.RowNote(refused.why, level: 1, failed: true, identifier: ShellIDs.cloudNote)
        }
    }

    private var renaming: ((String?) -> Void)? {
        panel.renaming == row.id ? { panel.endRename(row.id, typed: $0) } : nil
    }
}
