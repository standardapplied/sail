import AppKit
import SailAPI
import SailChat
import SailControls
import SailTerminalView
import SailWorkbench

/// The workbench's chats: a chat pane made for each chat or new chat of the model, following its
/// chat as whoever is signed in now; a new chat bound to the chat its first message opened;
/// closing one ending its chat on the server, asking first only while a turn is open.
extension WorkbenchView {
    /// A new chat in workspace `name` of `project` with `agent`, its tab selected and its field
    /// given the keys, its mode said in `mode`.
    func openChat(_ agent: AgentStart, project: String, name: String) {
        let id = model.newChat(in: .workspace(project: project, name: name), agent: agent)
        if let pane = model.panes[id], makeChat(pane) == nil { model.close(id) }
        apply()
        chats[id]?.focusField()
    }

    /// The view for chat or new chat `pane`, following its chat; the model a sign-out parked for
    /// it taken back, so it reads on from its last seq.
    @discardableResult
    func makeChat(_ pane: Pane) -> ChatPane? {
        guard pane.converses, let tab = model.tab(holding: pane.id), let agent = pane.agent, pane.place.onRunner else { return nil }
        let conversation = ChatConversation(
            chat: pane.form == .chat ? pane.session : nil, place: pane.place, agent: agent, model: parked.removeValue(forKey: pane.session) ?? ChatModel()
        ) { [weak self] in self?.chatClient() }
        let id = pane.id
        let view = ChatPane(pane, conversation: conversation, readers: readers, look: look, mono: labels, titles: titles)
        conversation.onOpened = { [weak self] chat in self?.bind(id, to: chat) ?? false }
        view.onDrawn = { [weak self] view in self?.drawn(view) }
        view.onDraft = { [weak self] text in
            self?.model.setDraft(text, of: id)
            self?.keepSoon()
        }
        view.onFocus = { [weak self] in self?.focusClicked(id) }
        view.onMore = { [weak self] in
            guard let self, let tab = model.tab(holding: id) else { return nil }
            return tabMenu(for: tab.id)
        }
        view.tabTitle = model.title(of: tab.id)
        chats[id] = view
        tabView(tab.id).addPane(view)
        chatPerson = signedIn()?.handle ?? chatPerson
        view.follow()
        return view
    }

    /// New chat `id`'s first message opened `chat`: bound to it, unless the pane is gone; a pane
    /// that held the chat already (adopted first) closed.
    private func bind(_ id: PaneID, to chat: String) -> Bool {
        guard model.panes[id] != nil else { return false }
        if let closed = model.bind(id, to: chat), let view = chats[closed.id] { removeChat(view) }
        apply()
        return true
    }

    /// The chat drew what it read: its state marks its tab and its title names it.
    private func drawn(_ view: ChatPane) {
        guard model.panes[view.id] != nil else { return }
        let before = TabMenu(model), mark = model.tab(holding: view.id).map { model.mark(of: $0.id) }
        model.show(view.conversation.model, in: view.id)
        guard TabMenu(model) != before || mark != model.tab(holding: view.id).map({ model.mark(of: $0.id) }) else { return }
        showTitles()
        keepSoon()
    }

    /// Who is signed in changed: every reader made for the one before is cancelled (``ChatReaders``),
    /// so none outlives that sign-in; the chats still open read on as the person signed in now.
    func chatsSignedIn() {
        readers.signedIn(chatReader())
        chats.values.forEach { $0.follow() }
    }

    /// Chat `view` leaves the window with its sign-in, its chat running on: what it read is kept
    /// for that person's sign-in to bring back, reading on from its last seq.
    func park(_ view: ChatPane) {
        parked[model.panes[view.id]?.session ?? ""] = view.conversation.model
        model.close(view.id)
        view.stopFollowing()
        view.removeFromSuperview()
        chats[view.id] = nil
    }

    func removeChat(_ view: ChatPane) {
        view.stopFollowing()
        model.close(view.id)
        view.removeFromSuperview()
        chats[view.id] = nil
    }

    /// Closes chat `view`, ending its chat: asking first only while its turn is open.
    func closeChat(_ view: ChatPane) {
        closeChats([view], question: "Close this chat?")
    }

    /// Ends `views`' chats, asking `question` first when a turn is open in one of them.
    func closeChats(_ views: [ChatPane], question: String, then: @escaping @MainActor () -> Void = {}) {
        guard let asking = views.first(where: \.conversation.asksBeforeEnding), let window else {
            endChats(views)
            return then()
        }
        let detail = "\(asking.conversation.agent.display)'s turn stops and the chat ends. Quitting Sail instead leaves every chat running."
        Confirmation.ask(question, detail: detail, action: "Close", on: window) { [weak self] close in
            guard close else { return }
            self?.endChats(views)
            then()
        }
    }

    /// Ends each chat on the server; its tab goes once the server confirms, else it stays, saying so
    /// and offering End Again and Close Anyway. A new chat closes with no call.
    /// Each is found again by its pane and its conversation when the answer comes, so a pane made
    /// again meanwhile (a change of look) is the one that goes or says so.
    func endChats(_ views: [ChatPane]) {
        for (id, conversation) in views.map({ ($0.id, $0.conversation) }) where chats[id]?.conversation === conversation {
            chats[id]?.hideBanner()
            Task { [weak self] in
                let refused = await conversation.end()
                guard let self, let view = chat(id, holding: conversation) else { return }
                guard let refused else {
                    removeChat(view)
                    return apply()
                }
                view.showUnended(refused, endAgain: { [weak self] in self?.endChats([view]) }, closeAnyway: { [weak self] in
                    guard let self, let view = chat(id, holding: conversation) else { return }
                    removeChat(view)
                    apply()
                })
            }
        }
    }

    private func chat(_ id: PaneID, holding conversation: ChatConversation) -> ChatPane? {
        chats[id].flatMap { $0.conversation === conversation ? $0 : nil }
    }

    /// The chats of `tab`.
    func chats(of tab: Tab) -> [ChatPane] {
        tab.layout.leaves.compactMap { chats[$0] }
    }

    /// The chat panes made again in the look now, each with the conversation it holds, drawn whole.
    func repaintChats() {
        for (id, view) in chats {
            guard let pane = model.panes[id], let tab = model.tab(holding: id) else { continue }
            let made = ChatPane(pane, conversation: view.conversation, readers: readers, look: look, mono: labels, titles: titles)
            made.onDrawn = view.onDrawn
            made.onDraft = view.onDraft
            made.onFocus = view.onFocus
            made.onMore = view.onMore
            made.tabTitle = view.tabTitle
            made.frame = view.frame
            made.isHidden = view.isHidden
            made.composer.text = view.composer.text
            if let place = view.rows.place { made.rows.go(to: place) }
            let held = view.holdsKeys
            view.retire()
            view.removeFromSuperview()
            chats[id] = made
            tabView(tab.id).addPane(made)
            if held { made.focusField() }
        }
    }

    /// The chat in front's words, every label and text of it: what the drive reads.
    package var chatWords: [String] {
        guard let chat = model.focusedPane.flatMap({ chats[$0.id] }) else { return [] }
        return Self.words(in: chat)
    }

    private static func words(in view: NSView) -> [String] {
        guard !view.isHidden else { return [] }
        let own: [String] = if let field = view as? NSTextField { [field.stringValue] } else if let text = view as? NSTextView { [text.string] } else if let button = view as? SailButton { [button.busyWord ?? button.title] } else { [] }
        return own + view.subviews.flatMap(words)
    }

    /// The chat in front's conversation scrolled to its top: false with no chat in front.
    package func scrollChatToTop() -> Bool {
        guard let chat = model.focusedPane.flatMap({ chats[$0.id] }) else { return false }
        chat.rows.scroll.contentView.scroll(to: .zero)
        chat.rows.scroll.reflectScrolledClipView(chat.rows.scroll.contentView)
        return true
    }
}
