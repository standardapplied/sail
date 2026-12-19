import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// Whom a thread's composer names, and the agent it brings in: its agent chip (``AgentChoice``) and the list `@` opens as it is
/// typed (``Mentions``), both in the kit's picker. Typing `@` at a word's start lists the channel's people and agents over the
/// composer, the keys staying in its field: ↑ ↓ move, Return or Tab picks, Escape closes it and leaves the text until the text
/// changes, and what is typed after `@` filters them by name (an agent's id too). A pick puts `@` and the name in the text, a space
/// after it, and keeps whom it names, and is not listed again, so Return then sends; the field draws a name standing in its words
/// in the medium weight (``ComposerField/picks``); a send names those still standing in the words (``mentions(in:)``), and the agent
/// the chip brings in. The chip's choice is the channel's on this Mac from then on
/// (``AgentMemory``). What the list shows is decided apart from the picker that shows it (``listing``, ``present``), and the keys
/// act on that.
@MainActor
final class ComposerAgents {
    /// Where the composer writes: its channel, the thread (nil for a new one), and where the person's choice for it is kept.
    struct Place: Equatable {
        let channel: String
        let thread: AgentChoice.Thread?
        let key: String?
    }

    static let full = "At most \(Mentions.most) mentions in a message", agentDetail = "Agent"

    let picker: Picker
    var memory: AgentMemory
    private weak var composer: ComposerView?
    /// The members picked from the list, kept with the draft they were picked in.
    private(set) var picks: [Mentions.Pick] = []
    /// Told the picks changed, to keep them with the draft.
    var onPicks: @MainActor ([Mentions.Pick]) -> Void = { _ in }
    private var place: Place?
    private var candidates: [Mentions.Pick] = []
    private var agents: [AgentChoice.Agent]?
    private var me: String?
    private(set) var offer: AgentChoice?
    /// The `@` whose list Escape closed: not listed again until the text changes.
    private var dismissed: Int?
    /// What the `@` list shows, as ``Mentions/listing(in:selected:picks:candidates:brings:threadAgent:dismissed:)`` decides it from the
    /// text, the caret and the picks; nil while none shows.
    private(set) var listing: Mentions.Listing?
    /// Shows ``listing`` over the composer, or closes it where it is nil: the kit's picker. A test, which orders no window in, says.
    var present: @MainActor (Mentions.Listing?) -> Void = { _ in }

    init(look: Look, mono: LabelFont, memory: AgentMemory) {
        picker = Picker(look: look, mono: mono)
        self.memory = memory
        present = { [weak self] listing in self?.showList(listing) }
    }

    /// The composer it serves, made in `look`.
    func attach(_ composer: ComposerView, look: Look) {
        picker.close()
        picker.look = look
        picker.onClose = { [weak self] in self?.listing = nil }
        self.composer = composer
        composer.field.picks = picks
        composer.onTyped = { [weak self] changed in self?.typed(changed: changed) }
        composer.onAgent = { [weak self] in self?.openAgents() }
        composer.onKey = { [weak self] command in self?.key(command) ?? false }
        showOffer()
    }

    /// What it offers in `channel` from `store`: in `thread`, as its owner and agent stand, or in a new thread (nil).
    func show(_ store: SessionStore?, in channel: String, thread: ChannelThread?) {
        let facts = thread.map { thread in
            AgentChoice.Thread(
                owner: thread.owner, ownerName: store?.name(of: thread.owner, in: channel) ?? SessionStore.someone, agent: thread.agent?.id,
                othersDirect: thread.agent?.directEffective == .known(.participants)
            )
        }
        let key = store?.me.map { AgentMemory.key(server: $0.server.id, person: $0.person.id, channel: channel) }
        place = Place(channel: channel, thread: facts, key: key)
        me = store?.me?.person.id
        let members = place.flatMap { store?.members[$0.channel] }
        candidates = members.map { Mentions.candidates($0, me: me) } ?? []
        agents = members.map { $0.filter { $0.kind == .known(.agent) && !$0.left }.map { AgentChoice.Agent(id: $0.id, name: $0.name) } }
        showOffer()
    }

    /// Nothing to offer until the thread is read: the chip hidden.
    func hide() {
        place = nil
        showOffer()
    }

    /// The picks of the draft now in the composer, given before its words.
    func restore(_ picks: [Mentions.Pick]) {
        self.picks = picks
        composer?.field.picks = picks
        dismissed = nil
    }

    /// The ids a send of `text` names: those standing in it, and the agent the chip brings in.
    func mentions(in text: String) -> [String] {
        Mentions.sent(picks, in: text, bringing: offer?.brings)
    }

    private func showOffer() {
        let remembered = place?.key.map(memory.remembered) ?? .unset
        let mentioned = picks.contains(where: \.agent) ? Mentions.named(picks, in: composer?.words ?? "").first(where: \.agent)?.id : nil
        offer = AgentChoice.of(agents: place == nil ? nil : agents, thread: place?.thread, me: me, remembered: remembered, mentioned: mentioned)
        composer?.show(agent: offer)
    }

    private func typed(changed: Bool) {
        guard let composer else { return }
        if changed {
            dismissed = nil
            showOffer()
        }
        relist()
    }

    /// The list for the `@` typed before the caret while the composer's field holds the keys, or none; the keys stay on the row they
    /// were on while the same rows are listed. With no one picked yet the caret's own line is all that is read: an `@` and a name
    /// stand on one line, and only a pick standing elsewhere in the words changes what is offered.
    private func relist() {
        guard let composer, KeyHolder.isFirst(composer.field) else { return show(nil) }
        let selected = composer.field.selectedRange()
        let read = picks.isEmpty ? composer.field.line(at: selected.location) : (words: composer.words, start: 0)
        let next = Mentions.listing(
            in: read.words, selected: NSRange(location: selected.location - read.start, length: selected.length), picks: picks, candidates: candidates,
            brings: offer?.brings, threadAgent: place?.thread?.agent, dismissed: dismissed.map { $0 - read.start }
        )
        show(next.map { next in
            var kept = Mentions.Listing(rows: next.rows, full: next.full, replacing: NSRange(location: next.replacing.location + read.start, length: next.replacing.length), highlighted: next.highlighted)
            if let listing, listing.rows == next.rows { kept.highlighted = listing.highlighted }
            return kept
        })
    }

    /// `next` is what the list shows, shown.
    private func show(_ next: Mentions.Listing?) {
        guard next != listing else { return }
        listing = next
        present(next)
    }

    /// `listing` in the picker over the composer, its keys' row highlighted; nil, the picker closed.
    private func showList(_ listing: Mentions.Listing?) {
        guard let composer, let listing else { return closeList() }
        var items = listing.rows.map { Picker.Item(MenuRow.Content($0.name, detail: $0.agent ? Self.agentDetail : nil)) }
        if listing.full {
            var foot = MenuRow.Content(Self.full)
            foot.dimmed = true
            items.append(Picker.Item(foot, divided: !items.isEmpty))
        }
        picker.side = .over
        picker.width = nil
        picker.open(items, from: composer.box, withKeys: listing.highlighted != nil, takingKeys: false) { [weak self] index in
            guard listing.rows.indices.contains(index) else { return }
            self?.pick(listing.rows[index], replacing: listing.replacing)
        }
        if listOpen, picker.list.highlighted != listing.highlighted { picker.highlight(listing.highlighted) }
    }

    private var listOpen: Bool {
        picker.isOpen && picker.anchor === composer?.box
    }

    private func closeList() {
        if listOpen { picker.close() }
    }

    /// `pick` in place of the `@` and what was typed after it, a space after it.
    func pick(_ pick: Mentions.Pick, replacing range: NSRange) {
        guard let field = composer?.field, NSMaxRange(range) <= (field.string as NSString).length else { return }
        if !picks.contains(pick) { picks.append(pick) }
        field.picks = picks
        onPicks(picks)
        field.insertText(pick.token + " ", replacementRange: range)
    }

    /// A key of the composer's field the list takes while it shows: ↑ ↓ move round its rows, Return and Tab pick the row the keys are
    /// on (the pointer may have moved them), and Escape closes it; any other, and these where it lists no row, the field's.
    private func key(_ command: Selector) -> Bool {
        guard var listing else { return false }
        if listOpen, let pointed = picker.list.highlighted, listing.rows.indices.contains(pointed) { listing.highlighted = pointed }
        switch command {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            guard !listing.rows.isEmpty else { return false }
            let by = command == #selector(NSResponder.moveUp(_:)) ? -1 : 1, count = listing.rows.count
            listing.highlighted = ((listing.highlighted ?? (by > 0 ? -1 : count)) + by + count) % count
            show(listing)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            guard let at = listing.highlighted, listing.rows.indices.contains(at) else { return false }
            show(nil)
            pick(listing.rows[at], replacing: listing.replacing)
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.complete(_:)):
            dismissed = listing.replacing.location
            show(nil)
        default: return false
        }
        return true
    }

    /// The channel's agents and No Agent under the chip, the one the next send brings in checked; a choice is the channel's on this
    /// Mac from then on.
    private func openAgents() {
        guard let composer, let offer, offer.chooses else { return }
        if picker.isOpen, picker.anchor === composer.agent { return picker.close() }
        show(nil)
        let choices: [String?] = offer.agents.map(\.id) + [nil]
        let items = offer.agents.map { Picker.Item(MenuRow.Content($0.name, current: $0.id == offer.brings)) }
            + [Picker.Item(MenuRow.Content(AgentChoice.noAgent, current: offer.brings == nil), divided: true)]
        picker.side = .over
        picker.width = nil
        picker.open(items, from: composer.agent, withKeys: false) { [weak self] index in
            guard let self, choices.indices.contains(index), let key = place?.key else { return }
            memory.keep(choices[index], under: key)
            showOffer()
        }
    }
}
