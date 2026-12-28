import Foundation
import Observation
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession

/// A company agent's edit page's hold of the shared ``AgentEditor`` on the phone's session: made once as the page first draws, it tells
/// the editor each change of what it is drawn from (the agent read again, the agents' list, the person's channels) and no other, and
/// lets go of all of it when the page goes for good (not when a page of its own is pushed over it).
@MainActor
final class AgentEditFeed {
    let editor: AgentEditor
    private let session: PhoneSession
    private var subscription: Subscription?

    static let kinds: SessionStore.Changed = [.routines, .agents, .me]

    init(session: PhoneSession, agent: String?, reading: AgentsReading) {
        self.session = session
        editor = AgentEditor(store: session.store, agent: agent, standing: reading.standing, server: reading.server)
    }

    func start() {
        guard subscription == nil else { return }
        subscription = session.subscribe(to: Self.kinds) { [weak self] _ in self?.editor.heard() }
        editor.start()
    }

    isolated deinit {
        guard let subscription else { return }
        subscription.cancel()
        editor.stop()
    }
}

/// Holds the page's feed so it is made once, when first read: a screen's `init` runs on every pass of its parent's body.
@MainActor
final class HeldAgentEdit {
    private var made: AgentEditFeed?
    private let make: @MainActor () -> AgentEditFeed

    init(_ make: @escaping @MainActor () -> AgentEditFeed) {
        self.make = make
    }

    var feed: AgentEditFeed {
        if let made { return made }
        let feed = make()
        made = feed
        return feed
    }
}

/// What the shell asks of the edit page (``UnsavedWork``): its page, whether it holds changes not saved, and the ask, with the leave
/// the person's Discard goes on with.
@MainActor
final class AgentEditWatcher: UnsavedWork {
    var page = PhoneDestination.agents
    var holds: @MainActor () -> Bool = { false }
    var ask: @MainActor (_ leave: @escaping @MainActor () -> Void) -> Void = { _ in }
    var leave: (@MainActor () -> Void)?

    var holdsUnsaved: Bool {
        holds()
    }

    func askToLeave(_ leave: @escaping @MainActor () -> Void) {
        ask(leave)
    }
}
