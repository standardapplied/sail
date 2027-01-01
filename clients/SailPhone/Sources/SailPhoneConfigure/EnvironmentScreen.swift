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

/// A channel's Environment, pushed from its page (``EnvironmentPageModel``), read-only: where its template stands in one strong line
/// on a well with the line under it; then its repositories, its sandbox's size and its template's version and note, each under its
/// head; at the foot, that it is changed on the Mac. The store holds it while the page shows (``SessionStore/open(environment:)``),
/// kept true by `environment.changed`, so a build's steps move here as they run. Its first read draws the page's shape in skeleton; a
/// failure the server's words with Try again; a channel with none says so in one line.
struct EnvironmentScreen: View {
    let session: PhoneSession
    let channel: String
    /// The channel's name, for its bar's line.
    let name: String?
    /// The skeleton of the first read showed, so what takes its place fades in.
    @State private var arrived = false
    /// This page's hold of the company's templates, which the way to the channel's is read from.
    @State private var templates: ConfigureHolds
    @Environment(\.look) private var look
    @Environment(\.phoneShell) private var shell

    init(session: PhoneSession, channel: String, name: String?) {
        self.session = session
        self.channel = channel
        self.name = name
        _templates = State(initialValue: ConfigureHolds(store: session.store, kinds: [], templates: true))
    }

    var body: some View {
        Watching(session, [.environment, .connection, .threads, .templates]) { store in
            content(EnvironmentPageModel(Self.facts(store, channel: channel)), template: Self.template(store, channel: channel))
        }
        .background(Color(look.ground).ignoresSafeArea())
        .navigationTitle(FoundationWords.environment)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    BarTitle(FoundationWords.environment)
                    if let name { Text(FoundationWords.channel(name)).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(1) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .refreshable { await session.store.refresh(environment: channel) }
        .onAppear {
            session.store.open(environment: channel)
            templates.appear(following: session)
        }
        .onDisappear {
            templates.disappear()
            if session.store.environment?.channel == channel { session.store.closeEnvironment() }
        }
        .accessibilityIdentifier("environment-page")
    }

    /// What the page is drawn from: the Environment held, if it is this channel's, why its read failed, and the names of the people
    /// it names, from the channel's members held.
    static func facts(_ store: SessionStore, channel: String) -> EnvironmentFacts {
        var facts = EnvironmentFacts()
        let held = store.environment?.channel == channel ? store.environment : nil
        facts.environment = held?.environment
        facts.built = held?.built
        facts.failed = store.failed[.environment(channel)]
        facts.me = store.me?.person.id
        let template = held?.environment?.template
        let named = [template?.build?.by, template?.editing?.by, template?.savedBy].compactMap(\.self)
        for id in named {
            if let name = store.name(of: id, in: channel) { facts.names[id] = name }
        }
        return facts
    }

    /// The slug of the template the channel uses, as the templates held say it; nil while none says.
    static func template(_ store: SessionStore, channel: String) -> String? {
        store.namedTemplates.list.value?.first { $0.channels.contains(channel) }?.slug
    }

    private func content(_ page: EnvironmentPageModel, template: String?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch page.state {
                case .reading: ConfigureLoader(rows: 4, said: FoundationWords.readingEnvironment) { arrived = true }
                case let .failed(words, again):
                    ConfigureLack(title: EnvironmentWords.failed, words: words, retry: again ? { session.store.open(environment: channel) } : nil)
                        .transition(TouchLoader.arrival(arrived))
                case .notSetUp:
                    ConfigureLack(title: EnvironmentWords.notSetUp, words: EnvironmentWords.notSetUpBody).transition(TouchLoader.arrival(arrived))
                case .shown:
                    Group { shown(page) }.transition(TouchLoader.arrival(arrived))
                }
                if page.state != .reading, let template {
                    RowButton(NamedTemplateWords.openTemplate) { shell?.push(.configure(.template(template))) }
                        .padding(.horizontal, ConfigureMeasure.inset)
                        .padding(.top, Look.Space.l)
                        .accessibilityIdentifier("environment-template")
                }
                if page.state != .reading {
                    Text(FoundationWords.changeOnMac)
                        .sailText(.small)
                        .foregroundStyle(Color(look.textTertiary))
                        .padding(.horizontal, ConfigureMeasure.inset)
                        .padding(.top, Look.Space.xxl)
                        .accessibilityIdentifier("environment-on-the-mac")
                }
            }
            .padding(.bottom, Look.Space.xxl)
        }
    }

    @ViewBuilder private func shown(_ page: EnvironmentPageModel) -> some View {
        if let head = page.head { EnvironmentHead(head: head) }
        AgentsHead(title: EnvironmentWords.repositories, count: page.repositories.count)
        if page.repositories.isEmpty {
            ConfigureQuiet(words: EnvironmentWords.noRepositories)
        }
        ForEach(Array(page.repositories.enumerated()), id: \.offset) { _, row in
            ConfigureRow(title: row.title, detail: row.detail, opens: false) { ConfigureSymbol(symbol: .folder) }
        }
        AgentsHead(title: FoundationWords.size, count: nil)
        if let size = page.size {
            ConfigureRow(title: size.title, detail: size.detail, opens: false) { ConfigureSymbol(symbol: .computer) }
        } else {
            ConfigureQuiet(words: EnvironmentWords.noSize)
        }
        ForEach(page.sizeNotes, id: \.self) { note in ConfigureQuiet(words: note) }
        if let template = page.template {
            AgentsHead(title: FoundationWords.template, count: nil)
            ConfigureRow(title: template.title, detail: template.detail, opens: false) { ConfigureSymbol(symbol: .environment) }
            if let note = page.note {
                Text(note)
                    .sailText(.small)
                    .foregroundStyle(Color(look.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, ConfigureMeasure.inset + ConfigureMeasure.tile + ConfigureMeasure.gap)
                    .padding(.trailing, ConfigureMeasure.inset)
                    .accessibilityLabel(EnvironmentWords.note + ", " + note)
            }
        }
    }
}

/// Where the template stands, the page's one strong line: its words in the title's serif, after its glyph where it has one, over the
/// line under them, on the well; a header to VoiceOver.
private struct EnvironmentHead: View {
    let head: EnvironmentPageModel.Head
    @Environment(\.look) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.xs) {
            HStack(spacing: Look.Space.s) {
                if let glyph = head.glyph { StatusGlyphView(glyph: glyph) }
                Text(head.title).sailTitle(.heading).foregroundStyle(Color(look.text)).lineLimit(2)
            }
            if let detail = head.detail {
                Text(detail).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Look.Space.l)
        .background(Color(look.fillWell), in: RoundedRectangle(cornerRadius: Look.Corner.box))
        .padding(.horizontal, Look.Space.l)
        .padding(.top, Look.Space.s)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("environment-head")
    }
}
