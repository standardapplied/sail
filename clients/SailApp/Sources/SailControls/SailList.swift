import AppKit
import os
import SailLook

private let listLog = Logger(subsystem: "sh.standardapplied.sail", category: "list")

/// A list of rows in one of the two row styles (`RowStyle`): group heads and items. It is its own
/// data source and delegate, and owns the row keys: ↑↓ move the choice (group heads cannot be
/// chosen), Home and End jump to the first and last item, type-select finds a name, Return presses
/// the chosen row's first action, and every other action's key works on the chosen row. A row
/// offers all its actions to VoiceOver as custom actions and in its context menu.
@MainActor
public final class SailList: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    /// One thing a row does; on the row as a small button, or only in its menu (⋯ and right-click).
    public struct Action {
        public let title: String
        public let key: String
        public let modifiers: NSEvent.ModifierFlags
        public let onRow: Bool
        /// It starts a group of its own in the menu, under a separator (Stop after Copy Name).
        public let startsGroup: Bool
        /// It destroys something: its menu item is drawn in the error ink (Delete).
        public let destructive: Bool
        /// On the row it is this icon alone, beside ⋯ (New Session's +), its title the tooltip's.
        public let icon: LineIcon?
        /// It is under way: its button on the row in flight under this word, taking no press.
        public let busy: String?
        /// Whether it can be done now, asked each time its menu opens or its key comes: off, its item
        /// is dimmed and its key does nothing (Reveal in Terminal with no terminal in the tab).
        public let enabled: @MainActor () -> Bool
        public let run: @MainActor () -> Void

        public init(
            _ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [], onRow: Bool = true, startsGroup: Bool = false, destructive: Bool = false,
            icon: LineIcon? = nil, busy: String? = nil, enabled: @escaping @MainActor () -> Bool = { true }, run: @escaping @MainActor () -> Void
        ) {
            self.title = title
            self.key = key
            self.modifiers = modifiers
            self.onRow = onRow
            self.startsGroup = startsGroup
            self.destructive = destructive
            self.icon = icon
            self.busy = busy
            self.enabled = enabled
            self.run = run
        }
    }

    /// An item: its id, the name type-select finds, what VoiceOver reads, what it shows, what it does.
    public struct Item {
        public let id: String
        public let name: String
        public let voice: String
        /// What it shows, made when its row is: the table makes rows only for what is on screen,
        /// so a long list drawn again builds a screenful, not every row.
        @MainActor public var content: NSView {
            make()
        }

        private let make: @MainActor () -> NSView
        public let actions: [Action]
        /// Words before its actions, shown with them (who may open it).
        public let note: String?
        /// Its own height, for a row taller than its style's (the create row with its refusal).
        public let height: Double?
        /// How it is drawn whatever its state: the create row, drawn chosen while its field holds the
        /// keys, and in the error's tint once refused.
        public let paint: RowPaint?
        /// Its content takes the whole row, past the actions column: a row that holds its own buttons,
        /// so the list draws none of its actions on it (its keys, menu and VoiceOver still offer them).
        public let full: Bool
        /// A view after its note among its actions (a spinner).
        public let accessory: NSView?
        /// Words among the rows that cannot be chosen (a folder's refusal in a tree): the keys pass it.
        public let inert: Bool
        /// Its place in a tree, as VoiceOver hears an outline's row: how deep, and open or shut.
        public let outline: Outline?

        public init(
            id: String, name: String, voice: String, content: @autoclosure @escaping @MainActor () -> NSView, actions: [Action] = [], note: String? = nil, height: Double? = nil,
            paint: RowPaint? = nil, full: Bool = false, accessory: NSView? = nil, inert: Bool = false, outline: Outline? = nil
        ) {
            self.id = id
            self.name = name
            self.voice = voice
            make = content
            self.actions = actions
            self.note = note
            self.height = height
            self.paint = paint
            self.full = full
            self.accessory = accessory
            self.inert = inert
            self.outline = outline
        }
    }

    /// A tree row's depth (0 at the top) and whether it is an open folder, a shut one, or no folder.
    public struct Outline: Equatable {
        public let level: Int
        public let expanded: Bool?

        public init(level: Int, expanded: Bool?) {
            self.level = level
            self.expanded = expanded
        }
    }

    public enum Entry {
        /// A group head with its count; with none, its title alone (a list still loading); its icon
        /// before its words when it has one; its action, a quiet button, before its count; its
        /// words, where a sidebar cuts them, cut as `cut` says.
        case head(String, count: Int?, icon: LineIcon? = nil, action: NSView? = nil, cut: NSLineBreakMode = .byTruncatingMiddle)
        case item(Item)
    }

    /// Its look: a change redraws the rows, the chosen one still chosen, and never tells
    /// `onChoose`, as no one chose. Rows whose contents take a look are given it where they stand
    /// by ``recolour(_:look:)``.
    public var look: Look {
        didSet {
            guard !applying else { return }
            let kept = chosen
            reloading = true
            reloadKeepingHover()
            select(kept)
            reloading = false
        }
    }

    /// Where the pointer is in the window (``Hover/pointer(in:)``); nil, not known. Tests and the
    /// drive place it (`pointer`).
    var pointerNow: NSPoint? {
        Hover.pointer(in: window, placed: pointer)
    }

    package var pointer: (@MainActor () -> NSPoint?)?

    /// Rows made, each a cell for a row on screen: a redraw makes a screenful, not every row.
    package private(set) var rowsMade = 0

    /// Reloads the rows with the one under the pointer drawn hovered, its actions shown: a new row
    /// does not know the pointer is over it until the pointer moves.
    private func reloadKeepingHover() {
        if editing != nil { editGone() }
        Tooltip.putAway()
        reloadData()
        guard let row = rowUnderPointer(), item(at: row) != nil else { return }
        (rowView(atRow: row, makeIfNecessary: true) as? SailRowView)?.hovered = true
    }

    /// The row shown under the pointer, nil when it is over none or not known.
    private func rowUnderPointer() -> Int? {
        guard let point = pointerNow else { return nil }
        let inList = convert(point, from: nil), hit = window.flatMap { Hover.hit(in: $0, at: point) }
        let under = visibleRect.contains(inList) && hit?.isDescendant(of: self) == true ? row(at: inList) : -1
        return under >= 0 ? under : nil
    }

    /// The pointer held over the middle of row `id`, wherever the row is laid out, as the drive puts
    /// it there: the row drawn hovered, and found so again by every reload (a change of look or
    /// direction); nil gives the pointer back.
    package func point(at id: String?) {
        pointer = id.map { id -> @MainActor () -> NSPoint? in { [weak self] in self?.middle(of: id) } }
        let under = rowUnderPointer()
        enumerateAvailableRowViews { view, row in (view as? SailRowView)?.hovered = row == under }
    }

    /// Where row `id`'s middle is in its window, nil while it is not a row.
    private func middle(of id: String) -> NSPoint? {
        guard let row = rowIndex(of: id) else { return nil }
        let box = rect(ofRow: row)
        return convert(NSPoint(x: box.midX, y: box.midY), to: nil)
    }

    private func rowIndex(of id: String) -> Int? {
        entries.indices.first { item(at: $0)?.id == id }
    }

    /// Whether row `id`'s actions are shown whole: what a hover or a choice brings up.
    package func actionsShown(_ id: String) -> Bool {
        guard let row = rowIndex(of: id), let cell = rowView(atRow: row, makeIfNecessary: false)?.view(atColumn: 0) as? RowCell else { return false }
        return !cell.actions.isHidden && cell.actions.alphaValue == 1 && !cell.actions.views.isEmpty
    }

    public let rowStyle: RowStyle
    /// A width kept for every row's actions, so the rows' content lines up in columns whatever
    /// actions each shows; nil, the content runs to its row's actions.
    public var actionsColumn: Double?
    /// The chosen row's first action shows ⏎ while the list holds the keys; off, it shows none,
    /// and Return still presses it (a narrow row's actions column has no room for the keycap).
    public var returnKeyShown = true
    /// The one primary in view is elsewhere (a panel floating over the list): no row's first action
    /// is drawn primary, the chosen row's in its outline form until this is false again.
    public var primaryElsewhere = false {
        didSet {
            guard primaryElsewhere != oldValue else { return }
            enumerateAvailableRowViews { row, _ in (row as? SailRowView)?.refresh() }
        }
    }

    public var onChoose: @MainActor (String?) -> Void = { _ in }
    /// A key the list's owner takes before the list does (a tree's → and ←): true, taken.
    package var onKey: (@MainActor (NSEvent) -> Bool)?
    /// What holds its window's keys changed (the list or another view taking them, the window
    /// becoming or ceasing to be key), ``holdsKeys`` saying whether the list holds them now.
    package var onKeys: @MainActor () -> Void = {}
    private lazy var keysWatch = HolderWatch { [weak self] in self?.keysChanged() }

    /// It holds the keys (``KeyHolder``): the chosen row's first action names ⏎ only then.
    package var holdsKeys: Bool {
        KeyHolder.holds(self)
    }

    /// It is its window's first responder, the window key or not: the chosen row's first action has
    /// Return as its key then, and so keeps the key's room while a sheet or another window takes it.
    var leadsKeys: Bool {
        KeyHolder.isFirst(self)
    }

    override public func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        keysWatch.watch(newWindow)
    }

    private func keysChanged() {
        enumerateAvailableRowViews { row, _ in (row as? SailRowView)?.refresh() }
        onKeys()
    }
    private let mono: LabelFont

    /// The rows. A new set keeps the chosen item chosen by its id wherever it now is, and tells
    /// `onChoose` only when the choice really changed (its item went).
    public var entries: [Entry] = [] {
        willSet { kept = chosen }
        didSet {
            guard !applying else { return }
            fills += 1
            reloading = true
            reloadKeepingHover()
            select(kept)
            reloading = false
            if chosen != kept { onChoose(chosen) }
        }
    }

    /// The chosen item's id as the old rows had it, taken before they change.
    private var kept: String?
    private var reloading = false
    private var applying = false
    /// Times the rows were filled afresh, and rows `apply` inserted or made again: what the drive
    /// holds the rows made against, so only changed rows are ever made.
    package private(set) var fills = 0
    package private(set) var appliedRows = 0

    /// How many rows in or out ``apply(_:changed:)`` moves one by one: past it the table is filled
    /// afresh. Measured on the drive (#508, round five): 5,000 rows inserted one by one took 188 ms to
    /// draw against a fill's 21 ms, while a watch's change moves a few rows; 200 sits between, the
    /// exact crossing unmeasured. Counts apart by more are filled before any difference is taken,
    /// whose cost grows with the rows times the changes (98 ms for a 5,000-row folder, round six).
    /// While a row is being edited (``editing``) nothing is filled, so a change of any size goes row
    /// by row: 5,000 rows that way cost the 188 ms above against a fill's 21 ms, paid only while an
    /// edit lasts.
    public static let applied = 200

    /// The id of the row holding an inline edit (a rename, a new file's name), nil for none.
    /// ``apply(_:changed:)`` never remakes it: rows go and come around it, however many, and its
    /// own change waits until this is set back to nil, which remakes it then. A row that moves
    /// among the rows or leaves them goes with its edit, and this is nil again; so does every row at
    /// a fill (new ``entries``, a look or direction changed), which ends the edit and sets this nil.
    public var editing: String? {
        didSet {
            guard oldValue != editing, let oldValue, editedChanged else { return }
            editedChanged = false
            guard let row = entries.firstIndex(where: { Self.id($0) == oldValue }) else { return }
            reloading = true
            beginUpdates()
            removeRows(at: IndexSet(integer: row), withAnimation: [])
            insertRows(at: IndexSet(integer: row), withAnimation: [])
            endUpdates()
            reloading = false
        }
    }

    /// Whether the edited row's item changed while it was being edited.
    private var editedChanged = false

    /// The edited row moved or left, and its edit with it: nothing is remade for it.
    private func editGone() {
        editedChanged = false
        editing = nil
    }

    /// A field in a row takes the keys on a click whatever its row. AppKit's table keeps a press on
    /// a field for itself unless the field's row is selected, and the row of a name being typed
    /// never is: once its field had lost the keys, no click gave them back.
    override public func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        (responder as? NSTextField)?.isEditable == true || super.validateProposedFirstResponder(responder, for: event)
    }

    /// The rows as `new`, changing only what differs, by id: rows gone removed and new ones inserted
    /// in one update, and only the rows named in `changed` made again, so a listing of thousands that
    /// adds one entry rebuilds one row. A changed item the update leaves in the list at its height is
    /// made over where it now stands (its new index: one shifted by an insertion keeps its row view),
    /// its row view, cell and buttons kept (``RowCell``), so a press under way on its ⋯ or + ends as
    /// that row's click, or, the row moved from under the pointer, as none; a changed head, or an item
    /// whose height changed, goes out and comes back whole, and so does a head that becomes or ceases
    /// to be the first row (one under another has the hairline above it). The choice follows its row
    /// as the table moves it, and once rows went or came, each row on screen is lit as the pointer is
    /// over it now.
    /// The row being edited (``editing``) is never made again, and the rows are never filled afresh
    /// around it. What shows stays: a list at its top is still at its top, rows that came above its
    /// first one shown; a scrolled list keeps the row at its top where it was, or, that row gone, the
    /// first row shown under it that stays, or, every row shown gone, the last row above them that
    /// stays, the rows after it coming up under it.
    public func apply(_ new: [Entry], changed: Set<String>) {
        let top = visibleTop(keptIn: new)
        guard update(to: new, changed: changed) else { return }
        if let top, let row = entries.firstIndex(where: { Self.id($0) == top.id }) { show(from: Double(rect(ofRow: row).minY) + top.into) }
        if pointerNow != nil { relight() }
    }

    /// The rows it shows drawn in `look`, `new` the same rows as made in it: every row it holds is
    /// recoloured where it stands, its content given the look when it takes one (``LookedRow``) and
    /// made over from `new`'s when not, so no row is made again, and the scroll, the choice, the
    /// hover and a press under way stay; rows not held are made from `new` as they come into view.
    /// `new` naming other rows, or a row being edited, the rows are filled afresh.
    public func recolour(_ new: [Entry], look: Look) {
        guard editing == nil, new.map(Self.id) == entries.map(Self.id) else {
            self.look = look
            entries = new
            return
        }
        applying = true
        self.look = look
        entries = new
        applying = false
        enumerateAvailableRowViews { view, row in
            guard let view = view as? SailRowView, view.numberOfColumns > 0 else { return }
            let cell = view.view(atColumn: 0), item = item(at: row)
            (cell as? HeadCell)?.look = look
            if let item, let cell = cell as? RowCell, !cell.recolour(as: item, look: look) {
                cell.configure(item, actionsColumn: actionsColumn, returnKey: returnKeyShown, look: look, inPlace: true)
            }
            view.recolour(as: item, look: look)
        }
    }

    /// The rows made `new` as ``apply(_:changed:)`` says; true when rows went or came.
    private func update(to new: [Entry], changed: Set<String>) -> Bool {
        let held = editing.flatMap { id in new.contains { Self.id($0) == id } ? id : nil }
        if editing != nil, held == nil { editGone() }
        guard held != nil || abs(new.count - entries.count) <= Self.applied else {
            entries = new
            return true
        }
        let difference = new.map(Self.id).difference(from: entries.map(Self.id))
        func offsets(_ changes: [CollectionDifference<String?>.Change]) -> IndexSet {
            IndexSet(changes.map { change in
                switch change {
                case let .insert(offset, _, _), let .remove(offset, _, _): offset
                }
            })
        }
        var removed = offsets(difference.removals), inserted = offsets(difference.insertions)
        guard held != nil || removed.count + inserted.count <= Self.applied else {
            entries = new
            return true
        }
        if let held, difference.removals.contains(where: { if case let .remove(_, id, _) = $0 { id == held } else { false } }) {
            editGone()
        }
        var remade = changed
        if let held = editing, remade.remove(held) != nil { editedChanged = true }
        let old = entries
        let before = Dictionary(old.compactMap { entry -> (String, Item)? in if case let .item(item) = entry { (item.id, item) } else { nil } }, uniquingKeysWith: { first, _ in first })
        let renewed = new.indices.compactMap { row -> (row: Int, item: Item)? in
            guard !inserted.contains(row), case let .item(item) = new[row], remade.contains(item.id), let was = before[item.id], was.height == item.height else { return nil }
            return (row, item)
        }
        let rebuilt = remade.subtracting(renewed.map(\.item.id)).union(Self.headsMovedFirst(old, new))
        removed.formUnion(IndexSet(old.indices.filter { Self.id(old[$0]).map(rebuilt.contains) ?? false }))
        inserted.formUnion(IndexSet(new.indices.filter { Self.id(new[$0]).map(rebuilt.contains) ?? false }))
        applying = true
        entries = new
        applying = false
        reloading = true
        beginUpdates()
        if !removed.isEmpty { removeRows(at: removed, withAnimation: []) }
        if !inserted.isEmpty { insertRows(at: inserted, withAnimation: []) }
        endUpdates()
        for (row, item) in renewed {
            renew(item, at: row)
        }
        appliedRows += inserted.count + renewed.count
        reloading = false
        return !removed.isEmpty || !inserted.isEmpty
    }

    /// The heads that become or cease to be the first row from `old` to `new`: a head under another
    /// row has the hairline above it, and is that much taller.
    private static func headsMovedFirst(_ old: [Entry], _ new: [Entry]) -> Set<String> {
        guard old.first.flatMap(id) != new.first.flatMap(id) else { return [] }
        return Set([old.first, new.first].compactMap { entry -> String? in
            guard case .head? = entry else { return nil }
            return entry.flatMap(id)
        })
    }

    /// The row at the top of what shows, or, `new` without it, the first row shown under it that
    /// `new` keeps, and how far into that row the top of what shows is (negative for a row under the
    /// top): what ``apply(_:changed:)`` keeps in place while rows go and come around it. None of them
    /// kept, the last row above them that `new` keeps, its bottom at the top, so the gap closes where
    /// the person was and the next row kept shows at the top; none above kept either, `new`'s first
    /// row at the top. Nil while the list's first row is at the top, or nothing shows: rows arriving
    /// above then show.
    private func visibleTop(keptIn new: [Entry]) -> (id: String, into: Double)? {
        let shown = visibleRect, top = row(at: NSPoint(x: shown.minX, y: shown.minY))
        guard shown.minY > 0, entries.indices.contains(top) else { return nil }
        let kept = Set(new.compactMap(Self.id))
        func keeps(_ row: Int) -> Bool { Self.id(entries[row]).map(kept.contains) ?? false }
        if let row = (top ..< max(top, rows(in: shown).upperBound)).first(where: keeps), let id = Self.id(entries[row]) { return (id, Double(shown.minY - rect(ofRow: row).minY)) }
        guard let row = (0 ..< top).last(where: keeps), let id = Self.id(entries[row]) else { return new.first.flatMap(Self.id).map { (id: $0, into: 0) } }
        return (id, Double(rect(ofRow: row).height))
    }

    /// The table's layout pass never scrolls the list: after rows go or come, macOS 15's places the
    /// rows on screen again from the estimate and scrolls by it, on some runs. What shows stays where
    /// the person or the app put it, as far as the rows reach.
    override public func layout() {
        let top = visibleRect.minY
        super.layout()
        LayoutPasses.ran(in: self)
        if visibleRect.minY != top { show(from: top) }
    }

    /// A list at its top stays at its top as the table prepares the rows coming into view. Preparing
    /// them, the table places again the rows it placed by an estimate of their height (their average:
    /// rows that came out of view) and scrolls the list by what it misjudged (measured on macOS 26 and
    /// 27: a list sent from 300 pt to its top after an apply was left 0.61 or 37.61 pt down), which
    /// hides its first rows; that scroll is undone. Nothing else is: a scrolled list is never moved
    /// here (measured on macOS 26: a scroll by 150 pt either way moved it once, to its aim).
    override public func prepareContent(in rect: NSRect) {
        guard visibleRect.minY <= 0 else { return super.prepareContent(in: rect) }
        super.prepareContent(in: rect)
        if visibleRect.minY > 0 { show(from: 0) }
    }

    /// The list scrolled to show from its point `y` down, as far as its rows reach: `scroll(to:)`
    /// takes any point, so a row kept from above the rows that went, with too few rows after it,
    /// would leave bare surface under the rows' end.
    private func show(from y: Double) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y = convert(NSPoint(x: 0, y: y), to: clip).y
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    /// Each row on screen lit as the pointer is over it now: rows that moved under a still pointer,
    /// of which AppKit tells nothing until it moves.
    private func relight() {
        let under = rowUnderPointer()
        enumerateAvailableRowViews { view, row in
            guard let view = view as? SailRowView, view.hovered != (row == under) else { return }
            view.hovered = row == under
        }
    }

    /// Row `row` made over for `item` where it stands, when the table holds a view for it; the table
    /// makes one it does not hold from `item` when the row comes into view.
    private func renew(_ item: Item, at row: Int) {
        guard let view = rowView(atRow: row, makeIfNecessary: false) as? SailRowView, view.numberOfColumns > 0 else { return }
        (view.view(atColumn: 0) as? RowCell)?.configure(item, actionsColumn: actionsColumn, returnKey: returnKeyShown, look: look, inPlace: true)
        view.renew(item)
    }

    /// A row's id in an update, what ``apply(_:changed:)``'s `changed` names it by: its item's, or
    /// its head's title.
    package static func id(_ entry: Entry) -> String? {
        switch entry {
        case let .item(item): item.id
        case let .head(title, _, _, _, _): "\u{0}head\u{0}" + title
        }
    }

    public init(rowStyle: RowStyle, look: Look, mono: LabelFont) {
        self.rowStyle = rowStyle
        self.look = look
        self.mono = mono
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("rows"))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        headerView = nil
        style = .plain
        intercellSpacing = .zero
        backgroundColor = .clear
        focusRingType = .none
        floatsGroupRows = false
        allowsTypeSelect = true
        gridStyleMask = []
        dataSource = self
        delegate = self
        if rowStyle == .tree { setAccessibilityRole(.outline) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let column = tableColumns.first, column.width != newSize.width else { return }
        column.width = newSize.width
    }

    func item(at row: Int) -> Item? {
        guard entries.indices.contains(row), case let .item(item) = entries[row] else { return nil }
        return item
    }

    /// The row drawing item `id`, and how it is drawn: for the calm tests, which find the chosen row
    /// by its tile and its weight.
    package func row(_ id: String) -> (view: NSTableRowView, paint: RowPaint)? {
        guard let index = entries.indices.first(where: { item(at: $0)?.id == id }),
              let row = rowView(atRow: index, makeIfNecessary: true) as? SailRowView
        else { return nil }
        return (row, row.paint)
    }

    /// The chosen item's id.
    public var chosen: String? {
        item(at: selectedRow)?.id
    }

    /// Every chosen item's id, in the list's order: a tree's rows are chosen several at once.
    public var chosenIDs: [String] {
        selectedRowIndexes.compactMap { item(at: $0)?.id }
    }

    /// Chooses the item of `id`, as a pane restoring its last choice does; nil chooses nothing.
    public func choose(_ id: String?) {
        guard let row = select(id) else { return }
        scrollRowToVisible(row)
    }

    /// Chooses `id` where it stands without scrolling to it: new rows keep the person's scroll.
    @discardableResult
    package func select(_ id: String?) -> Int? {
        guard let row = entries.indices.first(where: { item(at: $0)?.id == id }) else {
            deselectAll(nil)
            return nil
        }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return row
    }

    // MARK: Keys

    override public func keyDown(with event: NSEvent) {
        guard !act(on: event) else { return }
        if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with: event) }
    }

    /// Escape goes on up the chain to what holds the list (a files panel floating over a chat puts
    /// itself away). macOS 27's table keeps the key in its own `keyDown`, so `keyDown` sends it
    /// here, and before 27 the table does not answer the command at all.
    override public func cancelOperation(_: Any?) {
        passCancelUp()
    }

    override public func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, act(on: event) else { return super.performKeyEquivalent(with: event) }
        return true
    }

    /// Return, Home, End, or an action's key on the chosen row; false when the key is none of them,
    /// and for any key while the list is not shown (its section left with the keys still on it), so
    /// a second Return after an agent's Start never presses Open.
    func act(on event: NSEvent) -> Bool {
        guard !isHiddenOrHasHiddenAncestor else { return false }
        if onKey?(event) == true { return true }
        let items = entries.indices.filter { item(at: $0).map { !$0.inert } ?? false }
        switch event.keyCode {
        case 115, 119:
            guard let row = event.keyCode == 115 ? items.first : items.last else { return false }
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            scrollRowToVisible(row == items.first ? 0 : row)
            return true
        case 36, 76:
            guard let primary = item(at: selectedRow)?.actions.first(where: { $0.onRow }) else { return false }
            primary.run()
            return true
        default:
            let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
            let pressed = typed == "\u{7f}" ? "\u{8}" : typed
            let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !pressed.isEmpty, let action = item(at: selectedRow)?.actions.first(where: { $0.key == pressed && $0.modifiers == held }) else { return false }
            if action.enabled() { action.run() }
            return true
        }
    }

    // MARK: Data source and delegate

    public func numberOfRows(in _: NSTableView) -> Int {
        entries.count
    }

    public func tableView(_: NSTableView, isGroupRow row: Int) -> Bool {
        item(at: row) == nil
    }

    public func tableView(_: NSTableView, shouldSelectRow row: Int) -> Bool {
        item(at: row).map { !$0.inert } ?? false
    }

    public func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
        let hairline = rowStyle.hairline && row > 0 ? 1.0 : 0
        guard let item = item(at: row) else { return rowStyle.head + hairline }
        return (item.height ?? rowStyle.height) + (rowStyle.hairline ? 1 : 0)
    }

    public func tableView(_: NSTableView, typeSelectStringFor _: NSTableColumn?, row: Int) -> String? {
        item(at: row)?.name
    }

    /// Whether a misuse of the list (two items handing it one view) stops the process, as tests,
    /// debug builds and the drive want; a person's app says it once in the log and goes on without
    /// stopping, a row possibly blank until the next fill.
    package static var stopsOnMisuse = asserting
    private static let asserting: Bool = {
        var on = false
        assert({ on = true; return true }())
        return on
    }()

    private static var misuseSaid = false

    /// A programming slip in using the list: the process stops where ``stopsOnMisuse``, and
    /// otherwise the log says so once.
    static func misused(_ words: String) {
        if stopsOnMisuse { preconditionFailure("SailList: " + words) }
        guard !misuseSaid else { return }
        misuseSaid = true
        listLog.fault("SailList: \(words, privacy: .public); the view stays with the row that asked last")
    }

    /// The ids of rows on screen whose cell no longer holds the content its item gave it: a row
    /// gone blank.
    package var blankRows: [String] {
        let visible = rows(in: visibleRect)
        return (visible.lowerBound ..< visible.upperBound).compactMap { row in
            guard let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? RowCell else { return nil }
            return cell.content.superview === cell ? nil : cell.itemID ?? "row \(row)"
        }
    }

    /// The identifiers a row view and an item's cell are kept by for the next row that enters view.
    static let rowID = NSUserInterfaceItemIdentifier("sail.row"), cellID = NSUserInterfaceItemIdentifier("sail.cell")

    /// Of the rows made (``rowsMade``: each item's cell filled), those whose cell was taken again
    /// from the table's own pool, made over whole, rather than made new.
    package private(set) var rowsReused = 0
    /// The main thread's own CPU spent making rows, row views and cells, made new or made over,
    /// counted only while ``measuring``: what the drive splits a scroll's turn by.
    package private(set) var madeCPU: (rows: Int, nanoseconds: UInt64) = (0, 0)
    /// Whether ``madeCPU`` counts: off in the app, on only while the drive measures.
    package static var measuring = false

    private func made<View>(_ make: () -> View) -> View {
        guard Self.measuring else { return make() }
        let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let view = make()
        madeCPU = (madeCPU.rows + 1, madeCPU.nanoseconds + clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began)
        return view
    }

    public func tableView(_: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        made { rowView(for: row) }
    }

    private func rowView(for row: Int) -> NSTableRowView {
        if let view = makeView(withIdentifier: Self.rowID, owner: nil) as? SailRowView {
            view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            view.configure(look: look, item: item(at: row), first: row == 0)
            return view
        }
        let view = SailRowView(rowStyle: rowStyle, look: look, item: item(at: row), first: row == 0)
        view.identifier = Self.rowID
        view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        return view
    }

    public func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        made { cell(for: row) }
    }

    private func cell(for row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        switch entries[row] {
        case let .head(title, count, icon, action, cut):
            let sidebar = rowStyle == .sidebar
            let leading = sidebar ? HeadCell.sidebarLeading : RowStyle.list.leading
            let trailing = sidebar ? rowStyle.margin + rowStyle.trailing + (actionsColumn ?? 0) : nil
            let head = HeadCell(title, count: count, icon: icon, at: (leading, trailing), look: look, mono: mono, hairline: rowStyle.hairline && row > 0, action: action, cut: cut)
            head.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            return head
        case let .item(item):
            rowsMade += 1
            if let cell = makeView(withIdentifier: Self.cellID, owner: nil) as? RowCell {
                rowsReused += 1
                cell.userInterfaceLayoutDirection = userInterfaceLayoutDirection
                cell.configure(item, actionsColumn: actionsColumn, returnKey: returnKeyShown, look: look)
                (cell.superview as? SailRowView)?.refresh()
                return cell
            }
            let cell = RowCell(item, rowStyle: rowStyle, actionsColumn: actionsColumn, returnKey: returnKeyShown, look: look, mono: mono)
            cell.identifier = Self.cellID
            cell.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            return cell
        }
    }

    public func tableViewSelectionDidChange(_: Notification) {
        if !reloading { onChoose(chosen) }
    }

    // MARK: Moving rows by a drag, and taking files dragged in

    /// A tree's rows moved by a drag within it, and files of this Mac dragged into it: where a drop
    /// over row `over` (nil past the last row) lands, the id of the folder row it goes into, "" for
    /// the tree's root, nil for nowhere; the dragged rows' ids dropped there; the paths of the files
    /// dropped there, where the tree takes any (`files`); and the row a drag has rested over for
    /// `Look.Timing.springLoad`, which a tree opens when it is a shut folder.
    public struct Moves {
        public let lands: @MainActor (_ over: String?) -> String?
        public let drop: @MainActor (_ ids: [String], _ into: String) -> Void
        public let files: (@MainActor (_ paths: [String], _ into: String) -> Void)?
        public let held: @MainActor (_ id: String) -> Void

        public init(
            lands: @escaping @MainActor (_ over: String?) -> String?, drop: @escaping @MainActor (_ ids: [String], _ into: String) -> Void,
            files: (@MainActor (_ paths: [String], _ into: String) -> Void)? = nil, held: @escaping @MainActor (_ id: String) -> Void = { _ in }
        ) {
            self.lands = lands
            self.drop = drop
            self.files = files
            self.held = held
        }
    }

    /// Rows dragged within the list move; nil, nothing is dragged.
    public var moves: Moves? {
        didSet {
            registerForDraggedTypes(moves.map { $0.files == nil ? [Self.rowType] : [Self.rowType, .fileURL] } ?? [])
            setDraggingSourceOperationMask(moves == nil ? [] : .move, forLocal: true)
        }
    }

    static let rowType = NSPasteboard.PasteboardType("sh.standardapplied.sail.row")
    /// The row a drag rests over, and the wait until it has rested there long enough to be opened.
    package private(set) var resting: (id: String, wake: Timer)?

    public func tableView(_: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard moves != nil, let item = item(at: row), !item.inert else { return nil }
        let writer = NSPasteboardItem()
        writer.setString(item.id, forType: Self.rowType)
        return writer
    }

    public func tableView(_: NSTableView, draggingSession _: NSDraggingSession, willBeginAt _: NSPoint, forRowIndexes rows: IndexSet) {
        rows.forEach { rowView(atRow: $0, makeIfNecessary: false)?.alphaValue = Look.dim }
    }

    public func tableView(_: NSTableView, draggingSession _: NSDraggingSession, endedAt _: NSPoint, operation _: NSDragOperation) {
        enumerateAvailableRowViews { row, _ in row.alphaValue = 1 }
    }

    /// What a drag does here: the list's own rows move, files of this Mac from anywhere else are
    /// copied in where the list takes them, and anything else (text, a web address, another list's
    /// rows) does nothing.
    private func operation(of info: any NSDraggingInfo) -> NSDragOperation? {
        if info.draggingSource as? SailList === self { return .move }
        return moves?.files != nil && !info.draggingPasteboard.filePaths.isEmpty ? .copy : nil
    }

    /// A drop over a row lands on the folder `moves` says, the whole list for its root, and the row
    /// under it is the one the drag rests over; a drag that does nothing here lands nowhere.
    public func tableView(_: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation _: NSTableView.DropOperation) -> NSDragOperation {
        let over = item(at: row)?.id
        guard let moves, let operation = operation(of: info), let into = moves.lands(over) else {
            rest(over: nil)
            return []
        }
        rest(over: over)
        setDropRow(into.isEmpty ? -1 : entries.firstIndex { Self.id($0) == into } ?? -1, dropOperation: .on)
        return operation
    }

    public func tableView(_: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation _: NSTableView.DropOperation) -> Bool {
        rest(over: nil)
        guard let moves, let operation = operation(of: info) else { return false }
        let into = item(at: row)?.id ?? ""
        if operation == .copy {
            moves.files?(info.draggingPasteboard.filePaths, into)
            return true
        }
        let ids = info.draggingPasteboard.pasteboardItems?.compactMap { $0.string(forType: Self.rowType) } ?? []
        guard !ids.isEmpty else { return false }
        moves.drop(ids, into)
        return true
    }

    /// The drag rests over row `id` now, or over none: the wait begins again for another row. The
    /// wait runs in every mode of the run loop, as a drag may hold it in one of its own.
    private func rest(over id: String?) {
        guard id != resting?.id else { return }
        resting?.wake.invalidate()
        resting = id.map { id in
            let wake = Timer(timeInterval: Look.Timing.springLoad, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.moves?.held(id) }
            }
            RunLoop.main.add(wake, forMode: .common)
            return (id, wake)
        }
    }

    override public func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        rest(over: nil)
    }

    override public func draggingEnded(_ sender: any NSDraggingInfo) {
        super.draggingEnded(sender)
        rest(over: nil)
    }
}

public extension NSPasteboard {
    /// The files and folders of this Mac it holds, by their paths: none for text or a web address.
    var filePaths: [String] {
        (readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
    }
}

/// A row as the look draws it (`RowPaint`): the chosen tile, or the hover fill under the pointer
/// (neither on a row that cannot be chosen), and the hairline above a list's row; its actions shown
/// while it is hovered or chosen. VoiceOver reads its words and offers its
/// actions.
@MainActor
final class SailRowView: NSTableRowView {
    let rowStyle: RowStyle
    private(set) var look: Look
    private(set) var item: SailList.Item?
    private var first: Bool
    private var hover: Hover?
    /// The progress line along its foot, when its paint asks for one.
    private(set) var line: ProgressLine?

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        line?.frame = NSRect(x: 0, y: Double(bounds.height) - ProgressLine.height, width: Double(bounds.width), height: ProgressLine.height)
    }

    /// Under the pointer; its list sets it where it knows the pointer is.
    var hovered: Bool {
        get { hover?.inside == true }
        set { Hover.put(over: self, newValue) }
    }

    init(rowStyle: RowStyle, look: Look, item: SailList.Item?, first: Bool) {
        self.rowStyle = rowStyle
        self.look = look
        self.item = item
        self.first = first
        super.init(frame: .zero)
        // One layer a row, its cell and words drawn into it: each layer more is display and commit
        // work for every row that scrolls in (the round's sampled stacks spent the hold there).
        wantsLayer = true
        canDrawSubviewsIntoLayer = true
        hover = Hover(over: self, pointer: { [weak self] in (self?.superview as? SailList)?.pointerNow }) { [weak self] in self?.refresh() }
        configure(look: look, item: item, first: first)
    }

    /// Made over whole for `item`, as a reused row is: not hovered, its progress line only when its
    /// paint asks, what VoiceOver reads and offers.
    func configure(look: Look, item: SailList.Item?, first: Bool) {
        self.look = look
        self.first = first
        hovered = false
        alphaValue = 1
        renew(item)
    }

    /// Drawn in `look` where it stands as `item`, the item it shows made in that look
    /// (``SailList/recolour(_:look:)``).
    func recolour(as item: SailList.Item?, look: Look) {
        self.look = look
        self.item = item
        line?.look = look
        refresh()
        needsDisplay = true
    }

    /// Made over for `item` where it stands, its item changed (``SailList/apply(_:changed:)``): its
    /// hover kept, so it does not blink.
    func renew(_ item: SailList.Item?) {
        self.item = item
        line?.removeFromSuperview()
        line = nil
        if item?.paint?.progress == true {
            let line = ProgressLine(look: look)
            addSubview(line)
            self.line = line
        }
        setAccessibilityLabel(item?.voice)
        setAccessibilitySubrole(item?.outline == nil ? nil : .outlineRow)
        setAccessibilityDisclosureLevel(item?.outline?.level ?? 0)
        refresh()
        needsLayout = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Its actions that can be done now as VoiceOver offers them, made when VoiceOver asks: a row
    /// scrolled into a long tree makes none.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        item?.actions.filter { $0.enabled() }.map { action in
            let run = Run(action)
            return NSAccessibilityCustomAction(name: action.title) {
                MainActor.assumeIsolated { run.go(nil) }
                return true
            }
        }
    }

    /// A tree row is open or shut as its item says: a table's row answers false on its own, so the
    /// row says it.
    override func isAccessibilityExpanded() -> Bool {
        item?.outline?.expanded ?? false
    }

    override func isAccessibilityDisclosed() -> Bool {
        item?.outline?.expanded ?? false
    }

    var paint: RowPaint {
        item?.paint ?? RowPaint(RowState(chosen: isSelected, hovered: hovered))
    }

    /// The table sets a row's state on every layout pass; only a change touches the row, or each
    /// pass would ask for another.
    override var isSelected: Bool {
        didSet { if isSelected != oldValue { refresh() } }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        .normal
    }

    override var isFlipped: Bool {
        true
    }

    /// The table sets a new row's state before the row holds its cell, when asking for the cell
    /// throws; the cell's arrival refreshes the row again.
    func refresh() {
        let paint = self.paint
        if numberOfColumns > 0, let cell = view(atColumn: 0) as? RowCell {
            let list = superview as? SailList
            cell.show(paint.actions, chosen: isSelected, keys: list?.leadsKeys == true, quiet: list?.primaryElsewhere == true)
        }
        mark()
        needsDisplay = true
    }

    /// Its content, an item's or a head's, marked as the row is now: chosen, strong, and whether it
    /// offers its hover action: under the pointer alone, chosen or not.
    func mark() {
        guard numberOfColumns > 0, let cell = view(atColumn: 0) else { return }
        guard let content = ((cell as? RowCell)?.content ?? cell) as? MarkedRow else { return }
        content.mark(chosen: isSelected, strong: paint.strong, offers: hovered)
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        refresh()
    }

    /// Its list's `primaryElsewhere` reaches a row made while it holds.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        refresh()
    }

    /// The top of the row's own area, under a list's hairline.
    private var top: Double {
        rowStyle.hairline && !(item == nil && first) ? 1 : 0
    }

    override func drawBackground(in _: NSRect) {
        let content = NSRect(x: 0, y: top, width: Double(bounds.width), height: Double(bounds.height) - top)
        if top > 0 {
            NSColor(item == nil ? look.separator : look.gridLine).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: Double(bounds.width), height: 1)).fill()
        }
        guard let item, !item.inert, let fill = paint.fill(look) else { return }
        NSColor(fill).setFill()
        NSBezierPath(roundedRect: content.insetBy(dx: rowStyle.margin, dy: 0), xRadius: rowStyle.radius, yRadius: rowStyle.radius).fill()
    }

    override func drawSelection(in _: NSRect) {}

    /// The row a drag drops into, where what is dragged goes: the accent's 1 pt edge inside its tile.
    override func drawDraggingDestinationFeedback(in _: NSRect) {
        let box = NSRect(x: rowStyle.margin, y: top, width: Double(bounds.width) - 2 * rowStyle.margin, height: Double(bounds.height) - top).insetBy(dx: 0.5, dy: 0.5)
        let edge = NSBezierPath(roundedRect: box, xRadius: rowStyle.radius, yRadius: rowStyle.radius)
        edge.lineWidth = 1
        NSColor(Tint(look.accent)).setStroke()
        edge.stroke()
    }

    override func menu(for _: NSEvent) -> NSMenu? {
        guard let item, !item.actions.isEmpty else { return nil }
        return RowMenu(item.actions, look: look)
    }
}

/// A group head's words: mono capitals 20 pt in (14 pt in a sidebar, as the design's panel draws
/// its heads), after its icon when it has one, a list's count 8 pt after them, on the line the
/// browser puts a 10 pt line in the row's middle. A sidebar's head counts nothing; its action, the
/// one subview it may hold, ends where its rows' actions end, and the words yield to it: where they
/// would come within 8 pt of it, or of that end, they are cut (in their middle, or at their end where
/// it is made so), and its tooltip says them whole.
@MainActor
package final class HeadCell: NSView {
    package static let countGap = 8.0
    static let iconSide = 12.0, iconGap = 6.0, sidebarLeading = 14.0

    /// A new look draws its words and icon in its ink, where they are.
    var look: Look {
        didSet { needsDisplay = true }
    }

    private let mono: LabelFont
    private let counted: String
    private var title: NSAttributedString {
        Draw.eyebrow(whole, mono: mono, ink: ink)
    }

    private var count: NSAttributedString {
        Draw.eyebrow(counted, mono: mono, ink: ink)
    }

    private let icon: LineIcon?
    private var ink: Tint {
        look.textTertiary
    }
    private let hairline: Bool
    /// Where a sidebar cuts its words: in their middle (a host), or at their end (this Mac's name).
    private let cut: NSLineBreakMode
    /// Where it starts, its icon or else its words: a list's leading inset, or a sidebar's 14 pt.
    package let leading: Double
    /// How far before its trailing edge a sidebar's rows end, where its action ends; nil in a list.
    package let trailing: Double?
    /// Its words whole, said on hover while they are cut.
    private let whole: String
    /// The views it holds, its action among them; its tooltip's hover is none of them.
    private var held: [NSView] {
        subviews.filter { !($0 is Hover) }
    }
    /// Its action, a sidebar's +: shown while the pointer is over its row or it is in flight.
    private let action: NSView?
    private var offers = false

    package init(_ title: String, count: Int?, icon: LineIcon?, at inset: (leading: Double, trailing: Double?), look: Look, mono: LabelFont, hairline: Bool, action: NSView? = nil, cut: NSLineBreakMode = .byTruncatingMiddle) {
        precondition(inset.trailing == nil ? action == nil : count == nil, "a list's head holds no action and a sidebar's no count")
        leading = inset.leading
        trailing = inset.trailing
        self.icon = icon
        self.look = look
        self.mono = mono
        counted = count.map { "\($0)" } ?? ""
        self.hairline = hairline
        self.cut = cut
        whole = title
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        if let action { addSubview(action) }
        showAction()
    }

    /// Its action shown while the pointer is over its row, or while it is in flight under its word
    /// (Adding), so what it started stays said; never for anything else, as its rows' +s.
    package func showAction() {
        action?.isHidden = !offers && (action as? SailButton)?.busyWord == nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        tip = fitted.length < title.length ? whole : nil
    }

    private var words: Double {
        leading + (icon == nil ? 0 : Self.iconSide + Self.iconGap)
    }

    /// Its action placed at its rows' actions' end, at the width it is given.
    override package func resizeSubviews(withOldSize _: NSSize) {
        guard let action, let trailing else { return }
        let size = action.intrinsicContentSize, top = hairline ? 1.0 : 0
        let x = userInterfaceLayoutDirection == .rightToLeft ? trailing : Double(bounds.width) - trailing - Double(size.width)
        action.frame = action.frame(forAlignmentRect: NSRect(x: x, y: top + (Double(bounds.height) - top - Double(size.height)) / 2, width: Double(size.width), height: Double(size.height)))
    }

    /// Its words as drawn: whole, or in a sidebar cut as made to end 8 pt before its action, or
    /// before its rows' end with none.
    package var fitted: NSAttributedString {
        guard let trailing else { return title }
        let width = Double(bounds.width), rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let end = held.map { rightToLeft ? width - Double($0.frame.maxX) : Double($0.frame.minX) }.reduce(width - trailing, min)
        return title.cut(to: end - Self.countGap - words, cut)
    }

    /// The band its words take, as wide as they are drawn.
    package var titleFrame: NSRect {
        band(from: words, width: Double(fitted.size().width))
    }

    /// The band its count takes, 8 pt after its words.
    package var countFrame: NSRect {
        band(from: words + Double(title.size().width) + Self.countGap, width: Double(count.size().width))
    }

    /// Its whole height, `width` wide, starting `start` from its leading edge: mirrored right to left.
    private func band(from start: Double, width: Double) -> NSRect {
        let x = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - start - width : start
        return NSRect(x: x, y: 0, width: width, height: Double(bounds.height))
    }

    override package func draw(_: NSRect) {
        let points = TextStyle.eyebrow.size, top = hairline ? 1.0 : 0
        let baseline = TextLine.baseline(top: top + (Double(bounds.height) - top - points) / 2, points: points, lineHeight: points)
        Draw.line(fitted, x: Double(titleFrame.minX), baseline: baseline)
        Draw.line(count, x: Double(countFrame.minX), baseline: baseline)
        if let icon {
            let iconTop = top + (Double(bounds.height) - top - Self.iconSide) / 2
            Draw.icon(icon, in: NSRect(x: Double(band(from: leading, width: Self.iconSide).minX), y: iconTop, width: Self.iconSide, height: Self.iconSide), ink: ink)
        }
    }
}

extension HeadCell: MarkedRow {
    package func mark(chosen _: Bool, strong _: Bool, offers: Bool) {
        self.offers = offers
        showAction()
    }
}

/// An item's cell: what the item shows, from the row's leading inset to its actions (or to the
/// trailing inset when it has none), and its actions at the trailing edge: the first on-row action
/// secondary, or primary with ⏎ while the row is chosen; the rest secondary, or an icon of their own
/// (+); ⋯ for the menu when some action lives only there. Hidden actions are hidden, not only clear, so they take no click and Tab
/// passes them. Everything is placed by arithmetic, no constraint: a row scrolled into or out of a
/// long list costs the window's layout engine nothing. A cell is reused for the next row that enters
/// view, made over whole by ``configure(_:actionsColumn:returnKey:look:inPlace:)``, or in place when
/// its item changes where it stands.
@MainActor
final class RowCell: NSView {
    private(set) var content = NSView()
    /// The item it shows: an item's content belongs to its one row.
    private var item: SailList.Item?
    var itemID: String? {
        item?.id
    }
    let actions = RowActions()
    private let rowStyle: RowStyle
    private let mono: LabelFont
    /// Its first action shows ⏎ while chosen with the list's keys.
    private var returnKey = true
    private var first: SailButton?
    /// Its on-row actions' buttons, in order, and its ⋯ once made.
    private var buttons: [SailButton] = []
    private var more: SailButton?
    /// What its buttons show: a row made over in place showing the same keeps them.
    private var face: Face?
    private var runs: [Run] = []
    private var shown = false
    /// A tree row's menu-only actions, its ⋯ made the first time its actions show: a row scrolled
    /// into a long tree makes no button and no menu (the drive's scroll and burst budgets).
    private var moreOwed: (actions: [SailList.Action], look: Look)?
    /// What it keeps clear at its trailing end for every row's actions, nil none; 0 for a full row.
    private var column: Double?
    /// The gap between the content and the actions: 8 pt with buttons or a note, else none.
    private var gap = 0.0
    /// The note in full on hover while it is cut short (a tracking area does not keep its owner).
    private(set) var noteTip: Tooltip?

    init(rowStyle: RowStyle, mono: LabelFont) {
        self.rowStyle = rowStyle
        self.mono = mono
        super.init(frame: .zero)
        addSubview(content)
        // A layer of their own under the row's one: their 120 ms fade is the layer's opacity, not
        // the whole row drawn again every frame of it.
        actions.wantsLayer = true
        addSubview(actions)
    }

    convenience init(_ item: SailList.Item, rowStyle: RowStyle, actionsColumn: Double?, returnKey: Bool = true, look: Look, mono: LabelFont) {
        self.init(rowStyle: rowStyle, mono: mono)
        configure(item, actionsColumn: actionsColumn, returnKey: returnKey, look: look)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// What a row's buttons show: each on-row action's words, icon and busy word, whether the first
    /// keeps room for ⏎, and whether it has a ⋯. The look is the whole list's: a list drawn in
    /// another is filled afresh.
    private struct Face: Equatable {
        struct Button: Equatable {
            let title: String
            let icon: LineIcon?
            let busy: String?
        }

        let buttons: [Button]
        let returnKey: Bool
        let more: Bool
    }

    /// Made over whole for `item`: its content, its actions, note and tooltip, the actions put away.
    /// `inPlace`, its item changed where it stands (``SailList/apply(_:changed:)``): its actions stay
    /// as shown, and its buttons stay while they show the same, each told its new action and ⋯ its
    /// new menu, and a content that holds its own controls (``RenewedRow``) is made over from the
    /// new one, so a press under way on one is not taken from under the pointer and ends as its
    /// click. A content it already holds (the open create row, its field holding the keys) is left
    /// where it is, never added again.
    func configure(_ item: SailList.Item, actionsColumn: Double?, returnKey: Bool, look: Look, inPlace: Bool = false) {
        self.returnKey = returnKey
        let given = item.content
        let sharer = (given.superview as? RowCell).flatMap { $0 !== self && $0.itemID != item.id ? $0 : nil }
        if let sharer {
            SailList.misused("\(item.id)'s content is shown by \(sharer.itemID ?? "another") row too; build each item's content inside its closure")
        }
        self.item = item
        let kept = inPlace && sharer == nil && (content as? RenewedRow)?.renew(as: given) == true
        if !kept {
            if content !== given, content.superview === self { content.removeFromSuperview() }
            content = given
            if given.superview !== self { addSubview(content, positioned: .below, relativeTo: actions) }
            sharer?.contentTaken()
        }
        runs = item.full ? [] : item.actions.map { Run($0) }
        let onRow = runs.filter { $0.action.onRow }
        let face = Face(
            buttons: onRow.map { Face.Button(title: $0.action.title, icon: $0.action.icon, busy: $0.action.busy) }, returnKey: returnKey,
            more: rowStyle != .sidebar && runs.contains { !$0.action.onRow }
        )
        if inPlace, face == self.face {
            zip(buttons, onRow).forEach { button, run in
                button.target = run
                button.look = look
            }
            more?.look = look
            more?.menu = RowMenu(item.actions, look: look)
            if more == nil, face.more { moreOwed = (item.actions, look) }
        } else {
            self.face = face
            makeButtons(onRow, look: look)
            more = nil
            moreOwed = nil
            if face.more {
                if rowStyle == .tree { moreOwed = (item.actions, look) } else { more = Self.more(item.actions, rowStyle: rowStyle, look: look) }
            }
        }
        let note = item.note.map { words -> NSTextField in
            let label = NSTextField(labelWithAttributedString: Draw.text(words, .interface(.small), look.textTertiary).cut(.byTruncatingTail))
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            return label
        }
        noteTip?.hide(warming: false)
        noteTip = nil
        if let note, let words = item.note {
            note.tipWhenCut(words)
            noteTip = note.tooltip
        }
        actions.set(([note, item.accessory].compactMap { $0 } as [NSView]) + buttons + [more].compactMap { $0 }, note: note)
        gap = buttons.isEmpty && more == nil && note == nil ? 0 : 8
        column = item.full ? 0 : actionsColumn
        needsLayout = true
        guard !inPlace else { return }
        // Put away at once: a row made over for another enters view with its actions away, never
        // fading out the new row's actions as it scrolls in.
        shown = false
        actions.alphaValue = 0
        actions.isHidden = true
        show(false, chosen: false, keys: false)
    }

    /// Drawn in `look` where it stands as `item`, the item it shows made in that look, when its
    /// content takes a look (``LookedRow``): the content, its buttons and ⋯ given it, nothing made
    /// again. False, untouched, when its content takes none, or it says a note, which is made in a
    /// look.
    func recolour(as item: SailList.Item, look: Look) -> Bool {
        guard let content = content as? LookedRow, item.id == itemID, item.note == nil else { return false }
        self.item = item
        content.look = look
        (buttons + [more].compactMap { $0 }).forEach { $0.look = look }
        more?.menu = RowMenu(item.actions, look: look)
        if moreOwed != nil { moreOwed = (item.actions, look) }
        return true
    }

    /// A button for each of `onRow`: the first secondary with ⏎ room while the row shows Return,
    /// the rest secondary or their icon alone (+), in flight while busy.
    private func makeButtons(_ onRow: [Run], look: Look) {
        buttons = []
        first = nil
        if let primary = onRow.first {
            let first = SailButton(primary.action.title, kind: .secondary, size: .small, look: look, target: primary, action: #selector(Run.go(_:)))
            if returnKey { first.shortcut("\r", mono: mono) }
            first.keyEquivalent = ""
            self.first = first
            buttons.append(first)
        }
        for other in onRow.dropFirst() {
            let button = other.action.icon.map { SailButton(icon: $0, label: other.action.title, size: .small, look: look, target: other, action: #selector(Run.go(_:))) }
                ?? SailButton(other.action.title, kind: .secondary, size: .small, look: look, target: other, action: #selector(Run.go(_:)))
            if let busy = other.action.busy { button.fly(busy) }
            buttons.append(button)
        }
    }

    /// Its content was taken by a row handed the same view: made again from its own item's closure,
    /// or, when that closure hands back the view taken, an empty view: the row is blank until the
    /// next fill.
    private func contentTaken() {
        guard let item else { return }
        let again = item.content
        content = again.superview == nil ? again : NSView()
        addSubview(content, positioned: .below, relativeTo: actions)
        needsLayout = true
    }

    /// A content's own height: its intrinsic one, else what its own constraints give it (a sidebar
    /// row's 20 pt), else the row's.
    private static func height(of content: NSView, in room: Double) -> Double {
        let intrinsic = Double(content.intrinsicContentSize.height)
        if intrinsic != Double(NSView.noIntrinsicMetric) { return intrinsic }
        let fitting = Double(content.fittingSize.height)
        return fitting > 0 ? min(fitting, room) : room
    }

    /// The content from the row's leading inset, its own height centred on the row under any
    /// hairline; the actions at the trailing inset, as wide as they fit (under a column, at most the
    /// column, the note giving way first); the content up to the actions less the gap, or up to the
    /// column. Mirrored right to left.
    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), top = rowStyle.hairline ? 1.0 : 0, room = Double(bounds.height) - top
        let leading = rowStyle.margin + rowStyle.leading, trailing = rowStyle.margin + rowStyle.trailing
        let actionsWidth = column.map { min(actions.fittingWidth, $0) } ?? actions.fittingWidth
        let contentEnd = column.map { width - trailing - $0 } ?? width - trailing - actionsWidth - gap
        let contentHeight = Self.height(of: content, in: room), actionsHeight = actions.fittingHeight
        func place(_ view: NSView, from start: Double, width: Double, height: Double) {
            let x = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - start - width : start
            let below = (room - height) / 2
            let frame = backingAlignedRect(NSRect(x: x, y: isFlipped ? top + below : below, width: max(width, 0), height: height), options: .alignAllEdgesNearest)
            if view.frame != frame { view.frame = frame }
        }
        place(content, from: leading, width: contentEnd - leading, height: contentHeight)
        place(actions, from: width - trailing - actionsWidth, width: actionsWidth, height: actionsHeight)
    }

    /// The actions shown (over 120 ms, at once while motion is reduced) or gone; the primary loud
    /// while the row is chosen and the one primary is not elsewhere (`quiet`), and Return its key
    /// only while the list is its window's first responder (`keys`), named (⏎) only while that
    /// window is key too; laid out again whenever its Open's width changes, as the key's room comes
    /// or goes, or its label turns bold with the primary.
    func show(_ shown: Bool, chosen: Bool, keys: Bool, quiet: Bool = false) {
        if let first {
            let kind: ButtonKind = chosen && !quiet ? .primary : .secondary, key = chosen && keys && returnKey ? "\r" : ""
            if first.kind != kind || first.keyEquivalent != key {
                let width = first.intrinsicContentSize.width
                first.kind = kind
                first.keyEquivalent = key
                if first.intrinsicContentSize.width != width {
                    actions.needsLayout = true
                    needsLayout = true
                }
            }
        }
        if shown, let owed = moreOwed {
            moreOwed = nil
            let more = Self.more(owed.actions, rowStyle: rowStyle, look: owed.look)
            self.more = more
            actions.append(more)
            gap = 8
            needsLayout = true
        }
        guard shown != self.shown else { return }
        self.shown = shown
        if shown, actions.isHidden { actions.isHidden = false }
        let alpha: CGFloat = shown ? 1 : 0
        guard !Motion.shared.reduced, window != nil else {
            actions.alphaValue = alpha
            if !shown { actions.isHidden = true }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Look.Timing.fade
            self.actions.animator().alphaValue = alpha
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.shown else { return }
                self.actions.isHidden = true
            }
        }
    }
}

extension RowCell {
    /// ⋯, opening the menu of `actions` under it.
    static func more(_ actions: [SailList.Action], rowStyle: RowStyle, look: Look) -> SailButton {
        let more = SailButton(icon: .more, label: "More", size: rowStyle == .tree ? .row : .small, look: look, target: MenuOpener.shared, action: #selector(MenuOpener.open(_:)))
        more.menu = RowMenu(actions, look: look)
        return more
    }
}

/// A row's actions, as a trailing stack lays them out but by arithmetic: each view at its own
/// alignment width and height, 6 pt apart (10 after a note), centred, packed to the trailing end; a
/// note gives up width first when the actions are given less than they fit. Mirrored right to left.
@MainActor
final class RowActions: NSView {
    static let spacing = 6.0, afterNote = 10.0

    private(set) var views: [NSView] = []
    private var note: NSView?

    override var isFlipped: Bool {
        true
    }

    /// Its views as `views`: one it already holds stays where it is, never out of the window, so a
    /// press on it goes on; a view of its last that another row now shows (an item's accessory shown
    /// again through another cell) is left there.
    func set(_ views: [NSView], note: NSView?) {
        self.views.filter { old in old.superview === self && !views.contains { $0 === old } }.forEach { $0.removeFromSuperview() }
        self.views = views
        self.note = note
        views.filter { $0.superview !== self }.forEach { addSubview($0) }
        needsLayout = true
    }

    /// `view` added at the trailing end.
    func append(_ view: NSView) {
        views.append(view)
        addSubview(view)
        needsLayout = true
    }

    private func size(of view: NSView) -> NSSize {
        let intrinsic = view.intrinsicContentSize
        return NSSize(width: max(intrinsic.width, 0), height: max(intrinsic.height, 0))
    }

    private func spacing(after view: NSView) -> Double {
        view === note ? Self.afterNote : Self.spacing
    }

    var fittingWidth: Double {
        views.enumerated().reduce(0) { total, pair in
            total + Double(size(of: pair.element).width) + (pair.offset < views.count - 1 ? spacing(after: pair.element) : 0)
        }
    }

    var fittingHeight: Double {
        views.map { Double(size(of: $0).height) }.max() ?? 0
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let shortfall = max(fittingWidth - Double(bounds.width), 0), height = Double(bounds.height)
        var end = Double(bounds.width)
        for (index, view) in views.enumerated().reversed() {
            var size = size(of: view)
            if view === note { size.width = max(Double(size.width) - shortfall, 0) }
            let alignment = NSRect(x: end - Double(size.width), y: (height - Double(size.height)) / 2, width: Double(size.width), height: Double(size.height))
            var frame = view.frame(forAlignmentRect: alignment)
            if userInterfaceLayoutDirection == .rightToLeft { frame.origin.x = bounds.width - frame.maxX }
            frame = backingAlignedRect(frame, options: .alignAllEdgesNearest)
            if view.frame != frame { view.frame = frame }
            end = Double(alignment.minX) - (index > 0 ? spacing(after: views[index - 1]) : 0)
        }
    }
}

/// A row's menu, its actions in order with a separator before each group: a destructive one
/// (Delete, Remove) in the look's error ink, in the highlight's own text colour while it is
/// highlighted, where red on the selection reads badly, and in the disabled ink while it cannot
/// be done, as AppKit greys no title that carries its own colour. The menu is AppKit's, so its
/// highlight is the accent the bundle declares, or the one a person chose in System Settings; its
/// words are always its action's, set whole each time, since clearing an attributed title clears
/// the title with it.
@MainActor
package final class RowMenu: NSMenu, NSMenuDelegate {
    private let ink: NSColor

    package init(_ actions: [SailList.Action], look: Look) {
        ink = NSColor(Tint(look.error))
        super.init(title: "")
        delegate = self
        for action in actions {
            if action.startsGroup, !items.isEmpty { addItem(.separator()) }
            let run = Run(action)
            let entry = NSMenuItem(action.title, key: action.key, modifiers: action.modifiers, action: #selector(Run.go(_:)), target: run)
            entry.representedObject = run
            addItem(entry)
        }
        paint(highlighted: nil)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("a row's menu is made from its actions")
    }

    private func paint(highlighted: NSMenuItem?) {
        for item in items {
            guard let action = (item.representedObject as? Run)?.action, action.destructive else { continue }
            let colour = !action.enabled() ? NSColor.disabledControlTextColor : item === highlighted ? NSColor.selectedMenuItemTextColor : ink
            item.attributedTitle = NSAttributedString(string: action.title, attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: colour])
        }
    }

    package func menu(_: NSMenu, willHighlight item: NSMenuItem?) {
        paint(highlighted: item)
    }

    /// Opened again, as a row's ⋯ opens the one menu it keeps, it starts at rest: it may have
    /// closed with an item highlighted and no word that the highlight went.
    package func menuWillOpen(_: NSMenu) {
        paint(highlighted: nil)
    }
}

/// An action as a target: buttons and menu items send `go(_:)`, and a menu item is on only while
/// its action can be done.
@MainActor
package final class Run: NSObject, NSMenuItemValidation {
    package let action: SailList.Action

    package init(_ action: SailList.Action) {
        self.action = action
    }

    package func validateMenuItem(_: NSMenuItem) -> Bool {
        action.enabled()
    }

    @objc package func go(_: Any?) {
        if action.enabled() { action.run() }
    }
}

extension NSResponder {
    /// Escape, not taken here, goes on to the next responder that answers it, or the window beeps.
    /// AppKit's own views declare `cancelOperation(_:)` but do not answer it, so calling `super`
    /// for it throws.
    package func passCancelUp() {
        nextResponder?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
}

/// A menu item as the app builds one: `title`, `key` with `modifiers`.
package extension NSMenuItem {
    convenience init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command, action: Selector, target: AnyObject) {
        self.init(title: title, action: action, keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        self.target = target
    }
}

/// Opens a menu 2 pt under a button's box: the menu the button carries from the box's leading
/// corner, as a pop-up does, or a menu given from its trailing corner; either laid out in the
/// button's direction, so right to left the corners are mirrored.
@MainActor
package final class MenuOpener: NSObject {
    package static let shared = MenuOpener()

    /// AppKit hangs a popped-up menu by its first item, not its edge, so the menu's own top padding
    /// (5 pt, as the mockup's native menu has it) stands above the location given. AppKit says this
    /// padding nowhere a program can read it; the drive's real click on ⋯ checks the menu's edge on
    /// screen, so a macOS that changes it fails there.
    static let menuPadding = 5.0

    @objc package func open(_ sender: NSButton) {
        sender.menu?.userInterfaceLayoutDirection = sender.userInterfaceLayoutDirection
        sender.menu?.popUp(positioning: nil, at: Self.corner(under: sender), in: sender)
    }

    /// Where the menu's first item goes: under the box's leading corner, so that the menu's edge is
    /// 2 pt under the box.
    package static func corner(under button: NSView) -> NSPoint {
        let box = button.bounds, insets = button.alignmentRectInsets, below = 2 + menuPadding
        let bottom = button.isFlipped ? Double(box.maxY) - Double(insets.bottom) + below : Double(box.minY) + Double(insets.bottom) - below
        let leading = button.userInterfaceLayoutDirection == .rightToLeft ? Double(box.maxX) - Double(insets.right) : Double(box.minX) + Double(insets.left)
        return NSPoint(x: leading, y: bottom)
    }

    /// Hangs `menu` from `button`'s trailing corner, for a button at a window's trailing edge: a
    /// menu hung from its leading corner there runs past a screen the window fills, and macOS
    /// moves it.
    package static func open(_ menu: NSMenu, fromTrailingCornerOf button: NSView) {
        menu.userInterfaceLayoutDirection = button.userInterfaceLayoutDirection
        menu.popUp(positioning: nil, at: trailingCorner(under: button, menuWidth: Double(menu.size.width)), in: button)
    }

    /// Where a menu `menuWidth` wide goes so that its trailing edge is the box's and its edge 2 pt
    /// under it: AppKit places a menu by its leading corner, its right one right to left.
    package static func trailingCorner(under button: NSView, menuWidth: Double) -> NSPoint {
        let box = button.bounds, insets = button.alignmentRectInsets
        let x = button.userInterfaceLayoutDirection == .rightToLeft ? Double(box.minX) + Double(insets.left) + menuWidth : Double(box.maxX) - Double(insets.right) - menuWidth
        return NSPoint(x: x, y: corner(under: button).y)
    }
}

/// A 2 pt accent line along a row's foot growing to 94 % of it over 3 s, again and again, eased as
/// the design's `prog` is (cubic-bezier .2 .6 .3 1): a create under way, the server's median long.
/// Held at 94 % while motion is reduced. Work whose share done is known (``fraction``) stands at
/// that share instead, still.
@MainActor
final class ProgressLine: NSView, Marked {
    static let height = 2.0, reach = 0.94

    let bar = CALayer()
    /// The working ink, as every wait (``SpinnerInk/working(_:)``).
    var ink: Tint {
        SpinnerInk.working(look).arc
    }

    /// A new look gives the bar its ink where it stands.
    var look: Look {
        didSet { paint() }
    }

    package var drawnMarks: [Mark] {
        look.marks(line: ink)
    }
    private var laidWidth = 0.0
    var fraction: Double? {
        didSet {
            guard fraction != oldValue else { return }
            place()
            run()
        }
    }

    init(look: Look) {
        self.look = look
        super.init(frame: .zero)
        wantsLayer = true
        paint()
        bar.anchorPoint = CGPoint(x: 0, y: 0.5)
        layer?.addSublayer(bar)
        setAccessibilityElement(false)
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged), name: Motion.changed, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        guard Double(bounds.width) != laidWidth else { return }
        laidWidth = Double(bounds.width)
        place()
        run()
    }

    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.backgroundColor = NSColor(ink).cgColor
        CATransaction.commit()
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.bounds = CGRect(x: 0, y: 0, width: Double(bounds.width) * (fraction.map { min(max($0, 0), 1) } ?? Self.reach), height: Self.height)
        bar.position = CGPoint(x: 0, y: Double(bounds.height) / 2)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        run()
    }

    @objc private func motionChanged() {
        run()
    }

    /// The growth from nothing, while in a window and motion is not reduced.
    private func run() {
        bar.removeAnimation(forKey: "grow")
        guard fraction == nil, window != nil, !Motion.shared.reduced, bounds.width > 0 else { return }
        let grow = CABasicAnimation(keyPath: "bounds.size.width")
        grow.fromValue = 0
        grow.toValue = Double(bounds.width) * Self.reach
        grow.duration = Look.Timing.progress
        grow.repeatCount = .infinity
        grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.6, 0.3, 1)
        bar.add(grow, forKey: "grow")
    }
}

extension SailRowView: Marked {
    package var drawnMarks: [Mark] {
        let fill = item?.inert == false ? paint.fill(look) : nil
        return look.marks(fill: fill, area: Double(bounds.width * bounds.height))
    }
}

/// A row's content that marks it chosen on its row's tile: its name at full weight while `strong`
/// (chosen or under the pointer), its own chosen mark, and its hover action while it `offers` one:
/// under the pointer alone, never for being chosen.
@MainActor package protocol MarkedRow: AnyObject {
    func mark(chosen: Bool, strong: Bool, offers: Bool)
}

/// A row's content that takes a new look where it stands, so a change of look makes no row again
/// (``SailList/recolour(_:look:)``).
@MainActor package protocol LookedRow: AnyObject {
    var look: Look { get set }
}

/// A row's content holding a control of its own that a press can be under way on (the side panel's
/// +): when its item changes where it stands (``SailList/apply(_:changed:)``), it is made over from
/// the content the new item builds instead of giving way to it, so that control stays in the window
/// and the press ends as the new item's click, as a row's own buttons do.
@MainActor package protocol RenewedRow: AnyObject {
    /// Made over as `new` draws, its controls kept and pointed at `new`'s actions; false, untouched,
    /// when `new` is drawn with other controls: `new` then takes its place.
    func renew(as new: NSView) -> Bool
}
