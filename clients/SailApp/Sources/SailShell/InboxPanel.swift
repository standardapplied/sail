import SailAPI
import SailControls
import SailDesign
import SailLook
import SwiftUI

/// The Inbox's side panel (``InboxPanelModel``): Inbox and the person's count of open items; then the open items, the Snoozed head
/// and the snoozed ones, a two-line row an item, and Show more while a page is left; or the one line that says the inbox is read,
/// empty, or why it could not be read. ↑ and ↓ walk the rows, Return opens the one the keys stand on.
struct InboxPanel: View {
    let panel: InboxPanelModel
    @Environment(\.look) private var look

    var body: some View {
        SidePanelFrame {
            HStack(spacing: Look.Space.s) {
                Text(InboxWords.inbox)
                    .font(.interface(.panelTitle))
                    .foregroundStyle(Color(look.text))
                    .accessibilityAddTraits(.isHeader)
                if panel.count > 0 {
                    Text("\(panel.count)")
                        .font(.digits(.label))
                        .foregroundStyle(Color(look.textTertiary))
                }
            }
        } action: {
            EmptyView()
        } rows: {
            InboxRows(panel: panel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.inboxPanel)
    }
}

/// The panel's rows as it shows them, or the one line in their place.
private struct InboxRows: View {
    let panel: InboxPanelModel
    @Environment(\.look) private var look

    var body: some View {
        switch panel.shows {
        case .reading:
            InboxNote(words: PanelWords.loading)
        case .empty:
            InboxNote(words: InboxWords.empty)
        case let .failed(error):
            InboxNote(words: InboxWords.failed, failed: true, action: error.mayTryAgain ? Said.tryAgain : nil, press: panel.tryAgain)
        case let .items(rows, more, failed):
            let open = rows.filter { !$0.snoozed }, snoozed = rows.filter(\.snoozed)
            VStack(spacing: 0) {
                ForEach(open, id: \.id) { InboxRowView(facts: $0, panel: panel) }
                if !snoozed.isEmpty {
                    PanelHead(InboxWords.snoozed) {
                        if !more { Text("\(snoozed.count)").font(.digits(.small)).foregroundStyle(Color(look.textTertiary)) }
                    }
                    ForEach(snoozed, id: \.id) { InboxRowView(facts: $0, panel: panel) }
                }
            }
            .listKeys(panel.walked, chosen: panel.keyed, asked: panel.keysAsked) { panel.key($0) }
            .onKeyPress(.return) {
                panel.openKeyed()
                return .handled
            }
            if failed != nil {
                InboxNote(words: InboxWords.readFailed, failed: true, action: failed?.mayTryAgain == true ? Said.tryAgain : nil, press: panel.tryAgain)
            } else if more {
                InboxNote(words: InboxWords.showMore) { panel.more() }
                    .onScrollVisibilityChange { shown in
                        if shown { panel.more() }
                    }
            }
        }
    }
}

/// An inbox item's row on two lines: its kind's glyph in its slot (kept where the kind is one this app does not know), its words
/// and how long ago it came, and under them its channel and, while snoozed, until when; its words in full ink, semibold while its
/// thread is open, quiet while snoozed. Under the pointer, Mark done at its end where it may be marked done; in its menu and to
/// VoiceOver, Mark done and each way it may be snoozed. Dimmed and offering nothing while a write of it is under way; under it,
/// what became of one that failed, with Discard or Ask again.
private struct InboxRowView: View {
    let facts: InboxRowFacts
    let panel: InboxPanelModel
    @Environment(\.look) private var look
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { panel.choose(facts.id) } label: { content }
                .buttonStyle(TileStyle(chosen: facts.id == panel.keyed))
                .disabled(facts.pending)
                .overlay(alignment: .trailing) {
                    if hovering, facts.marksDone, !facts.pending {
                        IconButton(.check, label: InboxWords.markDone, side: Look.Size.controlRow) { panel.done(facts.id) }
                            .padding(.trailing, RowStyle.sidebar.leading)
                    }
                }
                .onHover { hovering = $0 }
                .contextMenu { if !facts.pending { menu } }
                .accessibilityLabel(facts.voice)
                .accessibilityAddTraits(facts.id == panel.chosen ? .isSelected : [])
                .accessibilityActions { if !facts.pending { menu } }
                .accessibilityIdentifier(ShellIDs.inboxItem(facts.id))
            if let outcome = facts.outcome {
                Group {
                    switch outcome {
                    case let .refused(words):
                        InboxNote(words: words, failed: true, action: ThreadWords.discard, id: ShellIDs.inboxNote(facts.id)) { panel.discard(facts.id) }
                    case .unconfirmed:
                        InboxNote(words: "\(InboxWords.notConfirmed). \(InboxWords.notKnown)", action: ThreadWords.askAgain, id: ShellIDs.inboxNote(facts.id)) {
                            panel.again(facts.id)
                        }
                    }
                }
                .padding(.leading, StatusGlyph.side + RowStyle.gap)
            }
        }
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: RowStyle.gap) {
            Group {
                if let status = facts.line.status {
                    StatusGlyphView(status.glyph, side: StatusGlyph.side)
                        .foregroundStyle(Color(look.textSecondary))
                        .help(status.said)
                } else {
                    Color.clear
                }
            }
            .frame(width: StatusGlyph.side, height: StatusGlyph.side)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: RowStyle.gap) {
                    Text(facts.line.text)
                        .font(.interface(facts.id == panel.chosen ? .labelStrong : .label))
                        .foregroundStyle(Color(facts.snoozed ? look.textTertiary : look.text))
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text(facts.line.time)
                        .font(.digits(.small))
                        .foregroundStyle(Color(look.textTertiary))
                        .fixedSize()
                }
                Text(facts.line.place)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textTertiary))
                    .truncationMode(.tail)
            }
            .lineLimit(1)
        }
        .padding(.horizontal, RowStyle.sidebar.leading)
        .frame(height: ShellMeasure.twoLineRow)
        .opacity(facts.pending ? Look.dim : 1)
    }

    /// Its acts, in its menu and to VoiceOver: Mark done where it may be, then each way it may be snoozed.
    @ViewBuilder private var menu: some View {
        if facts.marksDone {
            Button(InboxWords.markDone) { panel.done(facts.id) }
        }
        ForEach(facts.snoozes, id: \.self) { way in
            Button(way.title) { panel.snooze(facts.id, way) }
        }
    }
}

/// A quiet line of the Inbox's panel (``PanelNote``), in from the panel's rows.
private struct InboxNote: View {
    let words: String
    var failed = false
    var action: String?
    var id = ShellIDs.inboxNote
    var press: (() -> Void)?

    var body: some View {
        PanelNote(words: words, failed: failed, action: action, id: id, press: press)
            .padding(.horizontal, RowStyle.sidebar.leading)
    }
}
