import AppKit
import SailAPI
import SailControls
import SailLook
import SailSession

/// New Channel over the Channels section (``Sheet/newChannel(look:titleFont:mono:)``), drawn from its store at each change
/// (``show()``): the name says what it breaks of the wire's rule as it is typed, and Create is off until it keeps it. Create asks the
/// store to create the channel, which shows it at once in the sidebar, dimmed; the sheet then waits, Create in flight, the name and
/// Cancel off. A refusal in the server's words (nothing was made) is said under the name, which stays; Create again with the same
/// name sends it again under the same client id, and with another name lets the refused one go and creates anew. An outcome not
/// known (the server may have made it) locks the name, and Create asks again under the same client id; Cancel then leaves it to the
/// store, which shows it not confirmed and asks again until the server answers (``SessionStore/discard(_:)``). The store's answer
/// ends the sheet and names the channel to ``onMade``. While the store no longer asks the server, the connection's word is said
/// under the name, which is off, and nothing is sent. Return creates and Escape cancels, from the name too.
@MainActor
package final class NewChannelSheet: NSObject, NSTextFieldDelegate {
    package let sheet: Sheet
    /// The channel the server made, by its id, once it answered.
    var onMade: @MainActor (String) -> Void = { _ in }
    /// Told when it ends, made, cancelled or withdrawn.
    var onEnd: @MainActor () -> Void = {}
    /// The create sent last, and the name it was sent with.
    private(set) var sent: (clientID: ClientID, name: String)?
    private let store: SessionStore
    private var ended = false

    init(store: SessionStore, look: Look, titleFont: TitleFont, mono: LabelFont) {
        self.store = store
        sheet = .newChannel(look: look, titleFont: titleFont, mono: mono)
        super.init()
        sheet.field?.field.delegate = self
        show()
    }

    package var name: String {
        sheet.field?.field.stringValue ?? ""
    }

    /// The sheet's facts: what the store says of the create sent with the name as typed; a refusal only while the name is the one
    /// refused, and nothing under way once the store no longer asks.
    package var facts: NewChannelFacts {
        let stage: NewChannelFacts.Stage = switch sent.flatMap({ $0.name == name ? store.creation($0.clientID) : nil }) {
        case .underWay?: .creating
        case let .refused(words)?: .refused(words)
        case .unconfirmed?: .unconfirmed
        case .made?, nil: .typing
        }
        let closed = store.asks ? nil : ChannelConnection(store.connection).said ?? ChannelConnection.signedOut.said
        return NewChannelFacts(name: name, stage: closed == nil ? stage : .typing, closed: closed)
    }

    func ask(on window: NSWindow) {
        sheet.hold(on: window, confirmed: { [weak self] in self?.create() }, ended: { [weak self] in self?.end() })
    }

    /// The sheet drawn as its store stands; ended, and the channel told, once the server made it.
    func show() {
        guard !ended else { return }
        if let sent, case let .made(id)? = store.creation(sent.clientID) {
            sheet.withdraw()
            return onMade(id)
        }
        let before = facts.stage
        sheet.show(facts)
        if case .refused = before, let field = sheet.field?.field, sheet.window.firstResponder !== field.currentEditor() { sheet.window.makeFirstResponder(field) }
    }

    private func create() {
        let facts = facts
        guard facts.creates else { return }
        if let sent, facts.stage == .unconfirmed || sent.name == name && store.creation(sent.clientID) != nil {
            store.retry(sent.clientID)
        } else {
            if let sent { store.discard(sent.clientID) }
            sent = store.createChannel(named: name).map { ($0, name) }
        }
        show()
    }

    /// Ends it as Cancel does, when its store has gone; nothing once it ended.
    func withdraw() {
        sheet.withdraw()
    }

    private func end() {
        guard !ended else { return }
        ended = true
        if let sent { store.discard(sent.clientID) }
        onEnd()
    }

    package func controlTextDidChange(_: Notification) {
        show()
    }

    /// Return in the name creates, as Create does; Escape cancels, as Cancel does, while each is on.
    package func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): create()
        case #selector(NSResponder.cancelOperation(_:)): if sheet.cancel.isEnabled { sheet.withdraw() }
        default: return false
        }
        return true
    }
}
