import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// Add People over a channel (``Sheet/addPeople(list:look:titleFont:mono:)``), drawn from its store at each change (``show()``): as it
/// opens it asks the store who can be added (``SessionStore/readCandidates(of:)``), once, and lists them by name under a field that
/// filters them by name or handle (``PeopleList``); whoever joins the channel meanwhile leaves the list. One person is chosen, by a
/// click or by the arrows from the field, and Add (or Return) asks the store to add them: the sheet then waits, Add in flight, the
/// field, the list and Cancel off. The sheet ends once the channel's members hold the person, told by the add's answer or by the
/// stream, whichever comes first. A refusal in the server's words is said in the footer, the person still chosen: Add again sends
/// it again, and with another person chosen lets the refused one go. An outcome not known (the server may have added them) locks
/// the choice, and Add asks again; a refusal of that later send says only that it made nothing, so the sheet goes on saying the
/// earlier one is not known. Cancel, and any other end, lets the add go however it stands: the store sends nothing more for it, and
/// the channel's members say what came of it (``SessionStore/discard(_:)``). While the store no longer asks the server, the
/// connection's word is said in the footer, the field is off, and nothing is sent. Ending it lets go of who could be added. Return
/// adds and Escape cancels, from the field too.
@MainActor
package final class AddPeopleSheet: NSObject, NSTextFieldDelegate {
    package let sheet: Sheet
    package let people: PeopleList
    /// Told when it ends, added, cancelled or withdrawn.
    var onEnd: @MainActor () -> Void = {}
    /// The add sent last, and the person it adds.
    private(set) var sent: (clientID: ClientID, person: String)?
    private let store: SessionStore
    /// The channel it adds to.
    let channel: String
    private var ended = false

    init(store: SessionStore, channel: String, look: Look, titleFont: TitleFont, mono: LabelFont) {
        self.store = store
        self.channel = channel
        people = PeopleList(look: look, mono: mono, titleFont: titleFont)
        sheet = .addPeople(list: people.listed, look: look, titleFont: titleFont, mono: mono)
        super.init()
        sheet.field?.field.delegate = self
        people.onChoose = { [weak self] in self?.show() }
        people.onTryAgain = { [weak self] in self?.read() }
        read()
    }

    /// The sheet's facts: who the store says can be added, the filter as typed, the person chosen, and what the store says of the
    /// add sent for them: a refusal only while the person refused is the one chosen, said as a refusal though an earlier send may
    /// be the server's (``SessionStore/Outgoing/mayBeTaken``), which it then says too; and nothing under way once the store no
    /// longer asks.
    package var facts: AddPeopleFacts {
        let listed: AddPeopleFacts.People = switch store.addable(to: channel) {
        case nil: .reading
        case let .failure(error)?: .failed(error.description, again: ThreadsPane.again(error))
        case let .success(people)?: .read(people)
        }
        let chosen = people.chosen, add = sent.flatMap { sent in sent.person == chosen ? store.pending.first { $0.clientID == sent.clientID } : nil }
        let stage: AddPeopleFacts.Stage = switch sent.flatMap({ $0.person == chosen ? store.outcome(of: $0.clientID) : nil }) {
        case .underWay?: .adding
        case let .refused(words)?: .refused(words)
        case let .unconfirmed(words)?: add?.failed?.tookNothing == true ? .refused(words) : .unconfirmed
        case .made?, nil: .choosing
        }
        let closed = store.closed
        return AddPeopleFacts(
            people: listed, filter: sheet.field?.field.stringValue ?? "", chosen: chosen, stage: closed == nil ? stage : .choosing, unsure: add?.mayBeTaken == true,
            closed: closed
        )
    }

    func ask(on window: NSWindow) {
        sheet.hold(on: window, confirmed: { [weak self] in self?.add() }, ended: { [weak self] in self?.end() })
    }

    /// The sheet drawn as its store stands; ended once the channel's members hold the person added.
    func show() {
        guard !ended else { return }
        if let sent, case .made? = store.outcome(of: sent.clientID) { return sheet.withdraw() }
        people.show(facts)
        sheet.show(facts)
    }

    /// Who can be added asked of the store, where it does not hold them or their read failed.
    private func read() {
        store.readCandidates(of: channel)
        show()
    }

    private func add() {
        let facts = facts
        guard facts.adds, let person = facts.chosen else { return }
        if let sent, sent.person == person, store.outcome(of: sent.clientID) != nil {
            store.retry(sent.clientID)
        } else {
            if let sent { store.discard(sent.clientID) }
            sent = store.add(person, to: channel).map { ($0, person) }
        }
        show()
    }

    /// Ends it as Cancel does, when its store or its channel has gone; nothing once it ended.
    func withdraw() {
        sheet.withdraw()
    }

    private func end() {
        guard !ended else { return }
        ended = true
        if let sent { store.discard(sent.clientID) }
        store.closeCandidates()
        onEnd()
    }

    package func controlTextDidChange(_: Notification) {
        show()
    }

    /// Return in the field adds, as Add does; Escape cancels, as Cancel does, while each is on; the arrows move the choice.
    package func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): add()
        case #selector(NSResponder.cancelOperation(_:)): if sheet.cancel.isEnabled { sheet.withdraw() }
        case #selector(NSResponder.moveDown(_:)): people.move(1)
        case #selector(NSResponder.moveUp(_:)): people.move(-1)
        default: return false
        }
        return true
    }
}
