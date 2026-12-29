import AppKit
import SailLook

/// The one way to choose a value from a list: menu rows under their eyebrows in the floating box,
/// hung on its ``side`` of what opened it where all of it shows there, else on the other where all of it shows
/// there, else on the roomier, its leading edge on the opener's, never past its window's edges and
/// never taller than the room there or than its first ten rows (``PickerList/restingHeight``):
/// past that it scrolls, the row in force in sight as it opens. A button that opened it is
/// shown pressed while it is open. ↑ ↓ and Tab move, Return or Space chooses, Escape closes, and
/// the keys go back where they were; a list a field opens as it is typed in leaves the keys with
/// the field, which hands it the keys that are the list's. It closes on a choice, a click outside
/// it, or its window giving up the keys; opening it over another opener closes the one it showed.
@MainActor
package final class Picker: NSObject {
    package struct Item: Equatable {
        package var row: MenuRow.Content
        /// The eyebrow over it and the rows after it that share it.
        package var head: String?
        /// A divider over it, and over its eyebrow: it starts a group apart.
        package var divided: Bool

        package init(_ row: MenuRow.Content, head: String? = nil, divided: Bool = false) {
            self.row = row
            self.head = head
            self.divided = divided
        }
    }

    package enum Side {
        case over, under
    }

    /// Its least and most widths, how far over its opener it hangs, and the room it keeps from its
    /// window's edges.
    package static let least = 240.0, most = 360.0, gap = Look.Space.xs, margin = Look.Space.s
    /// The least height it opens at: one row inside its padding.
    package static let leastHeight = MenuRow.height + 2 * Popover.padding

    /// The side of its opener it hangs on where all of it shows there.
    package var side = Side.over
    /// Its width where it is not its rows': a menu of one width whatever it says.
    package var width: Double?

    package var look: Look {
        didSet {
            list.look = look
            popover.look = look
        }
    }

    package let list: PickerList
    package let popover: Popover
    package let keys = PickerKeys()
    /// What opened it, while it is open.
    package private(set) weak var anchor: NSView?
    /// Its trailing edge is on its anchor's, not its leading one: the list of a control at the
    /// trailing end of its row then stays over that row.
    private var trailing = false
    private var onChoose: @MainActor (Int) -> Void = { _ in }
    /// Told when it closes: by a choice, Escape, a click outside it or its window giving up the
    /// keys; not when another opener takes it.
    package var onClose: @MainActor () -> Void = {}

    package init(look: Look, mono: LabelFont) {
        self.look = look
        list = PickerList(look: look, mono: mono)
        popover = Popover(list, keys: keys, look: look)
        super.init()
        popover.onDismiss = { [weak self] in self?.close() }
        keys.owner = self
        list.onChoose = { [weak self] index in self?.choose(index) }
        list.onResized = { [weak self] in self?.place() }
        list.onHighlight = { [weak self] element in
            guard let self, isOpen, let element else { return }
            NSAccessibility.post(element: element, notification: .focusedUIElementChanged)
        }
    }

    package var isOpen: Bool {
        popover.isOpen
    }

    /// Lists `items` over `anchor`, telling `onChoose` which was chosen; no items, it closes.
    /// `withKeys`, the keys opened it: the value in force is highlighted, else the first row. Not
    /// `takingKeys`, the keys stay where they are. Open over `anchor` already, it lists `items` in
    /// place. `trailing`, its trailing edge is on the anchor's.
    package func open(_ items: [Item], from anchor: NSView, withKeys: Bool, takingKeys: Bool = true, trailing: Bool = false, onChoose: @escaping @MainActor (Int) -> Void) {
        guard let window = anchor.window.map({ $0.parent ?? $0 }), !items.isEmpty else { return close() }
        if isOpen, self.anchor !== anchor { shut() }
        self.trailing = trailing
        list.userInterfaceLayoutDirection = anchor.userInterfaceLayoutDirection
        let listed = !isOpen || items != list.items
        if listed { list.show(items, highlightingOne: withKeys) }
        guard let box = box(by: anchor, in: window) else { return close() }
        self.anchor = anchor
        self.onChoose = onChoose
        defer { if listed { list.reveal() } }
        guard !isOpen else { return popover.place(box) }
        (anchor as? SailButton)?.held = true
        popover.open(over: window, anchor: anchor, at: box, withKeys: withKeys, takingKeys: takingKeys)
        popover.appear(from: corner(of: box, by: anchor))
        keys.setAccessibilityElement(takingKeys)
        if takingKeys { NSAccessibility.post(element: keys, notification: NSAccessibility.Notification(rawValue: "AXMenuOpened")) }
    }

    /// Says `items` while open, what was highlighted still highlighted where it is still there; a
    /// row being pressed is never taken from under its press: they are said when it is let go.
    package func relist(_ items: [Item]) {
        guard isOpen else { return }
        list.relist(items)
        place()
    }

    /// By its opener again, where that now stands; closed where no row would show.
    package func place() {
        guard isOpen, let anchor, let window = anchor.window.map({ $0.parent ?? $0 }) else { return close() }
        guard let box = box(by: anchor, in: window) else { return close() }
        popover.place(box)
    }

    package func close() {
        guard isOpen else { return }
        shut()
        onClose()
    }

    private func shut() {
        list.letGo()
        popover.close(fading: true)
        if keys.isAccessibilityElement() {
            NSAccessibility.post(element: keys, notification: NSAccessibility.Notification(rawValue: "AXMenuClosed"))
            keys.setAccessibilityElement(false)
        }
        (anchor as? SailButton)?.held = false
        anchor = nil
    }

    package func move(_ by: Int) {
        list.move(by)
    }

    /// The row at `index` highlighted and in sight, as the keys of a field it lists for leave them; nil, none.
    package func highlight(_ index: Int?) {
        list.highlight(index)
        list.reveal()
    }

    /// Chooses the highlighted row; none highlighted, nothing.
    package func chooseHighlighted() {
        if let highlighted = list.highlighted { choose(highlighted) }
    }

    /// A press let go after it closed chooses nothing.
    private func choose(_ index: Int) {
        guard isOpen else { return }
        let chosen = onChoose
        close()
        chosen(index)
    }

    /// Where a list `needed` tall hangs, and how tall: on the `preferred` side where all of it
    /// shows in the room there, else on the other where all of it shows there, else on the roomier
    /// (the preferred when they are level), as tall as the room; nil where that shows no row.
    package static func hang(_ needed: Double, preferring preferred: Side, over: Double, under: Double) -> (side: Side, height: Double)? {
        let sides = preferred == .over ? [(Side.over, over), (.under, under)] : [(.under, under), (.over, over)]
        let (side, room) = sides.first { $0.1 >= needed } ?? (sides[0].1 >= sides[1].1 ? sides[0] : sides[1])
        return room >= leastHeight ? (side, min(needed, room)) : nil
    }

    /// The box's size where the room shows all of `list`: its rows' width inside its padding,
    /// between ``least`` and ``most``, or `width` where it is given one; and its resting height.
    package static func size(of list: PickerList, width: Double? = nil) -> NSSize {
        NSSize(width: width ?? min(max(list.fittingWidth + 2 * Popover.padding, least), most), height: list.restingHeight + 2 * Popover.padding)
    }

    /// The box on screen: `gap` from `anchor` on the side ``hang(_:preferring:over:under:)`` says,
    /// its leading edge on the anchor's (its trailing one, ``trailing``), inside the content of
    /// `window` by `margin`; nil where
    /// neither side shows a row.
    private func box(by anchor: NSView, in window: NSWindow) -> NSRect? {
        guard let own = anchor.window else { return nil }
        let opener = own.convertToScreen(anchor.convert(anchor.alignmentRect(forFrame: anchor.bounds), to: nil))
        let within = window.convertToScreen(window.contentLayoutRect).insetBy(dx: Self.margin, dy: Self.margin)
        let over = Double(within.maxY - opener.maxY) - Self.gap, under = Double(opener.minY - within.minY) - Self.gap
        let fitting = Self.size(of: list, width: width)
        guard let (hung, height) = Self.hang(Double(fitting.height), preferring: side, over: over, under: under) else { return nil }
        let width = min(Double(fitting.width), Double(within.width))
        let fromTheRight = (anchor.userInterfaceLayoutDirection == .rightToLeft) != trailing
        let leading = fromTheRight ? Double(opener.maxX) - width : Double(opener.minX)
        let y = hung == .over ? Double(opener.maxY) + Self.gap : Double(opener.minY) - Self.gap - height
        return NSRect(x: min(max(leading, Double(within.minX)), Double(within.maxX) - width), y: y, width: width, height: height)
    }

    /// The corner of `box` (on screen) nearest `anchor`, which it grows from as it opens: its top hung under the anchor, its
    /// bottom over it, at the edge it shares with the anchor.
    private func corner(of box: NSRect, by anchor: NSView) -> MenuPlacement.Corner {
        let opener = anchor.window.map { $0.convertToScreen(anchor.convert(anchor.alignmentRect(forFrame: anchor.bounds), to: nil)) } ?? box
        let fromTheRight = (anchor.userInterfaceLayoutDirection == .rightToLeft) != trailing, under = box.midY < opener.midY
        return under ? (fromTheRight ? .topRight : .topLeft) : (fromTheRight ? .bottomRight : .bottomLeft)
    }

    /// A key while it holds the keys: Tab never takes them out of it, ← → step the control they
    /// are on, and any other key is swallowed, as a menu swallows it.
    package func key(_ event: NSEvent) {
        let forward = list.userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        switch event.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 48: move(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 123: list.step(-forward)
        case 124: list.step(forward)
        case 36, 76, 49: chooseHighlighted()
        case 53: close()
        default: break
        }
    }
}

/// A control among a list's rows that the keys stop at, as the user menu's Appearance: lit while
/// they are on it, stepped by ← →.
@MainActor
package protocol PickerStop: NSView {
    var highlighted: Bool { get set }
    func step(_ by: Int)
}

extension Segments: PickerStop {}

/// Holds the window's keys while a picker that takes them is open; VoiceOver reads it as the menu,
/// its children the rows and the control, its focus the one highlighted, only while it is open.
@MainActor
package final class PickerKeys: NSView {
    weak var owner: Picker?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        setAccessibilityRole(.menu)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    package override func accessibilityChildren() -> [Any]? {
        guard let owner, owner.isOpen else { return nil }
        return owner.list.rows as [Any] + [owner.list.control?.view].compactMap { $0 }
    }

    package override var accessibilityFocusedUIElement: Any? {
        owner?.list.highlightedElement ?? self
    }

    package override var acceptsFirstResponder: Bool {
        true
    }

    package override func keyDown(with event: NSEvent) {
        owner?.key(event)
    }

    package override func cancelOperation(_: Any?) {
        owner?.close()
    }
}

/// What a picker's box holds: its rows under their eyebrows, a divider over a group apart, a view
/// of its owner's over them all and a control among them where its owner has one; scrolling where
/// it is given less than their height. One row or the control is highlighted, by the keys or by
/// the pointer as it moves: a pointer at rest where the list comes up takes no row from the keys.
@MainActor
package final class PickerList: NSView {
    /// An eyebrow's height, a divider's with the room around its hairline, the room under an
    /// eyebrow's words, and a control's room under it. At each side a control keeps the rows'
    /// own inset (``MenuRow/leading``), so it ends where a row's key does.
    package static let head = MenuMeasure.head, divider = MenuMeasure.divider, foot = Look.Space.xs, inset = Look.Space.s

    /// A control among the rows, under a divider and its eyebrow, over the row at `before`.
    package struct Control {
        package let view: any PickerStop
        package let head: String
        package let before: Int

        package init(_ view: any PickerStop, head: String, before: Int) {
            self.view = view
            self.head = head
            self.before = before
        }
    }

    package var look: Look {
        didSet { paint() }
    }

    package private(set) var items: [Picker.Item] = []
    package private(set) var rows: [MenuRow] = []
    /// The row highlighted, or `rows.count` for the control.
    package private(set) var highlighted: Int?
    /// The height that shows every row.
    package private(set) var contentHeight = 0.0
    /// The most height it is given, whatever the room: down to the foot of its tenth row, with
    /// the eyebrows and dividers over them, so at rest it ends on a row's edge and never runs the
    /// height of its window; all of it where it has no more rows.
    package var restingHeight: Double {
        guard rows.count > MenuMeasure.mostRows else { return contentHeight }
        let last = rows[MenuMeasure.mostRows - 1]
        return Double(last.frame.minY) + last.height
    }
    package let scroll: QuietScrollView
    /// Over the rows, as tall as it fits: who a menu is for. Read as the rows are listed.
    package var top: NSView?
    /// Read as the rows are listed.
    package var control: Control?
    package var onChoose: @MainActor (Int) -> Void = { _ in }
    /// A list that stays on its page and no keys lead: its highlight is the pointer's alone, gone
    /// as the pointer leaves it, and its rows are ``MenuRow/standing``.
    package var pointerOnly = false
    /// Told when rows held back under a press were listed: its height may have changed.
    var onResized: @MainActor () -> Void = {}
    /// Told the element highlighted, for VoiceOver to follow.
    var onHighlight: @MainActor (NSView?) -> Void = { _ in }
    /// The rows to list once the one being pressed is let go.
    private var waiting: [Picker.Item]?
    private let document: PickerRows
    private let mono: LabelFont

    package init(look: Look, mono: LabelFont) {
        self.look = look
        self.mono = mono
        scroll = QuietScrollView(look: look)
        document = PickerRows(look: look, mono: mono)
        super.init(frame: .zero)
        scroll.documentView = document
        scroll.drawsBackground = false
        addSubview(scroll)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        paint()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    package override var isFlipped: Bool {
        true
    }

    /// What it says, top to bottom: each eyebrow as drawn, then its rows' titles.
    package var words: [String] {
        items.enumerated().flatMap { index, item in
            (item.head.flatMap { index == 0 || $0 != items[index - 1].head ? [$0.uppercased()] : nil } ?? []) + [item.row.title]
        }
    }

    /// Where each divider's hairline is, from its top.
    package var dividers: [Double] {
        document.dividers
    }

    /// The width that shows every row's words.
    var fittingWidth: Double {
        rows.map(\.fittingWidth).max() ?? 0
    }

    /// What the keys stop at, top to bottom: the rows, the control in its place.
    private var stops: [Int] {
        guard let control else { return Array(rows.indices) }
        return rows.indices.filter { $0 < control.before } + [rows.count] + rows.indices.filter { $0 >= control.before }
    }

    /// The element highlighted, for VoiceOver: a row, the control, or none.
    var highlightedElement: NSView? {
        guard let highlighted else { return nil }
        return rows.indices.contains(highlighted) ? rows[highlighted] : control?.view
    }

    /// Lists `items`; `highlightingOne`, the value in force is highlighted, else the first row.
    package func show(_ items: [Picker.Item], highlightingOne: Bool) {
        waiting = nil
        build(items)
        highlight(highlightingOne ? stops.first { rows.indices.contains($0) && items[$0].row.current == true } ?? stops.first : nil)
    }

    /// Lists `items` in place of those shown, what was highlighted still highlighted where it is
    /// still there; while a row is pressed, once it is let go.
    func relist(_ items: [Picker.Item]) {
        guard !rows.contains(where: \.pressed) else { return waiting = items }
        waiting = nil
        let title = highlighted.flatMap { rows.indices.contains($0) ? self.items[$0].row.title : nil }, onControl = highlighted == rows.count
        build(items)
        highlight(onControl && control != nil ? rows.count : title.flatMap { title in stops.first { rows.indices.contains($0) && items[$0].row.title == title } })
    }

    private func build(_ items: [Picker.Item]) {
        self.items = items
        document.subviews.forEach { $0.removeFromSuperview() }
        document.heads = []
        document.dividers = []
        var y = 0.0
        if let top {
            document.addSubview(top)
            y = Double(top.fittingSize.height)
        }
        rows = items.enumerated().map { index, item in
            if let control, control.before == index { y = stand(control, at: y) }
            if item.divided { y = divide(at: y) }
            if let head = item.head, index == 0 || head != items[index - 1].head { y = say(head, at: y) }
            let row = MenuRow(item.row, look: look, mono: mono)
            row.standing = pointerOnly
            row.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            row.frame.origin.y = y
            row.onChoose = { [weak self, weak row] in
                guard let self, rows.indices.contains(index), rows[index] === row else { return }
                onChoose(index)
            }
            row.onRelease = { [weak self] in
                guard let self, let waiting else { return }
                relist(waiting)
                onResized()
            }
            document.addSubview(row)
            y += row.height
            return row
        }
        if let control, control.before >= items.count { y = stand(control, at: y) }
        contentHeight = y
        document.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        document.needsDisplay = true
        needsLayout = true
    }

    /// A divider at `top`, where there is anything over it; where what is under it starts.
    private func divide(at top: Double) -> Double {
        guard top > 0 else { return top }
        document.dividers.append(top + (Self.divider - Look.hairline) / 2)
        return top + Self.divider
    }

    private func say(_ head: String, at top: Double) -> Double {
        document.heads.append((head, top))
        return top + Self.head
    }

    private func stand(_ control: Control, at top: Double) -> Double {
        let y = say(control.head, at: divide(at: top))
        control.view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        control.view.frame.origin.y = y
        document.addSubview(control.view)
        return y + Double(control.view.fittingSize.height) + Self.inset
    }

    fileprivate func highlight(_ index: Int?) {
        highlighted = index
        for (at, row) in rows.enumerated() {
            row.highlighted = at == index
            row.setAccessibilitySelected(at == index)
        }
        control?.view.highlighted = index == rows.count
        control?.view.setAccessibilitySelected(index == rows.count)
        onHighlight(highlightedElement)
    }

    /// The highlight moved by the keys, round from the last stop to the first, and into sight.
    func move(_ by: Int) {
        let stops = stops
        guard !stops.isEmpty else { return }
        let at = highlighted.flatMap { stops.firstIndex(of: $0) } ?? (by > 0 ? -1 : stops.count)
        let next = stops[(at + by + stops.count) % stops.count]
        highlight(next)
        reveal()
    }

    /// What is highlighted scrolled into sight, the first stop with all that is over it; nothing
    /// highlighted, the list's top.
    func reveal() {
        let shown = highlightedElement?.frame ?? .zero
        document.scrollToVisible(highlighted == nil || highlighted == stops.first ? NSRect(x: 0, y: 0, width: 1, height: max(1, Double(shown.maxY))) : shown)
    }

    /// The control stepped, while the keys are on it.
    func step(_ by: Int) {
        if highlighted == rows.count { control?.view.step(by) }
    }

    /// A press under way is dropped as the picker closes, with what was waiting on it.
    func letGo() {
        waiting = nil
        rows.forEach { $0.cancelPress() }
    }

    package override func mouseMoved(with event: NSEvent) {
        point(at: event.locationInWindow)
    }

    package override func mouseExited(with _: NSEvent) {
        if pointerOnly { highlight(nil) }
    }

    /// The row showing under `point`, in its window, highlighted; over no row, the highlight
    /// stays unless it is the pointer's alone.
    package func point(at point: NSPoint) {
        let at = document.convert(point, from: nil), inside = bounds.contains(convert(point, from: nil))
        let index = inside ? rows.firstIndex { $0.frame.contains(at) } : nil
        if index != nil || pointerOnly { highlight(index) }
    }

    private func paint() {
        scroll.look = look
        document.look = look
        rows.forEach { $0.look = look }
    }

    package override func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        scroll.frame = bounds
        let width = Double(bounds.width)
        document.frame = NSRect(x: 0, y: 0, width: width, height: contentHeight)
        for row in rows {
            row.frame = NSRect(x: 0, y: Double(row.frame.minY), width: width, height: row.height)
        }
        if let stop = control?.view {
            stop.frame = NSRect(x: MenuRow.leading, y: Double(stop.frame.minY), width: width - 2 * MenuRow.leading, height: Double(stop.fittingSize.height))
        }
        top?.frame = NSRect(x: 0, y: 0, width: width, height: Double(top?.fittingSize.height ?? 0))
    }
}

/// The rows' ground, laid from its top, drawing the eyebrow over each group and the dividers.
@MainActor
private final class PickerRows: NSView {
    var heads: [(words: String, top: Double)] = []
    var dividers: [Double] = []
    var look: Look {
        didSet { needsDisplay = true }
    }

    private let mono: LabelFont

    init(look: Look, mono: LabelFont) {
        self.look = look
        self.mono = mono
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_: NSRect) {
        NSColor(look.separator).setFill()
        for divider in dividers {
            NSRect(x: 0, y: divider, width: Double(bounds.width), height: Look.hairline).fill()
        }
        for head in heads {
            let words = Draw.eyebrow(head.words, mono: mono, ink: look.textTertiary), size = words.size()
            let x = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - MenuRow.leading - Double(size.width) : MenuRow.leading
            words.draw(at: NSPoint(x: x, y: head.top + PickerList.head - Double(size.height) - PickerList.foot))
        }
    }
}
