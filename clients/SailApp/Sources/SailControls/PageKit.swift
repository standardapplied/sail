import SailAPI
import SailLook
import SwiftUI

/// A page of the main surface drawn in SwiftUI (Configure's, and every page after it), one scaffold: its head (``PageHead``), a
/// hairline, then its sections in a column no wider than ``widest``, which scrolls. Each part takes the design's tokens and nothing
/// of its own, so a new page is its words and its rows.
public enum PageMeasure {
    /// The widest a page's column stands, the Account's too.
    public static let widest = 720.0
}

/// Back and Forward through the places a window of pages showed (Settings'), which each page's head carries before its place: whether
/// each leads somewhere, where it goes, and what the drive finds it by. A window with a band of its own has none.
public struct PagePlaces {
    /// One of the two: on where `goes` is not nil.
    public struct Step {
        let goes: (() -> Void)?
        let identifier: String

        public init(goes: (() -> Void)?, identifier: String) {
            self.goes = goes
            self.identifier = identifier
        }
    }

    let back: Step
    let forward: Step

    public init(back: Step, forward: Step) {
        self.back = back
        self.forward = forward
    }
}

private struct PagePlacesKey: EnvironmentKey {
    static var defaultValue: PagePlaces? {
        nil
    }
}

public extension EnvironmentValues {
    /// The Back and Forward the heads of the pages here carry, whose row is then their window's top bar, which a drag moves.
    var pagePlaces: PagePlaces? {
        get { self[PagePlacesKey.self] }
        set { self[PagePlacesKey.self] = newValue }
    }
}

/// Back and Forward, the kit's IconButtons, at the leading end of a page's head, reaching over half the column its place
/// keeps for a state's glyph: no page of such a window has one.
private struct PageArrows: View {
    let places: PagePlaces

    var body: some View {
        HStack(spacing: BandMeasure.arrowGap) {
            arrow(places.back, .chevronBack, ShellWords.back, key: .back, nowhere: ShellWords.nowhereBack)
            arrow(places.forward, .chevronTrailing, ShellWords.forward, key: .forward, nowhere: ShellWords.nowhereForward)
        }
        .padding(.leading, HeaderMeasure.arrowsLead)
        .padding(.trailing, -Look.Space.s)
    }

    private func arrow(_ step: PagePlaces.Step, _ icon: Symbol, _ said: String, key: KeyAction, nowhere: String) -> some View {
        Kit.IconButton(.symbol(icon), tip: said, shortcut: Keys.said(key), offBecause: step.goes == nil ? nowhere : nil) { step.goes?() }
            .accessibilityIdentifier(step.identifier)
    }
}

/// A main surface's head, the kit's header row (``Kit/HeaderBar``): the page it stands in as a quiet button before it where it has
/// one (`crumb`, a page opened over a list), then what it is of where it is opened over that (`parent`: the row a form edits), its
/// title, a quiet line after it where it has one, and its controls at its end. In a window of pages it is the window's top bar: Back
/// and Forward stand before its place (``PagePlaces``), and a drag of it moves the window.
public struct PageHead<Trail: View>: View {
    let title: String
    let detail: String
    let crumb: Kit.PlaceLine.Crumb?
    let parent: Kit.PlaceLine.Crumb?
    let trail: Trail
    @Environment(\.pagePlaces) private var places

    public init(_ title: String, detail: String = "", crumb: Kit.PlaceLine.Crumb? = nil, parent: Kit.PlaceLine.Crumb? = nil, @ViewBuilder trail: () -> Trail) {
        self.title = title
        self.detail = detail
        self.crumb = crumb
        self.parent = parent
        self.trail = trail()
    }

    public var body: some View {
        Kit.HeaderBar {
            HStack(spacing: 0) {
                if let places { PageArrows(places: places) }
                Kit.PlaceLine(crumb: crumb, parent: parent, title: title, detail: detail)
            }
        } trail: {
            trail
        }
        .gesture(WindowDragGesture(), including: places == nil ? .subviews : .all)
    }
}

public extension PageHead where Trail == EmptyView {
    init(_ title: String, detail: String = "", crumb: Kit.PlaceLine.Crumb? = nil) {
        self.init(title, detail: detail, crumb: crumb) { EmptyView() }
    }
}

/// A page: its head, a hairline, and its sections, `Look.Space.xxl` apart in a column at most ``PageMeasure/widest`` wide, centred,
/// scrolling where they are taller than the room, on the main surface's ground; the head's controls at its end where it has them
/// (a list's one button that adds, a row's page's acts), and a quiet line after its title where it has one (`detail`). `fills`: its
/// column is at least as tall as the room under its head, so a part that takes what is left over fills the page (``Scrolls``).
public struct PageFrame<Trail: View, Content: View>: View {
    let title: String
    let detail: String
    let crumb: Kit.PlaceLine.Crumb?
    let parent: Kit.PlaceLine.Crumb?
    let fills: Bool
    let trail: Trail
    let content: Content
    @Environment(\.look) private var look

    public init(
        _ title: String, detail: String = "", crumb: Kit.PlaceLine.Crumb? = nil, parent: Kit.PlaceLine.Crumb? = nil, fills: Bool = false,
        @ViewBuilder trail: () -> Trail, @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.detail = detail
        self.crumb = crumb
        self.parent = parent
        self.fills = fills
        self.trail = trail()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHead(title, detail: detail, crumb: crumb, parent: parent) { trail }
            PageColumn(fills: fills) { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(look.surface))
    }
}

/// A page's sections under its head, or under a header that is not its own (a channel's): the column ``PageFrame`` says, scrolling.
public struct PageColumn<Content: View>: View {
    let fills: Bool
    let content: Content

    public init(fills: Bool = false, @ViewBuilder content: () -> Content) {
        self.fills = fills
        self.content = content()
    }

    public var body: some View {
        Scrolls(fills: fills) {
            VStack(alignment: .leading, spacing: Look.Space.xxl) { content }
                .frame(maxWidth: PageMeasure.widest, alignment: .topLeading)
                .padding(Look.Space.xxl)
                .frame(maxWidth: .infinity, alignment: .top)
        }
    }
}

public extension PageFrame where Trail == EmptyView {
    init(_ title: String, crumb: Kit.PlaceLine.Crumb? = nil, parent: Kit.PlaceLine.Crumb? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, crumb: crumb, parent: parent, trail: { EmptyView() }, content: content)
    }
}

/// A group's head (DESIGN.md, "Which to use where": label a section): its words in the eyebrow style, in the tertiary ink.
public struct Eyebrow: View {
    let words: String
    @Environment(\.look) private var look
    @Environment(\.mono) private var mono

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        Text(words)
            .font(mono.eyebrow)
            .kerning(mono.eyebrowKern)
            .textCase(.uppercase)
            .foregroundStyle(Color(look.textTertiary))
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A section of a page: its eyebrow, where it has words, and the count of its rows where it counts them, then its rows in a list frame (a box's corner
/// and a hairline, its rows cut to the corner inside the hairline), dimmed while what drew them is out of date (its last read
/// failed), and a quiet note under it where it has one.
public struct PageSection<Content: View>: View {
    let title: String?
    let count: Int?
    let note: String?
    let dimmed: Bool
    let content: Content
    @Environment(\.look) private var look

    public init(_ title: String? = nil, count: Int? = nil, note: String? = nil, dimmed: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.note = note
        self.dimmed = dimmed
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Look.Space.s) {
            if let title {
                HStack(spacing: Look.Space.s) {
                    Eyebrow(title)
                    if let count { Kit.Count(count) }
                }
            }
            VStack(spacing: 0) { content }
                .clipShape(RoundedRectangle(cornerRadius: Look.Corner.box - Look.hairline))
                .padding(Look.hairline)
                .overlay(RoundedRectangle(cornerRadius: Look.Corner.box).strokeBorder(Color(look.separator), lineWidth: Look.hairline))
                .opacity(dimmed ? Look.dim : 1)
            if let note {
                Text(note)
                    .font(.interface(.small))
                    .foregroundStyle(Color(look.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A row of a page's section, the main list's (``RowStyle/list``): its icon where it has one, what it names over its detail, and at
/// its end what it offers. A form's row is one too, its value the title and its control at its end; ``PageRowFrame`` holds a row
/// whose title is a control. `address`: its title is an address, in the code face; `warns`: its detail is in the ink, a warning;
/// `detailTip`: what its detail's tooltip says.
public struct PageRow<Trailing: View>: View {
    let title: String
    let detail: String?
    let failed: FieldProblem?
    let glyph: KitIcon?
    let address: Bool
    let warns: Bool
    let detailTip: String?
    let trailing: Trailing
    @Environment(\.look) private var look
    @Environment(\.mono) private var mono

    public init(
        _ title: String, detail: String? = nil, failed: FieldProblem? = nil, glyph: KitIcon? = nil, address: Bool = false, warns: Bool = false, detailTip: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.detail = detail
        self.failed = failed
        self.glyph = glyph
        self.address = address
        self.warns = warns
        self.detailTip = detailTip
        self.trailing = trailing()
    }

    public var body: some View {
        PageRowFrame(failed: failed, glyph: glyph) {
            Text(title)
                .font(address ? mono.code : .interface(.label))
                .foregroundStyle(Color(look.text))
            if let detail {
                Text(detail)
                    .font(.interface(.small))
                    .foregroundStyle(Color(warns ? look.text : look.textSecondary))
                    .tip(detailTip)
            }
        } trailing: {
            trailing
        }
    }
}

public extension PageRow where Trailing == EmptyView {
    init(_ title: String, detail: String? = nil, failed: FieldProblem? = nil, glyph: KitIcon? = nil) {
        self.init(title, detail: detail, failed: failed, glyph: glyph) { EmptyView() }
    }
}

/// A row's frame: its icon where it has one, its words, cut at their end on one line each, and what it offers at its end, the list
/// row's sides and least height; under its words, in the error's ink, why the last thing asked of it was refused.
public struct PageRowFrame<Words: View, Trailing: View>: View {
    let failed: FieldProblem?
    let glyph: KitIcon?
    let words: Words
    let trailing: Trailing
    @Environment(\.look) private var look

    public init(failed: FieldProblem? = nil, glyph: KitIcon? = nil, @ViewBuilder words: () -> Words, @ViewBuilder trailing: () -> Trailing) {
        self.failed = failed
        self.glyph = glyph
        self.words = words()
        self.trailing = trailing()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Look.Space.m) {
                if let glyph {
                    Kit.Icon(glyph, side: ListRowMeasure.glyph, even: true).foregroundStyle(Color(look.textSecondary))
                }
                VStack(alignment: .leading, spacing: 0) { words }
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                trailing
            }
            .frame(minHeight: RowStyle.list.height)
            if let failed {
                VStack(alignment: .leading, spacing: 0) {
                    Text(failed.said).foregroundStyle(Color(look.error))
                    if let remedy = failed.remedy { Text(remedy).foregroundStyle(Color(look.textSecondary)) }
                }
                .font(.interface(.small))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .padding(.leading, glyph == nil ? 0 : ListRowMeasure.glyph + Look.Space.m)
                .padding(.bottom, Look.Space.m)
            }
        }
        .padding(.leading, RowStyle.list.leading)
        .padding(.trailing, RowStyle.list.trailing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// Who a page is of: their disc (the kit's Avatar), their name, and a quiet line under it where it has one.
public struct PagePerson: View {
    let name: String
    let detail: String
    @Environment(\.look) private var look

    public init(_ name: String, detail: String = "") {
        self.name = name
        self.detail = detail
    }

    public var body: some View {
        HStack(spacing: Look.Space.m) {
            Kit.Avatar(name)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.interface(.labelStrong)).foregroundStyle(Color(look.text))
                if !detail.isEmpty {
                    Text(detail).font(.interface(.small)).foregroundStyle(Color(look.textTertiary))
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A row as a list of a page draws it: what it names, its detail under it, and a quiet word at its end (a state: Off, Offline).
public struct PageRowFacts: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let detail: String?
    public let note: String?

    public init(id: String, title: String, detail: String? = nil, note: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.note = note
    }

    /// What VoiceOver hears of its row.
    public var said: String {
        [title, detail, note].compactMap(\.self).joined(separator: ", ")
    }
}

/// A section's rows, 0 apart with no line between them (DESIGN-SYSTEM.md section 6, ListRow), each named to the drive by `id`; pressed, each goes where `press` takes it.
public struct PageList: View {
    let rows: [PageRowFacts]
    let id: (String) -> String
    let press: ((String) -> Void)?
    @Environment(\.look) private var look

    public init(_ rows: [PageRowFacts], id: @escaping (String) -> String, press: ((String) -> Void)? = nil) {
        self.rows = rows
        self.id = id
        self.press = press
    }

    public var body: some View {
        ForEach(rows) { row in
            Kit.ListRow(row.title, detail: row.detail, accessory: row.note.map(Kit.RowAccessory.word) ?? .none, main: true, press: press.map { press in { press(row.id) } })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.said)
                .accessibilityAddTraits(press == nil ? [] : .isButton)
                .accessibilityIdentifier(id(row.id))
        }
    }
}

/// What a page says in place of its rows, the kit's empty state (``Kit/EmptyState``): a title and its sentence, its tile dashed where
/// something is missing (a read failed), and what mends it where something does.
public struct PageNotice: View {
    let title: String
    let words: String?
    let failed: Bool
    let action: String?
    let press: (@MainActor () -> Void)?

    public init(title: String, words: String? = nil, failed: Bool = false, action: String? = nil, press: (@MainActor () -> Void)? = nil) {
        self.title = title
        self.words = words
        self.failed = failed
        self.action = action
        self.press = press
    }

    public var body: some View {
        Kit.EmptyState(tile: failed ? .missing : .empty, title: title, sentence: words ?? "", button: action.flatMap { action in press.map { Kit.EmptyAction(action, press: $0) } })
            .frame(maxWidth: .infinity)
            .padding(.vertical, Look.Space.x3l)
            .accessibilityElement(children: .contain)
    }
}

/// What a form's page offers at its head's end (DESIGN-SYSTEM.md section 5, Button: one primary a view, verb and object): its one
/// primary, saying `busy` with the spinner while its write is under way, off while the form may not be sent; and before it Cancel,
/// quiet, where the page has one, off while the write is under way.
public struct FormActs {
    let primary: String
    let busy: String?
    let enabled: Bool
    let cancel: String?
    let submit: @MainActor () -> Void
    let cancelled: @MainActor () -> Void

    /// `busy`: what the primary says while its write is under way, nil while none is; `cancel`: Cancel's words, nil for a page that
    /// only ends (a secret shown once, with Done).
    public init(
        _ primary: String, busy: String? = nil, enabled: Bool = true, cancel: String? = nil, submit: @escaping @MainActor () -> Void,
        cancelled: @escaping @MainActor () -> Void = {}
    ) {
        self.primary = primary
        self.busy = busy
        self.enabled = enabled
        self.cancel = cancel
        self.submit = submit
        self.cancelled = cancelled
    }
}

/// What the drive and VoiceOver find a form's primary, its Cancel and its refusal by.
public enum FormIDs {
    public static let primary = "form.primary", cancel = "form.cancel", refusal = "form.refusal"
}

/// A form as a page over its list (a thing made, or edited): its list as the crumb before its title, Cancel and its one primary at
/// its head's end (``FormActs``), then its sections ``FormMeasure/sections`` apart in a column no wider than a readable measure
/// (``FormMeasure/column``), at the page's leading edge. A refusal that names no field is said in a banner over the sections, in
/// the server's words; one that names a field is its field's to say (``Kit/FormField``). While its write is under way every field is
/// off. Return in a one-line field presses the primary where it is on. The keys that press it from anywhere on the page, and Escape,
/// are the screen's, from the shortcut registry. `fills`: the form is at least as tall as the page, so a text area that fills
/// (``Kit/TextArea``) takes the room its other fields leave.
public struct FormPage<Content: View>: View {
    let title: String
    let crumb: Kit.PlaceLine.Crumb
    let parent: Kit.PlaceLine.Crumb?
    let acts: FormActs
    let refusal: FieldProblem?
    let fills: Bool
    let content: Content

    /// `crumb`: the list it is a page over; `parent`: the row it edits, between the two, where it edits one.
    public init(
        _ title: String, crumb: Kit.PlaceLine.Crumb, parent: Kit.PlaceLine.Crumb? = nil, acts: FormActs, refusal: FieldProblem? = nil, fills: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.crumb = crumb
        self.parent = parent
        self.acts = acts
        self.refusal = refusal
        self.fills = fills
        self.content = content()
    }

    public var body: some View {
        let busy = acts.busy != nil
        PageFrame(title, crumb: crumb, parent: parent, fills: fills) {
            if let cancel = acts.cancel {
                Kit.Button(cancel, kind: .quiet, size: .small, action: acts.cancelled)
                    .disabled(busy)
                    .accessibilityIdentifier(FormIDs.cancel)
            }
            Kit.Button(acts.busy ?? acts.primary, kind: .primary, size: .small, busy: busy, action: acts.submit)
                .disabled(!acts.enabled && !busy)
                .allowsHitTesting(!busy)
                .accessibilityIdentifier(FormIDs.primary)
        } content: {
            VStack(alignment: .leading, spacing: Look.Space.xl) {
                if let refusal {
                    Kit.Banner(.error, title: refusal.said, sentence: refusal.remedy) {}.accessibilityIdentifier(FormIDs.refusal)
                }
                VStack(alignment: .leading, spacing: FormMeasure.sections) { content }
            }
            .frame(maxWidth: FormMeasure.column, alignment: .topLeading)
            .disabled(busy)
            .onSubmit { if acts.enabled, !busy { acts.submit() } }
        }
    }
}
