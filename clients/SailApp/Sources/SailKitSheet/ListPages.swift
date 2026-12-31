import SailControls
import SailLook
import SwiftUI

/// S3.8: a list row in each state the table lists, one line and two.
struct RowPage: View {
    static let close = Kit.RowAction(.symbol(.close), tip: "Close") {}
    static let more = Kit.RowAction.more([]) { _ in }
    static let done = Kit.RowAction(.symbol(.check), tip: "Done", shortcut: "E") {}
    static let snooze = Kit.RowAction(.symbol(.clock), tip: "Snooze", shortcut: "H") {}
    static let programs: [(String, ProgramMark.Family)] = [
        ("Home", .shell), ("Claude Code", .claudeCode), ("Codex", .codex), ("Antigravity", .antigravity), ("nvim", .editor), ("tmux", .multiplexer),
        ("ssh", .remote), ("python3", .runtime), ("lazygit", .git),
    ]

    var body: some View {
        Stage {
            VStack(alignment: .leading, spacing: Look.Space.s) {
                line("Level 0 · one-line 28 · rest") { Kit.ListRow("sail", glyph: .icon(.symbol(.hash)), actions: [Kit.RowAction(.symbol(.plus), tip: "New thread") {}, Self.more]) }
                line("Level 1 · child glyph under the parent title (+24)") { Kit.ListRow("V8c shell polish", glyph: .status(.working, said: "Working"), actions: [Self.more], level: 1) }
                line("Unread or needs you (data) · 600 ink") { Kit.ListRow("Kit sheet in both looks", glyph: .status(.needsYou, said: "Needs you"), level: 1, emphasised: true) }
                line("Hover · a This Mac terminal's folder replaced by its Close alone", shows: KitShows(hovered: true)) {
                    Kit.ListRow("sail-drive", glyph: .status(.working, said: "Working"), accessory: .path("~/sail-plan"), actions: [Self.close])
                }
                line("Rest · accessory: folder in ink-3") { Kit.ListRow("sail-drive", glyph: .status(.working, said: "Working"), accessory: .path("~/sail-plan"), actions: [Self.close]) }
                line("Pressed", shows: KitShows(hovered: true, pressed: true)) { Kit.ListRow("website", glyph: .status(.working, said: "Working"), accessory: .path("~/sail-website")) }
                line("Selected · ink-3 words step up to ink-2") { Kit.ListRow("claude · tab underline", glyph: .icon(.symbol(.terminals)), accessory: .word("4 tabs"), selected: true) }
                line("Selected, window inactive · hover fill") {
                    Kit.ListRow("claude · tab underline", glyph: .icon(.symbol(.terminals)), accessory: .word("4 tabs"), selected: true).environment(\.controlActiveState, .inactive)
                }
                line("Renaming · field 20, focus edge, text where the title was") { Kit.ListRow("V8c shell polish", glyph: .status(.working, said: "Working"), rename: { _ in }) }
                line("Disabled or pending · dim, no hover actions") { Kit.ListRow("Drive flake triage", glyph: .status(.paused, said: "Paused"), accessory: .word("Pending"), off: true) }
                line("Two-line 52 · selected") {
                    Kit.ListRow("ZFS pool migration", detail: "# infra · Approve the snapshot before the resize", glyph: .status(.needsYou, said: "Needs you"), accessory: .word("2m"), selected: true)
                }
                line("Two-line · unread · hover: Done and Snooze replace the time", shows: KitShows(hovered: true)) {
                    Kit.ListRow("Kit sheet in both looks", detail: "# sail · Choose the dark ground", glyph: .status(.needsYou, said: "Needs you"), accessory: .word("20m"), actions: [Self.done, Self.snooze], emphasised: true)
                }
                line("A folder gives way to the title · cut from its head a part at a time, then the title at its end") {
                    VStack(spacing: 0) {
                        Kit.ListRow("deep", glyph: .mark(.line(.terminal), said: nil), accessory: .path("/private/tmp/sail-split/deep"))
                        Kit.ListRow("sail-website redesign", glyph: .mark(.line(.terminal), said: nil), accessory: .path("~/Projects/sail-website/pages/home"))
                        Kit.ListRow("A title too long for its row even alone", glyph: .mark(.line(.terminal), said: nil), accessory: .path("~/Projects/sail"))
                    }
                }
                line("Program marks · what runs in a terminal, the terminal's frame holding its sign · shell, Claude Code, Codex, Antigravity, editor, tmux, ssh, runtime, git") {
                    VStack(spacing: 0) {
                        ForEach(Self.programs, id: \.0) { title, family in
                            Kit.ListRow(title, glyph: .mark(.line(family.icon), said: title), accessory: .path("~/sail"), selected: family == .claudeCode)
                        }
                    }
                }
                line("Chosen together · one block") {
                    VStack(spacing: 0) {
                        Kit.ListRow("sail", glyph: .status(.working, said: "Working"), accessory: .path("~/sail"), selected: true, block: .first)
                        Kit.ListRow("sail-drive", glyph: .status(.working, said: "Working"), accessory: .path("~/sail-plan"), selected: true, block: .middle)
                        Kit.ListRow("website", glyph: .status(.working, said: "Working"), accessory: .path("~/sail-website"), selected: true, block: .last)
                    }
                }
            }
        }
    }

    private func line(_ caption: String, shows: KitShows = KitShows(), @ViewBuilder _ row: () -> some View) -> some View {
        HStack(spacing: Look.Space.xl) {
            Panel { row().environment(\.kitShows, shows) }
            Caption(caption)
        }
    }
}

/// S3.9: section heads at rest, hovered, with a count and folded, and the sub-head.
struct HeadPage: View {
    @State private var folded = false

    var body: some View {
        Stage {
            VStack(alignment: .leading, spacing: Look.Space.s) {
                line("Rest · sentence case small 500 ink-3 · action slot reserved") { Kit.Section("Channels", action: Kit.RowAction(.symbol(.plus), tip: "New channel") {}, folded: .constant(false)) {} }
                line("Hover · words ink-2, chevron shows (down: open), + shows; This Mac's + opens its menu beside it", shows: KitShows(hovered: true)) {
                    Kit.Section("This Mac", action: .menu(.symbol(.plus), tip: "New terminal", items: [
                        .row(MenuChoice("new", "New terminal", shortcut: "⌘T")), .row(MenuChoice("in-folder", "New terminal in folder…")),
                    ]) { _ in }, folded: .constant(false)) {}
                }
                line("With a count") { Kit.Section("Needs you", count: 3, folded: .constant(false)) {} }
                line("A group that never folds · no chevron, no action") { Kit.GroupHead("Standard Applied") }
                line("Folded · chevron always shown, pointing trailing") { Kit.Section("Cloud", folded: .constant(true)) {} }
                line("Sub-head · not selectable · body 400 at the rows' edge · # channel ink-3, thread ink-2, its state after") { Kit.SubHead(mark: (.working, "Working"), lead: "# sail", title: "V8c shell polish", action: Kit.RowAction(.symbol(.plus), tip: "New session") {}) }
                line("Sub-head hover · words ink, + shows", shows: KitShows(hovered: true)) {
                    Kit.SubHead(mark: (.working, "Working"), lead: "# sail", title: "V8c shell polish", action: Kit.RowAction(.symbol(.plus), tip: "New session") {})
                }
                line("Sub-head · short of room · # channel › dropped whole, then the thread cut") {
                    Kit.SubHead(lead: "# infra", title: "Postgres failover drill in every region", action: Kit.RowAction(.symbol(.plus), tip: "New session") {})
                }
                line("Sub-head · how its group stands, small ink-3 at its end, never cut; # channel › gives way to it first") {
                    Kit.SubHead(mark: (.working, "Working"), lead: "# sail", title: "Billing service", word: "Kept")
                    Kit.SubHead(lead: "# infra", title: "Postgres failover drill", word: "Kept · Stopped")
                }
                line("Sub-head hover · an action in words in its word's place, a quiet row button", shows: KitShows(hovered: true)) {
                    Kit.SubHead(lead: "# sail", title: "Bump the SDK", word: "Stopped", button: Kit.RowButton("Start", identifier: "") {})
                }
                line("Sub-heads in a section · at the rows' edge, their rows one level in, 4 over each but the first") {
                    Kit.Section("This Mac", folded: .constant(false)) {
                        Kit.ListRow("sail", glyph: .mark(.line(.codex), said: "Codex"), accessory: .path("~/sail"))
                    }
                    Kit.Section("Cloud", folded: .constant(false)) {
                        Kit.SubHead(lead: "# app", title: "Fix the flaky upload test", action: Kit.RowAction(.symbol(.plus), tip: "New session") {})
                        Kit.ListRow("API server", glyph: .mark(.line(.claudeCode), said: "Claude Code"), level: 1, selected: true)
                        Kit.ListRow("Shell", glyph: .mark(.line(.terminal), said: nil), accessory: .word("Open elsewhere"), level: 1)
                        Kit.SubHead(mark: (.needsYou, "Needs you"), lead: "# infra", title: "ZFS pool", action: Kit.RowAction(.symbol(.plus), tip: "New session") {})
                            .padding(.top, SectionMeasure.subHeadAbove)
                        Kit.ListRow("Shell", glyph: .mark(.line(.terminal), said: nil), level: 1)
                    }
                    .padding(.top, SectionMeasure.above)
                }
                line("Channel row · open, at rest · no chevron, its slot kept after the name") {
                    Kit.ListRow("app", glyph: .icon(.symbol(.hash)), disclosure: Kit.Disclosure(open: true, said: ("Expand", "Collapse")) {})
                }
                line("Channel row · folded, at rest · chevron always shown, pointing trailing") {
                    Kit.ListRow("app", glyph: .icon(.symbol(.hash)), disclosure: Kit.Disclosure(open: false, said: ("Expand", "Collapse")) {})
                }
                line("Channel row · hover · chevron after the name, down: its threads open", shows: KitShows(hovered: true)) {
                    Kit.ListRow("app", glyph: .icon(.symbol(.hash)), disclosure: Kit.Disclosure(open: true, said: ("Expand", "Collapse")) {})
                }
                line("Channel row · hover · chevron pointing trailing: its threads folded", shows: KitShows(hovered: true)) {
                    Kit.ListRow("app", glyph: .icon(.symbol(.hash)), disclosure: Kit.Disclosure(open: false, said: ("Expand", "Collapse")) {})
                }
                line("Live · click the head to fold") {
                    Kit.Section("Channels", action: Kit.RowAction(.symbol(.plus), tip: "New channel") {}, folded: $folded) {
                        Kit.ListRow("sail", glyph: .icon(.symbol(.hash)))
                        Kit.ListRow("infra", glyph: .icon(.symbol(.hash)))
                        Kit.ListRow("design-review", glyph: .icon(.symbol(.hash)))
                    }
                }
                line("Panel title row · 44, title at 12, its action 6 in") {
                    Kit.PanelTitleRow("Standard Applied") { Kit.IconButton(.symbol(.compose), tip: "New thread", shortcut: "⌘N") {} }
                }
                line("Panel line · under the title, small ink-2 and its chevron") {
                    VStack(spacing: 0) {
                        Kit.PanelTitleRow("Sail")
                        Kit.PanelLine("Name this company") {}
                    }
                }
                line("Row notes · Show N more at the title column, a failure in danger with its remedy; a long one wraps, its remedy under it") {
                    VStack(spacing: 0) {
                        Kit.ListRow("Release notes 0.9", glyph: .status(.ready, said: "Ready"), level: 1)
                        Kit.RowNote("Show 3 more", level: 1, identifier: "more") {}
                        Kit.RowNote("Sail can’t list the threads", level: 1, failed: true, action: "Try again", identifier: "again") {}
                        Kit.RowNote("Sail could not reach the server: The network connection was lost.", level: 0, failed: true, action: "Try again", identifier: "reach") {}
                    }
                }
            }
        }
    }

    private func line(_ caption: String, shows: KitShows = KitShows(), @ViewBuilder _ head: () -> some View) -> some View {
        HStack(spacing: Look.Space.xl) {
            Panel { head().environment(\.kitShows, shows) }
            Caption(caption)
        }
    }
}

/// S3.10: the Inbox badge at its counts, the Terminals' quiet one, the count on a row, and every state's glyph.
struct BadgePage: View {
    static let glyphs: [(SailDesign.StatusGlyph?, String, String)] = [
        (.needsYou, "Needs you", "accent"), (.waitsOnYou, "For review", "ink · waits on you"), (.working, "Working", "ink-2 · turns in 2.4 s"), (.ready, "Ready", "ink-2"),
        (.paused, "Paused", "ink-2"), (.failed, "Failed", "danger"), (.running, "Ended", "ink-3 dot"), (nil, "No state", "column kept empty"),
    ]
    @Environment(\.look) private var look

    var body: some View {
        Stage {
            HStack(alignment: .top, spacing: Look.Space.xxl) {
                ForEach([3, 12, 120, 0], id: \.self) { count in
                    Specimen(count == 0 ? "0 · hidden" : Kit.Badge.said(count)) {
                        Kit.IconButton(.symbol(.inbox), tip: "Inbox", size: .rail) {}
                            .kitBadge(count)
                            .padding(Look.Space.m)
                            .background(RoundedRectangle(cornerRadius: Look.Corner.panel).fill(Color(look.chrome)))
                    }
                }
                Specimen("Terminals · quiet, inverse") {
                    Kit.IconButton(.symbol(.terminals), tip: "Terminals", size: .rail) {}
                        .kitBadge(2, quiet: true)
                        .padding(Look.Space.m)
                        .background(RoundedRectangle(cornerRadius: Look.Corner.panel).fill(Color(look.chrome)))
                }
                Specimen("Count · plain number, ink-3; ink-2 on a selected row") {
                    Panel {
                        Kit.ListRow("Open", glyph: .icon(.symbol(.inbox)), accessory: .count(5))
                        Kit.ListRow("Open", glyph: .icon(.symbol(.inbox)), accessory: .count(5), selected: true)
                    }
                }
            }
            HStack(alignment: .top, spacing: Look.Space.xxl) {
                ForEach(Array(Self.glyphs.enumerated()), id: \.offset) { _, glyph in
                    Specimen(glyph.2) {
                        HStack(spacing: Look.Space.s) {
                            Group {
                                if let state = glyph.0 { Kit.StatusGlyph(state, said: glyph.1) } else { Color.clear }
                            }
                            .frame(width: ListRowMeasure.glyph, height: ListRowMeasure.glyph)
                            Text(glyph.1).font(.interface(.label)).foregroundStyle(Color(look.textSecondary))
                        }
                    }
                }
            }
            .padding(.top, Look.Space.xxl)
        }
    }
}
