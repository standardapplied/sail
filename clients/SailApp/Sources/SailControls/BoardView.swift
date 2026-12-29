import AppKit
import SailAPI
import SailDesign
import SailLook

/// What a channel's board shows: its columns' heads, each its glyph and name, over skeleton cards while it is first read; its
/// columns, and why a later read of it failed while they are held; that nothing is on it; or why its first read failed.
public enum BoardShows: Equatable {
    case reading([Status])
    case columns([BoardColumnFacts], failed: SailError?)
    case empty
    case failed(SailError)
}

/// A column of the board as its view draws it: its name and the glyph before it in its head (its stage's; Needs you's a wait on
/// the person), its cards in the board's order, whether cards may follow on pages not read yet, when its count is not said, and
/// whether it asks for the next page (the column the pages read end in; never Needs you, which any page may add to).
public struct BoardColumnFacts: Equatable {
    public let id: String
    public let title: String
    public let glyph: StatusGlyph?
    public let tiles: [BoardTileFacts]
    public let more: Bool
    public let asks: Bool

    public init(id: String, title: String, glyph: StatusGlyph? = nil, tiles: [BoardTileFacts], more: Bool = false, asks: Bool = false) {
        self.id = id
        self.title = title
        self.glyph = glyph
        self.tiles = tiles
        self.more = more
        self.asks = asks
    }
}

/// A card of the board as its view draws it: the thread it is of, what the card says, what the person may do with its task (its
/// menu), whether a write of it is under way, and what became of one that failed; on the board of every channel, the channel its
/// thread is of, by its id and its name.
public struct BoardTileFacts: Equatable {
    public let id: String
    public let card: BoardCardFacts
    public let offers: [TaskOffer]
    public let pending: Bool
    public let outcome: WriteOutcome?
    public let channel: Channel?

    /// The channel a card's thread is of, by its id and as it is named.
    public struct Channel: Equatable, Sendable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public init(id: String, card: BoardCardFacts, offers: [TaskOffer], pending: Bool = false, outcome: WriteOutcome? = nil, channel: Channel? = nil) {
        self.id = id
        self.card = card
        self.offers = offers
        self.pending = pending
        self.outcome = outcome
        self.channel = channel
    }
}

extension BoardTileFacts {
    /// What the card says: its title, its channel where it names one, and its claim, then ", pending" while a write of it is under
    /// way, ", says" and the server's words after one was refused, or ", not confirmed".
    package var said: String {
        let after = switch outcome {
        case let .refused(words)?: ", says " + words
        case .unconfirmed?: ", not confirmed"
        case nil: pending ? ", pending" : ""
        }
        return ([card.title] + [channel.map { BoardWords.channel($0.name) }].compactMap(\.self) + [card.claim]).joined(separator: " · ") + after
    }

    /// What VoiceOver hears of the card: what it says, and its agent's state where its glyph shows one.
    package var voice: String {
        card.status.map { said + ", " + $0.said } ?? said
    }
}

/// The board's own measures: a column never narrower than a card reads well in nor wider than one reads at a glance; the board's
/// inset round its columns and the gap between two; a card's gap under the one above it, as under its column's head.
public enum BoardMeasure {
    public static let columnLeast = 240.0, columnMost = 320.0
    public static let inset = Look.Space.l, columnGap = Look.Space.m, cardGap = Look.Space.s
    /// A column's head (``BoardHead``): a list's group head's height, its glyph where a card's words start, its name in sentence
    /// case at full weight and its count in the label's style.
    public static let head = RowStyle.list.head, headLeading = BoardCardMeasure.padding + Look.hairline
    public static let headName = TextStyle<TextFace.Sans>.labelStrong, headCount = TextStyle<TextFace.Sans>.label
    /// A card of one title line, the room a skeleton card stands in.
    public static let oneLine = 2 * headLeading + BoardCardMeasure.title.lineHeight + BoardCardMeasure.between + BoardCardMeasure.foot.lineHeight
    /// The skeleton cards a column shows while the board is first read: the widths of the bars where a title and a claim will be.
    static let skeletonWords: [(title: Double, foot: Double)] = [(150, 64), (120, 80), (170, 56)]
    /// How many cards a column draws at first, and draws more by: a page's worth, however many it holds.
    public static let drawn = 50
    /// The claim's bar, lower than a title's as a detail's is.
    static let footBar = 8.0

    /// Each column's width in a board `width` wide holding `count`: their share of the room inside its inset, no less than the least
    /// (the board then scrolls sideways) and no more than the most.
    public static func columnWidth(_ width: Double, count: Int) -> Double {
        guard count > 0 else { return columnLeast }
        let room = width - 2 * inset - Double(count - 1) * columnGap
        return min(columnMost, max(columnLeast, room / Double(count)))
    }
}

/// A channel's board (``BoardShows``): its columns side by side, each its head (a list's group head: its name and, once every card of
/// it is read, its count) over its cards (``BoardTile``) in a list of its own that scrolls; where the columns take more than the
/// board's width they keep their least and the board scrolls sideways. A column whose cards may follow on pages not read yet says no
/// count; each draws a page of cards at a time, and the column the pages read end in asks for the next (``onMore``) as the person
/// scrolls its end into sight or presses Show More, never by itself (``BoardColumn``). While first read, each column shows
/// skeleton cards; empty, it says what to do; failed, why, with Try Again where asking again may mend it; a later read that failed
/// while columns are held is said in a banner over them. Clicking a card opens its thread; its menu (⋯ over its title's end under
/// the pointer, and a right-click) offers what the person may do with its task. Laid by arithmetic, mirrored right to left.
@MainActor
public final class BoardView: NSView {
    public var look: Look {
        didSet { relook() }
    }

    /// A card clicked: its thread opens.
    public var onOpen: @MainActor (String) -> Void = { _ in }
    /// An item of a card's menu chosen.
    public var onOffer: @MainActor (String, TaskOffer) -> Void = { _, _ in }
    /// Ask Again, or Discard, pressed on a card whose write failed.
    public var onAgain: @MainActor (String) -> Void = { _ in }
    public var onDiscard: @MainActor (String) -> Void = { _ in }
    /// The next page asked: the column the pages read end in was scrolled to its end, or its Show More pressed.
    public var onMore: @MainActor () -> Void = {}
    /// Try Again pressed where a read of the board failed.
    public var onTryAgain: @MainActor () -> Void = {}

    package let scroll: QuietScrollView
    package private(set) var columns: [BoardColumn] = []
    package private(set) var state: EmptyState?
    package private(set) var banner: Banner?
    package private(set) var shows: BoardShows?
    package private(set) var chosen: String?
    private let holder = Holder()
    /// The direction the columns were last scrolled to where they start in, and whether they then scrolled sideways: another
    /// direction, or columns that come to scroll sideways where they fitted, scroll them there again; a person's scroll is kept
    /// otherwise, as a column comes or goes or the window is resized.
    private var started: (direction: NSUserInterfaceLayoutDirection, sideways: Bool)?
    private let titleFont: TitleFont

    public init(look: Look, titleFont: TitleFont) {
        self.look = look
        self.titleFont = titleFont
        scroll = QuietScrollView(look: look, bothWays: true)
        super.init(frame: .zero)
        scroll.documentView = holder
        addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override public var isFlipped: Bool {
        true
    }

    /// The board as `shows` says, `chosen` the card of the thread open: only what changed is made again.
    public func show(_ shows: BoardShows, chosen: String?) {
        if shows != self.shows {
            switch shows {
            case let .reading(heads):
                lay(heads.map { BoardColumnFacts(id: $0.said, title: $0.said, glyph: $0.glyph, tiles: []) }, reading: true)
                say(nil)
                warn(nil)
            case let .columns(facts, failed):
                lay(facts, reading: false)
                say(nil)
                warn(failed)
            case .empty:
                lay([], reading: false)
                say(.empty)
                warn(nil)
            case let .failed(error):
                lay([], reading: false)
                say(.failed(error))
                warn(nil)
            }
            self.shows = shows
            needsLayout = true
        }
        if chosen != self.chosen {
            self.chosen = chosen
            for column in columns {
                column.choose(chosen)
            }
        }
    }

    /// What the board says, column by column: its name, its count once every card of it is read, and the cards it draws, one from
    /// the next by a semicolon (``BoardTileFacts/said``), then Show More or Not loaded yet where its foot says it; or, in place of
    /// columns, "reading", or what it says.
    package var said: [String] {
        switch shows {
        case nil: []
        case .reading?: ["reading"]
        case .empty?: [BoardWords.empty]
        case .failed?: [BoardWords.failed]
        case let .columns(columns, _)?:
            zip(columns, self.columns).map { facts, column in
                let head = facts.title + (facts.more ? "" : " \(facts.tiles.count)")
                let feet = [(column.more as NSView, BoardWords.showMore), (column.notLoaded, BoardWords.notLoadedYet)].filter { !$0.0.isHidden }.map(\.1)
                let said = column.tiles.map(\.facts.said) + feet
                return said.isEmpty ? head : head + ": " + said.joined(separator: "; ")
            }
        }
    }

    /// The tile of thread `id`, wherever it stands.
    package func tile(_ id: String) -> BoardTile? {
        columns.lazy.flatMap(\.tiles).first { $0.facts.id == id }
    }

    /// Each column of `facts` shown, one already shown kept where its id is the same, in their order.
    private func lay(_ facts: [BoardColumnFacts], reading: Bool) {
        let kept = Dictionary(columns.map { ($0.facts.id, $0) }, uniquingKeysWith: { first, _ in first })
        let next = facts.enumerated().map { index, facts in
            let column = kept[facts.id] ?? made()
            column.show(facts, reading: reading, saysSlow: index == 0)
            column.choose(chosen)
            return column
        }
        for gone in columns where !next.contains(where: { $0 === gone }) {
            gone.removeFromSuperview()
        }
        columns = next
    }

    private func made() -> BoardColumn {
        let column = BoardColumn(board: self, look: look)
        column.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        holder.addSubview(column)
        return column
    }

    /// What the board says in place of columns, made again only when that changes.
    private enum Said: Equatable {
        case empty
        case failed(SailError)
    }

    private var saying: Said?

    private func say(_ what: Said?) {
        guard what != saying else { return }
        saying = what
        state?.removeFromSuperview()
        let words: (title: String, body: String, again: Bool)? = switch what {
        case nil: nil
        case .empty?: (BoardWords.empty, BoardWords.emptyBody, false)
        case let .failed(error)?: (BoardWords.failed, error.description, error.mayTryAgain)
        }
        state = words.map { said in
            let again = said.again ? Kit.EmptyAction(SailAPI.Said.tryAgain) { [weak self] in self?.tryAgain(nil) } : nil
            let made = EmptyState(title: said.title, body: said.body, action: again, look: look, titleFont: titleFont)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            return made
        }
    }

    /// The banner over the columns saying why a later read of the board failed, made again only when that changes.
    private var warned: SailError?

    private func warn(_ error: SailError?) {
        guard error != warned else { return }
        warned = error
        banner?.leave()
        banner = error.map { error in
            let again = error.mayTryAgain ? SailButton(SailAPI.Said.tryAgain, kind: .secondary, size: .small, look: look, target: self, action: #selector(tryAgain(_:))) : nil
            let made = Banner(.error, title: BoardWords.readFailed, line: error.description, action: again, look: look)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            made.arrived()
            return made
        }
    }

    @objc private func tryAgain(_: Any?) {
        onTryAgain()
    }

    private func relook() {
        scroll.look = look
        state?.look = look
        banner?.look = look
        for column in columns {
            column.look = look
        }
        needsDisplay = true
    }

    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view: NSView in columns + [state, banner].compactMap(\.self) {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    override public func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), height = Double(bounds.height), inset = BoardMeasure.inset
        var top = 0.0
        if let banner {
            let wide = max(width - 2 * inset, 0)
            banner.frame = NSRect(x: inset, y: inset, width: wide, height: banner.height(width: wide))
            top = Double(banner.frame.maxY)
        }
        scroll.frame = NSRect(x: 0, y: top, width: width, height: max(height - top, 0))
        let count = columns.count, column = BoardMeasure.columnWidth(width, count: count)
        let wide = max(width, 2 * inset + Double(count) * column + Double(max(count - 1, 0)) * BoardMeasure.columnGap)
        let tall = Double(scroll.contentSize.height)
        holder.frame = NSRect(x: 0, y: 0, width: wide, height: tall)
        let sideways = wide > width
        if started.map({ $0.direction != userInterfaceLayoutDirection || sideways && !$0.sideways }) ?? true { showFirstColumn() }
        started = (userInterfaceLayoutDirection, sideways)
        for (index, view) in columns.enumerated() {
            let x = inset + Double(index) * (column + BoardMeasure.columnGap)
            let place = NSRect(x: x, y: 0, width: column, height: tall)
            view.frame = userInterfaceLayoutDirection == .rightToLeft ? NSRect(x: wide - Double(place.maxX), y: 0, width: column, height: tall) : place
        }
        if let state { state.centre(in: bounds, widest: EmptyState.column) }
    }

    /// The columns scrolled sideways to where they start in the reading direction: right to left, their right end.
    private func showFirstColumn() {
        let start = userInterfaceLayoutDirection == .rightToLeft ? max(Double(holder.frame.width) - Double(scroll.contentSize.width), 0) : 0
        scroll.contentView.scroll(to: NSPoint(x: start, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// What the columns hold, flipped so they stand from the top.
    private final class Holder: NSView {
        override var isFlipped: Bool {
            true
        }
    }
}

/// A column of the board: its head, its cards in a list of their own that scrolls, a card's gap apart, and at its foot what is
/// left: Show More while it holds cards not drawn yet, or while the next page may hold more of it; Not loaded yet while the pages read
/// reach none of it. It draws at most ``BoardMeasure/drawn`` cards past those it drew, however many it holds; scrolling its end into
/// sight, or Show More, draws a page more, and once all it holds are drawn, asks for the next page. A layout or a resize asks for
/// nothing. Skeleton cards while the board is first read. VoiceOver hears it as a group named as its head.
@MainActor
package final class BoardColumn: NSView {
    var look: Look {
        didSet {
            head?.look = look
            scroll.look = look
            more.look = look
            for skeleton in skeletons {
                skeleton.look = look
            }
            slow?.look = look
            for tile in tiles {
                tile.look = look
            }
            notLoaded.attributedStringValue = Self.notLoadedWords(look)
        }
    }

    package private(set) var facts = BoardColumnFacts(id: "", title: "", tiles: [])
    package private(set) var head: BoardHead?
    package let scroll: QuietScrollView
    /// The cards drawn: the first ``drawn`` it holds.
    package private(set) var tiles: [BoardTile] = []
    package private(set) var skeletons: [Skeleton] = []
    /// The one line a slow first read adds under its skeleton cards, in the board's first column alone: the board is one region.
    package private(set) var slow: SlowLine?
    /// Show More, at its foot.
    package let more: SailButton
    /// Not loaded yet, at its foot, its words where a card's start; Show More's words stand there too.
    package let notLoaded: NSTextField
    /// How many of its cards it draws.
    package private(set) var drawn = BoardMeasure.drawn
    private var reading = false
    private let stack = Stack()
    private weak var board: BoardView?
    /// Where the list stood when last told: a scroll moves it, a resize does not.
    private var scrolledTo = 0.0

    init(board: BoardView, look: Look) {
        self.board = board
        self.look = look
        scroll = QuietScrollView(look: look)
        more = SailButton(BoardWords.showMore, kind: .quiet, size: .small, look: look, target: nil, action: nil)
        notLoaded = NSTextField(labelWithAttributedString: Self.notLoadedWords(look))
        super.init(frame: .zero)
        more.target = self
        more.action = #selector(showMore(_:))
        scroll.documentView = stack
        scroll.contentView.postsBoundsChangedNotifications = true
        stack.addSubview(more)
        stack.addSubview(notLoaded)
        addSubview(scroll)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    private static func notLoadedWords(_ look: Look) -> NSAttributedString {
        Draw.text(BoardWords.notLoadedYet, .interface(.small), look.textTertiary)
    }

    /// The column as `facts` say, skeleton cards in place of cards while `reading`, with the board's one slow line under them where
    /// `saysSlow`: a card already drawn kept, and told only what changed; laid out again only when something did. Read, its
    /// skeleton goes at once, its room with it, and its cards fade in where it showed (``Motion/arrive(_:after:shown:)``).
    func show(_ facts: BoardColumnFacts, reading: Bool, saysSlow: Bool = false) {
        guard facts != self.facts || reading != self.reading || head == nil else { return }
        let count = facts.more || reading ? nil : facts.tiles.count
        if head == nil || facts.title != self.facts.title || facts.glyph != self.facts.glyph || facts.more != self.facts.more || facts.tiles.count != self.facts.tiles.count
            || reading != self.reading
        {
            head?.removeFromSuperview()
            let made = BoardHead(facts.title, glyph: facts.glyph, count: count, look: look)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            head = made
            setAccessibilityLabel(made.accessibilityLabel())
        }
        if reading != self.reading {
            if !reading { Motion.arrive(stack, after: nil, shown: skeletons.contains(where: \.shown)) }
            skeletons.forEach { $0.removeFromSuperview() }
            slow?.removeFromSuperview()
            slow = reading && saysSlow ? SlowLine(BoardWords.waitingOn, look: look) : nil
            slow.map(stack.addSubview)
            skeletons = reading ? BoardMeasure.skeletonWords.enumerated().flatMap { index, words in
                [Skeleton(width: words.title, look: look), Skeleton(width: words.foot, height: BoardMeasure.footBar, look: look)].map { bar in
                    bar.row = index
                    return bar
                }
            } : []
            skeletons.forEach(stack.addSubview)
            setAccessibilityValue(reading ? BoardWords.reading : nil)
        }
        self.facts = facts
        self.reading = reading
        draw()
    }

    /// The first ``drawn`` cards drawn, each kept where it was drawn before, those no longer among them let go; and its foot.
    private func draw() {
        let kept = Dictionary(tiles.map { ($0.facts.id, $0) }, uniquingKeysWith: { first, _ in first })
        let next = facts.tiles.prefix(drawn).map { tile in
            guard let held = kept[tile.id] else { return made(tile) }
            held.show(tile)
            return held
        }
        let staying = Set(next.map { ObjectIdentifier($0) })
        for gone in tiles where !staying.contains(ObjectIdentifier(gone)) {
            gone.removeFromSuperview()
        }
        tiles = next
        more.isHidden = reading || !(facts.tiles.count > drawn || facts.asks)
        notLoaded.isHidden = reading || !(facts.more && facts.tiles.isEmpty && !facts.asks)
        needsLayout = true
    }

    private func made(_ facts: BoardTileFacts) -> BoardTile {
        let tile = BoardTile(facts, look: look)
        tile.board = board
        tile.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        tile.card.chosen = facts.id == board?.chosen
        stack.addSubview(tile)
        return tile
    }

    /// The card of thread `id` chosen, none where it holds none.
    func choose(_ id: String?) {
        for tile in tiles {
            tile.card.chosen = tile.facts.id == id
        }
    }

    /// Whether its foot is in sight, as laid out now.
    var endInSight: Bool {
        Double(stack.frame.height) <= Double(scroll.documentVisibleRect.maxY) + Look.hairline
    }

    /// Show More: a page more of the cards it holds drawn, or once all are, the next page asked.
    @objc package func showMore(_: Any?) {
        if facts.tiles.count > drawn {
            drawn += BoardMeasure.drawn
            draw()
        } else if facts.asks {
            board?.onMore()
        }
    }

    /// Scrolled, its end in sight shows more, as Show More does; moved by a resize or a layout, nothing.
    @objc private func scrolled(_: Notification) {
        let to = Double(scroll.contentView.bounds.minY)
        guard to != scrolledTo else { return }
        scrolledTo = to
        if endInSight, !more.isHidden { showMore(nil) }
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view: NSView in tiles + [head, more, notLoaded].compactMap(\.self) {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), height = Double(bounds.height), top = BoardMeasure.head
        head?.frame = NSRect(x: 0, y: 0, width: width, height: top)
        scroll.frame = NSRect(x: 0, y: top, width: width, height: max(height - top, 0))
        var y = 0.0
        for tile in tiles {
            let tall = tile.height(at: width)
            tile.frame = NSRect(x: 0, y: y, width: width, height: tall)
            y += tall + BoardMeasure.cardGap
        }
        for index in stride(from: 0, to: skeletons.count - 1, by: 2) {
            layBars(skeletons[index], skeletons[index + 1], top: y, width: width)
            y += BoardMeasure.oneLine + BoardMeasure.cardGap
        }
        if let slow {
            let size = slow.intrinsicContentSize, wide = min(Double(size.width), max(width - 2 * BoardMeasure.headLeading, 0))
            let x = userInterfaceLayoutDirection == .rightToLeft ? width - BoardMeasure.headLeading - wide : BoardMeasure.headLeading
            slow.frame = NSRect(x: x, y: y, width: wide, height: Double(size.height))
            y += Double(size.height) + BoardMeasure.cardGap
        }
        for foot in [more, notLoaded] as [NSView] where !foot.isHidden {
            let size = foot.intrinsicContentSize, quiet = foot === more ? ButtonSize.small.padding + Look.hairline : 0
            let wide = foot === more ? Double(size.width) : max(width - BoardMeasure.headLeading, 0)
            let box = NSRect(x: BoardMeasure.headLeading - quiet, y: y, width: wide, height: Double(size.height))
            let place = foot === more ? foot.frame(forAlignmentRect: box) : box
            foot.frame = userInterfaceLayoutDirection == .rightToLeft ? NSRect(x: width - Double(place.maxX), y: Double(place.minY), width: Double(place.width), height: Double(place.height)) : place
            y += Double(size.height) + BoardMeasure.cardGap
        }
        stack.frame = NSRect(x: 0, y: 0, width: width, height: max(y - BoardMeasure.cardGap, 0))
    }

    /// A skeleton card's bars where its title's first line and its claim will be, in a card's room `width` wide from `top`.
    private func layBars(_ title: Skeleton, _ foot: Skeleton, top: Double, width: Double) {
        let inset = BoardMeasure.headLeading
        let footTop = top + BoardMeasure.oneLine - inset - BoardCardMeasure.foot.lineHeight
        for (bar, line, lineTop) in [(title, BoardCardMeasure.title.lineHeight, top + inset), (foot, BoardCardMeasure.foot.lineHeight, footTop)] {
            let size = bar.intrinsicContentSize, wide = min(Double(size.width), max(width - 2 * inset, 0))
            let place = NSRect(x: inset, y: lineTop + (line - Double(size.height)) / 2, width: wide, height: Double(size.height))
            bar.frame = userInterfaceLayoutDirection == .rightToLeft ? NSRect(x: width - Double(place.maxX), y: Double(place.minY), width: wide, height: Double(place.height)) : place
        }
    }

    /// What its cards stand in, flipped so they stand from the top.
    private final class Stack: NSView {
        override var isFlipped: Bool {
            true
        }
    }
}

/// A column's head (SHELL-LOOK-3): its glyph, then its name in sentence case at full weight and, once every card of it is read, its
/// count in the tertiary ink a head's count gap after it, its words where a card's words start; the name cut at its end and said
/// whole on hover where the column is narrow. The glyph says what the name says, so VoiceOver hears the name and the count, as a
/// list's head says them. Mirrored right to left.
@MainActor
package final class BoardHead: NSView {
    var look: Look {
        didSet { needsDisplay = true }
    }

    package let title: String
    package let glyph: StatusGlyph?
    package let count: Int?

    package init(_ title: String, glyph: StatusGlyph?, count: Int?, look: Look) {
        self.title = title
        self.glyph = glyph
        self.count = count
        self.look = look
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(count.map { "\(title), \($0)" } ?? title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    private var nameWords: NSAttributedString {
        Draw.text(title, .interface(BoardMeasure.headName), look.text)
    }

    private var countWords: NSAttributedString? {
        count.map { Draw.text("\($0)", .interface(BoardMeasure.headCount), look.textTertiary) }
    }

    /// Where its name starts: past its glyph and a row's inner gap where it has one.
    private var nameStart: Double {
        BoardMeasure.headLeading + (glyph == nil ? 0 : StatusGlyph.side + RowStyle.gap)
    }

    /// Its name as drawn: whole, or cut at its end before its count and the column's end.
    package var fittedName: NSAttributedString {
        let counted = countWords.map { Double($0.size().width) + HeadCell.countGap } ?? 0
        return nameWords.cut(to: Double(bounds.width) - nameStart - counted - BoardMeasure.headLeading, .byTruncatingTail)
    }

    /// Where its glyph is drawn: on whole points, centred in its height, mirrored right to left.
    package var glyphFrame: NSRect? {
        glyph.map { _ in reading(NSRect(x: BoardMeasure.headLeading, y: ((Double(bounds.height) - StatusGlyph.side) / 2).rounded(.down), width: StatusGlyph.side, height: StatusGlyph.side)) }
    }

    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        tip = fittedName.length < nameWords.length ? title : nil
    }

    override package func draw(_: NSRect) {
        if let glyph, let box = glyphFrame { Draw.status(glyph, in: box, look: look) }
        let name = fittedName, height = Double(bounds.height), style = BoardMeasure.headName
        let baseline = TwoLineRowCell.baseline(top: ((height - style.lineHeight) / 2).rounded(.down), style)
        Draw.line(name, x: Double(reading(NSRect(x: nameStart, y: 0, width: Double(name.size().width), height: 0)).minX), baseline: baseline)
        guard let count = countWords else { return }
        let start = nameStart + Double(name.size().width) + HeadCell.countGap
        Draw.line(count, x: Double(reading(NSRect(x: start, y: 0, width: Double(count.size().width), height: 0)).minX), baseline: baseline)
    }
}

/// A card of the board with what it does: the approved ``BoardCard``, which opens the thread; its menu (``TaskOffer``), on ⋯ over
/// the end of its title's first line, before its glyph where it has one, which stays in sight while the pointer is over it, backed in the card's own fill as a row's actions are, and on a
/// right-click; dimmed and offering nothing while a write of it is under way; and under it, a write that failed, as a new thread's
/// row says one: refused, in the server's words with Discard; or not known, with Ask Again.
@MainActor
package final class BoardTile: NSView {
    var look: Look {
        didSet {
            card.look = look
            note?.look = look
            more.look = look
            menus()
        }
    }

    package private(set) var facts: BoardTileFacts
    package private(set) var card: BoardCard
    package let more: SailButton
    package private(set) var note: Banner?
    weak var board: BoardView?
    private let actions = RowActions()
    /// Where its ⋯ stands, shown or not.
    package var menuFrame: NSRect {
        actions.frame
    }
    private var hover: Hover?

    package init(_ facts: BoardTileFacts, look: Look) {
        self.facts = facts
        self.look = look
        card = BoardCard(facts.card, look: look, target: nil, action: nil)
        more = SailButton(icon: .more, label: "More", size: .small, look: look, target: MenuOpener.shared, action: #selector(MenuOpener.open(_:)))
        super.init(frame: .zero)
        actions.set([more], note: nil)
        addSubview(card)
        addSubview(actions)
        hover = Hover(over: self, moves: true) { [weak self] in self?.showMore() }
        prepare()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The tile as `facts` say: its card made again only where it says something else.
    func show(_ facts: BoardTileFacts) {
        guard facts != self.facts else { return }
        let before = self.facts
        self.facts = facts
        if facts.card != before.card {
            let chosen = card.chosen
            card.removeFromSuperview()
            card = BoardCard(facts.card, look: look, target: nil, action: nil)
            card.chosen = chosen
            addSubview(card, positioned: .below, relativeTo: actions)
        }
        prepare()
    }

    /// Its card's press, pending state and menu, its note, and its ⋯, as its facts say.
    private func prepare() {
        card.target = self
        card.action = #selector(open(_:))
        card.isEnabled = !facts.pending
        card.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        menus()
        note?.removeFromSuperview()
        note = facts.outcome.map { outcome in
            let made: Banner = switch outcome {
            case let .refused(words):
                Banner(.error, title: words, bold: false, action: button(ThreadWords.discard, #selector(discard(_:))), look: look)
            case .unconfirmed:
                Banner(.warning, title: BoardWords.notConfirmed, line: BoardWords.notKnown, action: button(ThreadWords.askAgain, #selector(again(_:))), look: look)
            }
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            return made
        }
        showMore()
        needsLayout = true
    }

    /// Its card's right-click menu and ⋯'s, in the look: what the person may do with the task; none while a write of it is under
    /// way or it offers nothing. As a list's row offers its actions, VoiceOver hears the card as it says itself and is offered the same
    /// items as its actions, and its menu.
    private func menus() {
        let offered = facts.pending ? [] : TaskOffer.actions(facts.offers) { [weak self] offer in
            guard let self else { return }
            board?.onOffer(facts.id, offer)
        }
        let menu = offered.isEmpty ? nil : RowMenu(offered, look: look)
        card.menu = menu
        more.menu = menu
        card.setAccessibilityLabel(facts.voice)
        card.setAccessibilityCustomActions(offered.map { action in
            let run = Run(action)
            return NSAccessibilityCustomAction(name: action.title) {
                MainActor.assumeIsolated { run.go(nil) }
                return true
            }
        })
    }

    private func button(_ title: String, _ action: Selector) -> SailButton {
        SailButton(title, kind: .secondary, size: .small, look: look, target: self, action: action)
    }

    /// ⋯ shown while the pointer is over the tile and its menu offers something, backed in the card's fill as it is drawn now.
    private func showMore() {
        actions.isHidden = hover?.inside != true || more.menu == nil
        actions.backing = card.paint.fill.map { look.surface.blended(toward: $0.rgb, by: $0.alpha) } ?? look.surface
    }

    @objc private func open(_: Any?) {
        board?.onOpen(facts.id)
    }

    @objc private func again(_: Any?) {
        board?.onAgain(facts.id)
    }

    @objc private func discard(_: Any?) {
        board?.onDiscard(facts.id)
    }

    /// Its height `width` wide: its card's, and its note's under it.
    package func height(at width: Double) -> Double {
        card.height(at: width) + (note.map { BoardMeasure.cardGap + $0.height(width: width) } ?? 0)
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view: NSView in [card, actions, note].compactMap(\.self) {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let width = Double(bounds.width), tall = card.height(at: width)
        card.frame = NSRect(x: 0, y: 0, width: width, height: tall)
        if let note { note.frame = NSRect(x: 0, y: tall + BoardMeasure.cardGap, width: width, height: note.height(width: width)) }
        let inset = BoardMeasure.headLeading, wide = actions.fittingWidth + RowActions.backingRoom, line = BoardCardMeasure.title.lineHeight
        let end = width - inset - card.glyphRoom
        let high = max(actions.fittingHeight, line), place = NSRect(x: end - wide, y: inset + (line - high) / 2, width: wide, height: high)
        actions.frame = userInterfaceLayoutDirection == .rightToLeft ? NSRect(x: width - Double(place.maxX), y: Double(place.minY), width: wide, height: high) : place
    }
}
