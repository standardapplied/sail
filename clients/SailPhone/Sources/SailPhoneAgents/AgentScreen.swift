import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// One company agent's page (``AgentPageModel``), pushed from its row, from People and agents, or wherever an agent is named: its tile,
/// name, kind and where it stands; Resume as the one primary while it is paused, else Run now (asked first, on a short sheet: it may
/// cost and it writes), Pause and Open desk thread, quiet, each only where the person may; then Now, Triggers, Spend today and Recent
/// runs, each a section of its own under its head. A run's row opens the thread it ran in. Its first read draws skeleton rows; an
/// agent no longer among the person's says so.
struct AgentScreen: View {
    @State private var held: HeldAgentsFeed
    @State private var asksRunNow: Bool
    @State private var still = StillShown()
    /// The skeleton of the page's first read showed, and of its runs: what takes each one's place fades in.
    @State private var arrived = false
    @State private var runsArrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    init(session: PhoneSession, agent: String, reading: AgentsReading, asksRunNow: Bool = false) {
        _held = State(initialValue: HeldAgentsFeed { AgentsFeed(session: session, page: .one(agent), standing: reading.standing, refreshStanding: reading.refresh) })
        _asksRunNow = State(initialValue: asksRunNow)
    }

    private var feed: AgentsFeed {
        held.feed
    }

    var body: some View {
        let page = feed.agent
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                switch page?.state {
                case .shown?: if let page { Group { shown(page) }.transition(TouchLoader.arrival(arrived)) }
                case let .failed(words, again)?: AgentsFailed(words: words, again: again) { feed.tryAgain() }.transition(TouchLoader.arrival(arrived))
                case .gone?: gone.transition(TouchLoader.arrival(arrived))
                case .reading?, nil:
                    TouchLoader(Array(repeating: .page(glyph: false), count: 4), waitsOn: AgentWords.waitingOn, said: AgentWords.reading) { arrived = true }
                        .padding(.horizontal, Look.Space.xl)
                        .padding(.top, Look.Space.xl)
                }
            }
            .padding(.bottom, Look.Space.xxl)
        }
        .background(Color(look.ground).ignoresSafeArea())
        .navigationTitle(page?.name.isEmpty == false ? page?.name ?? "" : "Agent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbar { edit(page) }
        .refreshable { await feed.refresh() }
        .haptic(.done, trigger: WritesStanding(page), when: WritesStanding.took)
        .haptic(.refused, trigger: WritesStanding(page), when: WritesStanding.refused)
        .onChange(of: page?.acts.contains(.runNow) == true) { _, offered in
            if !offered { asksRunNow = false }
        }
        .sheet(isPresented: $asksRunNow) {
            if let page { RunNowSheet(name: page.name, said: page.runNowSaid) { feed.runNow(page.id) } }
        }
        .task { feed.start() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Look.Timing.ages))
                feed.redraw()
            }
        }
        .onAppear { still.shown = true }
        .onDisappear { still.shown = false }
        .accessibilityIdentifier("agent-page")
    }

    /// Edit in the bar, beside what is there: its owner's or an admin's.
    @ToolbarContentBuilder private func edit(_ page: AgentPageModel?) -> some ToolbarContent {
        if let page, page.state == .shown, page.mayEdit {
            ToolbarItem(placement: .topBarTrailing) {
                Button(AgentFormWords.edit) { shell?.push(.agentEdit(page.id)) }
                    .sailText(.label)
                    .accessibilityIdentifier("agent-edit")
            }
        }
    }

    @ViewBuilder private func shown(_ page: AgentPageModel) -> some View {
        AgentHead(page: page)
        if case let .signIn(harness, named)? = page.signIn {
            HStack(spacing: Look.Space.m) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(AgentWords.needsYourSignIn(named)).sailText(.small).foregroundStyle(Color(look.text))
                    SignInLine(harness: harness)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SignInButton(harness: harness, named: named, still: still)
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.m)
        }
        if let waitsOn = page.waitsOn { AgentLine(words: waitsOn, glyph: .failed) }
        if case let .signIn(harness, named)? = page.signInToUse {
            HStack(spacing: Look.Space.m) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(AgentWords.signInToUse(named)).sailText(.small).foregroundStyle(Color(look.textSecondary))
                    SignInLine(harness: harness)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SignInButton(harness: harness, named: named, still: still)
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.m)
        }
        if let words = page.standingUnread { AgentLine(words: words) }
        if let words = page.routinesUnread {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary))
                RowButton(AgentWords.tryAgain) { feed.tryAgain() }
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        AgentActs(page: page, act: act) { feed.letGoRefusal(page.id) }
        if !page.now.isEmpty {
            AgentsHead(title: page.working ? AgentWords.now : AgentWords.desk, count: nil)
            ForEach(NamedLine.named(page.now) { $0.thread ?? $0.title }) { named in
                NowRow(line: named.line) { if let thread = named.line.thread { shell?.push(.thread(thread)) } }
            }
        }
        if !page.schedule.isEmpty || page.nextRun != nil {
            AgentsHead(title: AgentWords.triggers, count: nil)
            ScheduleLines(lines: page.schedule, next: page.nextRun)
        }
        if let spend = page.spend {
            AgentsHead(title: AgentWords.spend, count: nil)
            Text(spend)
                .sailText(.body)
                .monospacedDigit()
                .foregroundStyle(Color(look.text))
                .padding(.horizontal, Look.Space.xl)
                .padding(.top, Look.Space.xs)
                .accessibilityIdentifier("agent-spend")
            if let note = page.spendNote {
                Text(note).sailText(.small).foregroundStyle(Color(look.textTertiary)).padding(.horizontal, Look.Space.xl)
            }
        }
        AgentsHead(title: AgentWords.runs, count: nil)
        runs(page.runs)
    }

    @ViewBuilder private func runs(_ runs: AgentPageModel.Runs) -> some View {
        switch runs {
        case .reading:
            TouchLoader(Array(repeating: .page(glyph: true), count: 3), waitsOn: AgentWords.waitingOn, said: AgentWords.readingRuns) { runsArrived = true }
                .padding(.horizontal, Look.Space.xl)
        case let .failed(words, again):
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                Text(AgentWords.runsUnread + " " + words).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                if again { RowButton(AgentWords.tryAgain) { feed.readRunsAgain() } }
            }
            .padding(.horizontal, Look.Space.xl)
        case let .listed(rows, more):
            if rows.isEmpty {
                Text(AgentWords.noRuns).sailText(.body).foregroundStyle(Color(look.textTertiary)).padding(.horizontal, Look.Space.xl).padding(.vertical, Look.Space.xs)
            }
            ForEach(rows) { row in
                RunRowView(row: row) { if let thread = row.thread { shell?.push(.thread(thread)) } }
                    .transition(TouchLoader.arrival(runsArrived))
            }
            if more {
                Button { feed.moreRuns() } label: {
                    Text(AgentWords.showMore)
                        .sailText(.body)
                        .foregroundStyle(Color(look.textSecondary))
                        .padding(.leading, Look.Space.xl + StatusGlyph.side + Look.Space.m)
                        .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.row)
                .accessibilityIdentifier("agent-more-runs")
            }
        }
    }

    private var gone: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            Text(AgentWords.gone).sailText(.label).foregroundStyle(Color(look.text))
            Text(AgentWords.goneSaid).sailText(.small).foregroundStyle(Color(look.textSecondary))
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
    }

    private func act(_ act: AgentPageModel.Act) {
        guard let page = feed.agent else { return }
        switch act {
        case .resume: if let channel = feed.channel(of: page.id) { feed.resume(page.id, in: channel) }
        case .pause: feed.pause(page.id)
        case .runNow: asksRunNow = true
        case let .openDesk(thread): shell?.push(.thread(thread))
        case .signIn: break
        }
    }
}

/// The page's head: the agent's tile, its name in the title's serif, what runs it, and where it stands; what it is for under them.
private struct AgentHead: View {
    let page: AgentPageModel
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.m) {
            HStack(spacing: Look.Space.m) {
                AgentFaceView(face: page.face, side: Look.Size.bar)
                VStack(alignment: .leading, spacing: 0) {
                    Text(page.name).sailTitle(.heading).foregroundStyle(Color(look.text)).lineLimit(2)
                    Text(page.kind).sailText(.small).foregroundStyle(Color(look.textSecondary))
                    Text(page.standing).sailText(.small).foregroundStyle(Color(look.textSecondary))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let description = page.description {
                Text(description)
                    .sailText(.body)
                    .foregroundStyle(Color(look.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.l)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("agent-head")
    }
}

/// What the person may do: the one primary across the width where there is one (Resume), then the quiet ones in a row (Run now,
/// Pause, Open desk thread), stacked where they do not fit; busy where the person's write is on its way; the server's refusal under
/// them in its words.
private struct AgentActs: View {
    let page: AgentPageModel
    let act: (AgentPageModel.Act) -> Void
    let dismiss: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        if page.primary != nil || !page.acts.isEmpty || page.refusal != nil || page.runNowBlocked != nil {
            VStack(alignment: .leading, spacing: Look.Space.s) {
                if let primary = page.primary {
                    Button { act(primary) } label: {
                        BusyLabel(Self.words(primary), busy: Self.busy(primary, page.busy), saying: Self.busyWords(primary)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(CardButtonStyle(kind: .primary, look: look))
                    .disabled(page.busy != nil)
                    .accessibilityIdentifier("agent-primary")
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Look.Space.s) { quiet }
                    VStack(alignment: .leading, spacing: Look.Space.s) { quiet }
                }
                if let blocked = page.runNowBlocked {
                    Text(blocked).sailText(.small).foregroundStyle(Color(look.textTertiary))
                        .accessibilityIdentifier("agent-run-now-blocked")
                }
                if let refusal = page.refusal {
                    RefusalLine(words: refusal, dismiss: dismiss).accessibilityIdentifier("agent-refusal")
                }
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.l)
        }
    }

    @ViewBuilder private var quiet: some View {
        ForEach(page.acts, id: \.self) { one in
            RowButton(Self.words(one), busy: Self.busy(one, page.busy), saying: Self.busyWords(one)) { act(one) }
                .accessibilityIdentifier("agent-act-\(Self.id(one))")
        }
    }

    static func words(_ act: AgentPageModel.Act) -> String {
        switch act {
        case .resume: AgentWords.resume
        case .runNow: AgentWords.runNow
        case .pause: AgentWords.pause
        case .openDesk: AgentWords.openDesk
        case .signIn: AgentWords.signIn
        }
    }

    /// What a button says while what it sent is on its way.
    static func busyWords(_ act: AgentPageModel.Act) -> String? {
        switch act {
        case .resume: AgentWords.resuming
        case .runNow: AgentWords.starting
        case .pause: AgentWords.pausing
        case .openDesk, .signIn: nil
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
        case .runNow: "run-now"
        case .pause: "pause"
        case .openDesk: "desk"
        case .signIn: "sign-in"
        }
    }
}

/// A quiet line of the page under its head: what it waits on, or why something is not offered; a glyph before it where one says it.
private struct AgentLine: View {
    let words: String
    var glyph: StatusGlyph?
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.s) {
            if let glyph { StatusGlyphView(glyph: glyph, side: StatusGlyph.least) }
            Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A line with no id of its own, named by what it is (`key`) and, among lines that are the same, its turn: so it keeps its name as
/// others come and go over it, which its place in the list would not.
struct NamedLine<Line>: Identifiable {
    let id: String
    let line: Line

    static func named(_ lines: [Line], by key: (Line) -> String) -> [NamedLine] {
        var seen: [String: Int] = [:]
        return lines.map { line in
            let key = key(line)
            let turn = seen[key, default: 0]
            seen[key] = turn + 1
            return NamedLine(id: "\(key)#\(turn)", line: line)
        }
    }
}

/// A line of Now: the thread it works in, what its turn is doing under it, and a chevron where it opens.
private struct NowRow: View {
    let line: AgentPageModel.NowLine
    let open: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: Look.Space.m) {
            Image(systemName: Symbol.hash.rawValue)
                .sailSymbol(.s)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: StatusGlyph.side)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(line.title).sailText(.label).foregroundStyle(Color(look.text)).lineLimit(1)
                if let detail = line.detail { Text(detail).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if line.thread != nil {
                Image(systemName: Symbol.chevronTrailing.rawValue)
                    .sailSymbol(.xs, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.vertical, AgentRowMeasure.padding)
        .frame(minHeight: AgentRowMeasure.height)
        .contentShape(Rectangle())
        .rowPress(opens: line.thread != nil)
        .onTapGesture(perform: open)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([line.title, line.detail].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(line.thread == nil ? [] : .isButton)
        .accessibilityAction { open() }
        .accessibilityIdentifier("agent-now")
    }
}

/// Every rule that wakes it, one a line, a cron the app cannot say plainly in the mono face with its zone; then when it runs next.
private struct ScheduleLines: View {
    let lines: [ScheduleWords.Line]
    let next: String?
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            ForEach(NamedLine.named(lines, by: Self.name)) { named in
                switch named.line {
                case let .words(words): Text(words).sailText(.body).foregroundStyle(Color(look.text))
                case let .cron(cron, zone, off):
                    HStack(spacing: Look.Space.s) {
                        Text(cron).sailMono(.code).foregroundStyle(Color(look.text))
                        if let zone { Text(zone).sailText(.small).foregroundStyle(Color(look.textSecondary)) }
                        if off { Text(ScheduleWords.off).sailText(.small).foregroundStyle(Color(look.textSecondary)) }
                    }
                }
            }
            if let next { Text(next).sailText(.small).foregroundStyle(Color(look.textSecondary)).padding(.top, Look.Space.xs) }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.vertical, Look.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agent-schedule")
    }

    /// What a line is, for its name among the lines: its words, or its cron and zone.
    private static func name(_ line: ScheduleWords.Line) -> String {
        switch line {
        case let .words(words): words
        case let .cron(cron, zone, _): [cron, zone].compactMap(\.self).joined(separator: " ")
        }
    }
}

/// A run: its glyph, its result over what it said of itself, and when, how long and what it cost; it opens the thread it ran in.
private struct RunRowView: View {
    let row: AgentPageModel.RunRow
    let open: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        HStack(alignment: .top, spacing: Look.Space.m) {
            StatusGlyphView(glyph: row.glyph)
                .padding(.top, Look.Space.xs / 2)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title).sailText(.label).foregroundStyle(Color(look.text)).lineLimit(1)
                if let detail = row.detail { Text(detail).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(2) }
                Text(row.facts).sailText(.small).monospacedDigit().foregroundStyle(Color(look.textTertiary)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.vertical, Look.Space.s)
        .frame(minHeight: AgentRowMeasure.height)
        .contentShape(Rectangle())
        .rowPress(opens: row.thread != nil)
        .onTapGesture(perform: open)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.said)
        .accessibilityAddTraits(row.thread == nil ? [] : .isButton)
        .accessibilityAction { open() }
        .accessibilityIdentifier("agent-run-\(row.id)")
    }
}
