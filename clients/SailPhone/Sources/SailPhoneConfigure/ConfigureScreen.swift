import SailAPI
import SailDesign
import SailPanels
import SailPhoneAgents
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// Configure, pushed from the drawer (``ConfigurePanelModel``): **Company**, Templates, Compute, Skills and Connectors, each with how many at
/// its end once read and a chevron to its page; **Agents**, the day's spend against its cap over a thin line of how much of it, and
/// whether the company's agents run, how many and how many work now, with Pause all agents (asked first) or Resume all for an admin,
/// busy in place while it is on its way and, where it did not take, the server's words under it until let go. It holds the lists it
/// counts while it shows, painting what the store holds at once; a pull reads them again. Nothing here is drawn per row from the
/// server: one read a kind.
struct ConfigureScreen: View {
    let session: PhoneSession
    let standing: @MainActor () -> AgentsStanding
    @State private var holds: ConfigureHolds
    @State private var asksPauseAll = false
    /// The launch holds every agent once the page shows.
    @State private var pausesAll: Bool
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    static let kinds: SessionStore.Changed = [.runners, .skills, .connectors, .templates, .me, .agents, .people]

    init(session: PhoneSession, standing: @escaping @MainActor () -> AgentsStanding, pausesAll: Bool = false) {
        self.session = session
        self.standing = standing
        _holds = State(initialValue: ConfigureHolds(store: session.store, kinds: Set(Foundation.allCases), agents: true, templates: true))
        _pausesAll = State(initialValue: pausesAll)
    }

    var body: some View {
        Watching(session, Self.kinds) { store in
            content(ConfigurePanelModel(Self.facts(store, standing: standing())), templates: store.namedTemplates.list.value?.count)
        }
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(FoundationWords.configure)
        .refreshable {
            async let templates: Void = session.store.refreshTemplates()
            await session.store.refreshFoundations()
            await templates
        }
        .alert(AgentWords.pauseAll + "?", isPresented: $asksPauseAll) {
            Button(AgentWords.pause, role: .destructive) { hold(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(AgentWords.pauseAllSaid)
        }
        .onAppear {
            holds.appear(following: session)
            if pausesAll {
                pausesAll = false
                hold(true)
            }
        }
        .onDisappear { holds.disappear() }
        .accessibilityIdentifier("configure-page")
    }

    /// What the page is drawn from, as the store holds it now.
    static func facts(_ store: SessionStore, standing: AgentsStanding) -> ConfigureFacts {
        ConfigureFacts(store: store, standing: standing)
    }

    private func content(_ panel: ConfigurePanelModel, templates: Int?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                AgentsHead(title: FoundationWords.company, count: nil)
                ConfigureRow(title: NamedTemplateWords.templates, note: templates.flatMap { $0 > 0 ? $0.formatted() : nil }, opens: true, open: { shell?.push(.configure(.templates)) }) {
                    ConfigureSymbol(symbol: .environment)
                }
                .accessibilityIdentifier("configure-templates")
                ForEach(panel.rows) { row in
                    ConfigureRow(title: row.page.title, note: row.count, opens: true, open: { shell?.push(.configure(row.page.place)) }) {
                        ConfigureSymbol(symbol: row.page.symbol)
                    }
                    .accessibilityIdentifier("configure-" + row.page.rawValue)
                }
                AgentsHead(title: FoundationWords.agents, count: nil)
                if let spend = panel.spend { SpendRow(spend: spend) }
                if let running = panel.running {
                    RunningRow(running: running) { act in
                        switch act {
                        case .pauseAll: asksPauseAll = true
                        case .resumeAll: hold(false)
                        }
                    }
                }
                if let running = panel.running, let refusal = running.hold.refusal {
                    let said = running.hold.held ? refusal : AgentWords.pauseAllFailed + " " + refusal
                    RefusalLine(words: said) { session.store.letGoCompanyHold() }
                        .padding(.leading, ConfigureMeasure.inset + ConfigureMeasure.tile + ConfigureMeasure.gap)
                        .padding(.trailing, Look.Space.s)
                        .accessibilityIdentifier("configure-hold-refusal")
                }
                if let words = panel.standingUnread {
                    Text(words)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textSecondary))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, ConfigureMeasure.inset)
                        .padding(.top, Look.Space.s)
                }
            }
            .padding(.bottom, Look.Space.xxl)
        }
        .feels(ConfigureWrite(underWay: panel.running?.hold.busy == true, refused: panel.running?.hold.refusal != nil))
    }

    /// Every agent held, or let go: the one hold of the Agents page, what failed of the last let go first.
    private func hold(_ paused: Bool) {
        session.store.letGoCompanyHold()
        session.store.holdCompanyAgents(paused)
    }
}

/// The day's spend: its glyph, Spend today over the amount against its cap, and under them, where a cap is set, a thin line of how
/// much of it is spent, ink on the well. Read as one element: "Spend today, $41.80 of $120.00".
private struct SpendRow: View {
    let spend: ConfigurePanelModel.Spend
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ConfigureRow(title: AgentWords.spend, detail: spend.said, opens: false) { ConfigureSymbol(symbol: .clock) }
            if let share = spend.share {
                Meter(share: share)
                    .padding(.leading, ConfigureMeasure.inset + ConfigureMeasure.tile + ConfigureMeasure.gap)
                    .padding(.trailing, ConfigureMeasure.inset)
                    .padding(.bottom, Look.Space.s)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("configure-spend")
    }
}

/// A share drawn as a line: the well's track, and the ink as far as the share; a share of nothing draws the track alone.
private struct Meter: View {
    let share: Double
    @Environment(\.look) private var look

    var body: some View {
        Capsule()
            .fill(Color(look.fillWellStrong))
            .frame(height: ConfigureMeasure.meter)
            .overlay(alignment: .leading) {
                GeometryReader { box in
                    Capsule().fill(Color(look.text)).frame(width: box.size.width * share)
                }
            }
            .clipShape(Capsule())
    }
}

/// Whether the company's agents run: its state's glyph, its line over how many there are and work, and at its end the hold an admin
/// may ask, busy in place, at a steady width, while it is on its way.
private struct RunningRow: View {
    let running: ConfigurePanelModel.Running
    let act: (CompanyHoldOffer.Act) -> Void
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: ConfigureMeasure.gap) {
            StatusGlyphView(glyph: running.glyph)
                .frame(width: ConfigureMeasure.tile, height: ConfigureMeasure.tile)
            VStack(alignment: .leading, spacing: 0) {
                Text(running.title).sailText(.label.weighted(.medium)).foregroundStyle(Color(look.text)).lineLimit(2)
                if let detail = running.detail { Text(detail).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if let offered = running.hold.act {
                RowButton(Self.words(offered), busy: running.hold.busy, saying: Self.busyWords(offered)) { act(offered) }
                    .accessibilityIdentifier(offered == .pauseAll ? "configure-pause-all" : "configure-resume-all")
            }
        }
        .padding(.leading, ConfigureMeasure.inset)
        .padding(.trailing, Look.Space.l)
        .padding(.vertical, Look.Space.xs)
        .frame(minHeight: ConfigureMeasure.height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("configure-running")
    }

    static func words(_ act: CompanyHoldOffer.Act) -> String {
        switch act {
        case .pauseAll: AgentWords.pauseAll
        case .resumeAll: AgentWords.resumeAll
        }
    }

    static func busyWords(_ act: CompanyHoldOffer.Act) -> String {
        switch act {
        case .pauseAll: AgentWords.pausingAll
        case .resumeAll: AgentWords.resumingAll
        }
    }
}
