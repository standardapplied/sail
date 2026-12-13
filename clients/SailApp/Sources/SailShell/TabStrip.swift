import AppKit
import SailControls
import SailLook
import SailTerminalView
import SailWorkbench

/// Sessions' tabs, in their own row under the window's band and over the sheet, as wide as the
/// sheet, laid out by ``TabRow``; shown only while Sessions is. A tab never moves the window; the
/// strip's empty part does, as a tab bar's does: a drag there moves the window and a double-click
/// does what System Settings says (``TitleBarClick``), as on the band beside the window buttons.
/// Past what fits, a sideways scroll moves the tabs a tab a step, an edge with tabs past it fades
/// over the next tab, and the count at the strip's end lists every tab. The strip draws no ground of
/// its own: the window's chrome shows through it, and along its foot the sheet's top edge, which the
/// selected tab stands on and opens into.
@MainActor
public final class TabStrip: NSView {
    public struct Item: Equatable, Sendable {
        public let id: TabID
        public let title: String
        public let zoomed: Bool
        /// A terminal in it may still be running: its end was not confirmed.
        public var unended = false
        /// Its pane in front is a chat or a new chat.
        public var chat = false
        /// Its chats' most urgent mark.
        public var mark = TabMark.none

        package init(id: TabID, title: String, zoomed: Bool, unended: Bool = false, chat: Bool = false, mark: TabMark = .none) {
            self.id = id
            self.title = title
            self.zoomed = zoomed
            self.unended = unended
            self.chat = chat
            self.mark = mark
        }
    }

    var onSelect: @MainActor (TabID) -> Void = { _ in }
    var onClose: @MainActor (TabID) -> Void = { _ in }
    var onNew: @MainActor () -> Void = {}
    /// A rename ended: the name typed, or nil when it was cancelled.
    var onRename: @MainActor (TabID, String?) -> Void = { _, _ in }
    var onMove: @MainActor (TabID, Int) -> Void = { _, _ in }
    /// A tab's context menu, for the tab it names.
    var onMenu: @MainActor (TabID) -> NSMenu? = { _ in nil }
    /// The menu the count opens: every tab.
    package var onCount: @MainActor () -> NSMenu = { SystemMenu.menu() }
    /// Where the pointer is in the window, when the one holding the strip knows better than the
    /// window server (a test); nil, the window server says.
    var pointer: (@MainActor () -> NSPoint?)?

    var look: Look {
        didSet { paint() }
    }

    public private(set) var tabs: [TabButton] = []
    public let add: RingedButton
    /// The number of tabs and a chevron, shown while not every tab is.
    public let count: RingedButton
    /// The room the tabs are drawn in, which cuts the tab past a fading edge; at an edge that does
    /// not fade it reaches a tab's foot further, so the selected tab's foot shows whole.
    let lane = NSView()
    /// The hairlines between neighbouring tabs, under them in the lane.
    let dividers = TabDividers()
    /// How far the lane reaches before the room's leading edge: what a tab's place in the lane is
    /// counted from.
    private var laneReach = 0.0
    let fades = (before: StripFade(), after: StripFade())
    /// A tab that needs the person scrolled out of sight, past either edge: one needs-you mark before
    /// the count, whose menu reaches it.
    package private(set) var needsYouHidden = false {
        didSet { if needsYouHidden != oldValue { count.attributedTitle = countTitle } }
    }
    package var showsTabs = true {
        didSet {
            needsLayout = true
            paint()
        }
    }

    public var isRenaming: Bool {
        tabs.contains { $0.field != nil }
    }

    package init(look: Look) {
        self.look = look
        add = RingedButton(symbol: "plus", tip: "New Session", look: look)
        count = RingedButton(symbol: "chevron.down", tip: "All Tabs", look: look)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: ShellApp.titleRow))
        wantsLayer = true
        lane.wantsLayer = true
        lane.layer?.masksToBounds = true
        lane.addSubview(dividers)
        add.target = self
        add.action = #selector(addTab)
        count.target = self
        count.action = #selector(openCount)
        count.imagePosition = .imageTrailing
        count.imageHugsTitle = true
        for view in [lane, fades.before, fades.after, add, count] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// Its empty part moves the window, as the band's does; a tab and its buttons never do.
    override public var mouseDownCanMoveWindow: Bool {
        true
    }

    /// A press on its empty part (or the lane's, which passes it on): a drag moves the window, a
    /// double-click does what System Settings says. It stands under the title bar, where AppKit
    /// moves no window by a view, so the strip asks the window itself.
    override public func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 { TitleBarClick.act(on: window) } else { window.performDrag(with: event) }
    }

    /// The strip's buttons take its direction, so the count's menu is laid out and hung as it is.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            guard userInterfaceLayoutDirection != oldValue else { return }
            add.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            count.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            count.attributedTitle = countTitle
            needsLayout = true
        }
    }

    private var rightToLeft: Bool {
        userInterfaceLayoutDirection == .rightToLeft
    }

    /// The left edge of a frame `width` wide whose leading edge is `x` from the leading edge of a
    /// room `room` wide: right to left the tabs run from the strip's right edge, next to the window
    /// buttons AppKit put there.
    private func placed(_ x: Double, width: Double, in room: Double? = nil) -> Double {
        rightToLeft ? (room ?? Double(bounds.width)) - x - width : x
    }

    package func show(_ items: [Item], selected: TabID?) {
        let held = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        let index = items.firstIndex { $0.id == selected }, countRoom = row.countRoom
        if selected != selectedID || index != selectedIndex || items.count != tabs.count { revealing = true }
        tabs = items.map { item in
            let tab = held[item.id] ?? makeTab(item.id)
            tab.show(item, selected: item.id == selected, look: look)
            return tab
        }
        for (id, tab) in held where !items.contains(where: { $0.id == id }) {
            tab.removeFromSuperview()
        }
        selectedID = selected
        selectedIndex = index
        if row.countRoom != countRoom { revealing = true }
        count.attributedTitle = countTitle
        setAccessibilityChildren(tabs)
        needsLayout = true
    }

    private var selectedID: TabID?
    private var selectedIndex: Int?
    /// Where a scroll left the strip (``TabRow/position``).
    private var scrolled = 0
    /// The selection, the tabs or the width changed since the last layout, or a mark changed the
    /// count's width, which is the tabs' width too: the selected tab is brought into view, the strip
    /// moved the least. A scroll that widens the count reveals nothing: the person moved the tabs.
    private var revealing = true
    /// A trackpad's travel since its last step.
    private var travelled = 0.0

    /// The strip's own empty space before the first tab: ``ShellApp/tabsIn`` past the sheet's
    /// leading edge, so the first tab's foot clears the sheet's rounded corner.
    package var leading = Look.Space.s {
        didSet { needsLayout = true }
    }

    /// The room the tabs leave over them under their row's top: they stand from there down to its
    /// foot, the sheet's top edge, where the selected tab joins the sheet.
    package static let headroom = 2.0

    /// How tall the tabs stand in a row `height` tall (a title row's, ``ShellApp/titleRow``).
    package static func tall(in height: Double) -> Double {
        max(0, height - headroom)
    }

    package var row: TabRow {
        TabRow(tabs: tabs.count, width: Double(bounds.width) - leading, first: scrolled, needing: tabs.indices.filter { tabs[$0].mark == .needsYou })
    }

    /// A new width lays the row out at once, not at AppKit's next pass: the drive read a strip
    /// widened from 0 pt still showing no tab, + before its edge, 12 ms before the pass that laid
    /// it out (when it stood in the title bar, fitted between passes).
    override public func setFrameSize(_ size: NSSize) {
        let widened = size.width != frame.width
        if widened { revealing = true }
        super.setFrameSize(size)
        if widened { layoutSubtreeIfNeeded() }
    }

    /// Each tab's frame is on whole points, so the hairline traced round the selected one falls on
    /// whole pixels on both of its sides.
    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let before = tabs.map(\.frame)
        defer { if tabs.map(\.frame) != before { Hover.read(under: self, at: Hover.pointer(in: window, placed: pointer)) } }
        if revealing {
            scrolled = row.revealing(selectedIndex).position
            revealing = false
        }
        let row = self.row, height = Double(bounds.height), tall = Self.tall(in: height), middle = height - tall / 2
        let reach = (before: row.fadesBefore ? 0 : TabButton.foot, after: row.fadesAfter ? 0 : TabButton.foot), laneWidth = row.room + reach.before + reach.after
        laneReach = reach.before
        lane.frame = CGRect(x: placed(leading - reach.before, width: laneWidth), y: 0, width: laneWidth, height: height)
        for (index, tab) in tabs.enumerated() {
            let start = row.start(of: index)
            tab.isHidden = !showsTabs || start == nil
            guard let start, !tab.isHidden, !tab.dragging else { continue }
            let x = placed(reach.before + start, width: row.width, in: laneWidth)
            tab.frame = CGRect(x: x.rounded(), y: 0, width: (x + row.width).rounded() - x.rounded(), height: tall)
        }
        placeDividers()
        add.frame = CGRect(x: placed(leading + row.add, width: TabRow.addSide), y: middle - TabRow.addSide / 2, width: TabRow.addSide, height: TabRow.addSide)
        add.isHidden = !showsTabs
        let countWidth = row.countRoom - Look.Space.s
        count.frame = CGRect(x: placed(Double(bounds.width) - row.countRoom, width: countWidth), y: middle - TabRow.addSide / 2, width: countWidth, height: TabRow.addSide)
        count.isHidden = !showsTabs || !row.scrolls
        let margins = row.margins, faded = max(0, height - Look.hairline)
        fades.before.frame = CGRect(x: placed(leading, width: margins.before), y: 0, width: margins.before, height: faded)
        fades.after.frame = CGRect(x: placed(leading + row.room - margins.after, width: margins.after), y: 0, width: margins.after, height: faded)
        fades.before.solidPart = margins.before > 0 ? max(0, (margins.before - TabRow.gap) / margins.before) : 0
        fades.before.isHidden = !showsTabs || !row.fadesBefore
        fades.after.isHidden = !showsTabs || !row.fadesAfter
        needsYouHidden = !count.isHidden && row.needsYouHidden
        fades.before.solidOnTheLeft = !rightToLeft
        fades.after.solidOnTheLeft = rightToLeft
    }

    /// A hairline in the middle of the gap between each two neighbours shown whole, on whole points
    /// so it is one crisp pixel; none beside a tab under a fade, which the fade hides, nor beside the
    /// selected tab or the one under the pointer, whose shapes reach into the gap.
    private func placeDividers() {
        dividers.frame = lane.bounds
        let row = self.row, shown = tabs.indices.filter { row.shows($0) && !tabs[$0].isHidden && !tabs[$0].dragging }.map { tabs[$0] }
        let lines = zip(shown, shown.dropFirst()).compactMap { pair -> NSRect? in
            let (one, next) = pair
            guard !one.isSelected, !next.isSelected, !one.hovering, !next.hovering else { return nil }
            let gapStart = rightToLeft ? Double(next.frame.maxX) : Double(one.frame.maxX)
            return NSRect(x: (gapStart + (TabRow.gap - Look.hairline) / 2).rounded(), y: (Double(one.frame.midY) - TabDividers.height / 2).rounded(), width: Look.hairline, height: TabDividers.height)
        }
        dividers.lines = lines
    }

    /// A sideways scroll, a trackpad's or a mouse's with Shift, moves the tabs a tab a step and
    /// selects none: a mouse's wheel a step a notch, a trackpad a step a tab's width of travel.
    override public func scrollWheel(with event: NSEvent) {
        let row = self.row, along = Double(event.scrollingDeltaX)
        guard showsTabs, row.scrolls, abs(along) > abs(Double(event.scrollingDeltaY)) else { return super.scrollWheel(with: event) }
        let steps: Int
        if event.hasPreciseScrollingDeltas {
            if event.phase == .began { travelled = 0 }
            travelled += along
            steps = Int(travelled / (row.width + TabRow.gap))
            travelled -= Double(steps) * (row.width + TabRow.gap)
        } else {
            steps = along > 0 ? 1 : -1
        }
        guard steps != 0 else { return }
        scrolled = row.stepped(rightToLeft ? steps : -steps).position
        needsLayout = true
    }

    /// Brings tab `id` into view whole, the strip moved the least, before a command acts on it: no
    /// command acts on a tab the person cannot see.
    func reveal(_ id: TabID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        scrolled = row.revealing(index).position
        revealing = false
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func makeTab(_ id: TabID) -> TabButton {
        let tab = TabButton(id: id, look: look)
        tab.onSelect = { [weak self] in self?.onSelect(id) }
        tab.onClose = { [weak self] in self?.onClose(id) }
        tab.onRename = { [weak self] name in self?.onRename(id, name) }
        tab.onDrop = { [weak self] tab in self?.drop(tab) }
        tab.onMenu = { [weak self] in self?.onMenu(id) }
        tab.onHover = { [weak self] in self?.placeDividers() }
        lane.addSubview(tab)
        return tab
    }

    /// A dragged tab let go: its place is where its middle is among the tabs shown whole.
    private func drop(_ tab: TabButton) {
        let row = self.row
        let middle = placed(Double(tab.frame.midX), width: 0, in: Double(lane.bounds.width)) - laneReach
        let place = Int(((middle - row.inset) / (row.width + TabRow.gap)).rounded(.down))
        tab.dragging = false
        onMove(tab.id, row.first + min(max(0, place), row.shown - 1))
        needsLayout = true
    }

    @objc private func addTab() {
        onNew()
    }

    /// The count's menu, hung from the count's trailing corner 2 pt under it, the count washed
    /// while it is open.
    @objc private func openCount() {
        count.layer?.backgroundColor = NSColor(Tint(look.chromeWash)).cgColor
        MenuOpener.open(onCount(), fromTrailingCornerOf: count)
        count.pointerChanged()
    }

    /// The number of tabs, in `micro` (a count beside something else) with digits of one width;
    /// after needs-you's mark, 4 pt before the number, while a tab that needs the person is out
    /// of sight. The 4 pt are in the mark's image,
    /// on its side toward the number, since a button's title does not draw a kern after an
    /// attachment; the title runs in the strip's direction, so the mark leads the number either way.
    private var countTitle: NSAttributedString {
        let font = NSFont.digits(.micro)
        let number = NSAttributedString(string: String(tabs.count), attributes: [.font: font, .foregroundColor: NSColor(look.textSecondary)])
        guard needsYouHidden else { return number }
        let image = StateGlyph.needsYou(room: Self.countMarkGap - StateMarkPaint.ringReach, rightToLeft: rightToLeft, look: look)
        let mark = NSTextAttachment()
        mark.image = image
        mark.bounds = CGRect(x: 0, y: ((Double(font.capHeight) - Double(image.size.height)) / 2).rounded(), width: Double(image.size.width), height: Double(image.size.height))
        let title = NSMutableAttributedString(attachment: mark), runs = NSMutableParagraphStyle()
        title.append(number)
        runs.alignment = .center
        runs.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
        title.addAttribute(.paragraphStyle, value: runs, range: NSRange(location: 0, length: title.length))
        return title
    }

    static let countMarkGap = Look.Space.xs

    private func paint() {
        add.paint(look)
        count.paint(look)
        count.attributedTitle = countTitle
        fades.before.chrome = look.chrome
        fades.after.chrome = look.chrome
        dividers.colour = look.separatorStrong
        tabs.forEach { $0.look = look }
    }
}

/// The strip's hairlines between tabs: one shape layer of 1 pt lines, 16 pt tall in the band's
/// middle, laid on whole pixels; it takes no click.
@MainActor
final class TabDividers: NSView {
    static let height = TabRow.divider
    private let shape = CAShapeLayer()

    var lines: [NSRect] = [] {
        didSet {
            guard lines != oldValue else { return }
            let path = CGMutablePath()
            path.addRects(lines)
            shape.path = path
        }
    }

    var colour = Look.light.separatorStrong {
        didSet { shape.fillColor = NSColor(colour).cgColor }
    }

    init() {
        super.init(frame: .zero)
        shape.actions = Dictionary(uniqueKeysWithValues: ["path", "fillColor", "bounds", "position", "hidden"].map { ($0, NSNull()) })
        shape.fillColor = NSColor(colour).cgColor
        layer = shape
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

/// The fade over an edge of the strip with tabs past it, over all the room the tab past it shows
/// in: the chrome, solid from the edge over ``solidPart`` of it and gone at its inner side. It takes
/// no click: one on it reaches the tab under it.
@MainActor
final class StripFade: NSView {
    private let gradient = CAGradientLayer()

    var chrome = Look.light.chrome {
        didSet { draw() }
    }

    var solidOnTheLeft = true {
        didSet { if solidOnTheLeft != oldValue { draw() } }
    }

    /// How much of it, from the edge, is the solid chrome. The leading fade is solid up to the title
    /// inset of the tab past it, so no part of that tab's title shows there; the trailing fade shows
    /// the next title's first letters fading out, which read as more.
    var solidPart = 0.4 {
        didSet { if solidPart != oldValue { gradient.locations = [0, NSNumber(value: solidPart), 1] } }
    }

    /// Its layer is its own, not AppKit's, so nothing of it animates unless it is told to: every
    /// change of colour, of place or of size is drawn at once, never caught midway by a frame.
    init() {
        super.init(frame: .zero)
        gradient.actions = Dictionary(uniqueKeysWithValues: ["bounds", "position", "locations", "colors", "startPoint", "endPoint", "hidden"].map { ($0, NSNull()) })
        layer = gradient
        wantsLayer = true
        gradient.locations = [0, NSNumber(value: solidPart), 1]
        draw()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// Its colour at its left edge and at its right: what the tests read.
    var solid: (left: CGColor?, right: CGColor?) {
        let colours = gradient.colors as? [CGColor] ?? []
        let left = solidOnTheLeft ? colours.first : colours.last
        let right = solidOnTheLeft ? colours.last : colours.first
        return (left, right)
    }

    private func draw() {
        let solid = NSColor(chrome).cgColor, clear = NSColor(chrome).withAlphaComponent(0).cgColor
        gradient.colors = [solid, solid, clear]
        gradient.startPoint = CGPoint(x: solidOnTheLeft ? 0 : 1, y: 0.5)
        gradient.endPoint = CGPoint(x: solidOnTheLeft ? 1 : 0, y: 0.5)
    }
}

/// A tab's icon as its menu items draw it: a 10 pt slot for its state's mark, then
/// its form's icon, one template image AppKit inks as the menu's text, drawn when it is made.
@MainActor
enum TabIcon {
    /// The side of the image a system menu draws before a tab's name: an icon's size, no spacing.
    static let slot = 10.0
    static let terminal = listed("terminal")

    /// A chat's: its mark in the slot in its colours, as the strip draws it, then the chat icon in
    /// `look`'s text ink; not a template, so the mark keeps its colour.
    static func chat(_ mark: TabMark, look: Look) -> NSImage {
        let icon = symbol("bubble.left"), size = room(icon)
        return MarkImage.drawn(size) {
            let box = iconBox(icon, in: size)
            icon.draw(in: box)
            NSColor(look.text).set()
            box.fill(using: .sourceAtop)
            guard mark.drawnInTheStrip else { return }
            StateGlyph.draw(mark, in: NSRect(x: (slot - StateMarkPaint.side) / 2, y: (Double(size.height) - StateMarkPaint.side) / 2, width: StateMarkPaint.side, height: StateMarkPaint.side), look: look)
        }
    }

    private static func listed(_ name: String) -> NSImage {
        let icon = symbol(name), size = room(icon)
        return MarkImage.drawn(size, template: true) { icon.draw(in: iconBox(icon, in: size)) }
    }

    private static func symbol(_ name: String) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: TextStyle.label.size, weight: .regular)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) ?? NSImage()
    }

    private static func room(_ icon: NSImage) -> NSSize {
        NSSize(width: slot + Look.Space.s + Double(icon.size.width), height: max(Double(icon.size.height), slot))
    }

    private static func iconBox(_ icon: NSImage, in size: NSSize) -> NSRect {
        NSRect(x: slot + Look.Space.s, y: (Double(size.height) - Double(icon.size.height)) / 2, width: Double(icon.size.width), height: Double(icon.size.height))
    }
}

@MainActor
public final class TabButton: NSView, NSTextFieldDelegate {
    public let id: TabID
    public let label = NSTextField(labelWithString: "")
    /// What follows the title in its ink and weight (``TabMark/sign``): an unseen turn's asterisk.
    /// The title and the sign each set their words on the side toward the other, so what a frame
    /// gains in rounding to the window's pixels (a whole point on a 1x display) falls outside them.
    let sign = NSTextField(labelWithString: "")
    public let close: RingedButton
    public private(set) var isSelected = false
    public private(set) var field: NSTextField?
    var onSelect: @MainActor () -> Void = {}
    var onClose: @MainActor () -> Void = {}
    var onRename: @MainActor (String?) -> Void = { _ in }
    var onDrop: @MainActor (TabButton) -> Void = { _ in }
    var onMenu: @MainActor () -> NSMenu? = { nil }
    /// The pointer came onto it or left it.
    var onHover: @MainActor () -> Void = {}
    var dragging = false
    var look: Look {
        didSet { paint() }
    }

    let zoomMark = NSImageView()
    /// The glyph of its kind it leads with, a terminal's or a chat's, in the slot the close button
    /// takes while the pointer is over the tab.
    let icon = KindGlyph()
    /// Its chats' state, at its trailing end where the zoom mark goes.
    let glyph: StateGlyph
    private(set) var mark = TabMark.none
    private(set) var chat = false
    /// Marks a tab holding a terminal whose end was not confirmed, where the zoom mark goes.
    let unendedMark = NSImageView()

    /// Whether the tab shows it holds a terminal that may still be running.
    package var showsUnended: Bool {
        !unendedMark.isHidden
    }
    /// The tab's shape: selected, in the card's colour, joined to the card; under the pointer, at
    /// half strength, short of the card's edge.
    let shape = CAShapeLayer()
    /// The card's hairline traced round the selected tab, in the looks whose card has one.
    let outline = CAShapeLayer()
    /// The rename's pill: a field holding the keys (`FieldPaint`), as tall as a strip button's box.
    let pill = CALayer()
    private var hover: Hover?
    /// The pointer is over it: its × shows, in its glyph's place.
    var hovering: Bool {
        hover?.inside == true
    }
    private var grabbedAt: (pointer: Double, origin: Double)?
    private var cancelled = false

    init(id: TabID, look: Look) {
        self.id = id
        self.look = look
        close = RingedButton(symbol: "xmark", tip: "Close Tab", look: look)
        glyph = StateGlyph(side: 9, look: look)
        super.init(frame: .zero)
        wantsLayer = true
        for part in [shape, outline] {
            part.actions = Dictionary(uniqueKeysWithValues: ["path", "fillColor", "strokeColor", "hidden", "bounds", "position"].map { ($0, NSNull()) })
        }
        pill.actions = Dictionary(uniqueKeysWithValues: ["backgroundColor", "borderColor", "hidden", "bounds", "position"].map { ($0, NSNull()) })
        pill.cornerRadius = Look.Corner.control
        pill.borderWidth = Look.hairline
        for (index, part) in [shape, outline, pill].enumerated() {
            layer?.insertSublayer(part, at: UInt32(index))
        }
        label.font = .interface(.label)
        label.lineBreakMode = .byTruncatingMiddle
        label.alignment = .center
        close.target = self
        close.action = #selector(closeTab)
        hover = Hover(over: self) { [weak self] in
            self?.paint()
            self?.onHover()
        }
        for view in [label, sign, close, zoomMark, unendedMark, icon, glyph] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let ends = [close, icon].map { $0.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.edge) }
            + [zoomMark, unendedMark].map { $0.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.edge) }
        let slots = [close, icon, zoomMark, unendedMark].flatMap { [$0.centerYAnchor.constraint(equalTo: centerYAnchor), $0.widthAnchor.constraint(equalToConstant: Self.slot)] }
        NSLayoutConstraint.activate(ends + slots + [
            icon.heightAnchor.constraint(equalToConstant: Self.slot),
            glyph.centerXAnchor.constraint(equalTo: zoomMark.centerXAnchor), glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: glyph.side), glyph.heightAnchor.constraint(equalToConstant: glyph.side),
            label.centerYAnchor.constraint(equalTo: centerYAnchor), label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: Self.titleInset),
            sign.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: TabMark.signGap), sign.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
        ])
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilitySubrole(Self.tabButton)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Close Tab") { [weak self] in MainActor.assumeIsolated { self?.onClose() } != nil },
            NSAccessibilityCustomAction(name: "Rename") { [weak self] in MainActor.assumeIsolated { self?.rename() } != nil },
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// How far what stands at a tab's ends is in from the tab's own edges, the same at both ends
    /// and in every tab, so nothing reads as touching the tab's corner.
    public static let edge = Look.Space.s
    /// The slot at each end of a tab: in the leading one the glyph of its kind or, under the
    /// pointer, its close button; in the trailing one its state's mark or its zoom mark.
    public static let slot = 16.0
    /// The title is centred in its tab at every width, and kept this far from both edges: a slot
    /// and a step after it, so the titles of every kind start on one line and a long one is cut
    /// between the two slots, which keep their places. A tab at its narrowest
    /// shows "Home 12" whole.
    public static let titleInset = edge + slot + Look.Space.s

    /// The glyph of what the tab holds in front: a chat's bubble, else a terminal's prompt.
    package var kind: LineIcon {
        chat ? .chat : .terminal
    }

    /// How far the tab's shape reaches past each side of its frame: its foot, a quarter circle of
    /// the content radius curving out into the card's top edge.
    package static let foot = Look.Corner.control

    /// AppKit's subrole for a tab (`NSAccessibilityTabButtonSubrole`, `AXTabButton`).
    public static let tabButton = NSAccessibility.Subrole(rawValue: "AXTabButton")

    /// A strip symbol at its size and weight, in `colour` (``SymbolInk``).
    static func symbol(_ name: String, accessibility: String, colour: Tint) -> NSImage {
        SymbolInk.image(name, points: TextStyle.micro.size, weight: .medium, colour: colour, accessibility: accessibility)
    }

    func show(_ item: TabStrip.Item, selected: Bool, look: Look) {
        label.stringValue = item.title
        label.lineBreakMode = item.chat ? .byTruncatingTail : .byTruncatingMiddle
        tip = item.title
        chat = item.chat
        mark = item.mark
        glyph.mark = item.unended ? .none : item.mark
        glyph.isHidden = item.unended || !item.mark.drawnInTheStrip
        unendedMark.isHidden = !item.unended
        zoomMark.isHidden = !item.zoomed || item.unended || item.mark.drawnInTheStrip || item.mark.sign != nil
        isSelected = selected
        setAccessibilityLabel(item.unended ? "\(item.title), a terminal in it may still be running" : item.title)
        setAccessibilityValue(selected)
        self.look = look
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        drawShape()
    }

    override public var mouseDownCanMoveWindow: Bool {
        false
    }

    override public func accessibilityPerformPress() -> Bool {
        onSelect()
        return true
    }

    /// The tab takes every click on it but its close button's and, while renaming, its field's: its
    /// title is no label of its own to click (or to move the window by).
    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === close || field.map { hit.isDescendant(of: $0) } == true ? hit : self
    }

    override public func mouseDown(with event: NSEvent) {
        guard event.clickCount < 2 else { return rename() }
        grabbedAt = (Double(event.locationInWindow.x), Double(frame.minX))
        onSelect()
    }

    override public func mouseDragged(with event: NSEvent) {
        guard let grabbedAt else { return }
        let moved = Double(event.locationInWindow.x) - grabbedAt.pointer
        guard dragging || abs(moved) > 3 else { return }
        dragging = true
        setFrameOrigin(NSPoint(x: grabbedAt.origin + moved, y: frame.minY))
    }

    override public func mouseUp(with _: NSEvent) {
        grabbedAt = nil
        if dragging { onDrop(self) }
    }

    @objc private func closeTab() {
        onClose()
    }

    /// A right-click or a control-click offers the tab's menu, the tab left as it is (selected or
    /// not); none while renaming.
    override public func menu(for event: NSEvent) -> NSMenu? {
        guard field == nil, event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return nil }
        return onMenu()
    }

    /// The title becomes a field where it is: the same font and baseline, centred between the
    /// title's insets as the title is, in the tab's own pill drawn as a field with the keys. Return,
    /// a click elsewhere or another tab selected names the tab what it holds (nothing clears the
    /// name); Escape leaves the name as it was.
    public func rename() {
        guard field == nil else { return }
        layoutSubtreeIfNeeded()
        let field = NSTextField(string: label.stringValue)
        field.font = label.font
        field.alignment = label.alignment
        field.focusRingType = .none
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        field.frame = NSRect(x: Self.titleInset, y: label.frame.minY, width: max(0, bounds.width - 2 * Self.titleInset), height: label.frame.height)
        self.field = field
        cancelled = false
        label.isHidden = true
        paint()
        addSubview(field)
        window?.makeFirstResponder(field)
        if let editor = field.currentEditor() as? NSTextView {
            editor.paintSelection(look)
            editor.insertionPointColor = NSColor(look.accent)
            editor.selectAll(nil)
        }
    }

    public func control(_: NSControl, textView _: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            endRename()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelled = true
            endRename()
            return true
        default:
            return false
        }
    }

    /// Editing ended with Tab or Return: the name is kept. With no key (the field lost the keys),
    /// what happens is decided once AppKit is done moving them, in ``keepOrEnd()``.
    public func controlTextDidEndEditing(_ note: Notification) {
        guard field != nil else { return }
        guard note.userInfo?[NSText.movementUserInfoKey] as? Int == NSTextMovement.other.rawValue else { return endRename() }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.keepOrEnd() }
        }
    }

    /// The field lost the keys. Taken by something (a click on a terminal, another tab selected),
    /// the name typed is kept; taken by nothing (the window laid out again, as on a change of
    /// appearance, leaves the window itself first responder), the field takes them back and the
    /// rename goes on, so Escape still restores the name.
    private func keepOrEnd() {
        guard let field else { return }
        guard let window = field.window, window.firstResponder === window else { return endRename() }
        window.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.moveToEndOfDocument(nil)
    }

    func endRename() {
        guard let field else { return }
        self.field = nil
        field.removeFromSuperview()
        label.isHidden = false
        paint()
        onRename(cancelled ? nil : field.stringValue)
    }

    private func paint() {
        let renaming = field != nil
        let ink = drawnInk
        pill.backgroundColor = ink.fill.map { NSColor($0).cgColor }
        pill.borderColor = NSColor(ink.edge).cgColor
        pill.isHidden = !renaming
        layer?.zPosition = isSelected ? 1 : 0
        drawShape()
        let strong = isSelected || mark == .needsYou, loud = strong || mark == .unseenTurn
        label.textColor = NSColor(mark == .ended ? look.textTertiary : loud ? look.text : look.textSecondary)
        let font = NSFont.interface(strong ? .labelStrong : .label)
        if label.font != font { label.font = font }
        sign.stringValue = mark.sign ?? ""
        sign.font = font
        sign.textColor = label.textColor
        sign.isHidden = mark.sign == nil || renaming
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        label.alignment = sign.isHidden ? .center : rightToLeft ? .left : .right
        sign.alignment = rightToLeft ? .right : .left
        close.paint(look)
        zoomMark.image = Self.symbol("arrow.up.left.and.arrow.down.right", accessibility: "Zoomed", colour: look.textSecondary)
        unendedMark.image = Self.symbol("exclamationmark.triangle", accessibility: "May still be running", colour: Tint(look.warning))
        close.isHidden = !hovering || renaming
        icon.isHidden = !close.isHidden
        icon.shown = KindGlyph.Shown(icon: kind, ink: isSelected ? look.text : look.textSecondary)
        glyph.look = look
        field?.textColor = NSColor(look.text)
    }

    /// The shape for what the tab is now: selected, the card's colour down to its foot and the
    /// card's hairline round it where the card has one; under the pointer (not renamed), the same
    /// shape at half strength over the chrome, never over the card: on its hairline where the card
    /// has one, else a point of chrome above it, as the page draws them; else none. The tab's bottom
    /// row is the card's top row. With no edge that row is the card's canvas, so the feet end
    /// tangent on its top edge: the page's 6 pt feet, on a card a point higher. With one (both looks
    /// now) it is the card's own hairline, the feet's last stretch: the outline stops above it, so
    /// the two never lie over each other.
    private func drawShape() {
        let width = Double(bounds.width), height = Double(bounds.height), ink = shapeInk, hairline = Look.hairline
        let base = look.cardEdge == nil ? hairline : 0
        shape.isHidden = ink.fill == nil
        outline.isHidden = ink.edge == nil
        shape.fillColor = ink.fill.map { NSColor($0).cgColor }
        outline.fillColor = ink.edge.map { NSColor($0).cgColor }
        let whole = Self.outline(width: width, height: height, base: base, inset: 0, closed: true)
        shape.path = isSelected ? whole : whole.intersection(Self.above(base + hairline, width: width, height: height))
        let traced = Self.outline(width: width, height: height, base: base, inset: hairline / 2, closed: false)
        outline.path = traced.copy(strokingWithWidth: hairline, lineCap: .butt, lineJoin: .miter, miterLimit: 10).intersection(Self.above(hairline, width: width, height: height))
        pill.frame = CGRect(x: Self.pillInset, y: (height - TabRow.addSide) / 2 - Self.pillRise, width: max(0, width - 2 * Self.pillInset), height: TabRow.addSide + 2 * Self.pillRise)
    }

    /// How far the rename's pill stands in from the tab's sides, so it reads as a field in the tab.
    static let pillInset = Look.Space.xs
    /// How far over and under the + the hovered tab's pill stands.
    static let pillRise = 1.0

    /// The tab's room from `y` up, its feet's reach on both sides.
    private static func above(_ y: Double, width: Double, height: Double) -> CGPath {
        CGPath(rect: CGRect(x: -foot, y: y, width: width + 2 * foot, height: max(0, height - y)), transform: nil)
    }

    /// The tab's edge, in its own space (y up from its foot): its sides and its 6 pt top corners,
    /// and past each side a foot curving out to the foot's line `base` up; `inset` points inside
    /// the shape (half a hairline puts a 1 pt line on whole pixels), each curve about its own
    /// centre: a top corner's radius less the inset, a foot's, which curves the other way, more,
    /// so no part of the line falls over the chrome. Closed, along the foot's line and down under
    /// the tab to its bottom.
    static func outline(width: Double, height: Double, base: Double, inset: Double, closed: Bool) -> CGPath {
        let foot = Self.foot, top = Look.Corner.control, feet = base + foot, path = CGMutablePath()
        path.move(to: CGPoint(x: -foot, y: base - inset))
        path.addArc(center: CGPoint(x: -foot, y: feet), radius: foot + inset, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
        path.addArc(center: CGPoint(x: top, y: height - top), radius: top - inset, startAngle: .pi, endAngle: .pi / 2, clockwise: true)
        path.addArc(center: CGPoint(x: width - top, y: height - top), radius: top - inset, startAngle: .pi / 2, endAngle: 0, clockwise: true)
        path.addArc(center: CGPoint(x: width + foot, y: feet), radius: foot + inset, startAngle: .pi, endAngle: 3 * .pi / 2, clockwise: false)
        guard closed else { return path }
        for point in [CGPoint(x: width, y: base), CGPoint(x: width, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 0, y: base)] {
            path.addLine(to: point)
        }
        path.closeSubpath()
        return path
    }
}

/// A tab's glyph of its kind: a line icon in the ink it is given, drawn again only when either
/// changes, so a tab repainted for its title or the pointer draws nothing anew.
@MainActor
final class KindGlyph: NSView {
    struct Shown: Equatable {
        let icon: LineIcon, ink: Tint
    }

    var shown: Shown? {
        didSet { if shown != oldValue { needsDisplay = true } }
    }

    override func draw(_: NSRect) {
        guard let shown else { return }
        Draw.icon(shown.icon, in: bounds, ink: shown.ink)
    }
}

/// A strip button with no bezel whose keyboard focus (Full Keyboard Access) is a 2 pt ring in the
/// accent, never the system's ring; under the pointer and pressed, a quiet button's fills.
@MainActor
public final class RingedButton: PointerButton {
    private let symbol: String
    private var look: Look

    /// A button showing the strip symbol `symbol`, coloured for `look`, its wash in a control's
    /// corners, as every button's, a tab's 16 pt close too.
    init(symbol: String, tip: String, look: Look) {
        self.symbol = symbol
        self.look = look
        super.init(frame: .zero)
        image = TabButton.symbol(symbol, accessibility: tip, colour: look.textSecondary)
        imagePosition = .imageOnly
        isBordered = false
        focusRingType = .none
        self.tip = tip
        wantsLayer = true
        layer?.cornerRadius = Look.Corner.control
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func paint(_ look: Look) {
        self.look = look
        image = TabButton.symbol(symbol, accessibility: tip ?? symbol, colour: look.textSecondary)
        layer?.borderColor = NSColor(look.accent).cgColor
        pointerChanged()
    }

    override public func pointerChanged() {
        layer?.backgroundColor = wash(look).map { NSColor($0).cgColor } ?? NSColor.clear.cgColor
    }

    override public func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { layer?.borderWidth = 2 }
        return became
    }

    override public func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { layer?.borderWidth = 0 }
        return resigned
    }
}

extension TabButton: Marked {
    /// What the tab's rename draws: every field's box while it holds the keys.
    var drawnInk: (fill: Tint?, edge: Tint) {
        let paint = FieldPaint(.row, FieldState(editing: true), look: look)
        return (field != nil ? paint.fill : nil, paint.edge)
    }

    /// What its shape draws: selected, the card's colour and, where the card has one, its hairline;
    /// under the pointer and not renamed, the hover fill; no accent.
    var shapeInk: (fill: Tint?, edge: Tint?) {
        if isSelected { return (Tint(look.canvas), look.cardEdge) }
        return (hovering && field == nil ? look.fillHover : nil, nil)
    }

    package var drawnMarks: [Mark] {
        let ink = drawnInk, renaming = field != nil, area = Double(bounds.width * bounds.height)
        let caret = renaming ? look.marks(line: Tint(look.accent)) : []
        return look.marks(fill: shapeInk.fill, area: area) + look.marks(line: shapeInk.edge) + look.marks(fill: ink.fill, area: area) + (renaming ? look.marks(line: ink.edge) : []) + caret
    }
}

extension RingedButton: Marked {
    /// Its 2 pt accent ring while it holds the keys.
    package var drawnMarks: [Mark] {
        layer?.borderWidth == 2 ? [.accentLine] : []
    }
}
