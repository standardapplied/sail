import SailAPI
import SailDesign
import SailTouchLook
import SwiftUI

/// The drawer's Recents (owner, 27 Dec, the Claude app's drawer as the model): its head, then the threads and terminals the person
/// last opened, newest first, each one plain line of its title alone on the drawer's ground, no card and no rule; a mark at the end
/// only where it says something (``DrawerLine/Trail``), the working mark turning only while the drawer is out. The first five show,
/// and Show more, quiet words, shows the rest kept until the drawer is put away. With nothing opened yet the section is not drawn.
///
/// Which threads have an open turn is the store's, which the shell does not know: the channels feature hands it in (`working`,
/// through ``PhoneScreens/recents(model:)``); left alone, none is.
public struct DrawerRecents: View {
    let model: PhoneShellModel
    let working: Set<String>
    @Environment(\.look) private var look

    /// The Recents of `model`, the threads of `working` (their ids) marked as at work.
    public init(model: PhoneShellModel, working: Set<String> = []) {
        self.model = model
        self.working = working
    }

    public var body: some View {
        let recents = model.recents
        let fold = Fold(count: recents.count, opened: model.recentsUnfolded)
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                DrawerHeading(DrawerWords.recents)
                ForEach(recents.prefix(fold.shown)) { recent in
                    DrawerRecentRow(
                        line: DrawerLine(recent, working: working.contains(recent.place)), seen: model.isDrawerOpen, identifier: "drawer-recent-" + recent.place
                    ) { model.select(recent.destination) }
                }
                if fold.more { more }
            }
        }
    }

    /// Show more: quiet words on the rows' line, a bar high to the finger.
    private var more: some View {
        Button { model.unfoldRecents() } label: {
            Text(DrawerWords.showMore)
                .sailText(.small)
                .foregroundStyle(Color(look.textTertiary))
                .padding(.horizontal, DrawerMeasure.side)
                .frame(maxWidth: .infinity, minHeight: Look.Size.bar, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(DrawerPress())
        .accessibilityIdentifier("drawer-recents-more")
    }

    /// How many of the places kept show, and whether Show more is offered for the rest.
    struct Fold: Equatable {
        /// How many show before Show more.
        static let first = 5

        let shown: Int
        let more: Bool

        init(shown: Int, more: Bool) {
            self.shown = shown
            self.more = more
        }

        init(count: Int, opened: Bool) {
            let shown = opened ? count : min(count, Self.first)
            self.init(shown: shown, more: shown < count)
        }
    }
}

/// A place of Recents: its title in the body's ink on one line, cut at its end (up to three lines at the accessibility sizes, wrapped
/// rather than cut to a few letters), and at the trailing edge the mark that says something of it, in the secondary ink, still while
/// the drawer is not `seen`. The whole row is the target; VoiceOver hears where it is too.
struct DrawerRecentRow: View {
    let line: DrawerLine
    let seen: Bool
    let identifier: String
    let action: () -> Void
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: Look.Space.m) {
                Text(line.title)
                    .sailText(.body)
                    .foregroundStyle(Color(look.text))
                    .lineLimit(typeSize.drawerLines)
                Spacer(minLength: 0)
                trail
            }
            .padding(.horizontal, DrawerMeasure.side)
            .padding(.vertical, Look.Space.s)
            .frame(maxWidth: .infinity, minHeight: TouchCard.line, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(DrawerPress())
        .accessibilityLabel(line.said)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var trail: some View {
        switch line.trail {
        case .working?:
            StatusGlyphView(glyph: .working, side: DrawerMeasure.mark, seen: seen)
        case .terminal?:
            Image(systemName: Symbol.terminals.rawValue)
                .sailSymbol(TouchIcon.row)
                .foregroundStyle(Color(look.textSecondary))
                .frame(width: DrawerMeasure.mark, height: DrawerMeasure.mark)
                .accessibilityHidden(true)
        case nil:
            EmptyView()
        }
    }
}

/// What a row of the drawer's Recents says, from the place kept: its title (where it has none, where it is, else its kind), the mark
/// that ends it where it says something, and what VoiceOver reads: the title, where it is (a thread's channel, a terminal's computer)
/// and its kind or state in words.
struct DrawerLine: Equatable {
    /// The mark at a row's end: an agent's turn open on the thread, or the place is a terminal. Nothing else is marked.
    enum Trail: Equatable {
        case working, terminal
    }

    let title: String
    let trail: Trail?
    /// What VoiceOver reads for the row.
    let said: String

    /// How a terminal's line under its title was kept (`Terminal · computer`), which the drawer names by its glyph instead.
    static let terminalLead = "Terminal · "

    /// The line of `recent`, a thread `working` while an agent's turn on it is open.
    init(_ recent: Recent, working: Bool) {
        var context = recent.subtitle.trimmingCharacters(in: .whitespaces)
        if recent.kind == .terminal, context.hasPrefix(Self.terminalLead) {
            context = String(context.dropFirst(Self.terminalLead.count)).trimmingCharacters(in: .whitespaces)
        }
        let named = recent.title.trimmingCharacters(in: .whitespaces)
        let terminal = recent.kind == .terminal
        let kind = terminal ? DrawerWords.terminal : DrawerWords.thread
        let title = named.isEmpty ? (context.isEmpty ? kind : context) : named
        let place = named.isEmpty || context.isEmpty ? nil : context
        let trail: Trail? = terminal ? .terminal : (working ? .working : nil)
        var words = [title]
        if let place { words.append(place) }
        if terminal, title != kind { words.append(kind) }
        if trail == .working { words.append(DrawerWords.working) }
        self.title = title
        self.trail = trail
        said = words.joined(separator: ", ")
    }
}

/// A head of the drawer's ("Recents", "More"): small strong words in the secondary ink, on the rows' leading line.
struct DrawerHeading: View {
    let title: String
    @Environment(\.look) private var look

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .sailText(.small.weighted(.semibold))
            .foregroundStyle(Color(look.textSecondary))
            .padding(.horizontal, DrawerMeasure.side)
            .padding(.top, Look.Space.l)
            .padding(.bottom, Look.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A plain row of the drawer pressed: the pressed fill under it while a finger is down, edge to edge. Never a tint.
struct DrawerPress: ButtonStyle {
    @Environment(\.look) private var look

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color(look.fillPressed) : .clear)
    }
}

extension DynamicTypeSize {
    /// How many lines a drawer row's words may take: one, until the accessibility sizes, where they wrap to three in place of being
    /// cut to a few letters.
    var drawerLines: Int {
        isAccessibilitySize ? 3 : 1
    }
}

/// The drawer's measures: its rows' side inset (the head's, the person's), and the box a row's trailing mark stands in.
enum DrawerMeasure {
    static let side = Look.Space.xxl
    static let mark = TouchIcon.inboxGlyph
}

/// What the drawer says, each once.
enum DrawerWords {
    static let recents = "Recents"
    static let more = "More"
    static let showMore = "Show more"
    static let thread = "Thread"
    static let terminal = "Terminal"
    static let working = "Working"
    static let newThread = "New thread"
    static let opensSettings = "Opens settings"
}
