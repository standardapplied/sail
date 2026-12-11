import AppKit
import SailAPI
import SailLook

/// The people Add People lists, in the room it keeps whatever it lists (``tall``): each a two-line row (``TwoLineRowCell``), their
/// name over their handle, one chosen at a time, their words on the sheet's column. Being read, the working mark; none to list, why in
/// words (everyone is here already, or no one matches the filter); a read that failed, why, with Try Again where asking again may
/// mend it. Off, no row can be chosen. A hairline runs over its first row while rows are scrolled under it, as one runs over the
/// footer. VoiceOver hears the list by its name and the chosen row by the person's; it takes the keys after the filter (Tab), and
/// the arrows move its choice from the filter too.
@MainActor
public final class PeopleList: NSView {
    /// How many people show before it scrolls.
    static let shown = 5
    public static let tall = Double(shown) * RowStyle.list.height

    /// A person chosen, or none; Try Again pressed.
    public var onChoose: @MainActor () -> Void = {}
    public var onTryAgain: @MainActor () -> Void = {}

    public var look: Look {
        didSet { relook() }
    }

    package let list: SailList
    package let scroll: QuietScrollView
    package let spinner: Spinner
    /// The hairline over the first row, shown while rows are scrolled under it.
    package let edge = NSView()
    /// What says why there are no rows, while it does.
    package private(set) var state: EmptyState?
    /// The people listed, and what the list's place says, as last drawn.
    package private(set) var drawn: (rows: [Candidate], place: AddPeopleFacts.Place)?
    private var drawing = false
    private let mono: LabelFont
    private let titleFont: TitleFont

    public init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        list = SailList(rowStyle: .list, look: look, mono: mono)
        scroll = QuietScrollView(look: look)
        spinner = Spinner(look: look)
        super.init(frame: .zero)
        list.actionsOver = \.surfacePop
        scroll.documentView = list
        spinner.isHidden = true
        edge.isHidden = true
        edge.wantsLayer = true
        edge.layer?.backgroundColor = NSColor(look.separator).cgColor
        list.setAccessibilityLabel(ChannelWords.addable)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        for view in [scroll, spinner, edge] as [NSView] {
            addSubview(view)
        }
        list.onChoose = { [weak self] _ in
            guard let self, !drawing else { return }
            onChoose()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// As a sheet holds it: at its height, its rows taking the keys.
    public var listed: Sheet.Listed {
        Sheet.Listed(self, keys: list, tall: Self.tall)
    }

    /// The rows moved under its top, or back: the hairline over them follows.
    @objc package func scrolled() {
        edge.isHidden = scroll.contentView.bounds.minY <= 0
    }

    /// The person chosen, by their id.
    public var chosen: String? {
        list.chosen
    }

    /// The list as `facts` say: only rows that changed are made again, and the person they say is chosen is, while listed.
    public func show(_ facts: AddPeopleFacts) {
        let rows = facts.listed, place = facts.place
        list.isEnabled = facts.editable
        drawing = true
        defer { drawing = false }
        if rows != drawn?.rows {
            let before = Dictionary((drawn?.rows ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            list.apply(entries(rows), changed: Set(rows.filter { row in before[row.id].map { $0 != row } ?? false }.map(\.id)))
            needsLayout = true
        }
        let chosen = rows.contains { $0.id == facts.chosen } ? facts.chosen : nil
        if list.chosen != chosen { list.select(chosen) }
        spinner.isHidden = place != .reading
        if place != drawn?.place { say(place) }
        drawn = (rows, place)
    }

    /// The choice moved `by` rows from the one chosen, or onto the first or the last with none chosen, and kept in sight.
    public func move(_ by: Int) {
        let ids = drawn?.rows.map(\.id) ?? []
        guard list.isEnabled, !ids.isEmpty else { return }
        let from = list.chosen.flatMap(ids.firstIndex(of:))
        list.choose(ids[from.map { min(max($0 + by, 0), ids.count - 1) } ?? (by > 0 ? 0 : ids.count - 1)])
    }

    private func entries(_ rows: [Candidate]) -> [SailList.Entry] {
        rows.map { .item(TwoLineRowCell.item(id: $0.id, TwoLineRow(title: $0.name, time: "", detail: $0.handle), look: look)) }
    }

    /// What the list's place says in place of rows, made again only when that changes.
    private func say(_ place: AddPeopleFacts.Place) {
        let said: (icon: LineIcon, title: String, body: String, again: String?)? = switch place {
        case .rows, .reading: nil
        case let .said(words): (.people, words, "", nil)
        case let .failed(why, again): (.cloudOff, ChannelWords.cantListPeople, why, again)
        }
        state?.removeFromSuperview()
        state = said.map { said in
            let again = said.again.map { [SailButton($0, kind: .secondary, look: look, target: self, action: #selector(tryAgain(_:)))] } ?? []
            let made = EmptyState(icon: said.icon, title: said.title, body: said.body, actions: again, look: look, titleFont: titleFont)
            addSubview(made)
            return made
        }
        needsLayout = true
    }

    @objc private func tryAgain(_: Any?) {
        onTryAgain()
    }

    private func relook() {
        scroll.look = look
        spinner.look = look
        state?.look = look
        edge.layer?.backgroundColor = NSColor(look.separator).cgColor
        list.recolour(entries(drawn?.rows ?? []), look: look)
    }

    /// The rows' place: the sheet's width less what brings a row's words onto the sheet's column.
    private var place: NSRect {
        bounds.insetBy(dx: SheetMeasure.padding - RowStyle.list.leading, dy: 0)
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let place = place, side = SpinnerRing.size
        scroll.frame = place
        let rows = list.numberOfRows > 0 ? Double(list.rect(ofRow: list.numberOfRows - 1).maxY) : 0
        list.frame = NSRect(x: 0, y: 0, width: Double(scroll.contentSize.width), height: rows)
        edge.frame = NSRect(x: 0, y: 0, width: Double(bounds.width), height: Look.hairline)
        spinner.frame = NSRect(x: ((Double(bounds.width) - side) / 2).rounded(.down), y: ((Double(bounds.height) - side) / 2).rounded(.down), width: side, height: side)
        state?.centre(in: place, widest: Double(place.width))
    }
}
