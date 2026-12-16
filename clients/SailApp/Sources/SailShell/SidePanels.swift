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
    package static let showThreads = "Show threads", hideThreads = "Hide threads"
    package static let newThreadIn = "New thread in this channel", channelActions = "Channel actions", threadActions = "Thread actions"

    /// Show more, where how many more is known: "Show 3 more".
    package static func showMore(_ count: Int) -> String {
        "Show \(count) more"
    }
}
