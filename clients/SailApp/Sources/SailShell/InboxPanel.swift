import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// The Inbox's side panel (DESIGN-SYSTEM.md section 6, Inbox; ``InboxPanelModel``), built from the kit on the panel's ground: its
/// title row, Inbox, with no action; the `Open N | Snoozed | Done` underline tabs; then the list chosen, a two-line row an item, the
/// Open list's under Needs you and For review with their counts, and Show more while a page is left; or the one line that says the
/// list is read, empty, or why it could not be read with Try again. ↑ and ↓ walk the rows, Return opens the one the keys stand on.
struct InboxPanel: View {
    let panel: InboxPanelModel
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Kit.PanelTitleRow(InboxWords.inbox)
            Kit.Tabs(
                InboxTab.allCases.map { Kit.Tabs.Tab($0.rawValue, $0.title, count: $0 == .open && panel.count > 0 ? panel.count : nil, identifier: ShellIDs.inboxTab($0)) },
                chosen: Binding(get: { panel.tab.rawValue }, set: { InboxTab(rawValue: $0).map(panel.choose) }),
                stepKeys: Command.siblingKeys
            )
            .padding(.horizontal, SectionMeasure.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            Scrolls { InboxLines(panel: panel).padding(.top, Look.Space.s) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(look.panel))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.inboxPanel)
    }
}

/// The list's lines as it shows them, or the one line in their place; while it is read, a skeleton of three two-line rows
/// (``Kit/Loader``), what takes its place fading in where it showed.
private struct InboxLines: View {
    let panel: InboxPanelModel
    @State private var folded: Set<String> = []
    /// The skeleton of this read showed.
    @State private var arrived = false

    var body: some View {
        Group { lines }
            .onChange(of: panel.shows == .reading) { _, reading in
                if reading { arrived = false }
            }
    }

    @ViewBuilder private var lines: some View {
        switch panel.shows {
        case .reading:
            Kit.Loader(Self.reading, waitsOn: PanelWords.waitingForServer, said: PanelWords.loading, identifier: ShellIDs.inboxNote) { arrived = true }
        case .empty:
            Kit.RowNote(panel.tab.empty.title, level: 0, identifier: ShellIDs.inboxNote).transition(Kit.arrival(arrived))
        case let .failed(error):
            Kit.RowNote(InboxWords.failed, level: 0, failed: true, action: error.mayTryAgain ? Said.tryAgain : nil, identifier: ShellIDs.inboxNote) { panel.tryAgain() }
                .transition(Kit.arrival(arrived))
        case let .items(_, more, failed):
            VStack(spacing: 0) {
                ForEach(Array(panel.sections.enumerated()), id: \.offset) { index, section in
                    if let head = section.head {
                        Kit.Section(head, count: more ? nil : section.rows.count, folded: fold(head)) {
                            ForEach(section.rows, id: \.id) { InboxRowView(facts: $0, panel: panel) }
                        }
                        .padding(.top, index == 0 ? 0 : SectionMeasure.above)
                    } else {
                        ForEach(section.rows, id: \.id) { InboxRowView(facts: $0, panel: panel) }
                    }
                }
            }
            .listKeys(walked, chosen: panel.keyed, asked: panel.keysAsked, titles: panel.titles, leave: panel.onLeave) { panel.key($0) }
            .onKeyPress(.return) {
                panel.openKeyed()
                return .handled
            }
            .transition(Kit.arrival(arrived))
            if let failed {
                Kit.RowNote(InboxWords.readFailed, level: 0, failed: true, action: failed.mayTryAgain ? Said.tryAgain : nil, identifier: ShellIDs.inboxNote) { panel.tryAgain() }
            } else if more {
                Kit.RowNote(InboxWords.showMore, level: 0, identifier: ShellIDs.inboxNote) { panel.more() }
                    .onScrollVisibilityChange { shown in
                        if shown { panel.more() }
                    }
            }
        }
    }

    /// The list being read: three two-line rows.
    static let reading = Array(repeating: SkeletonRow.twoLine, count: 3)

    /// The rows the keys walk: the model's, less those under a folded head.
    private var walked: [String] {
        let hidden = Set(panel.sections.filter { $0.head.map(folded.contains) == true }.flatMap(\.rows).map(\.id))
        return panel.walked.filter { !hidden.contains($0) }
    }

    private func fold(_ head: String) -> Binding<Bool> {
        Binding(get: { folded.contains(head) }, set: { if $0 { folded.insert(head) } else { folded.remove(head) } })
    }
}

/// An inbox item's two-line row: its kind's glyph (`Needs you` in the accent, the one flare here), its thread's title (600 while its
/// thread holds something unread) and how long ago it came; under them `# channel · words`, and until when while snoozed. Under the
/// pointer or with the keys, Mark done and Snooze (its ways in a menu beside the row) in the time's place, or Reopen on the Done
/// list; the same in its right-click menu and to VoiceOver. Dimmed and offering nothing while a write of it is under way; under it,
/// what became of one that failed, with Discard or Ask again.
private struct InboxRowView: View {
    let facts: InboxRowFacts
    let panel: InboxPanelModel

    var body: some View {
        Kit.ListRow(
            facts.line.title, detail: facts.line.place, glyph: facts.line.status.map { .status($0.glyph, said: $0.said) } ?? .none, accessory: .word(facts.line.time),
            actions: actions, selected: facts.id == panel.keyed, emphasised: facts.unread, off: facts.pending,
            context: facts.acts.isEmpty ? nil : (facts.menu, { panel.act($0, on: facts.id) }), press: { panel.choose(facts.id) }
        )
        .accessibilityLabel(facts.voice)
        .accessibilityIdentifier(ShellIDs.inboxItem(facts.id))
        if let outcome = facts.outcome {
            switch outcome {
            case let .refused(words):
                Kit.RowNote(words, level: 0, failed: true, action: ThreadWords.discard, identifier: ShellIDs.inboxNote(facts.id)) { panel.discard(facts.id) }
            case .unconfirmed:
                Kit.RowNote("\(InboxWords.notConfirmed). \(InboxWords.notKnown)", level: 0, action: ThreadWords.askAgain, identifier: ShellIDs.inboxNote(facts.id)) {
                    panel.again(facts.id)
                }
            }
        }
    }

    /// Mark done or Reopen, then Snooze with its ways, as the item allows.
    private var actions: [Kit.RowAction] {
        let acts = facts.acts
        var made = acts.filter { $0.snooze == nil }.map { act in Kit.RowAction(act.icon, tip: act.title) { panel.act(act.id, on: facts.id) } }
        let ways = acts.filter { $0.snooze != nil }
        if !ways.isEmpty {
            made.append(.menu(.symbol(.clock), tip: InboxWords.snooze, items: ways.map { .row(MenuChoice($0.id, $0.title)) }) { panel.act($0, on: facts.id) })
        }
        return made
    }
}
