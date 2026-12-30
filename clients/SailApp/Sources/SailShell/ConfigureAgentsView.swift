import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession
import SwiftUI

/// Configure ▸ Agents (``AgentsPanelModel``, the phone's): **Company**, whether the company's agents run, how many and how many work
/// now, with Pause all agents (asked first) or Resume all for an admin, busy in place, the server's words under it where it did not
/// take; and the day's spend against its cap over a thin line of how much. Then the company's agents grouped by what matters now
/// (Needs you, Working, Scheduled, Paused, Idle), state in words, a group of many its first rows and Show all; then the coding agents
/// with the person's sign-in to each. A company agent's row opens its page over the list; Resume, where it is offered, is its hover
/// action, its right-click menu's and VoiceOver's. Its first read draws skeleton rows of its shape, a failure the server's words with
/// Try again, a company with no agents one notice. At its head's end, for whoever may make an agent, New agent, which opens its form.
struct AgentsPageView: View {
    let agents: ConfigureAgents
    let configure: ConfigureModel
    /// The skeleton of the first read showed, so what takes its place fades in.
    @State private var arrived = false
    @State private var keyed: String?
    @Environment(\.look) private var look

    var body: some View {
        let panel = agents.panel
        PageFrame(AgentWords.title) {
            if let adds = agents.adds {
                Kit.Button(adds, size: .small) { configure.open(.new) }.accessibilityIdentifier(ShellIDs.configureAdd(.agents))
            }
        } content: {
            CompanyAgentsSection(company: agents.company, agents: agents)
            if let words = panel.standingUnread { AgentsNote(words: words) }
            if let words = panel.routinesUnread { AgentsNote(words: AgentWords.routinesUnread + " " + words, again: agents.tryAgain) }
            switch panel.state {
            case .reading:
                PageSection(AgentWords.title) {
                    Kit.Loader(Array(repeating: .page(glyph: true), count: 4), waitsOn: AgentWords.waitingOn, said: AgentWords.reading, identifier: ShellIDs.configureLoader(.agents)) { arrived = true }
                        .onDisappear { DispatchQueue.main.async { arrived = false } }
                }
            case let .failed(words, again):
                PageNotice(title: AgentWords.unread, words: words, failed: true, action: again ? AgentWords.tryAgain : nil, press: agents.tryAgain)
                    .transition(Kit.arrival(arrived))
            case .empty:
                PageNotice(title: AgentWords.empty, words: AgentWords.emptySaid).transition(Kit.arrival(arrived))
            case .listed:
                listed(panel).transition(Kit.arrival(arrived))
            }
        }
    }

    @ViewBuilder private func listed(_ panel: AgentsPanelModel) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.xxl) {
            if panel.companyEmpty { AgentsNote(words: AgentWords.empty + ". " + AgentWords.emptySaid) }
            ForEach(panel.sections) { section in
                PageSection(section.group.title, count: section.count) {
                    ForEach(section.rows) { row in
                        AgentRowView(row: row, needsYou: section.group == .needsYou, keyed: keyed == row.id, agents: agents) { configure.open(.row(row.id)) }
                    }
                    if section.capped {
                        let id = Self.showAll(section.group)
                        Kit.ListRow(AgentWords.showAll, accessory: .count(section.count), selected: keyed == id, main: true, press: { agents.showWhole(section.group) })
                            .accessibilityLabel(AgentWords.showAll + ", " + section.count.formatted())
                            .accessibilityIdentifier(ShellIDs.configureShowAll(section.group.rawValue))
                    }
                }
            }
        }
        .animation(KitMotion.leave(Look.Timing.fade), value: Self.standing(panel))
        .modifier(PageKeys(ids: Self.keyed(panel), asked: configure.pageKeysAsked, open: open, leave: configure.giveListKeys, keyed: $keyed))
    }

    /// Which rows stand in which group, by their ids, a capped group's Show all among them: what the list fades for, a row coming
    /// or going (DESIGN-SYSTEM.md section 3.7: an animation is scoped to the value that changed). A row whose words, state or
    /// figures change stands where it stood, and is drawn again at once with nothing animated.
    static func standing(_ panel: AgentsPanelModel) -> [[String]] {
        panel.sections.map { section in [section.id] + section.rows.map(\.id) + (section.capped ? [showAll(section.group)] : []) }
    }

    /// The rows the keys walk, in the page's order: each company agent's, which opens its page, and each capped group's Show all.
    static func keyed(_ panel: AgentsPanelModel) -> [String] {
        panel.sections.flatMap { section in
            section.rows.filter(\.opens).map(\.id) + (section.capped ? [showAll(section.group)] : [])
        }
    }

    /// The key of a group's Show all among the rows the keys walk.
    static func showAll(_ group: AgentsPanelModel.Group) -> String {
        "showAll." + group.rawValue
    }

    /// Return on the row the keys stand on: Show all shows its group whole, an agent's row opens its page.
    private func open(_ id: String) {
        if let group = AgentsPanelModel.Group.allCases.first(where: { Self.showAll($0) == id }) { return agents.showWhole(group) }
        configure.open(.row(id))
    }
}

/// The company line of Agents: whether its agents run, with the hold an admin may ask and, where it did not take, the server's words
/// under it with Dismiss, once the person and the agents are read; and the day's spend against its cap, once the server says one.
struct CompanyAgentsSection: View {
    let company: ConfigurePanelModel
    let agents: ConfigureAgents
    @Environment(\.look) private var look

    var body: some View {
        if company.running != nil || company.spend != nil {
            PageSection(FoundationWords.company) {
                if let running = company.running { runningRows(running) }
                if let spend = company.spend { spendRow(spend) }
            }
        }
    }

    @ViewBuilder private func runningRows(_ running: ConfigurePanelModel.Running) -> some View {
        PageRowFrame {
            Text(running.title).font(.interface(.label)).foregroundStyle(Color(look.text))
            if let detail = running.detail { Text(detail).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)) }
        } trailing: {
            if let act = running.hold.act {
                Kit.Button(Self.words(act, busy: running.hold.busy), size: .small, busy: running.hold.busy) { agents.holdAll(act == .pauseAll) }
                    .disabled(running.hold.busy)
                    .accessibilityIdentifier(act == .pauseAll ? ShellIDs.configurePauseAll : ShellIDs.configureResumeAll)
            }
        }
        .accessibilityIdentifier(ShellIDs.configureRunning)
        if let refusal = Self.refusal(running.hold) {
            HStack(spacing: Look.Space.s) {
                Kit.InlineError(refusal)
                Kit.Button(AgentWords.dismiss, kind: .quiet, size: .small, action: agents.letGoHold)
            }
            .padding(.leading, RowStyle.list.leading)
            .padding(.bottom, Look.Space.m)
            .accessibilityIdentifier(ShellIDs.configureHoldRefusal)
        }
    }

    private func spendRow(_ spend: ConfigurePanelModel.Spend) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PageRow(AgentWords.spend, detail: spend.said)
            if let share = spend.share {
                Meter(share: share)
                    .padding(.leading, RowStyle.list.leading)
                    .padding(.trailing, RowStyle.list.trailing)
                    .padding(.bottom, Look.Space.m)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(ShellIDs.configureSpend)
    }

    /// What the hold's button says, and while it is on its way.
    static func words(_ act: CompanyHoldOffer.Act, busy: Bool) -> String {
        switch act {
        case .pauseAll: busy ? AgentWords.pausingAll : AgentWords.pauseAll
        case .resumeAll: busy ? AgentWords.resumingAll : AgentWords.resumeAll
        }
    }

    /// The server's refusal of the hold, said with what did not take where it was Pause all.
    static func refusal(_ hold: CompanyHoldOffer) -> String? {
        hold.refusal.map { hold.held ? $0 : AgentWords.pauseAllFailed + " " + $0 }
    }
}

/// A share drawn as a line: the well's track, and the ink as far as the share.
private struct Meter: View {
    let share: Double
    @Environment(\.look) private var look

    var body: some View {
        Capsule()
            .fill(Color(look.fillWellStrong))
            .frame(height: MeterMeasure.height)
            .overlay(alignment: .leading) {
                GeometryReader { box in
                    Capsule().fill(Color(look.text)).frame(width: box.size.width * share)
                }
            }
            .clipShape(Capsule())
    }
}

/// A quiet line of a page over its list: why something is not said or offered, with Try again where asking again may mend it.
private struct AgentsNote: View {
    let words: String
    var again: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            Text(words).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let again { Kit.Button(AgentWords.tryAgain, size: .small, action: again) }
        }
        .accessibilityElement(children: .contain)
    }
}

/// An agent's row, its name in the strong weight under Needs you: a company agent's mark or a coding agent's program, its name over
/// its line, and at its end when it runs next or how long ago it ran, its state in words and no status glyph; Resume as its action,
/// shown under the pointer or with the keys on it (Tab reaches it), in its right-click menu and VoiceOver's, busy in place
/// ("Resuming"), the server's refusal under it with Dismiss. A coding agent's row opens nothing, and takes no hover and no press.
private struct AgentRowView: View {
    let row: AgentsPanelModel.Row
    /// It stands under Needs you: its name in the strong weight.
    let needsYou: Bool
    let keyed: Bool
    let agents: ConfigureAgents
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Kit.ListRow(
                row.name, detail: row.detail, glyph: Self.glyph(row), accessory: Self.accessory(row), actions: actions, selected: keyed,
                emphasised: needsYou, main: true, context: actions.isEmpty ? nil : (Self.menu, { _ in resume() }), press: row.opens ? open : nil
            )
            .accessibilityLabel(row.said)
            .accessibilityAddTraits(row.opens ? .isButton : [])
            if let refusal = row.refusal {
                HStack(spacing: Look.Space.s) {
                    Kit.InlineError(refusal)
                    Kit.Button(AgentWords.dismiss, kind: .quiet, size: .small) { agents.letGoRefusal(row.id) }
                }
                .padding(.leading, ListRowMeasure.mainInset + ListRowMeasure.glyph + ListRowMeasure.glyphGap)
                .padding(.bottom, Look.Space.s)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ShellIDs.configureRow(.agents, row.id))
    }

    /// Resume, where the row offers it and nothing is on its way.
    private var actions: [Kit.RowAction] {
        guard case .resume? = row.offer, !row.busy else { return [] }
        return [Kit.RowAction(.symbol(.resume), tip: AgentWords.resume) { resume() }]
    }

    private func resume() {
        agents.resume(row.id)
    }

    static let menu = [MenuItem.row(MenuChoice("resume", AgentWords.resume, icon: .symbol(.resume)))]

    static func glyph(_ row: AgentsPanelModel.Row) -> Kit.RowGlyph {
        switch row.face {
        case .company: .icon(.symbol(.agent))
        case let .harness(harness, name): .mark(.line(ProgramMark.of(harness: harness).family.icon), said: name)
        }
    }

    /// Its end: Resuming while its resume is on its way, else when it runs next or ran.
    static func accessory(_ row: AgentsPanelModel.Row) -> Kit.RowAccessory {
        if row.busy { return .word(AgentWords.resuming) }
        return row.trailing.map(Kit.RowAccessory.word) ?? .none
    }
}
