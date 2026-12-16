import Foundation
import Observation
import SailAPI
import SailControls
import SailDesign
import SailSession

/// A channel's threads as Home's side panel nests them under it: not read yet, read (with whether older ones are left to read and
/// the failure of the last read of them), or why they could not be read.
package enum ChannelThreads: Equatable, Sendable {
    case loading
    case rows([ThreadRowFacts], more: Bool, failed: SailError?)
    case failed(SailError)
}

/// Home's side panel (DESIGN-SYSTEM.md section 4), fed from the store's change path (``ChannelsView``): each channel as the server
/// lists them, a disclosure row, and under each one shown open its threads (``ordered(_:)``), as many as the person asked to see
/// (``cap`` at first, never fewer than those that need them or run) and Show more while there are more, or the one line that says they load, there are none or why they could not
/// be read; the channel chosen and the thread open in it; and whether New thread and New channel can act. Which channels show open
/// is the person's, kept on this Mac a channel at a time; one never opened or closed shows open while it is chosen, and the channel
/// of the thread open always does. A stream's event that changes none of it re-evaluates none of its rows.
@Observable
@MainActor
package final class ChannelsPanelModel {
    /// A line under the Channels head.
    package enum Line: Equatable, Identifiable, Sendable {
        /// A channel's row: whether its threads show under it.
        case channel(String, ChannelRow, open: Bool)
        /// A thread's row under its channel.
        case thread(ThreadRowFacts, channel: String)
        /// A line that says something in place of rows, or presses to read more.
        case note(Note)

        package var id: String {
            switch self {
            case let .channel(id, _, _): id
            case let .thread(facts, _): facts.id
            case let .note(note): note.id
            }
        }
    }

    /// A quiet line: its words, in the error's ink where something failed, and what pressing it does, if anything.
    package struct Note: Equatable, Sendable {
        package enum Press: Equatable, Sendable {
            /// Shows more of the channel's threads, reading older ones where none more are held, or asks again the read of them that
            /// failed.
            case more(String)
            /// Asks again the read of the channel's threads that failed.
            case again(String)
            /// Asks again the read of the person.
            case tryAgain
            case signInAgain
        }

        package let id: String
        package let words: String
        package let failed: Bool
        package let press: Press?
        /// What pressing it is called, where its words are not.
        package let action: String?

        init(_ id: String, _ words: String, failed: Bool = false, press: Press? = nil, action: String? = nil) {
            self.id = id
            self.words = words
            self.failed = failed
            self.press = press
            self.action = action
        }
    }

    /// What a channel's ⋯ menu offers (DESIGN-SYSTEM.md section 6, Home), each wired to what the app does today; the rest of the
    /// approved menu (rename, mark all read, notifications, pin, archive, leave) waits for the server.
    package enum ChannelItem: String, CaseIterable, Sendable {
        case newThread, fold, addPeople, environment
    }

    /// What a thread row's ⋯ menu offers: a thread not started may be asked for again or let go.
    package enum ThreadItem: String, Sendable {
        case askAgain, discard
    }

    /// The threads a channel shows open at first, and how many more Show more shows.
    package static let cap = 5
    /// The defaults key which channels the person opened or closed is kept under.
    package static let openKey = "home.channels.open"
    /// The defaults key whether the Channels section is folded is kept under.
    package static let foldedKey = "home.channels.folded"

    package private(set) var lines: [Line] = []
    /// The channel chosen, whose place the main surface shows.
    package private(set) var chosen: String?
    /// The row of the thread open in the chosen channel, or of the new thread written in it.
    package private(set) var open: String?
    /// How many times the list was given the keys (``takeKeys()``): each time its list takes them.
    package private(set) var keysAsked = 0
    /// Why New thread does nothing now; nil while it writes one.
    package private(set) var newThreadOff: String? = PanelWords.chooseAChannel
    /// Whether the store asks the server: New channel asks for one, and a channel's row writes a new thread in it and adds
    /// people to it.
    package private(set) var createsChannels = false
    /// The channels shown folded that hold a thread needing the person: their rows carry the accent's dot.
    package private(set) var needing: Set<String> = []
    /// The Channels section folded under its head, kept on this Mac.
    package var channelsFolded: Bool {
        didSet { if channelsFolded != oldValue { defaults?.set(channelsFolded, forKey: Self.foldedKey) } }
    }

    @ObservationIgnored var onChoose: @MainActor (String) -> Void = { _ in }
    /// A thread's row chosen, with its channel's id.
    @ObservationIgnored var onOpen: @MainActor (ThreadRowFacts.Key, String) -> Void = { _, _ in }
    @ObservationIgnored var onOffer: @MainActor (ClientID, ThreadRowFacts.Offer) -> Void = { _, _ in }
    /// The channel's threads to be read further: its next page, or again the read that failed.
    @ObservationIgnored var onMore: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onAgain: @MainActor (Note.Press) -> Void = { _ in }
    /// The channels shown open changed: their threads are to be read.
    @ObservationIgnored var onOpened: @MainActor () -> Void = {}
    @ObservationIgnored var onNewThread: @MainActor () -> Void = {}
    /// New thread in this channel, from a channel's row: that channel chosen and a new thread written in it.
    @ObservationIgnored var onNewThreadIn: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onNewChannel: @MainActor () -> Void = {}
    /// Add people to channel `id`, from its row's menu.
    @ObservationIgnored var onAddPeople: @MainActor (String) -> Void = { _ in }
    /// Channel `id`'s Environment, from its row's menu.
    @ObservationIgnored var onEnvironment: @MainActor (String) -> Void = { _ in }

    @ObservationIgnored private let defaults: UserDefaults?
    /// Which channels the person opened (true) or closed (false); one not here shows open while it is chosen.
    @ObservationIgnored private var kept: [String: Bool]
    /// How many threads each channel shows, once the person asked for more.
    @ObservationIgnored private var shown: [String: Int] = [:]
    @ObservationIgnored private var entries: [SidebarEntry] = []
    @ObservationIgnored private var threads: [String: ChannelThreads] = [:]
    @ObservationIgnored private var notice: Note?

    /// `defaults` keeps which channels show open; none keeps nothing past the model.
    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        kept = defaults?.dictionary(forKey: Self.openKey) as? [String: Bool] ?? [:]
        channelsFolded = defaults?.bool(forKey: Self.foldedKey) ?? false
    }

    /// Home entered by the person: its list takes the keys.
    package func takeKeys() {
        keysAsked += 1
    }

    /// Its rows as `entries` say them: channel `chosen` the one chosen, and `open` the row of its thread open; under each channel
    /// shown open its `threads`; `notice`, where the person could not be read, in place of every channel's threads.
    package func show(_ entries: [SidebarEntry], chosen: String?, open: String?, threads: [String: ChannelThreads], notice: Note? = nil) {
        let before = opened
        self.entries = entries
        self.chosen = chosen
        self.open = chosen == nil ? nil : open
        self.threads = threads
        self.notice = notice
        relay()
        if opened != before { onOpened() }
    }

    /// The row of the thread open in the chosen channel, or of the new thread written in it, alone: what opening a thread changes.
    package func show(open: String?) {
        let open = chosen == nil ? nil : open
        guard open != self.open else { return }
        let before = opened
        self.open = open
        relay()
        if opened != before { onOpened() }
    }

    /// What New thread and New channel offer now.
    package func offer(newThreadOff: String?, createsChannels: Bool) {
        self.newThreadOff = newThreadOff
        self.createsChannels = createsChannels
    }

    /// The person's channels whose threads show under them.
    package var opened: Set<String> {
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
    package struct Row: Equatable, Sendable {
        package let id: String
        package let row: ChannelRow
    }

    /// The channels' rows, in the order the server lists them.
    package var rows: [Row] {
        lines.compactMap { line in
            guard case let .channel(id, row, _) = line else { return nil }
            return Row(id: id, row: row)
        }
    }

    /// The note in place of every channel's threads, or under channel `id`.
    package func note(_ id: String? = nil) -> Note? {
        let wanted = id.map(Self.noteID) ?? Self.noticeID
        return lines.lazy.compactMap { line -> Note? in if case let .note(note) = line, note.id == wanted { note } else { nil } }.first
    }

    /// Each row the keys walk by its words, which typing chooses by (``walked``).
    package var titles: [String: String] {
        Dictionary(lines.compactMap { line in
            switch line {
            case let .channel(id, row, _): (id, row.name)
            case let .thread(facts, _): (facts.id, facts.row.title)
            case .note: nil
            }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Escape in the list: the keys given back to the main surface.
    @ObservationIgnored var onLeave: @MainActor () -> Void = {}

    /// The rows the keys walk: every channel the person has, not one being created, and every thread shown.
    package var walked: [String] {
        lines.compactMap { line in
            switch line {
            case let .channel(_, row, _): row.pending ? nil : line.id
            case .thread: line.id
            case .note: nil
            }
        }
    }

    /// The row the keys stand on: the thread open where it shows, else the channel chosen.
    package var keyed: String? {
        open.flatMap { open in walked.contains(open) ? open : nil } ?? chosen
    }

    /// A row chosen, by a click or the keys: a channel chosen, or a thread opened; a channel being created cannot be.
    package func choose(_ id: String) {
        for line in lines where line.id == id {
            switch line {
            case let .channel(_, row, _): return row.pending ? () : onChoose(id)
            case let .thread(facts, channel): return onOpen(facts.key, channel)
            case .note: return
            }
        }
    }

    /// The channel `id` shown open, or closed, as the person asked: kept on this Mac, so it stays so whichever channel is chosen.
    /// The channel of the thread open stays open.
    package func setOpen(_ id: String, _ isOpen: Bool) {
        guard !(id == chosen && open != nil && !isOpen) else { return }
        let changes = self.isOpen(id) != isOpen
        kept[id] = isOpen
        defaults?.set(kept, forKey: Self.openKey)
        guard changes else { return }
        relay()
        onOpened()
    }

    /// ← and → on the row the keys stand on: a channel closed or opened; ← on a thread goes to its channel.
    package func fold(_ isOpen: Bool) {
        guard let keyed else { return }
        for line in lines where line.id == keyed {
            switch line {
            case let .channel(id, _, _): setOpen(id, isOpen)
            case let .thread(_, channel) where !isOpen: onChoose(channel)
            case .thread, .note: break
            }
        }
    }

    /// Channel `id`'s ⋯ menu: New thread, Show or Hide threads, Add people, Environment; New thread and Add people off, saying why,
    /// while the store does not ask the server.
    package func menu(_ id: String) -> [MenuItem] {
        let off = rowActionOff
        let open = opened.contains(id)
        return [
            .row(MenuChoice(ChannelItem.newThread.rawValue, ChannelWords.newThread, icon: .symbol(.compose), offBecause: off)),
            .row(MenuChoice(ChannelItem.fold.rawValue, open ? PanelWords.hideThreads : PanelWords.showThreads, icon: .symbol(open ? .chevronDown : .chevronTrailing))),
            .separator,
            .row(MenuChoice(ChannelItem.addPeople.rawValue, ChannelWords.addPeople, icon: .symbol(.addPerson), offBecause: off)),
            .row(MenuChoice(ChannelItem.environment.rawValue, ChannelPart.environment.said, icon: .symbol(.configure))),
        ]
    }

    /// Why a channel row's New thread and Add people do nothing now: the store does not ask the server.
    package var rowActionOff: String? {
        createsChannels ? nil : PanelWords.notReached
    }

    /// An item of channel `id`'s ⋯ menu chosen.
    package func act(_ item: ChannelItem, on id: String) {
        switch item {
        case .newThread: onNewThreadIn(id)
        case .fold: setOpen(id, !opened.contains(id))
        case .addPeople: onAddPeople(id)
        case .environment: onEnvironment(id)
        }
    }

    /// A thread row's ⋯ menu: Ask again or Discard for a thread not started; nothing for one the server holds.
    package static func menu(_ facts: ThreadRowFacts) -> [MenuItem] {
        guard let offer = facts.offer, case .starting = facts.key else { return [] }
        return offer == .askAgain
            ? [.row(MenuChoice(ThreadItem.askAgain.rawValue, ThreadWords.askAgain))]
            : [.row(MenuChoice(ThreadItem.discard.rawValue, ThreadWords.discard, destructive: true))]
    }

    /// An item of a thread row's ⋯ menu chosen.
    package func act(_ item: ThreadItem, on facts: ThreadRowFacts) {
        guard let offer = facts.offer, case let .starting(sent) = facts.key, offer == (item == .askAgain ? .askAgain : .discard) else { return }
        onOffer(sent, offer)
    }

    /// A note pressed.
    package func press(_ note: Note) {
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
    package func said(of channel: String) -> [String] {
        if let notice { return [notice.words] }
        return lines.compactMap { line in
            switch line {
            case .channel: nil
            case let .thread(facts, of) where of == channel: facts.row.new ? facts.row.title + ", new" : facts.row.title
            case let .note(note) where note.id == Self.noteID(channel): note.words
            case .thread, .note: nil
            }
        }
    }

    /// The id of the note under channel `id`, and of the one in place of every channel's threads.
    package static func noteID(_ id: String) -> String {
        "panel.note.\(id)"
    }

    package static let noticeID = "panel.notice"

    private func relay() {
        lines = (notice.map { [.note($0)] } ?? []) + entries.flatMap(lines(of:))
        let folded = Set(lines.compactMap { line -> String? in if case let .channel(id, _, false) = line { id } else { nil } })
        let flagged = folded.filter { id in
            guard case let .rows(rows, _, _)? = threads[id] else { return false }
            return rows.contains { $0.rank == 0 }
        }
        if flagged != needing { needing = flagged }
    }

    private func lines(of entry: SidebarEntry) -> [Line] {
        switch entry {
        case let .creating(clientID, name, unconfirmed):
            return [.channel(clientID.rawValue, ChannelRow(name: name, pending: true, unconfirmed: unconfirmed), open: false)]
        case let .channel(channel):
            let row = ChannelRow(name: channel.name, unread: channel.unread, agentsPaused: channel.agentsPaused)
            guard isOpen(channel.id) else { return [.channel(channel.id, row, open: false)] }
            return [.channel(channel.id, row, open: true)] + (notice == nil ? nested(channel.id) : [])
        }
    }

    /// A channel's threads as the panel lists them (DESIGN-SYSTEM.md section 4): those that need the person, then those whose agent
    /// is working, then the rest, each group newest activity first as `rows` come.
    package static func ordered(_ rows: [ThreadRowFacts]) -> [ThreadRowFacts] {
        rows.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
    }

    /// The lines under channel `id`, shown open.
    private func nested(_ id: String) -> [Line] {
        let note = { (words: String, failed: Bool, press: Note.Press?, action: String?) in
            Line.note(Note(Self.noteID(id), words, failed: failed, press: press, action: action))
        }
        switch threads[id] ?? .loading {
        case .loading:
            return [note(PanelWords.loading, false, nil, nil)]
        case let .failed(error):
            return [note(PanelWords.cannotList, true, error.mayTryAgain ? .again(id) : nil, error.mayTryAgain ? Said.tryAgain : nil)]
        case let .rows(rows, more, failed):
            if rows.isEmpty, !more, failed == nil { return [note(PanelWords.noThreads, false, nil, nil)] }
            let ordered = Self.ordered(rows), urgent = rows.filter { $0.rank < 2 }.count
            let showing = max(count(id), urgent)
            let shown = ordered.prefix(showing).map { Line.thread($0, channel: id) }
            if failed != nil { return shown + [note(PanelWords.readFailed, true, .more(id), nil)] }
            let hidden = rows.count - shown.count
            guard hidden > 0 || more else { return shown }
            return shown + [note(more ? PanelWords.showMore : PanelWords.showMore(hidden), false, .more(id), nil)]
        }
    }
}

extension ThreadRowFacts {
    /// Where it stands among its channel's rows in Home's side panel: 0 it needs the person, 1 its agent is working, 2 the rest.
    var rank: Int {
        switch row.status?.glyph {
        case .needsYou?: 0
        case .working?: 1
        default: 2
        }
    }
}
