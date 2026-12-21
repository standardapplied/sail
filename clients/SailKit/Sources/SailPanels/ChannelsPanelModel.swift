import Foundation
import Observation
import SailAPI
import SailDesign
import SailSession

/// A channel's threads as Home's side panel nests them under it: not read yet, read (with whether older ones are left to read and
/// the failure of the last read of them), or why they could not be read.
public enum ChannelThreads: Equatable, Sendable {
    case loading
    case rows([ThreadRowFacts], more: Bool, failed: SailError?)
    case failed(SailError)
}

/// Home's side panel (DESIGN-SYSTEM.md section 4), fed from the store's change path (``ChannelsView``): each channel as the server
/// lists them, a disclosure row, and under each one shown open its threads (``ordered(_:)``), as many as the person asked to see
/// (``cap`` at first, never fewer than those that need them or run) and Show more while there are more, or the one line that says they load, there are none or why they could not
/// be read; the channel chosen and the thread open in it; and whether New thread and New channel can act. Which channels show open
/// is the person's, kept on this Mac a channel at a time; one never opened or closed shows open while it is chosen, and the channel
/// of the thread open always does. A thread that has sub-threads says how many and, shown open, lists them one level in under it,
/// theirs in turn under them (``Line/child(_:channel:parent:level:)``); which threads show open is the person's too, kept on this
/// Mac. A stream's event that changes none of it re-evaluates none of its rows.
@Observable
@MainActor
public final class ChannelsPanelModel {
    /// A line under the Channels head.
    public enum Line: Equatable, Identifiable, Sendable {
        /// A channel's row: whether its threads show under it.
        case channel(String, ChannelRow, open: Bool)
        /// A thread's row under its channel.
        case thread(ThreadRowFacts, channel: String)
        /// A sub-thread's row under the thread `parent` it was started from, at row level `level`: 2, or 3 for a sub-thread's own.
        case child(ThreadRowFacts, channel: String, parent: String, level: Int)
        /// A line that says something in place of rows, or presses to read more.
        case note(Note)

        public var id: String {
            switch self {
            case let .channel(id, _, _): id
            case let .thread(facts, _), let .child(facts, _, _, _): facts.id
            case let .note(note): note.id
            }
        }
    }

    /// A quiet line: its words, in the error's ink where something failed, and what pressing it does, if anything.
    public struct Note: Equatable, Sendable {
        public enum Press: Equatable, Sendable {
            /// Shows more of the channel's threads, reading older ones where none more are held, or asks again the read of them that
            /// failed.
            case more(String)
            /// Asks again the read of the channel's threads that failed.
            case again(String)
            /// Asks again the read of the person.
            case tryAgain
            case signInAgain
            /// Sends again the person's write to the channel that is not known to have been taken.
            case writeAgain(String)
            /// Lets go of the person's write to the channel that failed.
            case letGo(String)
            /// Sends again the person's mark of the thread that is not known to have been taken.
            case markAgain(String)
            /// Lets go of the person's mark of the thread that failed.
            case letGoMark(String)
            /// Reads the next page of the thread's sub-threads, or asks again the read of them that failed.
            case moreChildren(String)
        }

        public let id: String
        public let words: String
        public let failed: Bool
        public let press: Press?
        /// What pressing it is called, where its words are not.
        public let action: String?
        /// The row level it stands at where it is not a channel's threads' (a channel's or a thread's own note).
        public let level: Int?
        /// It stands for the channel's threads while they are read: a skeleton of them, its words only VoiceOver's.
        public let loading: Bool

        public init(_ id: String, _ words: String, failed: Bool = false, press: Press? = nil, action: String? = nil, level: Int? = nil, loading: Bool = false) {
            self.id = id
            self.words = words
            self.failed = failed
            self.press = press
            self.action = action
            self.level = level
            self.loading = loading
        }
    }

    /// What a channel's ⋯ menu offers (DESIGN-SYSTEM.md section 6, Home; the gallery's S3.5), each a write the server takes (I20) or
    /// what the app does: New thread, Rename, Mark all read, Notifications ▸ (all messages, needs you only, nothing); under Channel
    /// settings Add people, Environment, Pin to top, Archive channel (an admin's); Leave channel.
    public enum ChannelItem: String, CaseIterable, Sendable {
        case newThread, rename, readAll, notifications, notifyAll, notifyNeedsYou, notifyNone, addPeople, environment, pin, archive, leave

        /// The level a Notifications row sets.
        var level: Channel.Notifications? {
            switch self {
            case .notifyAll: .all
            case .notifyNeedsYou: .needsYou
            case .notifyNone: Channel.Notifications.none
            default: nil
            }
        }
    }

    /// What a thread row's ⋯ menu offers: a thread not started may be asked for again or let go; one the server holds marked done
    /// for the person, or open again.
    public enum ThreadItem: String, Sendable {
        case askAgain, discard, markDone, reopen
    }

    /// The threads a channel shows open at first, and how many more Show more shows.
    public static let cap = 5
    /// The defaults key which channels the person opened or closed is kept under.
    public static let openKey = "home.channels.open"
    /// The defaults key whether the Channels section is folded is kept under.
    public static let foldedKey = "home.channels.folded"
    /// The defaults key the threads whose sub-threads the person showed are kept under.
    public static let expandedKey = "home.threads.expanded"
    /// The deepest row level a sub-thread stands at: a sub-thread's own sub-threads (WIRE.md 4r: two levels under a thread).
    public static let deepest = 3

    public private(set) var lines: [Line] = []
    /// The channel chosen, whose place the main surface shows.
    public private(set) var chosen: String?
    /// The row of the thread open in the chosen channel, or of the new thread written in it.
    public private(set) var open: String?
    /// How many times the list was given the keys (``takeKeys()``): each time its list takes them.
    public private(set) var keysAsked = 0
    /// Why New thread does nothing now; nil while it writes one.
    public private(set) var newThreadOff: String? = PanelWords.chooseAChannel
    /// Whether the store asks the server: New channel asks for one, and a channel's row writes a new thread in it and adds
    /// people to it.
    public private(set) var createsChannels = false
    /// The channels shown folded that hold a thread needing the person, and the threads shown folded that hold a sub-thread
    /// needing them, as far as their sub-threads are held: their rows carry the accent's dot.
    public private(set) var needing: Set<String> = []
    /// The threads whose sub-threads show under them now: what the store is asked to list.
    public private(set) var listing: Set<String> = []
    /// The Channels section folded under its head, kept on this Mac.
    public var channelsFolded: Bool {
        didSet { if channelsFolded != oldValue { defaults?.set(channelsFolded, forKey: Self.foldedKey) } }
    }

    @ObservationIgnored public var onChoose: @MainActor (String) -> Void = { _ in }
    /// A thread's row chosen, with its channel's id.
    @ObservationIgnored public var onOpen: @MainActor (ThreadRowFacts.Key, String) -> Void = { _, _ in }
    @ObservationIgnored public var onOffer: @MainActor (ClientID, ThreadRowFacts.Offer) -> Void = { _, _ in }
    /// The channel's threads to be read further: its next page, or again the read that failed.
    @ObservationIgnored public var onMore: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored public var onAgain: @MainActor (Note.Press) -> Void = { _ in }
    /// The channels shown open changed: their threads are to be read.
    @ObservationIgnored public var onOpened: @MainActor () -> Void = {}
    /// The threads whose sub-threads show changed: their sub-threads are to be read.
    @ObservationIgnored public var onListing: @MainActor () -> Void = {}
    @ObservationIgnored public var onNewThread: @MainActor () -> Void = {}
    /// New thread in this channel, from a channel's row: that channel chosen and a new thread written in it.
    @ObservationIgnored public var onNewThreadIn: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored public var onNewChannel: @MainActor () -> Void = {}
    /// Add people to channel `id`, from its row's menu.
    @ObservationIgnored public var onAddPeople: @MainActor (String) -> Void = { _ in }
    /// Channel `id`'s Environment, from its row's menu.
    @ObservationIgnored public var onEnvironment: @MainActor (String) -> Void = { _ in }
    /// A write to a channel the person asked for: its kind and the channel's id.
    @ObservationIgnored public var onWrite: @MainActor (ChannelWrite.Kind, String) -> Void = { _, _ in }
    /// Archive channel chosen: what the app asks first, for the channel's id.
    @ObservationIgnored public var onArchive: @MainActor (String) -> Void = { _ in }
    /// A thread marked done for the person, or open again.
    @ObservationIgnored public var onMark: @MainActor (String, Bool) -> Void = { _, _ in }

    /// Whether the person is an admin, who may archive a channel.
    public var admin = false
    /// The channel whose name is being edited in its row (F2, Rename).
    public private(set) var renaming: String?

    /// The channel the keys stand on, where they stand on a channel's row.
    public var keyedChannel: String? {
        guard let keyed else { return nil }
        return entries.contains { if case let .channel(channel) = $0 { channel.id == keyed } else { false } } ? keyed : nil
    }

    @ObservationIgnored private let defaults: UserDefaults?
    /// Which channels the person opened (true) or closed (false); one not here shows open while it is chosen.
    @ObservationIgnored private var kept: [String: Bool]
    /// How many threads each channel shows, once the person asked for more.
    @ObservationIgnored private var shown: [String: Int] = [:]
    private var entries: [SidebarEntry] = []
    @ObservationIgnored private var threads: [String: ChannelThreads] = [:]
    /// The sub-threads held of each thread, and the threads whose sub-threads the person showed.
    @ObservationIgnored private var children: [String: ThreadChildren] = [:]
    @ObservationIgnored private var expanded: Set<String>
    @ObservationIgnored private var notice: Note?

    /// `defaults` keeps which channels show open; none keeps nothing past the model.
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        kept = defaults?.dictionary(forKey: Self.openKey) as? [String: Bool] ?? [:]
        expanded = Set(defaults?.stringArray(forKey: Self.expandedKey) ?? [])
        channelsFolded = defaults?.bool(forKey: Self.foldedKey) ?? false
    }

    /// Home entered by the person: its list takes the keys.
    public func takeKeys() {
        keysAsked += 1
    }

    /// Its rows as `entries` say them: channel `chosen` the one chosen, and `open` the row of its thread open; under each channel
    /// shown open its `threads`, and under each thread shown open its `children`, the sub-threads held of it; `notice`, where the
    /// person could not be read, in place of every channel's threads.
    public func show(
        _ entries: [SidebarEntry], chosen: String?, open: String?, threads: [String: ChannelThreads], children: [String: ThreadChildren] = [:], notice: Note? = nil
    ) {
        let before = opened
        self.entries = entries
        self.chosen = chosen
        self.open = chosen == nil ? nil : open
        self.threads = threads
        self.children = children
        self.notice = notice
        relay()
        if opened != before { onOpened() }
    }

    /// The threads whose sub-threads the person showed, shown or not now: what is held of each is asked of the store.
    public var showsChildren: Set<String> {
        expanded
    }

    /// Whether thread `id`'s sub-threads show under it.
    public func isExpanded(_ id: String) -> Bool {
        expanded.contains(id)
    }

    /// Thread `id`'s sub-threads shown under it, or put away, as the person asked: kept on this Mac.
    public func setExpanded(_ id: String, _ shows: Bool) {
        guard expanded.contains(id) != shows else { return }
        if shows { expanded.insert(id) } else { expanded.remove(id) }
        defaults?.set(expanded.sorted(), forKey: Self.expandedKey)
        relay()
    }

    /// The row of the thread open in the chosen channel, or of the new thread written in it, alone: what opening a thread changes.
    public func show(open: String?) {
        let open = chosen == nil ? nil : open
        guard open != self.open else { return }
        let before = opened
        self.open = open
        relay()
        if opened != before { onOpened() }
    }

    /// What New thread and New channel offer now.
    public func offer(newThreadOff: String?, createsChannels: Bool) {
        self.newThreadOff = newThreadOff
        self.createsChannels = createsChannels
    }

    /// The person's channels whose threads show under them.
    public var opened: Set<String> {
        Set(entries.compactMap { entry in
            guard case let .channel(channel) = entry, isOpen(channel.id) else { return nil }
            return channel.id
        })
    }

    private func isOpen(_ id: String) -> Bool {
        if id == chosen, open != nil { return true }
        return kept[id] ?? (id == chosen)
    }

    /// A channel's row, by its id: one of the person's, or one being created.
    public struct Row: Equatable, Sendable {
        public let id: String
        public let row: ChannelRow
    }

    /// The channels' rows, in the order the server lists them.
    public var rows: [Row] {
        lines.compactMap { line in
            guard case let .channel(id, row, _) = line else { return nil }
            return Row(id: id, row: row)
        }
    }

    /// The note in place of every channel's threads, or under channel `id`.
    public func note(_ id: String? = nil) -> Note? {
        let wanted = id.map(Self.noteID) ?? Self.noticeID
        return lines.lazy.compactMap { line -> Note? in if case let .note(note) = line, note.id == wanted { note } else { nil } }.first
    }

    /// Each row the keys walk by its words, which typing chooses by (``walked``).
    public var titles: [String: String] {
        Dictionary(lines.compactMap { line in
            switch line {
            case let .channel(id, row, _): (id, row.name)
            case let .thread(facts, _), let .child(facts, _, _, _): (facts.id, facts.row.title)
            case .note: nil
            }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Escape in the list: the keys given back to the main surface.
    @ObservationIgnored public var onLeave: @MainActor () -> Void = {}

    /// The rows the keys walk: every channel the person has, not one being created, and every thread shown.
    public var walked: [String] {
        lines.compactMap { line in
            switch line {
            case let .channel(_, row, _): row.pending ? nil : line.id
            case .thread, .child: line.id
            case .note: nil
            }
        }
    }

    /// The row the keys stand on: the thread open where it shows, else the channel chosen.
    public var keyed: String? {
        open.flatMap { open in walked.contains(open) ? open : nil } ?? chosen
    }

    /// A row chosen, by a click or the keys: a channel chosen, or a thread opened; a channel being created cannot be.
    public func choose(_ id: String) {
        for line in lines where line.id == id {
            switch line {
            case let .channel(_, row, _): return row.pending ? () : onChoose(id)
            case let .thread(facts, channel), let .child(facts, channel, _, _): return onOpen(facts.key, channel)
            case .note: return
            }
        }
    }

    /// The channel `id` shown open, or closed, as the person asked: kept on this Mac, so it stays so whichever channel is chosen.
    /// The channel of the thread open stays open.
    public func setOpen(_ id: String, _ isOpen: Bool) {
        guard !(id == chosen && open != nil && !isOpen) else { return }
        let changes = self.isOpen(id) != isOpen
        kept[id] = isOpen
        defaults?.set(kept, forKey: Self.openKey)
        guard changes else { return }
        relay()
        onOpened()
    }

    /// ← and → on the row the keys stand on: a channel closed or opened; a thread's sub-threads shown or put away; ← on a
    /// thread that shows none goes to what it stands under, its channel or the thread it was started from.
    public func fold(_ isOpen: Bool) {
        guard let keyed else { return }
        for line in lines where line.id == keyed {
            switch line {
            case let .channel(id, _, _): setOpen(id, isOpen)
            case let .thread(facts, _) where facts.children > 0 && isOpen != isExpanded(facts.id),
                 let .child(facts, _, _, _) where facts.children > 0 && isOpen != isExpanded(facts.id):
                setExpanded(facts.id, isOpen)
            case let .thread(_, channel) where !isOpen: onChoose(channel)
            case let .child(_, channel, parent, _) where !isOpen: onOpen(.thread(parent), channel)
            case .thread, .child, .note: break
            }
        }
    }

    /// Channel `id`'s ⋯ menu: New thread, Rename (F2), Mark all read (⇧⌘A), Notifications ▸ with the level in force checked; under
    /// Channel settings, Add people, Environment, Pin to top or Unpin, Archive channel for an admin alone (no one else ever may, so
    /// it is not offered); Leave channel in the danger's ink. The writes, New thread and Add people are off, saying why, while the
    /// store does not ask the server, and a write while one of the channel's is on its way. A key is named only where it fires:
    /// while the list holds the keys.
    public func menu(_ id: String) -> [MenuItem] {
        let channel = sidebarChannel(id)
        let off = rowActionOff, writeOff = off ?? (channel?.outcome == .underWay ? PanelWords.writing : nil)
        let level = channel?.notifications ?? .all
        func row(_ item: ChannelItem, _ title: String, _ icon: Symbol?, key: KeyAction? = nil, off: String? = nil, checked: Bool = false, danger: Bool = false) -> MenuItem {
            .row(MenuChoice(
                item.rawValue, title, icon: icon.map { .symbol($0) }, shortcut: key.flatMap { Keys.said($0, in: [.list]) }, checked: checked, offBecause: off,
                destructive: danger
            ))
        }
        let levels: [MenuItem] = [(ChannelItem.notifyAll, PanelWords.allMessages), (.notifyNeedsYou, PanelWords.needsYouOnly), (.notifyNone, PanelWords.nothing)]
            .map { item, title in row(item, title, nil, off: writeOff, checked: item.level == level) }
        var notifications = MenuChoice(ChannelItem.notifications.rawValue, PanelWords.notifications, icon: .symbol(.bell))
        notifications.submenu = levels
        return [
            row(.newThread, ChannelWords.newThread, .compose, off: off),
            row(.rename, PanelWords.rename, .pencil, key: .rename, off: writeOff),
            row(.readAll, PanelWords.markAllRead, .check, key: .markAllRead, off: writeOff),
            .row(notifications),
            .separator,
            .head(PanelWords.channelSettings),
            row(.addPeople, ChannelWords.addPeople, .addPerson, off: off),
            row(.environment, ChannelPart.environment.said, .configure),
            row(.pin, channel?.pinned == true ? PanelWords.unpin : PanelWords.pin, .pin, off: writeOff),
        ] + (admin ? [row(.archive, PanelWords.archive, .archive, off: writeOff)] : []) + [
            .separator,
            row(.leave, PanelWords.leave, .leave, off: writeOff, danger: true),
        ]
    }

    /// Why a channel row's New thread and Add people do nothing now: the store does not ask the server.
    public var rowActionOff: String? {
        createsChannels ? nil : PanelWords.notReached
    }

    /// The channel `id` as the store lists it.
    private func sidebarChannel(_ id: String) -> SidebarChannel? {
        entries.lazy.compactMap { if case let .channel(channel) = $0, channel.id == id { channel } else { nil } }.first
    }

    /// An item of channel `id`'s ⋯ menu chosen.
    public func act(_ item: ChannelItem, on id: String) {
        if let level = item.level { return onWrite(.notify(level), id) }
        switch item {
        case .newThread: onNewThreadIn(id)
        case .rename: beginRename(id)
        case .readAll: onWrite(.readAll, id)
        case .addPeople: onAddPeople(id)
        case .environment: onEnvironment(id)
        case .pin: onWrite(.pin(sidebarChannel(id)?.pinned != true), id)
        case .archive: if admin { onArchive(id) }
        case .leave: onWrite(.leave, id)
        case .notifications, .notifyAll, .notifyNeedsYou, .notifyNone: break
        }
    }

    /// Channel `id`'s name edited in its row (F2, Rename), where the store asks the server and the channel is listed.
    public func beginRename(_ id: String) {
        guard rowActionOff == nil, let channel = sidebarChannel(id), channel.outcome != .underWay else { return }
        renaming = id
    }

    /// The edit of channel `id`'s name ended: `name` asked for, trimmed, where it is a channel's name and not the one it holds;
    /// nil, or a name that is no channel's, kept as it was.
    public func endRename(_ id: String, _ name: String?) {
        guard renaming == id else { return }
        renaming = nil
        guard let name, let channel = sidebarChannel(id) else { return }
        let kept = ChannelName.kept(name)
        guard !kept.isEmpty, ChannelName.broken(kept) == nil, kept != channel.name else { return }
        onWrite(.rename(kept), id)
    }

    /// A thread row's ⋯ menu: Ask again or Discard for a thread not started; Mark done, or Reopen once done, for one the server
    /// holds, off while a mark of it is on its way.
    public static func menu(_ facts: ThreadRowFacts) -> [MenuItem] {
        guard case .starting = facts.key else {
            let off = facts.marking == .underWay ? PanelWords.writing : nil
            return [facts.done
                ? .row(MenuChoice(ThreadItem.reopen.rawValue, PanelWords.reopen, icon: .symbol(.inbox), offBecause: off))
                : .row(MenuChoice(ThreadItem.markDone.rawValue, PanelWords.markDone, icon: .symbol(.archive), offBecause: off))]
        }
        guard let offer = facts.offer else { return [] }
        return offer == .askAgain
            ? [.row(MenuChoice(ThreadItem.askAgain.rawValue, ThreadWords.askAgain))]
            : [.row(MenuChoice(ThreadItem.discard.rawValue, ThreadWords.discard, destructive: true))]
    }

    /// An item of a thread row's ⋯ menu chosen.
    public func act(_ item: ThreadItem, on facts: ThreadRowFacts) {
        if case let .thread(id) = facts.key {
            guard item == .markDone || item == .reopen, facts.marking != .underWay else { return }
            return onMark(id, item == .markDone)
        }
        guard let offer = facts.offer, case let .starting(sent) = facts.key, offer == (item == .askAgain ? .askAgain : .discard) else { return }
        onOffer(sent, offer)
    }

    /// A note pressed.
    public func press(_ note: Note) {
        guard let press = note.press else { return }
        guard case let .more(id) = press else { return onAgain(press) }
        if case let .rows(rows, more, failed) = threads[id], failed == nil {
            let wanted = count(id) + Self.cap
            shown[id] = wanted
            relay()
            if rows.count < wanted, more { onMore(id) }
        } else {
            onMore(id)
        }
    }

    private func count(_ id: String) -> Int {
        shown[id] ?? Self.cap
    }

    /// What the panel says under its head, line by line, as the drive reads it: each channel's name and, under one open, its threads'
    /// titles, ", new" after one unread, and its notes' words.
    public func said(of channel: String) -> [String] {
        if let notice { return [notice.words] }
        return lines.compactMap { line in
            switch line {
            case .channel: nil
            case let .thread(facts, of) where of == channel: facts.row.new ? facts.row.title + ", new" : facts.row.title
            case let .note(note) where note.id == Self.noteID(channel): note.words
            case .thread, .child, .note: nil
            }
        }
    }

    /// The id of the note under channel `id`, and of the one in place of every channel's threads.
    public static func noteID(_ id: String) -> String {
        "panel.note.\(id)"
    }

    public static let noticeID = "panel.notice"

    /// The id of the note under channel `id` that says how the person's write to it failed.
    public static func writeID(_ id: String) -> String {
        "panel.write.\(id)"
    }

    /// The id of the note under thread `id`'s row that says how the person's mark of it failed.
    public static func markID(_ id: String) -> String {
        "panel.mark.\(id)"
    }

    /// The id of the note under thread `id`'s row that stands for its sub-threads: their skeleton, why they could not be read, or
    /// Show more.
    public static func childrenID(_ id: String) -> String {
        "panel.children.\(id)"
    }

    /// What the panel says under thread `id`, line by line, as the drive reads it: its sub-threads' titles, each after its state's
    /// word where it has one ("Working: Drive steps"), and its note's words.
    public func said(under id: String) -> [String] {
        lines.compactMap { line in
            switch line {
            case let .child(facts, _, parent, _) where parent == id: facts.row.status.map { "\($0.said): \(facts.row.title)" } ?? facts.row.title
            case let .note(note) where note.id == Self.childrenID(id): note.words
            case .channel, .thread, .child, .note: nil
            }
        }
    }

    /// The note that says how a write failed, as other rows say it (``CommandOutcome``): refused, in the server's words with
    /// Discard; not known, with Ask again; none while it is on its way or once it was taken.
    static func outcomeNote(_ outcome: CommandOutcome?, id: String, level: Int, again: Note.Press, letGo: Note.Press) -> [Line] {
        switch outcome {
        case let .refused(words)?: [.note(Note(id, words, failed: true, press: letGo, action: ThreadWords.discard, level: level))]
        case let .unconfirmed(words)?: [.note(Note(id, words, failed: false, press: again, action: ThreadWords.askAgain, level: level))]
        default: []
        }
    }

    private func relay() {
        lines = (notice.map { [.note($0)] } ?? []) + entries.flatMap(lines(of:))
        let flagged = Set(entries.compactMap { entry -> String? in
            guard case let .channel(channel) = entry, channel.needsYou, !isOpen(channel.id) else { return nil }
            return channel.id
        })
        var parents: Set<String> = [], folded: Set<String> = []
        for line in lines {
            guard let facts = line.thread, facts.children > 0 else { continue }
            let nests = if case let .child(_, _, _, level) = line { level < Self.deepest } else { true }
            if isExpanded(facts.id), nests { parents.insert(facts.id) } else if holdsNeed(facts.id) { folded.insert(facts.id) }
        }
        if flagged.union(folded) != needing { needing = flagged.union(folded) }
        guard parents != listing else { return }
        listing = parents
        onListing()
    }

    /// Whether a sub-thread held of thread `id`, or one held of those, needs the person.
    private func holdsNeed(_ id: String) -> Bool {
        (children[id]?.rows ?? []).contains { $0.rank == 0 || holdsNeed($0.id) }
    }

    /// The lines under thread `parent`, a row at `level - 1`, while its sub-threads show: a skeleton of them until they are read;
    /// why they could not be; or their rows, newest made first, each with its own under it, and Show more while more are left.
    private func nested(under parent: ThreadRowFacts, channel: String, level: Int) -> [Line] {
        guard parent.children > 0, isExpanded(parent.id), level <= Self.deepest else { return [] }
        let id = Self.childrenID(parent.id), held = children[parent.id]
        guard let rows = held?.rows else {
            guard let error = held?.failed else { return [.note(Note(id, PanelWords.loading, level: level, loading: true))] }
            let again = error.mayTryAgain
            return [.note(Note(id, SubThreadWords.cannotList, failed: true, press: again ? .moreChildren(parent.id) : nil, action: again ? Said.tryAgain : nil, level: level))]
        }
        let shown = rows.flatMap { facts in
            [Line.child(facts, channel: channel, parent: parent.id, level: level)]
                + Self.outcomeNote(facts.marking, id: Self.markID(facts.id), level: level, again: .markAgain(facts.id), letGo: .letGoMark(facts.id))
                + nested(under: facts, channel: channel, level: level + 1)
        }
        if held?.failed != nil { return shown + [.note(Note(id, PanelWords.readFailed, failed: true, press: .moreChildren(parent.id), level: level))] }
        return shown + (held?.more == true ? [.note(Note(id, SubThreadWords.showMore, press: .moreChildren(parent.id), level: level))] : [])
    }

    private func lines(of entry: SidebarEntry) -> [Line] {
        switch entry {
        case let .creating(clientID, name, unconfirmed):
            return [.channel(clientID.rawValue, ChannelRow(name: name, pending: true, unconfirmed: unconfirmed), open: false)]
        case let .channel(channel):
            let row = ChannelRow(name: channel.name, unread: channel.unread, agentsPaused: channel.agentsPaused, pending: channel.leaving)
            let written = Self.outcomeNote(channel.outcome, id: Self.writeID(channel.id), level: 0, again: .writeAgain(channel.id), letGo: .letGo(channel.id))
            guard isOpen(channel.id) else { return [.channel(channel.id, row, open: false)] + written }
            return [.channel(channel.id, row, open: true)] + written + (notice == nil ? nested(channel.id) : [])
        }
    }

    /// A channel's threads as the panel lists them (DESIGN-SYSTEM.md section 4): those that need the person, then those whose agent
    /// is working, then the rest, each group newest activity first as `rows` come.
    public static func ordered(_ rows: [ThreadRowFacts]) -> [ThreadRowFacts] {
        rows.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
    }

    /// The lines under channel `id`, shown open.
    private func nested(_ id: String) -> [Line] {
        let note = { (words: String, failed: Bool, press: Note.Press?, action: String?) in
            Line.note(Note(Self.noteID(id), words, failed: failed, press: press, action: action))
        }
        switch threads[id] ?? .loading {
        case .loading:
            return [.note(Note(Self.noteID(id), PanelWords.loading, loading: true))]
        case let .failed(error):
            return [note(PanelWords.cannotList, true, error.mayTryAgain ? .again(id) : nil, error.mayTryAgain ? Said.tryAgain : nil)]
        case let .rows(rows, more, failed):
            if rows.isEmpty, !more, failed == nil { return [note(PanelWords.noThreads, false, nil, nil)] }
            let ordered = Self.ordered(rows), urgent = rows.filter { $0.rank < 2 }.count
            let showing = max(count(id), urgent)
            let shown = ordered.prefix(showing).flatMap { facts in
                [Line.thread(facts, channel: id)]
                    + Self.outcomeNote(facts.marking, id: Self.markID(facts.id), level: 1, again: .markAgain(facts.id), letGo: .letGoMark(facts.id))
                    + nested(under: facts, channel: id, level: 2)
            }
            if failed != nil { return shown + [note(PanelWords.readFailed, true, .more(id), nil)] }
            let hidden = rows.count - shown.count
            guard hidden > 0 || more else { return shown }
            return shown + [note(more ? PanelWords.showMore : PanelWords.showMore(hidden), false, .more(id), nil)]
        }
    }
}

extension ChannelsPanelModel.Line {
    /// The thread it is the row of, a channel's own or a sub-thread; nil for a channel's row and a note.
    public var thread: ThreadRowFacts? {
        switch self {
        case let .thread(facts, _), let .child(facts, _, _, _): facts
        case .channel, .note: nil
        }
    }
}

extension ThreadRowFacts {
    /// Where it stands among its channel's rows in Home's side panel: 0 it needs the person, 1 its agent is working, 2 the rest.
    public var rank: Int {
        switch row.status?.glyph {
        case .needsYou?: 0
        case .working?: 1
        default: 2
        }
    }
}
