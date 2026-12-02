import AppKit
import SailLook

/// The one way to choose a value from a list: menu rows under their eyebrows in the floating box,
/// hung over what opened it (under it where no row fits over it), its leading edge on the opener's,
/// never past its window's edges and never taller than the room there: past that it scrolls. A button that opened it is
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

        package init(_ row: MenuRow.Content, head: String? = nil) {
            self.row = row
            self.head = head
        }
    }

    /// Its least and most widths, how far over its opener it hangs, and the room it keeps from its
    /// window's edges.
    package static let least = 240.0, most = 360.0, gap = 4.0, margin = 8.0
    /// The least height it opens at: one row inside its padding.
    package static let leastHeight = MenuRow.height + 2 * PickerList.padding

    package var look: Look {
        didSet {
            list.look = look
            popover.look = look
        }
    }

    package let list: PickerList
    package let popover: Popover
    private let keys = PickerKeys()
    /// What opened it, while it is open.
    package private(set) weak var anchor: NSView?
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
    }

    package var isOpen: Bool {
        popover.isOpen
    }

    /// Lists `items` over `anchor`, telling `onChoose` which was chosen; no items, it closes.
    /// `withKeys`, the keys opened it: the value in force is highlighted, else the first row. Not
    /// `takingKeys`, the keys stay where they are. Open over `anchor` already, it lists `items` in
    /// place.
    package func open(_ items: [Item], from anchor: NSView, withKeys: Bool, takingKeys: Bool = true, onChoose: @escaping @MainActor (Int) -> Void) {
        guard let window = anchor.window, !items.isEmpty else { return close() }
        if isOpen, self.anchor !== anchor { shut() }
        list.userInterfaceLayoutDirection = anchor.userInterfaceLayoutDirection
        if !isOpen || items != list.items { list.show(items, highlightingOne: withKeys) }
        guard let box = box(by: anchor, in: window) else { return close() }
        self.anchor = anchor
        self.onChoose = onChoose
        guard !isOpen else { return popover.place(box) }
        (anchor as? SailButton)?.held = true
        popover.open(over: window, anchor: anchor, at: box, withKeys: withKeys, takingKeys: takingKeys)
    }

    /// By its opener again, where that now stands; closed where no row would show.
    package func place() {
        guard isOpen, let anchor, let window = anchor.window else { return }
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
        popover.close()
        (anchor as? SailButton)?.held = false
        anchor = nil
    }

    package func move(_ by: Int) {
        list.move(by)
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

    /// The box on screen: `gap` over `anchor`, its leading edge on the anchor's, inside the window's
    /// content by `margin`, as tall as its rows up to the room over the anchor; under the anchor
    /// where the room over it shows no row; nil where neither side shows one.
    private func box(by anchor: NSView, in window: NSWindow) -> NSRect? {
        let opener = window.convertToScreen(anchor.convert(anchor.alignmentRect(forFrame: anchor.bounds), to: nil))
        let within = window.convertToScreen(window.contentLayoutRect).insetBy(dx: Self.margin, dy: Self.margin)
        let over = Double(within.maxY - opener.maxY) - Self.gap, under = Double(opener.minY - within.minY) - Self.gap
        guard let room = [over, under].first(where: { $0 >= Self.leastHeight }) else { return nil }
        let width = min(max(list.fittingWidth, Self.least), Self.most, Double(within.width)), height = min(list.contentHeight, room)
        let leading = anchor.userInterfaceLayoutDirection == .rightToLeft ? Double(opener.maxX) - width : Double(opener.minX)
        let y = room == over ? Double(opener.maxY) + Self.gap : Double(opener.minY) - Self.gap - height
        return NSRect(x: min(max(leading, Double(within.minX)), Double(within.maxX) - width), y: y, width: width, height: height)
    }

    /// A key while it holds the keys: Tab never takes them out of it, and any other key is
    /// swallowed, as a menu swallows it.
    fileprivate func key(_ event: NSEvent) {
        switch event.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 48: move(event.modifierFlags.contains(.shift) ? -1 : 1)
        case 36, 76, 49: chooseHighlighted()
        case 53: close()
        default: break
        }
    }
}

/// Holds the window's keys while a picker that takes them is open.
@MainActor
final class PickerKeys: NSView {
    weak var owner: Picker?

    override var acceptsFirstResponder: Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        owner?.key(event)
    }

    override func cancelOperation(_: Any?) {
        owner?.close()
    }
}

/// A picker's box: its rows under their eyebrows on the pop surface inside the strong hairline,
/// scrolling where it is given less than their height. One row is highlighted, by the keys or by
/// the pointer as it moves: a pointer at rest where the list comes up takes no row from the keys.
@MainActor
package final class PickerList: NSView {
    package static let padding = 4.0, head = 24.0

    var look: Look {
        didSet { paint() }
    }

    package private(set) var items: [Picker.Item] = []
    package private(set) var rows: [MenuRow] = []
    package private(set) var highlighted: Int?
    /// The height that shows every row.
    package private(set) var contentHeight = 0.0
    package let scroll: QuietScrollView
    var onChoose: @MainActor (Int) -> Void = { _ in }
    private let document: PickerRows
    private let mono: LabelFont

    init(look: Look, mono: LabelFont) {
        self.look = look
        self.mono = mono
        scroll = QuietScrollView(look: look)
        document = PickerRows(look: look, mono: mono)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Look.Corner.panel
        layer?.borderWidth = Look.hairline
        layer?.masksToBounds = true
        scroll.documentView = document
        scroll.drawsBackground = false
        addSubview(scroll)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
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

    /// The width that shows every row's words.
    var fittingWidth: Double {
        (rows.map(\.fittingWidth).max() ?? 0) + 2 * Self.padding
    }

    /// Lists `items`; `highlightingOne`, the value in force is highlighted, else the first row.
    func show(_ items: [Picker.Item], highlightingOne: Bool) {
        self.items = items
        rows.forEach { $0.removeFromSuperview() }
        document.heads = []
        var y = Self.padding
        rows = items.enumerated().map { index, item in
            if let head = item.head, index == 0 || head != items[index - 1].head {
                document.heads.append((head, y))
                y += Self.head
            }
            let row = MenuRow(item.row, look: look, mono: mono)
            row.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            row.frame.origin.y = y
            row.onChoose = { [weak self, weak row] in
                guard let self, rows.indices.contains(index), rows[index] === row else { return }
                onChoose(index)
            }
            document.addSubview(row)
            y += row.height
            return row
        }
        contentHeight = y + Self.padding
        document.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        document.needsDisplay = true
        highlight(highlightingOne ? items.firstIndex { $0.row.current == true } ?? 0 : nil)
        needsLayout = true
    }

    private func highlight(_ index: Int?) {
        highlighted = index
        for (at, row) in rows.enumerated() {
            row.highlighted = at == index
        }
    }

    /// The highlight moved by the keys, round from the last row to the first, and into sight.
    func move(_ by: Int) {
        guard !rows.isEmpty else { return }
        let next = ((highlighted ?? (by > 0 ? -1 : rows.count)) + by + rows.count) % rows.count
        highlight(next)
        let row = rows[next].frame
        document.scrollToVisible(next == 0 ? NSRect(x: 0, y: 0, width: 1, height: row.maxY) : row.insetBy(dx: 0, dy: -Self.padding))
    }

    /// A press under way is dropped as the picker closes.
    func letGo() {
        rows.forEach { $0.cancelPress() }
    }

    package override func mouseMoved(with event: NSEvent) {
        let at = document.convert(event.locationInWindow, from: nil)
        guard let index = rows.firstIndex(where: { $0.frame.contains(at) }) else { return }
        highlight(index)
    }

    private func paint() {
        layer?.borderColor = NSColor(look.separatorStrong).cgColor
        layer?.backgroundColor = NSColor(Tint(look.surfacePop)).cgColor
        scroll.look = look
        document.look = look
        rows.forEach { $0.look = look }
    }

    package override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = Double(bounds.width)
        document.frame = NSRect(x: 0, y: 0, width: width, height: contentHeight)
        for row in rows {
            row.frame = NSRect(x: Self.padding, y: Double(row.frame.minY), width: width - 2 * Self.padding, height: row.height)
        }
    }
}

/// The rows' ground, laid from its top, drawing the eyebrow over each group.
@MainActor
private final class PickerRows: NSView {
    var heads: [(words: String, top: Double)] = []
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
        let inset = PickerList.padding + MenuRow.leading
        for head in heads {
            let words = Draw.text(head.words, mono.font(Look.Step.caption.points) as NSFont, look.textTertiary, tracking: Look.Tracking.eyebrow, upper: true), size = words.size()
            let x = userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - inset - Double(size.width) : inset
            words.draw(at: NSPoint(x: x, y: head.top + PickerList.head - Double(size.height) - 4))
        }
    }
}
