import AppKit
import SailControls
import SailLook
import SwiftUI

/// S3.5: a channel's ⋯ menu open beside its row with its submenu, and the two fallbacks of its placement.
struct MenuPage: View {
    static let channel: [MenuItem] = [
        .row(MenuChoice("new", "New thread", icon: .symbol(.compose), shortcut: "⌘N")), .row(MenuChoice("rename", "Rename", icon: .symbol(.pencil), shortcut: "F2")),
        .row(MenuChoice("read", "Mark all read", icon: .symbol(.check), shortcut: "⇧⌘A")),
        .row(MenuChoice("notify", "Notifications", icon: .symbol(.bell), submenu: [.row(MenuChoice("all", "All messages")), .row(MenuChoice("needs", "Needs you only", checked: true)), .row(MenuChoice("none", "Nothing"))])),
        .separator, .head("Channel settings"), .row(MenuChoice("environment", "Environment", icon: .symbol(.configure), shortcut: "⌘,")),
        .row(MenuChoice("pin", "Pin to top", icon: .symbol(.pin))), .row(MenuChoice("archive", "Archive channel", icon: .symbol(.archive), offBecause: "Only an admin can archive it")),
        .separator, .row(MenuChoice("leave", "Leave channel", icon: .symbol(.leave), destructive: true)),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Stage(.panel) {
                HStack(alignment: .top, spacing: MenuMeasure.gap) {
                    Panel {
                        Kit.Section("Channels", action: Kit.RowAction(.symbol(.plus), tip: "New channel") {}, folded: .constant(false)) {
                            Kit.ListRow("sail", glyph: .icon(.symbol(.hash)))
                            Kit.ListRow("infra", glyph: .icon(.symbol(.hash)))
                            Kit.ListRow("design-review", glyph: .icon(.symbol(.hash)), accessory: .dot, actions: [Kit.RowAction(.symbol(.plus), tip: "New thread") {}, .more([]) { _ in }])
                                .environment(\.kitShows, KitShows(hovered: true))
                            Kit.ListRow("hiring", glyph: .icon(.symbol(.hash)))
                        }
                    }
                    StandIn(items: Self.channel, highlighted: "notify", opened: "notify")
                    StandIn(items: Self.channel[3].choice?.submenu ?? [], highlighted: nil).padding(.top, 3 * MenuMeasure.row)
                }
            }
            HStack(alignment: .top, spacing: Look.Space.l) {
                Stage(.panel) {
                    Caption("No room below: grows up from the trigger's bottom")
                    StandIn(items: [.row(MenuChoice("new", "New thread", icon: .symbol(.compose))), .row(MenuChoice("rename", "Rename", icon: .symbol(.pencil))), .separator, .row(MenuChoice("leave", "Leave", icon: .symbol(.leave), destructive: true))], highlighted: "rename")
                }
                Stage {
                    Caption("Header button: under the trigger, leading edges aligned")
                    Kit.Button("Claude Code", kind: .quiet, size: .small, chevron: true) {}
                    StandIn(items: [.head("Agent"), .row(MenuChoice("claude", "Claude Code", checked: true)), .row(MenuChoice("codex", "Codex")), .row(MenuChoice("agy", "Antigravity"))], highlighted: "codex")
                        .padding(.top, MenuMeasure.gap)
                }
            }
        }
    }
}

/// A menu's box as it floats (`Popover`'s box: `raised`, a `line-2` edge, a floating thing's corner, the floating shadow), drawn in
/// place on the sheet so its rows can be seen beside their trigger: the rows are the kit's own (``MenuBox``).
struct StandIn: View {
    let state: MenuState
    @Environment(\.look) private var look

    init(items: [MenuItem], highlighted: String?, opened: String? = nil) {
        state = MenuState(items, byKeys: false)
        state.point(at: highlighted)
        state.opened = opened
    }

    var body: some View {
        let box = RoundedRectangle(cornerRadius: Look.Corner.panel)
        MenuBox(state: state)
            .padding(MenuMeasure.padding)
            .background(box.fill(Color(look.surfacePop)))
            .overlay(box.strokeBorder(Color(look.separatorStrong), lineWidth: Look.hairline))
            .depth(.floating)
            .fixedSize()
    }
}

/// S3.6: the rail's tooltip beside its item, one under its control with its shortcut, one saying why its control is off. The card is
/// the app's one (`TooltipChip`), which only a window draws.
struct TooltipPage: View {
    var body: some View {
        Stage(.chrome) {
            HStack(alignment: .top, spacing: Look.Space.x3l * 2) {
                Specimen("Rail · trailing side, centred, 6 gap") {
                    HStack(spacing: TooltipStyle.gap) {
                        Kit.IconButton(.symbol(.tasks), tip: "Tasks", size: .rail) {}.environment(\.kitShows, KitShows(hovered: true))
                        Chip(words: "Tasks", key: nil)
                    }
                }
                Specimen("Elsewhere · under, centred, shortcut at 60%") {
                    VStack(spacing: TooltipStyle.gap) {
                        Kit.IconButton(.symbol(.compose), tip: "New thread") {}.environment(\.kitShows, KitShows(hovered: true))
                        Chip(words: "New thread", key: "⌘N")
                    }
                }
                Specimen("Disabled control · says why, no shortcut") {
                    VStack(spacing: TooltipStyle.gap) {
                        Kit.IconButton(.symbol(.terminals), tip: "Terminal", offBecause: "No computer is running") {}
                        Chip(words: "No computer is running", key: nil)
                    }
                }
            }
        }
    }

    /// The app's tooltip card, standing as it shows.
    struct Chip: NSViewRepresentable {
        let words: String
        let key: String?
        @Environment(\.look) private var look

        func makeNSView(context _: Context) -> TooltipChip {
            TooltipChip(words, hint: key, look: look, mono: TooltipChip.mono)
        }

        func updateNSView(_ chip: TooltipChip, context _: Context) {
            chip.look = look
        }

        func sizeThatFits(_: ProposedViewSize, nsView chip: TooltipChip, context _: Context) -> CGSize? {
            chip.intrinsicContentSize
        }
    }
}
