import SailDesign
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The Agents page, pushed from the drawer (``AgentsPanelModel``): one quiet line over the list while every agent is held, with
/// Resume all for an admin; then the groups, each under its head with its count, its rows lazily, a group of many its first rows and
/// Show all; then the coding agents and their sign-ins; at the foot, for an admin, Pause all agents, busy while it is on its way and,
/// where it did not take, the server's words under it until let go or asked again. A pull reads everything again through the page's
/// own hold and ends when the agents' read that went after it lands; the floor bounds how often. Its first read draws skeleton rows
/// after the design's delay, a failure the server's words with Try again, a company with no agents one short line. A row keeps its
/// place as the stream moves it: rows are keyed by the agent, so a run that starts moves its row into Working where it lands, with the
/// kit's row motion (a fade under Reduce Motion): only where a row stands moves it (``ListPlaces``), never what a row says changing.
struct AgentsScreen: View {
    @State private var held: HeldAgentsFeed
    @State private var asksPauseAll = false
    @State private var still = StillShown()
    /// The skeleton of the first read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    /// The launch holds every agent once the page shows.
    @State private var pausesAll: Bool

    init(session: PhoneSession, reading: AgentsReading, pausesAll: Bool = false) {
        _held = State(initialValue: HeldAgentsFeed { AgentsFeed(session: session, page: .all, standing: reading.standing, refreshStanding: reading.refresh) })
        _pausesAll = State(initialValue: pausesAll)
    }

    private var feed: AgentsFeed {
        held.feed
    }

    var body: some View {
        let panel = feed.panel
        ScrollViewReader { reader in ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let banner = panel.banner { AgentsBanner(banner: banner) { feed.holdAll(false) } }
                switch panel.state {
                case .reading: AgentsLoader { arrived = true }
                case let .failed(words, again): AgentsFailed(words: words, again: again) { feed.tryAgain() }.transition(TouchLoader.arrival(arrived))
                case .empty: AgentsEmpty().transition(TouchLoader.arrival(arrived))
                case .listed: Group { sections(panel) }.transition(TouchLoader.arrival(arrived))
                }
            }
            .padding(.bottom, Look.Space.xxl)
            .enters(on: ListPlaces(panel))
        }
        .onChange(of: panel.pauseAll?.refusal != nil && panel.state == .listed) { _, refused in
            if refused { reader.scrollTo(Self.pauseAllAnchor, anchor: .bottom) }
        }
        }
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(AgentWords.title)
        .toolbar { newAgent(panel) }
        .refreshable { await feed.refresh() }
        .haptic(.done, trigger: AgentWrites(panel), when: AgentWrites.took)
        .haptic(.refused, trigger: AgentWrites(panel), when: AgentWrites.refused)
        .alert(AgentWords.pauseAll + "?", isPresented: $asksPauseAll) {
            Button(AgentWords.pause, role: .destructive) { feed.holdAll(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(AgentWords.pauseAllSaid)
        }
        .task {
            feed.start()
            if pausesAll {
                pausesAll = false
                feed.holdAll(true)
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Look.Timing.ages))
                feed.redraw()
            }
        }
        .onDisappear { still.shown = false }
        .onAppear { still.shown = true }
        .accessibilityIdentifier("agents-page")
    }

    @ViewBuilder private func sections(_ panel: AgentsPanelModel) -> some View {
        if let words = panel.standingUnread { AgentsNote(words: words) }
        if let words = panel.routinesUnread {
            AgentsNote(words: AgentWords.routinesUnread + " " + words, retry: { feed.tryAgain() })
        }
        if panel.companyEmpty {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                Text(AgentWords.empty).sailText(.label).foregroundStyle(Color(look.text))
                Text(AgentWords.emptySaid).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.l)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("agents-none")
        }
        ForEach(panel.sections) { section in
            AgentsHead(title: section.group.title, count: section.count)
            ForEach(section.rows) { row in
                AgentRowView(row: row, still: still, act: act, dismiss: { feed.letGoRefusal(row.id) }) {
                    if row.opens { shell?.push(.agent(row.id)) }
                }
                .arrives()
            }
            if section.capped {
                ShowAllRow(count: section.count) { feed.showWhole(section.group) }
            }
        }
        if panel.pausesAll {
            VStack(alignment: .leading, spacing: Look.Space.xs) {
                RowButton(AgentWords.pauseAll, busy: panel.pauseAll?.busy == true, saying: AgentWords.pausingAll) { asksPauseAll = true }
                    .accessibilityIdentifier("agents-pause-all")
                if let refusal = panel.pauseAll?.refusal {
                    RefusalLine(words: AgentWords.pauseAllFailed + " " + refusal) { feed.letGoHold() }
                        .accessibilityIdentifier("agents-pause-all-refusal")
                }
            }
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.xl)
            .id(Self.pauseAllAnchor)
        }
    }

    /// "+" in the bar: a new agent's page, for anyone who writes in a channel of theirs.
    @ToolbarContentBuilder private func newAgent(_ panel: AgentsPanelModel) -> some ToolbarContent {
        if panel.adds {
            ToolbarItem(placement: .topBarTrailing) {
                Button { shell?.push(.agentEdit(nil)) } label: { LineIconView(icon: .plus, size: TouchIcon.barLine) }
                    .tip(AgentFormWords.newAgent)
                    .accessibilityLabel(AgentFormWords.newAgent)
                    .accessibilityIdentifier("agents-new")
            }
        }
    }

    /// Where Pause all agents stands, which the page scrolls to when it did not take, so its words are seen.
    static let pauseAllAnchor = "agents-pause-all"

    private func act(_ row: AgentsPanelModel.Row) {
        guard case let .resume(channel)? = row.offer else { return }
        feed.resume(row.id, in: channel)
    }
}

extension ListPlaces {
    /// Where each row of the Agents page stands: its groups in order, each group's head and then its rows by agent, as one list.
    /// What the page's motion follows, so a row arriving among others, leaving or changing group moves; a row's words, its time or
    /// a count changing moves nothing, and neither does the first read taking its loader's place.
    init(_ panel: AgentsPanelModel) {
        self.init(rows: panel.sections.flatMap { section in [Self.head + section.group.rawValue] + section.rows.map(\.id) })
    }

    /// What marks a group's head among the rows, which no agent's id begins with.
    private static let head = "group:"
}

/// How a page's writes stand, for its haptics (DESIGN-SYSTEM.md section 3.7, Haptics): how many are on their way and how many the
/// server refused, in words on the page.
struct AgentWrites: Equatable {
    let busy: Int
    let refused: Int

    init(busy: Int, refused: Int) {
        self.busy = busy
        self.refused = refused
    }

    /// The Agents page's: each row's resume, Resume all and Pause all agents.
    init(_ panel: AgentsPanelModel) {
        let rows = panel.sections.flatMap(\.rows)
        let all = [(panel.banner?.busy, panel.banner?.refusal), (panel.pauseAll?.busy, panel.pauseAll?.refusal)]
        busy = rows.count { $0.busy } + all.count { $0.0 == true }
        refused = rows.count { $0.refusal != nil } + all.count { $0.1 != nil }
    }

    /// An agent's page's: its one write (resume, pause, run now).
    init(_ page: AgentPageModel?) {
        busy = page?.busy == nil ? 0 : 1
        refused = page?.refusal == nil ? 0 : 1
    }

    /// The server took a write: one fewer is on its way and none more is refused.
    static func took(_ old: AgentWrites, _ new: AgentWrites) -> Bool {
        new.busy < old.busy && new.refused <= old.refused
    }

    /// The server refused a write: its words are on the page now.
    static func refused(_ old: AgentWrites, _ new: AgentWrites) -> Bool {
        new.refused > old.refused
    }
}

/// Holds the screen's feed so it is made once, when first read: a screen's `init` runs on every pass of its parent's body.
@MainActor
final class HeldAgentsFeed {
    private var made: AgentsFeed?
    private let make: @MainActor () -> AgentsFeed

    init(_ make: @escaping @MainActor () -> AgentsFeed) {
        self.make = make
    }

    var feed: AgentsFeed {
        if let made { return made }
        let feed = make()
        made = feed
        return feed
    }
}

/// A group's head: its name in the small style at full weight and how many it holds, in the quiet ink, a section's air above it; a
/// header to VoiceOver. The channel page's head, the same family; Configure's pages' too.
public struct AgentsHead: View {
    let title: String
    let count: Int?
    @Environment(\.look) private var look

    public init(title: String, count: Int?) {
        self.title = title
        self.count = count
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.s) {
            Text(title).sailText(.small.weighted(.semibold))
            if let count { Text(count.formatted()).sailText(.small.weighted(.medium)).monospacedDigit() }
        }
        .foregroundStyle(Color(look.textSecondary))
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.l)
        .padding(.bottom, Look.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Show all, at a capped group's foot: the words and how many in all, quiet, the whole row the target.
private struct ShowAllRow: View {
    let count: Int
    let action: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.s) {
                Text(AgentWords.showAll).sailText(.body)
                Text(count.formatted()).sailText(.small).monospacedDigit()
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color(look.textSecondary))
            .padding(.leading, Look.Space.xl + AgentRowMeasure.face + AgentRowMeasure.faceGap)
            .padding(.trailing, Look.Space.xl)
            .frame(minHeight: Look.Size.bar)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row)
        .accessibilityLabel("\(AgentWords.showAll), \(AgentWords.agents(count))")
        .accessibilityIdentifier("agents-show-all")
    }
}

/// Every agent held: one quiet line in a well, the pause glyph and its words, and Resume all for an admin (busy while it is on its
/// way); the server's refusal under it in its words.
private struct AgentsBanner: View {
    let banner: AgentsPanelModel.Banner
    let resume: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            HStack(spacing: Look.Space.m) {
                StatusGlyphView(glyph: .paused)
                Text(AgentWords.companyPaused)
                    .sailText(.label)
                    .foregroundStyle(Color(look.text))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if banner.resumes {
                    RowButton(AgentWords.resumeAll, busy: banner.busy, saying: AgentWords.resumingAll, action: resume)
                        .accessibilityIdentifier("agents-resume-all")
                }
            }
            if let refusal = banner.refusal {
                Text(refusal).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, Look.Space.m)
        .padding(.trailing, Look.Space.s)
        .padding(.vertical, Look.Space.xs)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .padding(.horizontal, Look.Space.l)
        .padding(.top, Look.Space.s)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agents-paused-banner")
    }
}

/// A quiet line over the list: why something is not said or offered, with Try again where asking again may help.
private struct AgentsNote: View {
    let words: String
    var retry: (() -> Void)?
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            if let retry { RowButton(AgentWords.tryAgain, action: retry) }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agents-note")
    }
}

/// The server's refusal of what the person asked, in its words and the error ink, with a quiet close that lets it go.
public struct RefusalLine: View {
    let words: String
    let dismiss: () -> Void
    @Environment(\.look) private var look

    public init(words: String, dismiss: @escaping () -> Void) {
        self.words = words
        self.dismiss = dismiss
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Look.Space.xs) {
            Text(words).sailText(.small).foregroundStyle(Color(look.error)).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: Symbol.close.rawValue)
                    .sailSymbol(.xs, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
                    .touchTarget()
            }
            .buttonStyle(.dim)
            .tip(AgentWords.dismiss)
            .accessibilityLabel(AgentWords.dismiss)
        }
    }
}

/// The first read's wait: skeleton rows of the list's shape after the design's delay, the words of what it waits on after three seconds.
private struct AgentsLoader: View {
    let shown: () -> Void

    var body: some View {
        TouchLoader(Array(repeating: .page(glyph: true), count: 5), waitsOn: AgentWords.waitingOn, said: AgentWords.reading, shown: shown)
            .padding(.horizontal, Look.Space.xl)
            .padding(.top, Look.Space.xl)
    }
}

/// The agents could not be read: why, in the server's words, and Try again where it may help.
struct AgentsFailed: View {
    let words: String
    let again: Bool
    let retry: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            Text(AgentWords.unread).sailText(.label).foregroundStyle(Color(look.text))
            Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            if again { RowButton(AgentWords.tryAgain, action: retry).accessibilityIdentifier("agents-try-again") }
        }
        .padding(.horizontal, Look.Space.xl)
        .padding(.top, Look.Space.xxl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// A company with no agents and no coding agents offered: one short line, centred in the page's upper part, no setup to walk through.
private struct AgentsEmpty: View {
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: Look.Space.s) {
            Text(AgentWords.empty).sailTitle(.display).foregroundStyle(Color(look.text))
            Text(AgentWords.emptySaid)
                .sailText(.body)
                .foregroundStyle(Color(look.textSecondary))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: EmptyMeasure.width)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Look.Space.xxl)
        .padding(.top, Look.Space.xxl * 3)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agents-empty")
    }
}

enum EmptyMeasure {
    /// An empty state's most width (DESIGN-SYSTEM.md section 5, EmptyState).
    static let width = 320.0
}
