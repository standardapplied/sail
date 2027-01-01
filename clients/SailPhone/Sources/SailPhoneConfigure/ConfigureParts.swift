import SailDesign
import SailPanels
import SailPhoneSession
import SailSession
import SailTouchChat
import SailTouchLook
import SwiftUI

/// The measures of Configure's rows: a two-line row's height at the least, its glyph in a tile's square, a row's gap to the words, and
/// a page's leading inset; a row's words start where its glyph's column ends.
enum ConfigureMeasure {
    static let height = Look.Size.rowTwoLine
    static let tile = Look.Size.tileM
    static let gap = Look.Space.m
    static let inset = Look.Space.xl
    /// The spend's line: as thick as the design's hairline doubled twice, its corner its half.
    static let meter = MeterMeasure.height
}

/// A row of Configure: its glyph in a tile's square (a symbol or a state), its name over its one line (or, on a channel's Setup, a
/// line for each thing it says of itself, which may wrap once), and at its end the quiet word
/// or count and a chevron where it opens a page; the whole row the target, one element to VoiceOver, a button where it opens. A row
/// that needs the person (`needsYou`) says Needs you in flare in place of its note.
struct ConfigureRow<Lead: View>: View {
    let title: String
    let lines: [String]
    let note: String?
    let needsYou: Bool
    let opens: Bool
    let lead: Lead
    let open: () -> Void
    @Environment(\.look) private var look

    init(title: String, detail: String? = nil, note: String? = nil, needsYou: Bool = false, opens: Bool, open: @escaping () -> Void = {}, @ViewBuilder lead: () -> Lead) {
        self.init(title: title, lines: [detail].compactMap(\.self), note: note, needsYou: needsYou, opens: opens, open: open, lead: lead)
    }

    init(title: String, lines: [String], note: String? = nil, needsYou: Bool = false, opens: Bool, open: @escaping () -> Void = {}, @ViewBuilder lead: () -> Lead) {
        self.title = title
        self.lines = lines
        self.note = note
        self.needsYou = needsYou
        self.opens = opens
        self.open = open
        self.lead = lead()
    }

    var body: some View {
        HStack(spacing: ConfigureMeasure.gap) {
            lead.frame(width: ConfigureMeasure.tile, height: ConfigureMeasure.tile)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).sailText(.label.weighted(.medium)).foregroundStyle(Color(look.text)).lineLimit(2)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).sailText(.small).foregroundStyle(Color(look.textSecondary)).lineLimit(lines.count == 1 ? 1 : 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if needsYou {
                NeedsYouWords().layoutPriority(1)
            } else if let note {
                Text(note).sailText(.small).monospacedDigit().foregroundStyle(Color(look.textTertiary)).lineLimit(1).layoutPriority(1)
            }
            if opens {
                Image(Symbol.chevronTrailing)
                    .sailSymbol(.xs, weight: .semibold)
                    .foregroundStyle(Color(look.textTertiary))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, ConfigureMeasure.inset)
        .padding(.vertical, Look.Space.xs)
        .frame(minHeight: ConfigureMeasure.height)
        .contentShape(Rectangle())
        .rowPress(opens: opens)
        .onTapGesture { if opens { open() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([title] + lines + [note].compactMap(\.self)).joined(separator: ", "))
        .accessibilityAddTraits(opens ? .isButton : [])
        .accessibilityAction { if opens { open() } }
    }
}

/// A row's glyph: one of the design's symbols in the secondary ink, centred in its tile.
struct ConfigureSymbol: View {
    let symbol: Symbol
    @Environment(\.look) private var look

    var body: some View {
        Image(symbol)
            .sailSymbol(.l)
            .symbolInk(symbol, Color(look.textSecondary))
            .accessibilityHidden(true)
    }
}

/// A quiet line a page says of what it holds, at its rows' inset.
struct ConfigureQuiet: View {
    let words: String
    @Environment(\.look) private var look

    var body: some View {
        Text(words)
            .sailText(.small)
            .foregroundStyle(Color(look.textTertiary))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, ConfigureMeasure.inset)
            .padding(.vertical, Look.Space.xs)
    }
}

/// The first read's wait: skeleton rows of the page's shape after the design's delay, the words of what it waits on after three
/// seconds. A page takes it with its content (``SwiftUI/View/configureLoader(reading:rows:said:)``), which fades in where it showed;
/// one whose wait holds more than the loader tells the content itself (`shown`, ``TouchLoader/arrival(_:)``).
public struct ConfigureLoader: View {
    let rows: Int
    let said: String
    var shown: () -> Void = {}

    public init(rows: Int, said: String, shown: @escaping () -> Void = {}) {
        self.rows = rows
        self.said = said
        self.shown = shown
    }

    public var body: some View {
        TouchLoader(Self.rows(rows), waitsOn: FoundationWords.waitingOn, said: said, shown: shown)
            .padding(Self.inset)
    }

    /// A page's rows as its loader draws them, `count` of them.
    static func rows(_ count: Int) -> [SkeletonRow] {
        Array(repeating: .page(glyph: true), count: count)
    }

    /// Where the loader stands in a page: at its rows' inset, a little under what is over it.
    static let inset = EdgeInsets(top: Look.Space.s, leading: ConfigureMeasure.inset, bottom: 0, trailing: ConfigureMeasure.inset)
}

/// How a write a page sent stands, for its haptics (DESIGN-SYSTEM.md section 3.7, Haptics): on its way, and whether the server's
/// refusal of the last one is on the page.
public struct ConfigureWrite: Equatable, Sendable {
    let underWay: Bool
    let refused: Bool

    public init(underWay: Bool, refused: Bool) {
        self.underWay = underWay
        self.refused = refused
    }

    /// A write ended and the server took it.
    static func took(_ old: ConfigureWrite, _ new: ConfigureWrite) -> Bool {
        old.underWay && !new.underWay && !new.refused
    }

    /// A write ended refused: its words are on the page now.
    static func refused(_ old: ConfigureWrite, _ new: ConfigureWrite) -> Bool {
        old.underWay && !new.underWay && new.refused
    }
}

public extension View {
    /// A page's write as it is felt: done as the server takes it, refused as its words appear.
    func feels(_ write: ConfigureWrite) -> some View {
        haptic(.done, trigger: write, when: ConfigureWrite.took).haptic(.refused, trigger: write, when: ConfigureWrite.refused)
    }

    /// This content with its first read's wait: while `reading`, the page's loader (``ConfigureLoader``) of `rows` rows stands in its
    /// place; once read, this arrives by the design's cross-fade where the loader showed, and at once where the read was fast. What a
    /// page whose loader and content are one place asks, so none keeps a flag or names a transition.
    func configureLoader(reading: Bool, rows: Int, said: String) -> some View {
        touchLoader(reading: reading, rows: ConfigureLoader.rows(rows), waitsOn: FoundationWords.waitingOn, said: said, inset: ConfigureLoader.inset)
    }
}

/// What a page says in place of its rows: a list that could not be read (why, in the server's words, and Try again where asking again
/// may help), or one that holds none, in one line.
public struct ConfigureLack: View {
    let title: String
    var words: String?
    var retry: (() -> Void)?
    var offer: Offer?
    @Environment(\.look) private var look

    /// Where the person may go from a page that lacks what it shows, a plain button under its words.
    public struct Offer {
        let words: String
        let id: String
        let press: () -> Void

        public init(words: String, id: String, press: @escaping () -> Void) {
            self.words = words
            self.id = id
            self.press = press
        }
    }

    public init(title: String, words: String? = nil, retry: (() -> Void)? = nil, offer: Offer? = nil) {
        self.title = title
        self.words = words
        self.retry = retry
        self.offer = offer
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            Text(title).sailText(.label).foregroundStyle(Color(look.text))
            if let words { Text(words).sailText(.small).foregroundStyle(Color(look.textSecondary)).fixedSize(horizontal: false, vertical: true) }
            if let retry { RowButton(FoundationWords.tryAgain, action: retry).accessibilityIdentifier("configure-try-again") }
            if let offer { RowButton(offer.words, action: offer.press).accessibilityIdentifier(offer.id) }
        }
        .padding(.horizontal, ConfigureMeasure.inset)
        .padding(.top, Look.Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The holds a page of Configure takes while it shows: of the foundations it lists, and of the agents' list where it counts them;
/// each taken as it appears and given back as it goes, exactly once.
@MainActor
public final class ConfigureHolds {
    private let store: SessionStore
    private let kinds: Set<Foundation>
    private let agents: Bool
    private let templates: Bool
    private var token: Int?
    private var watch: Int?
    private var named: Int?
    private var following: Subscription?

    public init(store: SessionStore, kinds: Set<Foundation>, agents: Bool = false, templates: Bool = false) {
        self.store = store
        self.kinds = kinds
        self.agents = agents
        self.templates = templates
    }

    public func appear() {
        if token == nil, !kinds.isEmpty { token = store.showFoundations(kinds) }
        if agents, watch == nil, store.asks { watch = store.watchCompanyAgents() }
        if templates, named == nil { named = store.showTemplates() }
    }

    /// ``appear()``, asked again as `session`'s connection changes: a hold the store would not give as the page showed is taken
    /// once it asks.
    public func appear(following session: PhoneSession) {
        appear()
        if following == nil { following = session.subscribe(to: [.connection]) { [weak self] _ in self?.appear() } }
    }

    public func disappear() {
        following?.cancel()
        following = nil
        store.hideFoundations(token)
        token = nil
        if let watch { store.unwatchCompanyAgents(watch) }
        watch = nil
        store.hideTemplates(named)
        named = nil
    }

    isolated deinit {
        disappear()
    }
}
