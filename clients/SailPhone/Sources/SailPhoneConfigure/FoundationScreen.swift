import SailAPI
import SailDesign
import SailPanels
import SailPhoneAgents
import SailPhoneSession
import SailPhoneShell
import SailSession
import SailTouchLook
import SwiftUI

/// A page Configure opens (``FoundationPage``): the company's compute, its skills (the person's own under Yours above them, where
/// they have any) or its connectors and its channels', read-only, each section under its head with how many it holds, its rows
/// lazily; Skills with a field over the list that narrows what is held as it is typed, and a row that opens the skill's page. It holds its list while it shows, painted at once from what the store holds and
/// kept live by the stream; its first read draws skeleton rows of its shape, a failure the server's words with Try again, a list of
/// none one line, and one of its two lists unread a quiet line under the other's rows. A pull reads it again.
struct FoundationScreen: View {
    let session: PhoneSession
    let page: ConfigurePanelModel.Page
    /// What the person may do, which says whether the page offers "+".
    var standing: (@MainActor () -> AgentsStanding)?
    @State private var holds: ConfigureHolds
    @State private var finding: String
    /// The kinds of skill the person may make, offered by the bar's plus on Skills: none, no plus.
    let adds: [SkillScope]
    /// The skeleton of the first read showed, so what takes its place fades in.
    @State private var arrived = false
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    init(session: PhoneSession, page: ConfigurePanelModel.Page, finding: String = "", adds: [SkillScope] = [], standing: (@MainActor () -> AgentsStanding)? = nil) {
        self.session = session
        self.page = page
        self.adds = adds
        self.standing = standing
        _holds = State(initialValue: ConfigureHolds(store: session.store, kinds: page.foundations))
        _finding = State(initialValue: finding)
    }

    var body: some View {
        Watching(session, Self.watched(page)) { store in
            content(Self.drawn(page, store.foundations, finding: finding, channelNames: Self.channelNames(store)))
        }
        .background(Color(look.ground).ignoresSafeArea())
        .barTitle(page.title)
        .toolbar {
            if page == .skills, !adds.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { SkillAddButton(scopes: adds) }
            } else if let adds = standing.flatMap({ page.adds($0()) }) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { shell?.push(.configure(adds)) } label: { LineIconView(icon: .plus, size: TouchIcon.barLine) }
                        .tip(Self.addSaid(page))
                        .accessibilityLabel(Self.addSaid(page))
                        .accessibilityIdentifier("configure-add-" + page.rawValue)
                }
            }
        }
        .refreshable { await session.store.refreshFoundations() }
        .onAppear { holds.appear() }
        .onDisappear { holds.disappear() }
        .accessibilityIdentifier("configure-page-" + page.rawValue)
    }

    /// What redraws it: its lists, and for Connectors the person's channels, whose names its channels' connectors carry.
    static func watched(_ page: ConfigurePanelModel.Page) -> SessionStore.Changed {
        page == .connectors ? page.changed.union(.me) : page.changed
    }

    static func drawn(_ page: ConfigurePanelModel.Page, _ foundations: Foundations, finding: String, channelNames: [String: String] = [:]) -> FoundationPage {
        switch page {
        case .compute: FoundationPage.compute(foundations.runners, opens: true)
        case .skills: FoundationPage.skills(foundations.skills, personal: foundations.personalSkills, query: finding)
        case .connectors: FoundationPage.connectors(foundations.connectors, personal: foundations.personalConnectors, channelNames: channelNames, opens: true)
        }
    }

    /// The person's channels' names, by id.
    static func channelNames(_ store: SessionStore) -> [String: String] {
        let channels = store.me?.channels ?? []
        return Dictionary(channels.map { (channel: Channel) in (channel.id, channel.name) }, uniquingKeysWith: { first, _ in first })
    }

    private func content(_ drawn: FoundationPage) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if page == .skills, drawn.state == .listed { FindField(text: $finding, prompt: FoundationWords.findSkill) }
                switch drawn.state {
                case .reading:
                    if page == .skills { FindField(text: $finding, prompt: FoundationWords.findSkill).disabled(true) }
                    ConfigureLoader(rows: 4, said: FoundationWords.reading(page.listed)) { arrived = true }
                case let .failed(words, again):
                    ConfigureLack(title: FoundationWords.unread(page.listed), words: words, retry: again ? { session.store.readFoundationsAgain() } : nil)
                        .transition(TouchLoader.arrival(arrived))
                case let .empty(words):
                    ConfigureLack(title: words, words: Self.emptySaid(page)).transition(TouchLoader.arrival(arrived))
                case .listed:
                    Group { listed(drawn) }.transition(TouchLoader.arrival(arrived))
                }
            }
            .padding(.bottom, Look.Space.xxl)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    @ViewBuilder private func listed(_ drawn: FoundationPage) -> some View {
        ForEach(drawn.sections) { section in
            AgentsHead(title: section.title, count: section.count)
            ForEach(section.rows) { row in
                ConfigureRow(title: row.title, detail: row.detail, note: row.note, needsYou: row.needsYou, opens: row.opens, open: { shell?.push(.configure(page.opened(row.id))) }) {
                    if let glyph = row.glyph { StatusGlyphView(glyph: glyph) } else { ConfigureSymbol(symbol: page.symbol) }
                }
                .accessibilityIdentifier("configure-row-" + row.id)
            }
        }
        if let none = drawn.noMatch {
            Text(none)
                .sailText(.body)
                .foregroundStyle(Color(look.textTertiary))
                .padding(.horizontal, ConfigureMeasure.inset)
                .padding(.vertical, Look.Space.m)
                .accessibilityIdentifier("configure-no-match")
        }
        if let unread = drawn.unread {
            Text(unread)
                .sailText(.small)
                .foregroundStyle(Color(look.textTertiary))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, ConfigureMeasure.inset)
                .padding(.vertical, Look.Space.m)
                .accessibilityIdentifier("configure-part-unread")
        }
    }

    static func emptySaid(_ page: ConfigurePanelModel.Page) -> String {
        page.emptySaid
    }

    /// What its "+" says.
    static func addSaid(_ page: ConfigurePanelModel.Page) -> String {
        page == .compute ? ConnectorWords.enrollMachine : ConnectorWords.addConnector
    }
}

/// The field over a list that narrows what is held as it is typed: the lens, the words, and a clear button while there are any; a
/// bar high, a box's corners, on the well. Nothing is asked of the server.
struct FindField: View {
    @Binding var text: String
    let prompt: String
    @Environment(\.look) private var look
    @ScaledMetric(relativeTo: .body) private var height = Look.Size.bar

    var body: some View {
        HStack(spacing: Look.Space.s) {
            Image(systemName: Symbol.lens.rawValue)
                .sailSymbol(.s, weight: .medium)
                .foregroundStyle(Color(look.textTertiary))
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .sailText(.body)
                .foregroundStyle(Color(look.text))
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("configure-find")
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: Symbol.close.rawValue)
                        .font(TouchFont.symbol(points: FindFieldMeasure.cross, weight: .semibold))
                        .foregroundStyle(Color(look.surface))
                        .frame(width: FindFieldMeasure.disc, height: FindFieldMeasure.disc)
                        .background(Color(look.textTertiary), in: Circle())
                        .frame(width: Look.Size.bar, height: Look.Size.bar)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dim)
                .tip(FindFieldMeasure.clear)
                .accessibilityLabel(FindFieldMeasure.clear)
                .accessibilityIdentifier("configure-find-clear")
            }
        }
        .padding(.leading, Look.Space.m)
        .padding(.trailing, text.isEmpty ? Look.Space.m : 0)
        .frame(minHeight: height)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .padding(.horizontal, Look.Space.l)
        .padding(.top, Look.Space.xs)
        .padding(.bottom, Look.Space.xs)
    }
}

/// The clear button's disc and its cross, as Search's field and the system draw them, and what it says.
enum FindFieldMeasure {
    static let disc = 16.0
    static let cross = 8.0
    static let clear = "Clear"
}
