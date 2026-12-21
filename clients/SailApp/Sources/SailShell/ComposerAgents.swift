import AppKit
import SailAPI
import SailChat
import SailControls
import SailDesign
import SailLook
import SailPanels
import SailSession

/// Whom a thread's composer names: the list `@` opens as it is typed (``Mentions``), in the kit's picker. Typing `@` at a word's
/// start lists the channel's people and agents over the composer, the keys staying in its field: ↑ ↓ move, Return or Tab picks,
/// Escape closes it and leaves the text until the text changes, and what is typed after `@` filters them by name (an agent's id
/// too). A pick puts `@` and the name in the text, a space after it, and keeps whom it names, and is not listed again, so Return
/// then sends; the field draws a name standing in its words in the medium weight (``ComposerField/picks``); a send names those
/// still standing in the words and no one else (``mentions(in:)``), several agents among them. Which agents it offers, and why
/// naming one may add none, is the thread's (``AgentReach``, ``refusal``). What the list shows is decided apart from the picker that
/// shows it (``listing``, ``present``), and the keys act on that.
@MainActor
final class ComposerAgents {
    static let full = "At most \(Mentions.most) mentions in a message", agentDetail = "Agent"

    let picker: Picker
    private weak var composer: ComposerView?
    /// The members picked from the list, kept with the draft they were picked in.
    private(set) var picks: [Mentions.Pick] = []
    /// Told the picks changed, to keep them with the draft.
    var onPicks: @MainActor ([Mentions.Pick]) -> Void = { _ in }
    private var reach: AgentReach?
    private var candidates: [Mentions.Pick] = []
    /// The channel's agents that ask before they act.
    private var askFirst: Set<String> = []
    /// Why an agent the words name is not added to the thread, said on the line above the composer; nil while every one named is.
    private(set) var refusal: String?
    /// Told ``refusal`` changed as the words did.
    var onRefusal: @MainActor () -> Void = {}
    /// The `@` whose list Escape closed: not listed again until the text changes.
    private var dismissed: Int?
    /// What the `@` list shows, as ``Mentions/listing(in:selected:picks:candidates:agents:dismissed:)`` decides it from the text,
    /// the caret and the picks; nil while none shows.
    private(set) var listing: Mentions.Listing?
    /// Shows ``listing`` over the composer, or closes it where it is nil: the kit's picker. A test, which orders no window in, says.
    var present: @MainActor (Mentions.Listing?) -> Void = { _ in }

    init(look: Look, mono: LabelFont) {
        picker = Picker(look: look, mono: mono)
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
        composer.onKey = { [weak self] command in self?.key(command) ?? false }
    }

    /// Whom it offers in `channel` from `store`: in `thread`, as its owner and agents stand, or in a new thread (nil).
    func show(_ store: SessionStore?, in channel: String, thread: ChannelThread?) {
        let me = store?.me?.person.id, members = store?.members[channel] ?? []
        reach = AgentReach(thread: thread.map(AgentReach.Thread.init), me: me)
        candidates = Mentions.candidates(members, me: me)
        askFirst = Set(members.filter { $0.asksFirst == true }.map(\.id))
        refusal = refused()
    }

    /// No one to offer until the thread is read.
    func hide() {
        (reach, candidates, askFirst, refusal) = (nil, [], [], nil)
    }

    /// The picks of the draft now in the composer, given before its words.
    func restore(_ picks: [Mentions.Pick]) {
        self.picks = picks
        composer?.field.picks = picks
        dismissed = nil
    }

    /// The ids a send of `text` names: those standing in it, and no one else.
    func mentions(in text: String) -> [String] {
        Mentions.sent(picks, in: text)
    }

    /// Why an agent standing in the composer's words is not added to the thread: only its owner adds one.
    private func refused() -> String? {
        guard let reach, let composer, picks.contains(where: \.agent) else { return nil }
        let turnedAway = Mentions.named(picks, in: composer.words).contains { $0.agent && !reach.takes($0.id, asksFirst: askFirst.contains($0.id)) }
        return turnedAway ? ThreadWords.ownerAddsAgents : nil
    }

    private func typed(changed: Bool) {
        guard let composer else { return }
        if changed {
            dismissed = nil
            let next = refused()
            if next != refusal {
                refusal = next
                onRefusal()
            }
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
            agents: reach?.listed, dismissed: dismissed.map { $0 - read.start }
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
}
