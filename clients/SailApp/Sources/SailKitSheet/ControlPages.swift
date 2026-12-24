import SailControls
import SailLook
import SwiftUI

/// S3.1: every kind in every state, the sizes, and the anatomy's parts.
struct ButtonPage: View {
    static let kinds: [(ButtonKind, String, String)] = [
        (.primary, "Primary", "Create channel"), (.inkPrimary, "Ink primary", "Approve and send"), (.secondary, "Secondary", "Show diff"),
        (.quiet, "Quiet", "Not now"), (.destructive, "Destructive", "Leave channel"), (.destructivePrimary, "Destructive primary", "Delete channel"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            Stage {
                Grid(alignment: .leading, horizontalSpacing: Look.Space.xxl, verticalSpacing: Look.Space.l) {
                    GridRow {
                        Text("")
                        ForEach(Shown.allCases, id: \.self) { Caption($0.caption) }
                    }
                    ForEach(Self.kinds, id: \.1) { kind, name, title in
                        GridRow {
                            Caption(name)
                            ForEach(Shown.allCases, id: \.self) { shown in
                                Kit.Button(title, kind: kind) {}
                                    .environment(\.kitShows, shown.shows)
                                    .disabled(shown == .disabled)
                            }
                        }
                    }
                }
                HStack(alignment: .bottom, spacing: Look.Space.xxl) {
                    ForEach(Array([ButtonSize.small, .regular, .large].enumerated()), id: \.offset) { index, size in
                        Specimen(["S 28 / 10 / small", "M 32 / 14 / label", "L 36 / 18 / body"][index]) { Kit.Button("Create channel", kind: .primary, size: size) {} }
                    }
                    ForEach(Array([ButtonSize.small, .regular, .large].enumerated()), id: \.offset) { index, size in
                        Specimen(["S 28", "M 32", "L 36"][index]) { Kit.Button("Cancel", size: size) {} }
                    }
                }
                .padding(.top, Look.Space.xl)
            }
            Stage {
                HStack(alignment: .bottom, spacing: Look.Space.xxl) {
                    Specimen("S 28 · leading icon") { Kit.Button("New channel", size: .small, icon: .symbol(.plus)) {} }
                    Specimen("M 32 · shortcut hint") { Kit.Button("New thread", shortcut: "⌘N") {} }
                    Specimen("Quiet S · chevron 11") { Kit.Button("Claude Code", kind: .quiet, size: .small, chevron: true) {} }
                    Specimen("L 36 · welcome, sign-in") { Kit.Button("Sign in to Standard Applied", kind: .primary, size: .large) {} }
                    Specimen("Primary busy") { Kit.Button("Create channel", kind: .primary, busy: true) {} }
                    Specimen("Ink primary busy") { Kit.Button("Approve and send", kind: .inkPrimary, busy: true) {} }
                    Specimen("Secondary busy") { Kit.Button("Push", busy: true) {} }
                }
            }
        }
    }
}

/// S3.2: the three sizes in every state.
struct IconButtonPage: View {
    static let states: [(String, KitShows, Bool, Bool)] = [
        ("Rest", KitShows(), false, false), ("Hover", KitShows(hovered: true), false, false), ("Pressed", KitShows(hovered: true, pressed: true), false, false),
        ("On", KitShows(), true, false), ("Focus", KitShows(focused: true), false, false), ("Disabled", KitShows(), false, true),
    ]

    var body: some View {
        Stage {
            HStack(alignment: .top, spacing: Look.Space.x3l) {
                ForEach(Array([(Kit.IconButton.Size.bar, KitIcon.symbol(.folder), "28 · icon 16"), (.row, .symbol(.close), "20 · icon 14"), (.rail, .symbol(.home), "Rail 32 · icon 17")].enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: Look.Space.xs) {
                        Caption(item.2)
                        HStack(spacing: Look.Space.m) {
                            ForEach(Self.states, id: \.0) { name, shows, on, off in
                                Specimen(name, shows: shows) { Kit.IconButton(item.1, tip: "Files", size: item.0, on: on, offBecause: off ? "No computer is running" : nil) {} }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// S3.3: a header's strip and a side panel's, at rest, hovered, with the keys and with a tab off.
struct TabsPage: View {
    @State private var header = "threads"
    @State private var panel = "open"
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            VStack(spacing: 0) {
                Kit.HeaderBar {
                    Kit.PlaceLine(glyph: .icon(.symbol(.hash)), title: "sail", detail: "Reconnecting")
                } trail: {
                    Kit.Tabs([.init("threads", "Threads"), .init("board", "Board"), .init("environment", "Environment")], chosen: $header, height: TabsMeasure.header)
                    Kit.Button("3", kind: .quiet, size: .small, icon: .symbol(.people)) {}
                }
                Kit.HeaderBar {
                    Kit.PlaceLine(
                        glyph: .status(.working, said: "Working"), crumb: .init("# sail", identifier: "crumb") {}, title: "V8c shell polish", detail: "Claude Code · Cloud · 12m",
                        mark: (.symbol(.lock), "Only its participants can read this thread")
                    )
                } trail: {
                    Kit.IconButton(.symbol(.folder), tip: "Show files", shortcut: "⌥⌘F") {}
                    Kit.IconButton(.symbol(.terminals), tip: "Hide terminal", shortcut: "⌥⌘T", on: true) {}
                    Kit.IconButton(.symbol(.more), tip: "More") {}
                }
                Caption("The main surface's header, 44 over its hairline, words from 20 in: a channel page's tabs on the hairline and its members; a thread's place and its controls, on while their drawer shows")
                    .padding(Look.Space.l).frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).strokeBorder(Color(look.separator), lineWidth: Look.hairline))
            Stage(.panel) {
                HStack(alignment: .top, spacing: Look.Space.x3l) {
                    Specimen("Live · 32 in a side panel, count in ink-3") {
                        Kit.Tabs([.init("open", "Open", count: 5), .init("snoozed", "Snoozed"), .init("done", "Done")], chosen: $panel)
                    }
                    Specimen("Rest · hover", shows: KitShows(hovered: true)) {
                        Kit.Tabs([.init("preview", "Preview"), .init("raw", "Raw")], chosen: .constant("preview"))
                    }
                    Specimen("Selected · focus", shows: KitShows(focused: true)) {
                        Kit.Tabs([.init("preview", "Preview"), .init("raw", "Raw")], chosen: .constant("preview"))
                    }
                    Specimen("Disabled (Raw)") {
                        Kit.Tabs([.init("preview", "Preview"), .init("raw", "Raw", enabled: false)], chosen: .constant("preview"))
                    }
                }
            }
        }
    }
}

/// S3.4: the setting's switch at rest, hovered, with the keys, and off.
struct SegmentedPage: View {
    @State private var theme = "light"
    static let themes = [("light", "Light"), ("dark", "Dark"), ("system", "System")].map { (value: $0.0, title: $0.1) }

    var body: some View {
        Stage {
            HStack(alignment: .top, spacing: Look.Space.x3l) {
                Specimen("Live · segments equal, widest + 16") { Kit.Segmented("Theme", Self.themes, chosen: $theme) }
                Specimen("Hover", shows: KitShows(hovered: true)) { Kit.Segmented("Theme", Self.themes, chosen: .constant("dark")) }
                Specimen("Focus · ring round the track", shows: KitShows(focused: true)) {
                    Kit.Segmented("Size", [("s", "Small"), ("m", "Medium"), ("l", "Large")].map { (value: $0.0, title: $0.1) }, chosen: .constant("m"))
                }
                Specimen("Disabled") { Kit.Segmented("Theme", Array(Self.themes.prefix(2)), chosen: .constant("light")).disabled(true) }
            }
        }
    }
}

/// A caption in `small` `ink-3`.
struct Caption: View {
    let words: String
    @Environment(\.look) private var look

    init(_ words: String) {
        self.words = words
    }

    var body: some View {
        Text(words).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).fixedSize()
    }
}
