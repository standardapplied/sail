import SailAPI
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession
import SwiftUI

/// One company agent's page over Agents (``AgentPageModel``, the phone's), as a thread opens over its channel: Agents › its name in
/// the header, its crumb going back to the list, as Escape does. Under the header what runs it and where it stands, what it is for,
/// and what the person may do: Resume as the one primary while it is paused, else Run now (asked first: it may cost, and it writes)
/// and Pause, quiet, each only where the person may, busy in place, the server's refusal under them in its words; why Run now is not
/// offered where it is not. Then **Now**, the thread it works in (its desk), which opens in its channel; **Schedule**, every rule
/// that wakes it in plain words; **Spend today**, with its cap; **Recent runs**, newest first, each opening the thread it ran in, more
/// on Show more runs. Its first read draws skeleton rows; an agent no longer among the person's says so.
struct AgentPageView: View {
    let agents: ConfigureAgents
    let configure: ConfigureModel
    @State private var arrived = false
    @Environment(\.look) private var look

    var body: some View {
        let page = agents.agent
        PageFrame(Self.title(page), crumb: Kit.PlaceLine.Crumb(AgentWords.title, identifier: ShellIDs.configureCrumb) { configure.backToList() }) {
            switch page?.state {
            case .shown?: if let page { shown(page).transition(Kit.arrival(arrived)) }
            case let .failed(words, again)?:
                PageNotice(title: AgentWords.unread, words: words, failed: true, action: again ? AgentWords.tryAgain : nil, press: agents.tryAgain)
            case .gone?: PageNotice(title: AgentWords.gone, words: AgentWords.goneSaid)
            case .reading?, nil:
                Kit.Loader(Array(repeating: .page(glyph: false), count: 4), waitsOn: AgentWords.waitingOn, said: AgentWords.reading, identifier: ShellIDs.configureLoader(.agents)) { arrived = true }
            }
        }
        .backOnEscape(configure)
        .accessibilityIdentifier(ShellIDs.configureOpened(.agents))
    }

    static func title(_ page: AgentPageModel?) -> String {
        guard let name = page?.name, !name.isEmpty else { return AgentWords.title }
        return name
    }

    @ViewBuilder private func shown(_ page: AgentPageModel) -> some View {
        VStack(alignment: .leading, spacing: Look.Space.xxl) {
            AgentHead(page: page, agents: agents)
            if !page.now.isEmpty {
                PageSection(page.working ? AgentWords.now : AgentWords.desk) {
                    ForEach(Array(page.now.enumerated()), id: \.offset) { _, line in
                        Kit.ListRow(
                            line.title, detail: line.detail, glyph: .icon(.symbol(.hash)), accessory: line.thread == nil ? .none : .mark(.symbol(.chevronTrailing), said: nil),
                            main: true, press: { if let thread = line.thread { agents.open(thread: thread) } }
                        )
                        .accessibilityIdentifier(ShellIDs.configureAgentNow)
                    }
                }
            }
            if !page.schedule.isEmpty || page.nextRun != nil {
                PageSection(AgentWords.schedule) { ScheduleRows(lines: page.schedule, next: page.nextRun) }
            }
            if let spend = page.spend {
                PageSection(AgentWords.spend, note: page.spendNote) {
                    Kit.ListRow(spend, main: true).accessibilityIdentifier(ShellIDs.configureAgentSpend)
                }
            }
            PageSection(AgentWords.runs) { RunsRows(runs: page.runs, agents: agents) }
        }
    }
}

/// The head of an agent's page: what runs it and where it stands, what it is for, and the acts the person may take.
private struct AgentHead: View {
    let page: AgentPageModel
    let agents: ConfigureAgents
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            VStack(alignment: .leading, spacing: 0) {
                Text(page.kind).font(.interface(.small)).foregroundStyle(Color(look.textSecondary))
                Text(page.standing).font(.interface(.label)).foregroundStyle(Color(look.text))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(ShellIDs.configureAgentStanding)
            if let description = page.description {
                Text(description).font(.interface(.body)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            }
            if let waitsOn = page.waitsOn { Line(words: waitsOn) }
            if case let .signIn(_, named)? = page.signIn { Line(words: AgentWords.needsYourSignIn(named)) }
            if case let .signIn(_, named)? = page.signInToUse { Line(words: AgentWords.signInToUse(named)) }
            if let words = page.standingUnread { Line(words: words) }
            if let words = page.routinesUnread {
                HStack(spacing: Look.Space.m) {
                    Line(words: words)
                    Kit.Button(AgentWords.tryAgain, size: .small, action: agents.tryAgain)
                }
            }
            AgentActs(page: page, agents: agents)
        }
    }

    /// A quiet line under the head.
    private struct Line: View {
        let words: String
        @Environment(\.look) private var look

        var body: some View {
            Text(words).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What the person may do on an agent's page: the one primary (Resume) where there is one, then the quiet ones (Run now, Pause),
/// busy where the person's write is on its way; why Run now is not offered; the server's refusal under them, in its words.
struct AgentActs: View {
    let page: AgentPageModel
    let agents: ConfigureAgents
    @Environment(\.look) private var look

    var body: some View {
        if page.primary != nil || !page.acts.isEmpty || page.refusal != nil || page.runNowBlocked != nil {
            VStack(alignment: .leading, spacing: Look.Space.s) {
                HStack(spacing: Look.Space.s) {
                    if let primary = page.primary { button(primary, kind: .primary) }
                    ForEach(page.acts, id: \.self) { act in button(act, kind: .secondary) }
                }
                if let blocked = page.runNowBlocked {
                    Text(blocked).font(.interface(.small)).foregroundStyle(Color(look.textTertiary)).accessibilityIdentifier(ShellIDs.configureAgentBlocked)
                }
                if let refusal = page.refusal {
                    HStack(spacing: Look.Space.s) {
                        Kit.InlineError(refusal)
                        Kit.Button(AgentWords.dismiss, kind: .quiet, size: .small) { agents.letGoRefusal(page.id) }
                    }
                    .accessibilityIdentifier(ShellIDs.configureAgentRefusal)
                }
            }
        }
    }

    private func button(_ act: AgentPageModel.Act, kind: ButtonKind) -> some View {
        let busy = Self.busy(act, page.busy)
        return Kit.Button(Self.words(act, busy: busy), kind: kind, size: .small, busy: busy) { press(act) }
            .disabled(page.busy != nil)
            .accessibilityIdentifier(ShellIDs.configureAgentAct(Self.id(act)))
    }

    private func press(_ act: AgentPageModel.Act) {
        switch act {
        case .resume: agents.resume(page.id)
        case .pause: agents.pause(page.id)
        case .runNow: agents.askRunNow()
        case let .openDesk(thread): agents.open(thread: thread)
        case .signIn: break
        }
    }

    /// What a button says, and while what it sent is on its way.
    static func words(_ act: AgentPageModel.Act, busy: Bool) -> String {
        switch act {
        case .resume: busy ? AgentWords.resuming : AgentWords.resume
        case .runNow: busy ? AgentWords.starting : AgentWords.runNow
        case .pause: busy ? AgentWords.pausing : AgentWords.pause
        case .openDesk: AgentWords.openDesk
        case .signIn: AgentWords.signIn
        }
    }

    static func busy(_ act: AgentPageModel.Act, _ kind: AgentWrite.Kind?) -> Bool {
        switch (act, kind) {
        case (.runNow, .run?), (.pause, .pause?), (.resume, .resume?): true
        default: false
        }
    }

    static func id(_ act: AgentPageModel.Act) -> String {
        switch act {
        case .resume: "resume"
        case .runNow: "runNow"
        case .pause: "pause"
        case .openDesk: "desk"
        case .signIn: "signIn"
        }
    }
}

/// Every rule that wakes it, a row each, a cron the words cannot say plainly in the code face with its zone; then when it runs next.
private struct ScheduleRows: View {
    let lines: [ScheduleWords.Line]
    let next: String?
    @Environment(\.look) private var look
    @Environment(\.mono) private var mono

    var body: some View {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
            switch line {
            case let .words(words): Kit.ListRow(words, main: true)
            case let .cron(cron, zone, off):
                HStack(spacing: Look.Space.s) {
                    Text(cron).font(mono.code).foregroundStyle(Color(look.text))
                    if let zone { Text(zone).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)) }
                    if off { Text(ScheduleWords.off).font(.interface(.small)).foregroundStyle(Color(look.textSecondary)) }
                }
                .padding(.horizontal, ListRowMeasure.mainInset)
                .frame(maxWidth: .infinity, minHeight: ListRowMeasure.mainOneLine, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityIdentifier(ShellIDs.configureAgentSchedule)
        if let next { Kit.ListRow(next, main: true) }
    }
}

/// The agent's runs: skeleton rows while they are read, why they could not be with Try again, none in one line, else each run's result
/// glyph, its result over what it said of itself and when, how long and what it cost, opening the thread it ran in; Show more runs
/// while more may be asked.
private struct RunsRows: View {
    let runs: AgentPageModel.Runs
    let agents: ConfigureAgents
    @State private var arrived = false

    var body: some View {
        switch runs {
        case .reading:
            Kit.Loader(Array(repeating: .page(glyph: true), count: 3), waitsOn: AgentWords.waitingOn, said: AgentWords.readingRuns, identifier: ShellIDs.configureAgentRunsLoader) { arrived = true }
        case let .failed(words, again):
            PageRowFrame {
                Kit.InlineError(AgentWords.runsUnread + " " + words)
            } trailing: {
                if again { Kit.Button(AgentWords.tryAgain, size: .small, action: agents.readRunsAgain) }
            }
        case let .listed(rows, more):
            if rows.isEmpty { Kit.ListRow(AgentWords.noRuns, main: true) }
            ForEach(rows) { row in
                Kit.ListRow(row.title, detail: Self.detail(row), glyph: .status(row.glyph, said: row.title), main: true, press: {
                    if let thread = row.thread { agents.open(thread: thread) }
                })
                .accessibilityLabel(row.said)
                .accessibilityIdentifier(ShellIDs.configureAgentRun(row.id))
                .transition(Kit.arrival(arrived))
            }
            if more {
                Kit.ListRow(AgentWords.showMore, main: true, press: agents.moreRuns).accessibilityIdentifier(ShellIDs.configureAgentMoreRuns)
            }
        }
    }

    /// What the run said of itself, then when, how long and what it cost.
    static func detail(_ row: AgentPageModel.RunRow) -> String {
        [row.detail, row.facts].compactMap(\.self).joined(separator: FoundationWords.between)
    }
}
