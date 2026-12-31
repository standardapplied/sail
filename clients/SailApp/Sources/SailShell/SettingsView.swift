import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// Settings' window: its sidebar at the leading side and, a hairline after it, the page chosen (`main`: AppKit's host of
/// ``ConfigureSurface`` in the app), whose head is the window's top bar. `headAbove`: how far down the window that head stands, so
/// its words are level with the window's buttons (``SettingsWindow/headAbove(in:)``).
package struct SettingsView<Main: View>: View {
    let shell: ShellModel
    let settings: SettingsModel
    let mono: MonoFaces
    let headAbove: Double
    let main: Main

    package init(shell: ShellModel, settings: SettingsModel, mono: MonoFaces, headAbove: Double, @ViewBuilder main: () -> Main) {
        self.shell = shell
        self.settings = settings
        self.mono = mono
        self.headAbove = headAbove
        self.main = main()
    }

    package var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(shell: shell, settings: settings, top: headAbove + HeaderMeasure.height).frame(width: ShellMeasure.sidePanel)
            Hairline(.down)
            main.padding(.top, headAbove).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(shell.look.surface))
        }
        .ignoresSafeArea()
        .environment(\.look, shell.look)
        .environment(\.mono, mono)
    }
}

/// Settings' sidebar, on a side panel's ground: room for the window's buttons (`top`, which a drag moves the window by), the search
/// field, then the company's pages under its name and the person's under You, one-line rows each with its icon, the one chosen on
/// the chosen fill. ↑ and ↓ walk the rows listed, each page shown as the keys reach it, and Escape gives the page the keys; in the
/// field ↓ goes to the list, Return shows the first page found, and Escape lets what was typed go.
struct SettingsSidebar: View {
    let shell: ShellModel
    let settings: SettingsModel
    let top: Double
    @Environment(\.look) private var look

    var body: some View {
        @Bindable var settings = settings
        let configure = settings.configure, groups = settings.groups(company: shell.company.name)
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: top).contentShape(Rectangle()).gesture(WindowDragGesture())
            Kit.TextField(text: $settings.query, placeholder: SettingsWords.search, size: .small, icon: .symbol(.lens), id: ShellIDs.settingsSearch)
                .onSubmit { settings.chooseFirstFound() }
                .onKeyPress(.downArrow) {
                    configure.takeKeys()
                    return .handled
                }
                .onKeyPress(.escape) {
                    settings.leaveSearch()
                    return .handled
                }
                .accessibilityLabel(SettingsWords.searchSettings)
                .padding(.horizontal, SectionMeasure.inset)
                .padding(.bottom, Look.Space.m)
            if groups.isEmpty {
                Kit.RowNote(SettingsWords.noMatch(Jump.typed(settings.query)), level: 0, identifier: ShellIDs.settingsNoMatch)
            }
            Scrolls {
                VStack(spacing: 0) {
                    ForEach(groups) { group in
                        VStack(spacing: 0) {
                            Kit.GroupHead(group.title)
                            ForEach(group.pages, id: \.self) { page in
                                Kit.ListRow(page.title, glyph: .icon(page.icon), selected: page == configure.chosen, press: { configure.choose(page) })
                                    .accessibilityIdentifier(ShellIDs.settingsPage(page))
                            }
                        }
                        .padding(.bottom, Look.Space.m)
                    }
                }
                .listKeys(
                    groups.flatMap(\.pages).map(\.rawValue), chosen: configure.chosen.rawValue, asked: configure.keysAsked, titles: configure.titles, leave: configure.onLeave
                ) { id in
                    if let page = ConfigurePage(rawValue: id) { configure.choose(page) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(look.panel))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SettingsWords.sidebar)
        .accessibilityIdentifier(ShellIDs.settingsSidebar)
    }
}
