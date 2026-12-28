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

    /// The shell asks `watcher` before anything takes page `page` away: while a save is on its way, or a secret it made is still to be
    /// seen, the leave waits (``settle(_:asks:)`` lets it go on); then, with changes not saved, `asks` asks the person first. Nothing it
    /// holds keeps the editor or the watcher alive.
    func guarding(_ watcher: AgentEditWatcher, page: PhoneDestination, asks: @escaping @MainActor () -> Void) {
        watcher.page = page
        watcher.holds = { [weak editor] in editor.map(Self.holds) ?? false }
        watcher.ask = { [weak watcher, weak editor] leave in
            watcher?.leave = leave
            guard let editor, !Self.busy(editor) else { return }
            asks()
        }
    }

    /// A save ended or a secret was seen: a leave that waited goes on where nothing is left unsaved, else the person is asked first.
    func settle(_ watcher: AgentEditWatcher, asks: @MainActor () -> Void) {
        guard let leave = watcher.leave, !Self.busy(editor) else { return }
        if Self.unsaved(editor) {
            asks()
        } else {
            watcher.leave = nil
            leave()
        }
    }

    /// A save on its way, or a secret it made not seen yet: the page may not go.
    static func busy(_ editor: AgentEditor) -> Bool {
        editor.form?.saving == true || !editor.webhooks.isEmpty
    }

    static func unsaved(_ editor: AgentEditor) -> Bool {
        editor.form?.changed == true && editor.form?.mayEdit == true && !editor.deleted
    }

    static func holds(_ editor: AgentEditor) -> Bool {
        busy(editor) || unsaved(editor)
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
