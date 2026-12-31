import SailAPI
import SailDesign
import SailPanels
import SailPhoneAgents
import SailPhoneSession
import SailPhoneShell
import SailTouchChat
import SailTouchLook
import SwiftUI

/// A channel's Setup, pushed from its menu (``ChannelSetupPage``): its template with what a sandbox gets of it, the agents that live
/// in it, the skills its agents are given and its connectors, each under its head, a row opening its own page in Configure, each
/// section's offer a plain button under its rows. Open Environment stands under Template and on the empty page, whatever the channel
/// holds: the Environment is where a channel with no template is set up. A skill attached to the channel is detached by a swipe or
/// its row's menu. A template and a skill are chosen on a pick sheet. One write at a time: it says itself where it was asked, and
/// every other waits; a refusal is said there in the server's words. A pull reads it again.
struct ChannelSetupScreen: View {
    let channel: String
    /// The channel's name, for its bar's line.
    let name: String?
    let standing: @MainActor () -> AgentsStanding
    let launch: ChannelSetupLaunch
    @State private var feed: ChannelSetupFeed
    @State private var picking: ChannelSetupPick?
    @State private var launched = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    init(
        session: PhoneSession, channel: String, name: String?, standing: @escaping @MainActor () -> AgentsStanding,
        launch: ChannelSetupLaunch = ChannelSetupLaunch()
    ) {
        self.channel = channel
        self.name = name
        self.standing = standing
        self.launch = launch
        _feed = State(initialValue: ChannelSetupFeed(session: session, channel: channel, standing: standing))
    }

    /// The air at the page's end, which a launch scrolls to.
    private static let end = "end"

    private var model: ChannelSetupModel {
        feed.model
    }

    var body: some View {
        let page = model.page
        ScrollViewReader { reader in
            List {
                Group { content(page) }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color(look.ground))
                    .listRowSeparator(.hidden)
            }
            .onChange(of: launched) { _, _ in if launch.scrolled { reader.scrollTo(Self.end, anchor: .bottom) } }
        }
        .pickList(on: look.ground)
        .environment(\.defaultMinListRowHeight, 0)
        .configureLoader(reading: page.state == .reading, rows: 4, said: ChannelSetupWords.reading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(look.ground).ignoresSafeArea())
        .navigationTitle(ChannelSetupWords.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { BarTitleItem(ChannelSetupWords.title, detail: name.map(FoundationWords.channel)) }
        .refreshable { await model.refresh() }
        .feels(ConfigureWrite(underWay: model.busy != nil, refused: model.refusal != nil))
        .sheet(item: $picking) { pick in ChannelSetupPickSheet(model: model, pick: pick) }
        .onAppear {
            feed.leads { [weak shell] in shell?.push($0) }
            feed.appear()
        }
        .onDisappear { feed.disappear(covered: shell?.holds(.channelSetup(channel)) == true) }
        .onChange(of: standing()) { _, _ in model.heard() }
        .onChange(of: model.page, initial: true) { _, page in launchOnce(page) }
        .accessibilityIdentifier("channel-setup-page")
    }

    @ViewBuilder private func content(_ page: ChannelSetupPage) -> some View {
        switch page.state {
        case .reading: EmptyView()
        case let .failed(words, again):
            ConfigureLack(title: ChannelSetupWords.unread, words: words, retry: again ? { model.tryAgain() } : nil)
        case .gone: ConfigureLack(title: ChannelSetupWords.gone, words: ChannelSetupWords.goneSaid)
        case .shown:
            if let words = page.standingUnread { ConfigureQuiet(words: words) }
            if page.isEmpty {
                ConfigureLack(
                    title: ChannelSetupWords.empty,
                    offer: .init(words: ChannelSetupWords.openEnvironment, id: "channel-setup-environment") { model.onEnvironment(channel) }
                )
            } else {
                template(page.template)
                rows(ChannelSetupWords.agents, page.agents, id: "agents", open: { model.onAgent($0) }) { model.onNewAgent(channel) } lead: { row in
                    AgentMark(letters: AgentWords.initials(of: row.title), side: ConfigureMeasure.tile)
                }
                rows(ChannelSetupWords.skills, page.skills, id: "skills", open: { model.onSkill($0) }) { pick(.skill) } lead: { _ in
                    ConfigureSymbol(symbol: .skill)
                }
                refused { !$0.assigns }
                rows(ChannelSetupWords.connectors, page.connectors, id: "connectors", open: { model.onConnector($0) }) { model.onNewConnector(channel) } lead: { _ in
                    ConfigureSymbol(symbol: .connector)
                }
            }
            ForEach(page.unread, id: \.self) { words in ConfigureQuiet(words: words) }
            Color.clear.frame(height: Look.Space.xxl).accessibilityHidden(true).id(Self.end)
        }
    }

    @ViewBuilder private func template(_ section: ChannelSetupPage.Section<ChannelSetupPage.Template>) -> some View {
        AgentsHead(title: ChannelSetupWords.template, count: nil)
        if let template = section.content {
            ConfigureRow(
                title: template.name ?? template.state, detail: template.stateSaid, note: template.name == nil ? nil : template.state, opens: false
            ) { ConfigureSymbol(symbol: .environment) }
                .accessibilityIdentifier("channel-setup-template")
            ForEach(Array(template.repositories.enumerated()), id: \.offset) { _, row in
                ConfigureRow(title: row.title, detail: row.detail, opens: false) { ConfigureSymbol(symbol: .folder) }
            }
            if let size = template.size {
                ConfigureRow(title: size.title, detail: size.detail, opens: false) { ConfigureSymbol(symbol: .computer) }
            }
            ForEach(template.sizeNotes, id: \.self) { ConfigureQuiet(words: $0) }
        }
        let assigning = model.busy?.assigns == true
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Look.Space.s) { templateButtons(section, assigning: assigning) }
            VStack(alignment: .leading, spacing: 0) { templateButtons(section, assigning: assigning) }
        }
        .padding(.horizontal, ConfigureMeasure.inset)
        refused(\.assigns)
    }

    @ViewBuilder private func templateButtons(_ section: ChannelSetupPage.Section<ChannelSetupPage.Template>, assigning: Bool) -> some View {
        ForEach(ChannelSetupTemplateOffer.under(section), id: \.self) { offer in
            switch offer {
            case let .pick(words):
                RowButton(words, busy: assigning, saying: ChannelSetupWords.underWay(.assign(""))) { pick(.template) }
                    .disabled(model.busy != nil)
                    .accessibilityIdentifier("channel-setup-template-pick")
            case .environment:
                RowButton(ChannelSetupWords.openEnvironment) { model.onEnvironment(channel) }
                    .accessibilityIdentifier("channel-setup-environment")
            }
        }
    }

    /// A section of rows under its head with how many it holds, and its offer under them.
    @ViewBuilder private func rows(
        _ title: String, _ section: ChannelSetupPage.Section<[ChannelSetupPage.Row]>, id: String, open: @escaping @MainActor (String) -> Void,
        offer: @escaping () -> Void, @ViewBuilder lead: @escaping (ChannelSetupPage.Row) -> some View
    ) -> some View {
        if section != .absent { AgentsHead(title: title, count: section.content?.count) }
        ForEach(section.content ?? []) { row in
            ChannelSetupRow(row: row, busy: model.busy, open: { open(row.id) }, detach: { model.detach(skill: row.id) }) { lead(row) }
        }
        if let words = section.offer {
            let writes = id == "skills"
            let attaching = writes && model.busy.map { if case .attach = $0 { true } else { false } } == true
            RowButton(words, busy: attaching, saying: writes ? ChannelSetupWords.underWay(.attach("")) : nil, action: offer)
                .disabled(writes && model.busy != nil)
                .padding(.horizontal, ConfigureMeasure.inset)
                .accessibilityIdentifier("channel-setup-offer-" + id)
        }
    }

    /// What the server said of a write `asked` that did not take, where it was asked.
    @ViewBuilder private func refused(_ asked: (ChannelSetupAsk) -> Bool) -> some View {
        if let refusal = model.refusal, asked(refusal.ask) {
            TouchNotice(refusal.problem.said, tone: .refused, remedy: refusal.problem.remedy, close: { model.dismissRefusal() })
                .padding(.horizontal, TouchCard.side)
                .padding(.vertical, Look.Space.xs)
                .accessibilityIdentifier("channel-setup-refused")
        }
    }

    /// The pick `asked`, over choices read again.
    private func pick(_ asked: ChannelSetupPick) {
        picking = asked
        Task { await model.refresh() }
    }

    /// What the launch asks once there is something to choose from, for a frame of each state.
    private func launchOnce(_ page: ChannelSetupPage) {
        guard !launched, !page.templateChoices.isEmpty, !page.skillChoices.isEmpty else { return }
        launched = true
        if let picks = launch.picks { picking = ChannelSetupPick(rawValue: picks) }
        if let slug = launch.assigns { model.assign(template: slug) }
    }
}

/// An agent, a skill or a connector of a channel's Setup, opening its own page. One the person may detach is detached by a swipe or
/// the row's menu, while no write is under way; while its detach is, it says so where its state stands.
private struct ChannelSetupRow<Lead: View>: View {
    let row: ChannelSetupPage.Row
    let busy: ChannelSetupAsk?
    let open: () -> Void
    let detach: @MainActor () -> Void
    let lead: () -> Lead
    @Environment(\.look) private var look

    init(row: ChannelSetupPage.Row, busy: ChannelSetupAsk?, open: @escaping () -> Void, detach: @escaping @MainActor () -> Void, @ViewBuilder lead: @escaping () -> Lead) {
        self.row = row
        self.busy = busy
        self.open = open
        self.detach = detach
        self.lead = lead
    }

    var body: some View {
        let detaching = busy == .detach(row.id)
        let placed = ChannelSetupRowWords(row)
        ConfigureRow(
            title: row.title, lines: placed.lines, note: detaching ? busy.map(ChannelSetupWords.underWay) : placed.note, needsYou: row.needsYou,
            opens: true, open: open, lead: lead
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if row.detaches, busy == nil { detachButton.tint(Color(look.error)) }
        }
        .contextMenu {
            if row.detaches, busy == nil { detachButton }
        }
        .accessibilityIdentifier("channel-setup-row-" + row.id)
    }

    private var detachButton: some View {
        Button(ChannelSetupWords.detach, symbol: Symbol.close, role: .destructive, action: detach)
    }
}

/// What stands under the Template head, in order: the template's pick where the person may, and Open Environment, always.
enum ChannelSetupTemplateOffer: Hashable {
    case pick(String)
    case environment

    static func under(_ section: ChannelSetupPage.Section<ChannelSetupPage.Template>) -> [Self] {
        [section.offer.map(Self.pick), .environment].compactMap(\.self)
    }
}

/// Where a row's words stand. A skill every channel takes says so as a further line, its title and description having the row's
/// width; any other state is short and stands at the row's end.
struct ChannelSetupRowWords: Equatable {
    let lines: [String]
    let note: String?

    init(_ row: ChannelSetupPage.Row) {
        let under = row.state == ChannelSetupWords.everyChannel
        lines = row.lines + (under ? [row.state].compactMap(\.self) : [])
        note = under ? nil : row.state
    }
}

private extension ChannelSetupAsk {
    /// It assigns a template, where every other writes a skill.
    var assigns: Bool {
        if case .assign = self { true } else { false }
    }
}

/// What a channel's Setup is choosing on a sheet.
enum ChannelSetupPick: String, Identifiable {
    case template, skill

    var id: String {
        rawValue
    }
}

/// The pick sheet of a channel's template (the chosen one checked) or of a company skill to attach, by name.
struct ChannelSetupPickSheet: View {
    let model: ChannelSetupModel
    let pick: ChannelSetupPick

    var body: some View {
        switch pick {
        case .template:
            ChoiceSheet(
                title: model.page.template.content == nil ? ChannelSetupWords.chooseTemplate : ChannelSetupWords.changeTemplate,
                options: Self.options(model.page.templateChoices), chosen: model.page.templateChoices.first(where: \.chosen)?.id,
                id: "channel-setup-templates"
            ) { model.assign(template: $0) }
        case .skill:
            ChoiceSheet(
                title: ChannelSetupWords.attachSkill, options: Self.options(model.page.skillChoices), chosen: nil, id: "channel-setup-skills"
            ) { model.attach(skill: $0) }
        }
    }

    static func options(_ choices: [ChannelSetupPage.Choice]) -> [ChoiceOption<String>] {
        choices.map { ChoiceOption(choice: $0.id, title: $0.title, detail: $0.detail) }
    }
}
