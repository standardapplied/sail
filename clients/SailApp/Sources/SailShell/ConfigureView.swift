import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SwiftUI

/// Configure's side panel (DESIGN-SYSTEM.md section 6, Configure), the kit's: its title row with no action, and a one-line row a page
/// with its icon, the one chosen on the chosen fill; ↑ and ↓ walk them, each page shown as the keys reach it, and entering Configure
/// gives the list the keys.
struct ConfigurePanel: View {
    let panel: ConfigureModel
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Kit.PanelTitleRow(FoundationWords.configure)
            Scrolls {
                VStack(spacing: 0) {
                    ForEach(panel.pages, id: \.self) { page in
                        Kit.ListRow(page.title, glyph: .icon(page.icon), selected: page == panel.chosen, press: { panel.choose(page) })
                            .accessibilityIdentifier(ShellIDs.configurePage(page))
                    }
                }
                .listKeys(panel.pages.map(\.rawValue), chosen: panel.chosen.rawValue, asked: panel.keysAsked, titles: panel.titles, leave: panel.onLeave) { id in
                    if let page = ConfigurePage(rawValue: id) { panel.choose(page) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(look.panel))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.configurePanel)
    }
}

/// Configure's main surface: the page chosen, or the row of it opened over its list, each its own view over its own model, in the
/// look the window is drawn in. What ``ChannelsView`` hosts.
struct ConfigureSurface: View {
    let shell: ShellModel
    let configure: ConfigureModel
    let pages: ConfigurePages
    let mono: MonoFaces

    var body: some View {
        ConfigurePageView(configure: configure, shell: shell, pages: pages)
            .environment(\.look, shell.look)
            .environment(\.mono, mono)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(ShellIDs.configureSurface)
    }
}

/// The page of Configure chosen, or the agent's or skill's page opened over its list.
package struct ConfigurePageView: View {
    let configure: ConfigureModel
    let shell: ShellModel
    let pages: ConfigurePages

    package init(configure: ConfigureModel, shell: ShellModel, pages: ConfigurePages) {
        self.configure = configure
        self.shell = shell
        self.pages = pages
    }

    package var body: some View {
        let page = configure.chosen
        switch page {
        case .company:
            CompanyPageView(shell: shell, model: pages.company, people: pages.people)
        case .agents:
            if configure.opened != nil {
                AgentPageView(agents: pages.agents, configure: configure)
            } else {
                AgentsPageView(agents: pages.agents, configure: configure)
            }
        case .skills, .connectors, .compute:
            if page == .skills, configure.opened != nil {
                SkillPageView(pages: pages, configure: configure)
            } else {
                FoundationPageView(page: page, pages: pages, configure: configure)
            }
        case .environments:
            EnvironmentsPage(pages: pages)
        }
    }
}

/// A page's rows walked by the keys in the main surface (DESIGN-SYSTEM.md section 6a, principle 3): ↑ and ↓ move the row the keys
/// stand on, which is drawn chosen, Return opens it, Escape gives the keys back to the side panel's list. Each new ask gives the list
/// the keys.
struct PageKeys: ViewModifier {
    let ids: [String]
    let asked: Int
    let open: @MainActor (String) -> Void
    let leave: @MainActor () -> Void
    @Binding var keyed: String?

    func body(content: Content) -> some View {
        content
            .listKeys(ids, chosen: keyed, asked: asked, leave: leave) { keyed = $0 }
            .onKeyPress(.return) {
                guard let keyed, ids.contains(keyed) else { return .ignored }
                open(keyed)
                return .handled
            }
    }
}

/// A page of the company's foundations (``FoundationPage``): Compute, Cloud then Your Macs, each machine with how many of its
/// sandboxes run and its status in words; Skills, the person's own under Yours then the company's, each opening its page; Connectors,
/// the company's then its channels', one whose sign-in lapsed saying it needs the person. Its first read draws skeleton rows of its
/// shape under its title, a failure the server's words with Try again, none at all one notice; one of its two lists unread a quiet
/// line under the other's rows.
private struct FoundationPageView: View {
    let page: ConfigurePage
    let pages: ConfigurePages
    let configure: ConfigureModel
    /// The skeleton of this read showed, so what takes its place fades in.
    @State private var arrived = false
    @State private var keyed: String?
    @Environment(\.look) private var look

    var body: some View {
        let drawn = pages.foundation
        PageFrame(page.title) {
            switch drawn?.state {
            case .reading?, nil:
                PageSection(page.title) {
                    Kit.Loader(Self.reading, waitsOn: FoundationWords.waitingOn, said: Self.readingSaid(page), identifier: ShellIDs.configureLoader(page)) { arrived = true }
                        .onDisappear { DispatchQueue.main.async { arrived = false } }
                }
            case let .failed(words, again)?:
                PageNotice(title: FoundationWords.unread(page.foundation?.listed ?? page.title), words: words, failed: true, action: again ? FoundationWords.tryAgain : nil, press: pages.readAgain)
                    .transition(Kit.arrival(arrived))
            case let .empty(words)?:
                PageNotice(title: words, words: page.foundation?.emptySaid).transition(Kit.arrival(arrived))
            case .listed?:
                if let drawn { listed(drawn).transition(Kit.arrival(arrived)) }
            }
        }
    }

    @ViewBuilder private func listed(_ drawn: FoundationPage) -> some View {
        let opens = drawn.sections.flatMap(\.rows).filter(\.opens).map(\.id)
        VStack(alignment: .leading, spacing: Look.Space.xxl) {
            ForEach(drawn.sections) { section in
                PageSection(section.title, count: section.count) {
                    ForEach(section.rows) { row in
                        FoundationRowView(row: row, page: page, keyed: keyed == row.id) { configure.open(row.id) }
                    }
                }
            }
            if let none = drawn.noMatch { Text(none).font(.interface(.body)).foregroundStyle(Color(look.textTertiary)) }
            if let unread = drawn.unread {
                Text(unread)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textTertiary))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(ShellIDs.configureNote(page))
            }
        }
        .modifier(PageKeys(ids: opens, asked: configure.pageKeysAsked, open: { configure.open($0) }, leave: configure.giveListKeys, keyed: $keyed))
    }

    /// A page's list being read: three of its rows under its title.
    static var reading: [SkeletonRow] {
        Array(repeating: .page(glyph: true), count: 3)
    }

    /// What VoiceOver hears while it is read: "Reading the machines".
    static func readingSaid(_ page: ConfigurePage) -> String {
        FoundationWords.reading(page.foundation?.listed ?? page.title)
    }
}

/// A row of a page of the foundations: a machine's status glyph, else the page's icon; what it names over its detail; at its end its
/// state in words. A connector whose sign-in lapsed leads with the Needs you glyph, in flare, its title in the strong weight, says
/// Needs you at its end and what to do on its second line. A skill's row opens its page.
struct FoundationRowView: View {
    let row: FoundationPage.Row
    let page: ConfigurePage
    let keyed: Bool
    let open: () -> Void

    var body: some View {
        Kit.ListRow(
            row.title, detail: Self.detail(row), glyph: Self.glyph(row, page: page), accessory: Self.accessory(row), selected: keyed, emphasised: row.needsYou,
            main: true, press: { if row.opens { open() } }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.said(row))
        .accessibilityAddTraits(row.opens ? .isButton : [])
        .accessibilityIdentifier(ShellIDs.configureRow(page, row.id))
    }

    static func glyph(_ row: FoundationPage.Row, page: ConfigurePage) -> Kit.RowGlyph {
        if row.needsYou { return .status(.needsYou, said: FoundationWords.needsYou) }
        if let glyph = row.glyph { return .status(glyph, said: row.note ?? "") }
        return .icon(page.icon)
    }

    /// Its detail, and where it needs the person, what they must do after it.
    static func detail(_ row: FoundationPage.Row) -> String? {
        guard row.needsYou, let note = row.note else { return row.detail }
        return [row.detail, note].compactMap(\.self).joined(separator: FoundationWords.between)
    }

    static func accessory(_ row: FoundationPage.Row) -> Kit.RowAccessory {
        if row.needsYou { return .word(FoundationWords.needsYou) }
        return row.note.map(Kit.RowAccessory.word) ?? .none
    }

    /// What VoiceOver hears of it: Needs you first where it does.
    static func said(_ row: FoundationPage.Row) -> String {
        row.needsYou ? [row.title, FoundationWords.needsYou, detail(row)].compactMap(\.self).joined(separator: ", ") : row.said
    }
}

/// One skill's page over Skills (``SkillPageModel``), read-only: Skills › its name in the header, what it is for, Every channel takes it
/// where it attaches by itself, what it says to an agent drawn as the conversation draws Markdown, and its version, when it last
/// changed and who changed it. One deleted says so. Escape, or its crumb, goes back to Skills.
private struct SkillPageView: View {
    let pages: ConfigurePages
    let configure: ConfigureModel
    @Environment(\.look) private var look

    var body: some View {
        let skill = pages.skill
        PageFrame(skill?.name.isEmpty == false ? skill?.name ?? "" : FoundationWords.skills, crumb: Self.crumb(configure)) {
            switch skill?.state {
            case .reading?, nil:
                Kit.Loader(Array(repeating: .page(glyph: false), count: 3), waitsOn: FoundationWords.waitingOn, said: FoundationWords.reading(FoundationWords.skills), identifier: ShellIDs.configureLoader(.skills))
            case let .failed(words, again)?:
                PageNotice(title: FoundationWords.unread(FoundationWords.skills), words: words, failed: true, action: again ? FoundationWords.tryAgain : nil, press: pages.readAgain)
            case .gone?:
                PageNotice(title: FoundationWords.skillGone, words: FoundationWords.skillGoneSaid)
            case .shown?:
                if let skill { shown(skill) }
            }
        }
        .backOnEscape(configure)
        .accessibilityIdentifier(ShellIDs.configureOpened(.skills))
    }

    @ViewBuilder private func shown(_ skill: SkillPageModel) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            if let description = skill.description {
                Text(description).font(.interface(.body)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            }
            if skill.auto {
                Text(FoundationWords.everyChannel).font(.interface(.small)).foregroundStyle(Color(look.textTertiary))
            }
        }
        .accessibilityElement(children: .combine)
        if let content = skill.content {
            MarkdownBlocks(markdown: content, look: look, labels: pages.labels)
                .accessibilityIdentifier(ShellIDs.configureSkillContent)
        }
        if let version = skill.version {
            Text(version)
                .font(.interface(.small))
                .foregroundStyle(Color(look.textTertiary))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(ShellIDs.configureSkillVersion)
        }
    }

    static func crumb(_ configure: ConfigureModel) -> Kit.PlaceLine.Crumb {
        Kit.PlaceLine.Crumb(FoundationWords.skills, identifier: ShellIDs.configureCrumb) { configure.backToList() }
    }
}

extension View {
    /// A page opened over a list holds the keys as it opens and each time it is given them, and Escape goes back to the list.
    func backOnEscape(_ configure: ConfigureModel) -> some View {
        modifier(BackOnEscape(configure: configure))
    }
}

/// What ``View/backOnEscape(_:)`` does.
private struct BackOnEscape: ViewModifier {
    let configure: ConfigureModel
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onChange(of: configure.pageKeysAsked) { focused = true }
            .onKeyPress(.escape) { configure.backToList() ? .handled : .ignored }
    }
}

/// Environments: the person's channels, each opening its own Environment in its channel, where it is set up and edited.
struct EnvironmentsPage: View {
    let pages: ConfigurePages

    var body: some View {
        PageFrame(FoundationWords.environments) {
            let rows = Self.rows(pages.channels)
            if rows.isEmpty {
                PageNotice(title: ConfigureWords.noEnvironments.title, words: ConfigureWords.noEnvironments.words)
            } else {
                PageSection(FoundationWords.environments, note: ConfigureWords.environmentsNote) {
                    PageList(rows, id: { ShellIDs.configureRow(.environments, $0) }, press: { pages.onEnvironment($0) })
                }
            }
        }
    }

    /// A channel's Environment, by its channel.
    static func rows(_ channels: [Channel]) -> [PageRowFacts] {
        channels.map { PageRowFacts(id: $0.id, title: "# \($0.name)", detail: ChannelPart.environment.said) }
    }
}

extension ConfigureModel {
    /// Escape in a page's list: the keys back to the side panel's list.
    func giveListKeys() {
        takeKeys()
    }
}
