import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// A channel's threads: its header (``ChannelHeader``), and under it its threads as two-line rows
/// (``TwoLineRowCell``), newest activity first, the one open chosen. Before the first are read,
/// skeleton rows; with none, that there are none; a read that failed, why, with Try Again where
/// asking again may mend it. While older threads are left to read, a quiet row at the list's end
/// reads them when chosen; a read of the list that failed with rows held (an older page, or the
/// first again after a break) is said in that row under them, and choosing it asks again. The
/// header's room is kept whatever it shows, so nothing under it moves as the list comes, changes
/// or fails; a hairline runs down its trailing edge, mirrored right to left.
@MainActor
package final class ThreadsPane: NSView {
    /// What the list shows.
    package enum Body: Equatable {
        /// Nothing is read yet.
        case loading
        /// The rows, whether older ones are left to read, and the failure of the last read of them.
        case rows([ThreadRowFacts], more: Bool, failed: SailError?)
        /// The channel holds no thread.
        case empty
        /// No channel is the person's.
        case noChannels
        /// The read failed: its words, and whether asking again may mend it.
        case failed(SailError)
    }

    /// What the header says: the channel, its members, how the connection stands, and whether New Thread can start one (the store
    /// still asks the server).
    package struct Head: Equatable {
        let id: String
        let name: String
        let members: ChannelMembers
        let connection: ChannelConnection
        let starts: Bool
        /// Whether Add People is offered among the members: they are read, and the store still asks the server.
        let adds: Bool
    }

    /// The row at the list's end that reads older threads.
    static let more = "\u{0}more"
    static let older = "Show older threads", readFailed = "Threads could not be read. Try again."
    static let empty = "No threads yet", noChannels = "No channels yet", failed = "Sail can’t list the threads"

    /// A thread chosen; the row that reads older threads chosen; Try Again, or Sign In Again where
    /// the sign-in ended, pressed; New Thread pressed.
    var onChoose: @MainActor (ThreadRowFacts.Key) -> Void = { _ in }
    /// What the row of a thread not started offers, pressed: Ask Again for one that may be started, Discard for one that was
    /// not.
    var onOffer: @MainActor (ClientID, ThreadRowFacts.Offer) -> Void = { _, _ in }
    var onMore: @MainActor () -> Void = {}
    var onTryAgain: @MainActor () -> Void = {}
    var onNewThread: @MainActor () -> Void = {}
    /// Add People chosen among the members.
    var onAddPeople: @MainActor () -> Void = {}

    var look: Look {
        didSet { relook() }
    }

    package let list: SailList
    package let scroll: QuietScrollView
    let skeleton: SkeletonRows
    package private(set) var header: ChannelHeader?
    /// What the list's place says instead of rows: none, empty, no channels, or a failure.
    package private(set) var state: EmptyState?
    package private(set) var body: Body?
    /// The title of what says why there are no rows, while it shows.
    private var stated: String?
    private var head: Head?
    package private(set) var drawn: [String: TwoLineRow] = [:]
    /// What each row drawn is of, by the id the list knows it by.
    private var keys: [String: ThreadRowFacts.Key] = [:]
    private var offers: [String: ThreadRowFacts.Offer] = [:]
    private var drawing = false
    private let mono: LabelFont
    private let titleFont: TitleFont

    init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        list = SailList(rowStyle: .list, look: look, mono: mono)
        scroll = QuietScrollView(look: look)
        skeleton = SkeletonRows(look: look, kind: .threads)
        super.init(frame: .zero)
        list.actionsOver = \.surface
        scroll.documentView = list
        skeleton.isHidden = true
        for view in [scroll, skeleton] as [NSView] {
            addSubview(view)
        }
        list.onChoose = { [weak self] id in
            guard let self, !drawing, let id else { return }
            if id == Self.more { return onMore() }
            if let key = keys[id] { onChoose(key) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    /// The header for `head`: made again for another channel, else told only what changed.
    func show(_ head: Head?) {
        guard head != self.head else { return }
        if head?.id != self.head?.id || head?.name != self.head?.name {
            header?.removeFromSuperview()
            header = head.map { head in
                let made = ChannelHeader(name: head.name, members: head.members, connection: head.connection, look: look, mono: mono) { [weak self] in self?.onNewThread() }
                made.members.onAddPeople = { [weak self] in self?.onAddPeople() }
                addSubview(made)
                return made
            }
        } else if let head {
            header?.members.members = head.members
            header?.connection = head.connection
            header?.needsLayout = true
        }
        header?.newThread.isEnabled = head?.starts == true
        header?.members.adds = head?.adds == true
        self.head = head
        needsLayout = true
    }

    /// The list as `body` says, `chosen` the thread chosen: only rows that changed are made again.
    func show(_ body: Body, chosen: String?) {
        if body != self.body {
            drawing = true
            defer { drawing = false }
            let rows: [ThreadRowFacts]
            var tail: SailList.Item?
            if case let .rows(shown, more, failed) = body {
                rows = shown
                if more || failed != nil { tail = moreItem(failed: failed != nil) }
            } else {
                rows = []
            }
            let changed = Set(rows.filter { row in drawn[row.id].map { $0 != row.row } ?? false }.map(\.id)).union(drawnTail(body) == drawnTail(self.body) ? [] : [Self.more])
            drawn = Dictionary(rows.map { ($0.id, $0.row) }, uniquingKeysWith: { first, _ in first })
            keys = Dictionary(rows.map { ($0.id, $0.key) }, uniquingKeysWith: { first, _ in first })
            offers = Dictionary(rows.compactMap { row in row.offer.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
            list.apply(rows.map { .item(item($0.id, $0.row)) } + (tail.map { [.item($0)] } ?? []), changed: changed)
            skeleton.isHidden = body != .loading
            say(body)
            self.body = body
            needsLayout = true
        }
        choose(chosen)
    }

    /// The thread `id` chosen in the list, nil none, as the store has it open: told to no one.
    func choose(_ id: String?) {
        guard list.chosen != id else { return }
        drawing = true
        defer { drawing = false }
        list.select(id)
    }

    /// What the list says, row by row: each thread's title, ", new" after one unread, and the
    /// row that reads older threads; or, in place of rows, what says why there are none.
    package var said: [String] {
        if let stated { return [stated] }
        return list.entries.compactMap { entry in
            guard case let .item(item) = entry else { return nil }
            return drawn[item.id]?.new == true ? item.name + ", new" : item.name
        }
    }

    /// The tail row's words for `body`: none, older to read, or their read failed.
    private func drawnTail(_ body: Body?) -> Bool? {
        guard case let .rows(_, more, failed)? = body, more || failed != nil else { return nil }
        return failed != nil
    }

    private func moreItem(failed: Bool) -> SailList.Item {
        let words = failed ? Self.readFailed : Self.older, look = look, mono = mono
        return SailList.Item(id: Self.more, name: words, voice: words, content: SidebarRowCell(words, lead: .words, look: look, mono: mono))
    }

    /// What the list's place says in place of rows, made again only when that changes.
    private func say(_ body: Body) {
        let said: (icon: LineIcon, title: String, body: String, again: String?)? = switch body {
        case .loading, .rows: nil
        case .empty: (.chat, Self.empty, "", nil)
        case .noChannels: (.chat, Self.noChannels, "", nil)
        case let .failed(error): (.cloudOff, Self.failed, error.description, Self.again(error))
        }
        state?.removeFromSuperview()
        stated = said?.title
        state = said.map { said in
            let again = said.again.map { [SailButton($0, kind: .secondary, look: look, target: self, action: #selector(tryAgain(_:)))] } ?? []
            let made = EmptyState(icon: said.icon, title: said.title, body: said.body, actions: again, look: look, titleFont: titleFont)
            addSubview(made)
            return made
        }
    }

    /// What mends `error`, as a button says it: asking again, signing in again, or nothing here.
    static func again(_ error: SailError) -> String? {
        if error.mayTryAgain { return "Try Again" }
        return error == .signIn(.ended) ? "Sign In Again" : nil
    }

    @objc private func tryAgain(_: Any?) {
        onTryAgain()
    }

    /// The row `id` as its list shows it: with what it offers, the row of a thread not started.
    private func item(_ id: String, _ row: TwoLineRow) -> SailList.Item {
        guard let offer = offers[id], case let .starting(sent)? = keys[id] else { return TwoLineRowCell.item(id: id, row, look: look) }
        let action = SailList.Action(offer == .askAgain ? ThreadWords.askAgain : ThreadWords.discard) { [weak self] in self?.onOffer(sent, offer) }
        return TwoLineRowCell.item(id: id, row, look: look, actions: [action])
    }

    private func relook() {
        scroll.look = look
        skeleton.look = look
        header?.look = look
        state?.look = look
        let rows: [SailList.Entry] = list.entries.map { entry in
            guard case let .item(item) = entry else { return entry }
            if item.id == Self.more { return .item(moreItem(failed: drawnTail(body) == true)) }
            return drawn[item.id].map { .item(self.item(item.id, $0)) } ?? entry
        }
        list.recolour(rows, look: look)
        needsDisplay = true
    }

    /// The list's place: everything under the header's room.
    private var place: NSRect {
        let top = ChannelHeaderMeasure.height
        let leading = userInterfaceLayoutDirection == .rightToLeft ? Look.hairline : 0
        return NSRect(x: leading, y: top, width: max(Double(bounds.width) - Look.hairline, 0), height: max(Double(bounds.height) - top, 0))
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let place = place
        header?.frame = NSRect(x: Double(place.minX), y: 0, width: Double(place.width), height: ChannelHeaderMeasure.height)
        scroll.frame = place
        let rows = list.numberOfRows > 0 ? Double(list.rect(ofRow: list.numberOfRows - 1).maxY) : 0
        list.frame = NSRect(x: 0, y: 0, width: Double(scroll.contentSize.width), height: rows)
        skeleton.frame = NSRect(x: Double(place.minX), y: Double(place.minY), width: Double(place.width), height: Double(SkeletonRows.threadWords.count) * RowStyle.list.height)
        if let state { ChannelsView.centre(state, in: place) }
    }

    override package func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        NSColor(look.separator).setFill()
        let edge = userInterfaceLayoutDirection == .rightToLeft ? 0 : Double(bounds.width) - Look.hairline
        NSRect(x: edge, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }
}

extension ChannelConnection {
    /// The store's connection as a channel's header says it: nothing while it is live, connecting
    /// for the first time or stopped.
    init(_ connection: SessionStore.Connection) {
        switch connection {
        case .live, .connecting, .stopped: self = .live
        case .reconnecting: self = .reconnecting
        case .signedOut: self = .signedOut
        case .needsUpdate: self = .needsUpdate
        }
    }
}

extension SessionStore {
    /// Why nothing can be asked of the server now, as a sheet says it under its field: the connection's word; nil while it asks.
    var closed: String? {
        asks ? nil : ChannelConnection(connection).said ?? ChannelConnection.signedOut.said
    }
}
