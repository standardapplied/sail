import AppKit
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

/// Configure's main surface: the page chosen, or what is opened over its list, each its own view over its own model, in the look the
/// window is drawn in. What ``ChannelsView`` hosts, in a ``ConfigureHost``.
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

/// Configure's surface as the window hosts it, and a form's keys where the window gives them (DESIGN-SYSTEM.md section 6a): while a
/// form shows, the registry's keys for its primary (``KeyAction/submitForm``, ``KeyAction/save``) press it from anywhere on the page,
/// before the menu bar is asked, and Escape, which a field passes up as a cancel, backs out of it as its Cancel does. Hidden,
/// under a sheet, or while a view outside it holds the keys (the jump field), it takes no key.
final class ConfigureHost: NSHostingView<ConfigureSurface> {
    private let configure: ConfigureModel

    required init(rootView: ConfigureSurface) {
        configure = rootView.configure
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    /// The form whose keys these are now.
    private var form: (any ConfigureForm)? {
        let elsewhere = (window?.firstResponder as? NSView).map { !$0.isDescendant(of: self) } ?? false
        return isHiddenOrHasHiddenAncestor || window?.attachedSheet != nil || elsewhere ? nil : configure.formShown
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let form, [KeyAction.submitForm, .save].contains(where: { Keys.chord($0).pressed(by: event) }) else { return super.performKeyEquivalent(with: event) }
        form.submit()
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        guard form != nil else { return super.cancelOperation(sender) }
        configure.backToList()
    }
}

/// The page of Configure chosen, or what is opened over its list: an agent's page, a skill's, a machine's, a form.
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
        switch (page, configure.opened) {
        case (.company, _): CompanyPageView(shell: shell, model: pages.company, people: pages.people)
        case (.agents, .row): AgentPageView(agents: pages.agents, configure: configure)
        case (.agents, .new), (.agents, .edit): AgentEditPageView(edit: pages.agents.editing, configure: configure)
        case (.agents, _): AgentsPageView(agents: pages.agents, configure: configure)
        case (.skills, .row): SkillPageView(pages: pages, configure: configure)
        case (.compute, .row): MachinePageView(compute: pages.compute, pages: pages, configure: configure)
        case (.compute, .new): EnrollPageView(enrollment: pages.compute.enrollment, configure: configure)
        case (.skills, _), (.connectors, _), (.compute, _): FoundationPageView(page: page, pages: pages, configure: configure)
        case (.environments, _): EnvironmentsPage(pages: pages)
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

/// A page of the company's foundations (``FoundationPage``): Compute, the server, Cloud then Your Macs, each machine with how many
/// of its sandboxes run and its status in words, each opening its page; Skills, the person's own under Yours then the company's, each opening its page; Connectors,
/// the company's then its channels', one whose sign-in lapsed saying it needs the person. Its first read draws skeleton rows of its
/// shape under its title, a failure the server's words with Try again, none at all one notice; one of its two lists unread a quiet
/// line under the other's rows. At its head's end, where the person may add one, the one button that opens the page's form
/// (``ConfigurePages/adds(_:)``).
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
            if let adds = pages.adds(page) {
                Kit.Button(adds, size: .small) { configure.open(.new) }.accessibilityIdentifier(ShellIDs.configureAdd(page))
            }
        } content: {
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
                        FoundationRowView(row: row, page: page, keyed: keyed == row.id) { configure.open(.row(row.id)) }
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
        .modifier(PageKeys(ids: opens, asked: configure.pageKeysAsked, open: { configure.open(.row($0)) }, leave: configure.giveListKeys, keyed: $keyed))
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

/// A row of a page of the foundations: the page's icon (state is said in words, never a dot); what it names over its detail; at its
/// end its state in words. A connector whose sign-in ended says Needs you in flare at its end, its title in the strong weight. A
/// skill's row opens its page; any other row opens nothing, and takes no hover and no press.
struct FoundationRowView: View {
    let row: FoundationPage.Row
    let page: ConfigurePage
    let keyed: Bool
    let open: () -> Void

    var body: some View {
        Kit.ListRow(
            row.title, detail: row.detail, glyph: .icon(page.icon), accessory: Self.accessory(row), selected: keyed, emphasised: row.needsYou,
            main: true, press: row.opens ? open : nil
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.said)
        .accessibilityAddTraits(row.opens ? .isButton : [])
        .accessibilityIdentifier(ShellIDs.configureRow(page, row.id))
    }

    static func accessory(_ row: FoundationPage.Row) -> Kit.RowAccessory {
        guard let note = row.note else { return .none }
        return row.needsYou ? .needsYou(note) : .word(note)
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
        .openedPageKeys(configure)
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
    /// A page opened over a list holds the keys as it opens and each time it is given them: ↑ and ↓ move the row the keys stand on among
    /// `ids` (drawn chosen through `keyed`), Return does what that row does, Escape goes back to the list.
    func openedPageKeys(_ configure: ConfigureModel, ids: [String] = [], keyed: Binding<String?> = .constant(nil), open: @escaping @MainActor (String) -> Void = { _ in }) -> some View {
        modifier(OpenedPageKeys(configure: configure, ids: ids, keyed: keyed, open: open))
    }
}

/// What ``View/openedPageKeys(_:ids:keyed:open:)`` does.
private struct OpenedPageKeys: ViewModifier {
    let configure: ConfigureModel
    let ids: [String]
    @Binding var keyed: String?
    let open: @MainActor (String) -> Void
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onChange(of: configure.pageKeysAsked) { focused = true }
            .onKeyPress(.upArrow) { step(-1) }
            .onKeyPress(.downArrow) { step(1) }
            .onKeyPress(.return) {
                guard let keyed, ids.contains(keyed) else { return .ignored }
                open(keyed)
                return .handled
            }
            .onKeyPress(.escape) { configure.backToList() ? .handled : .ignored }
    }

    private func step(_ by: Int) -> KeyPress.Result {
        guard let next = ListKeys.next(after: keyed, by: by, in: ids) else { return .ignored }
        keyed = next
        return .handled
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
