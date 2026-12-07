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
    /// A new chat in workspace `place` with `agent`, its tab selected and its field given the keys,
    /// its harness's sign-in asked at once where the workspace holds none.
    func openChat(_ agent: AgentStart, in place: Place) {
        let id = model.newChat(in: place, agent: agent)
        if let pane = model.panes[id], makeChat(pane) == nil { model.close(id) }
        apply()
        showAsked()
        chats[id]?.focusField()
        if let conversation = chats[id]?.conversation { Task { await conversation.signInFirst() } }
    }

    /// The view for chat or new chat `pane`, following its chat; the conversation a sign-out parked
    /// for it taken back, so it reads on from its last seq.
    @discardableResult
    func makeChat(_ pane: Pane) -> ChatPane? {
        guard pane.converses, let tab = model.tab(holding: pane.id), let agent = pane.agent, pane.place.onRunner else { return nil }
        let conversation = parked.removeValue(forKey: pane.session) ?? ChatConversation(chat: pane.form == .chat ? pane.session : nil, place: pane.place, agent: agent) { [weak self] in
            self?.chatClient()
        }
        conversation.signIn = signIns
        conversation.attachments = attachments(in: pane.place)
        let id = pane.id
        conversation.person = { [weak self] in self?.signedIn()?.handle }
        conversation.remembered = { [weak self] in self?.memory().models(of: agent.harness) ?? ModelMemory() }
        conversation.remember = { [weak self] models in self?.keepModels(models, agent.harness) }
        let view = ChatPane(pane, conversation: conversation, readers: readers, look: look, mono: labels, titles: titles)
        conversation.onOpened = { [weak self] chat in self?.bind(id, to: chat) ?? false }
        view.onRead = { [weak self] view in self?.read(view) }
        view.onDraft = { [weak self] text in
            self?.model.setDraft(text, of: id)
            self?.keepSoon()
        }
        view.onFocus = { [weak self] in self?.focusClicked(id) }
        view.onRefused = { [weak self] words in self?.drops(holding: id)?.refuse(words) }
        view.onBarWords = { [weak self] in self?.showBar() }
        chats[id] = view
        tabView(tab.id).addPane(view)
        chatPerson = signedIn()?.handle ?? chatPerson
        view.follow()
        return view
    }

    /// New chat `id`'s first message opened `chat`: bound to it, unless the pane is gone; a pane
    /// that held the chat already (adopted first) closed.
    private func bind(_ id: PaneID, to chat: String) -> Bool {
        guard let place = model.panes[id]?.place else { return false }
        if let closed = model.bind(id, to: chat), let view = chats[closed.id] { removeChat(view) }
        apply()
        runnerTabsChanged(in: place)
        return true
    }

    /// The chat read something, in sight or not: its state marks its tab and its title names it;
    /// ended on its own, its workspace's sessions are counted again.
    private func read(_ view: ChatPane) {
        guard let pane = model.panes[view.id] else { return }
        let before = TabMenu(model)
        model.show(view.conversation.model, in: view.id)
        if pane.chatState != .known(.ended), view.conversation.model.ended { runnerTabsChanged(in: pane.place) }
        guard TabMenu(model) != before else { return }
        showTitles()
        keepSoon()
    }

    /// Chat `view` leaves the window with its sign-in, its chat running on: its conversation is
    /// kept, its queued messages unsent, for that person's sign-in to bring back, reading on from
    /// its last seq.
    func park(_ view: ChatPane) {
        let session = model.panes[view.id]?.session ?? ""
        removeChat(view)
        parked[session] = view.conversation
    }

    func removeChat(_ view: ChatPane) {
        unmake(view)
        model.close(view.id)
        if view.conversation.chat != nil { runnerTabsChanged(in: view.conversation.place) }
    }

    /// Chat `view` gone from the window, its pane left as it is.
    func unmake(_ view: ChatPane) {
        view.stopFollowing()
        view.removeFromSuperview()
        chats[view.id] = nil
    }

    /// Closes chat `view`, ending its chat: asking first only while its turn is open.
    func closeChat(_ view: ChatPane) {
        closing([view], [], question: "Close this chat?", detail: "")
    }

    /// Ends each chat on the server; its tab goes once the server confirms, else it stays, saying so
    /// and offering End Again and Close Anyway. A new chat closes with no call.
    func endChats(_ views: [ChatPane]) {
        for view in views where chats[view.id] === view {
            view.hideBanner()
            Task { [weak self, view] in
                let refused = await view.conversation.end()
                guard let self, chats[view.id] === view else { return }
                guard let refused else {
                    removeChat(view)
                    return apply()
                }
                view.showUnended(refused, endAgain: { [weak self, weak view] in view.map { self?.endChats([$0]) } }, closeAnyway: { [weak self, weak view] in
                    guard let self, let view, chats[view.id] === view else { return }
                    if let session = view.conversation.chat { closedHere.insert(session) }
                    removeChat(view)
                    apply()
                })
            }
        }
    }

    /// The chats of `tab`.
    func chats(of tab: Tab) -> [ChatPane] {
        tab.layout.leaves.compactMap { chats[$0] }
    }

    /// Every chat pane painted in the look now.
    func repaintChats() {
        chats.values.forEach { $0.paint(look) }
    }

    /// The chat in front's words, every label and text of it and of the bar over it: what the
    /// drive reads.
    package var chatWords: [String] {
        frontChat.map { Self.words(in: bar) + Self.words(in: $0) + ($0.picker.isOpen ? $0.picker.list.words : []) } ?? []
    }

    private var frontChat: ChatPane? {
        model.focusedPane.flatMap { chats[$0.id] }
    }

    /// The button titled `title`, the line opening what it names, or the first choice of that
    /// label (Other for Other's), on the newest card of the chat in front that offers one; or the
    /// newest line of a turn's work its words begin (its time is the clock's), a run's line of those
    /// words, or tool row of those words that opens.
    package func cardControl(_ title: String) -> NSView? {
        func opening(_ row: RowView?) -> NSView? {
            if let worked = row as? WorkedRow { return worked.line.words.stringValue.hasPrefix(title) ? worked : opening(worked.first) }
            if let run = row as? RunRow { return run.line.words.stringValue == title ? run : opening(run.first) }
            return (row as? ToolRow).flatMap { $0.opens && $0.line.words.stringValue == title ? $0 : nil }
        }
        return frontChat?.rows.live.sorted { $0.key < $1.key }.compactMap { _, row -> NSView? in
            if row is WorkedRow || row is RunRow || row is ToolRow { return opening(row) }
            guard let card = row as? CardRow else { return nil }
            if let always = (card as? RequestCard)?.always, always.words.string == title { return always }
            if let choice = (card as? RequestCard)?.choices.first(where: { $0.name.string == title }) { return choice }
            return card.foot.buttons.first { $0.title == title }
        }.last
    }

    /// Where a person clicks `control`, one ``cardControl(_:)`` found: a tool row's, a run's or a
    /// turn's work's line, which opens or shuts it, the middle of anything else.
    package func cardPoint(_ control: NSView) -> NSPoint {
        NSPoint(x: control.bounds.midX, y: control is ToolRow || control is RunRow || control is WorkedRow ? ToolRow.height / 2 : control.bounds.midY)
    }

    /// The pointer resting on the middle of the chat in front's Jump to Latest, read by every
    /// control in its conversation as a click there reaches it: the choice under the pill and
    /// whether it lit, and whether the pill lit; nil with no pill over a choice.
    package func pointJump() -> (choice: String, lit: Bool, jumpLit: Bool)? {
        guard let chat = frontChat, !chat.rows.jump.isHidden else { return nil }
        let jump = chat.rows.jump, at = jump.convert(NSPoint(x: jump.bounds.midX, y: jump.bounds.midY), to: nil)
        let choices = chat.rows.live.values.compactMap { ($0 as? RequestCard)?.choices }.joined()
        guard let under = choices.first(where: { $0.convert($0.bounds, to: nil).contains(at) }) else { return nil }
        Hover.read(under: chat.rows, at: at)
        return (under.name.string, Hover.of(under)?.inside == true, Hover.of(jump)?.inside == true)
    }

    /// The chat in front's Jump to Latest while it shows.
    package var chatJump: NSView? {
        frontChat.map(\.rows.jump).flatMap { $0.isHidden ? nil : $0 }
    }

    /// The chat in front's mode control, as its button.
    package var modeButton: NSButton? {
        frontChat?.composer.mode.button
    }

    /// The chat in front's model control, as its button.
    package var modelButton: NSButton? {
        frontChat?.composer.model.button
    }

    /// The chat in front's pane, and the seq of the last item it read.
    package var chatInFront: (pane: NSView, last: Int64)? {
        frontChat.map { ($0, $0.conversation.model.last) }
    }

    /// The chat in front's picker: its / list, its modes or its models.
    package var chatPicker: Picker? {
        frontChat?.picker
    }

    /// Whether the chat in front's composer holds the keys.
    package var chatHoldsKeys: Bool {
        frontChat?.holdsKeys == true
    }

    /// The new chat in front's workspace menu on the bar, whether its name is cut, and the tooltip a
    /// hover shows of it: what the drive clicks and reads; nil with no new chat in front.
    package var barWorkspace: (button: NSButton, cut: Bool, tip: String?)? {
        bar.layoutSubtreeIfNeeded()
        guard frontChat != nil, !bar.workspace.isHidden else { return nil }
        return (bar.workspace, bar.workspace.isCut, bar.workspace.tooltip?.shows == true ? bar.workspace.tip : nil)
    }

    /// The chat in front's banner's action titled `title` pressed, as a click does: false where it
    /// offers none.
    package func pressChatBanner(_ title: String) -> Bool {
        frontChat?.banner.press(title) == true
    }

    /// A drag of the files at `paths` come over the chat in front, as one from Finder comes, or
    /// (none) gone again: whether its box then wears the edge.
    package func chatTarget(files paths: [String]) -> Bool {
        guard let chat = frontChat else { return false }
        let board = Self.dragged(paths)
        defer { board.releaseGlobally() }
        _ = paths.isEmpty ? chat.drag(over: nil) : chat.entered(board)
        return chat.composer.over
    }

    /// Files of this Mac at `paths` dropped on the chat in front, as a drag from Finder comes over
    /// it and drops them: false where the chat takes none.
    package func chatDrop(files paths: [String]) -> Bool {
        guard let chat = frontChat else { return false }
        let board = Self.dragged(paths)
        defer { board.releaseGlobally() }
        _ = chat.entered(board)
        return chat.drop(board)
    }

    /// The control titled `title` (Remove, Try Again) that the chip named `name` in the chat in
    /// front's box offers now.
    package func chatChip(_ name: String, control title: String) -> NSView? {
        guard let chip = frontChat?.composer.attached.chips.first(where: { $0.view.content.name == name })?.view else { return nil }
        return ([chip.action, chip.remove] as [NSButton]).first { !$0.isHidden && ($0.title == title || $0.tip == title) }
    }

    /// Where a drag is let go over the chat in front: its box's field, or the conversation over it.
    package func chatDropPlace(box: Bool) -> NSView? {
        box ? frontChat?.composer.field : frontChat?.rows
    }

    /// The words in the chat in front's empty box that say what to ask: where a person clicks it.
    package var chatBoxWords: NSView? {
        frontChat.flatMap { $0.composer.placeholder.isHiddenOrHasHiddenAncestor ? nil : $0.composer.placeholder }
    }

    /// What the chat in front's box holds.
    package var chatDraft: String? {
        frontChat?.composer.text
    }

    /// The chat in front's composer holds `words`, as typed over what it held: false with no chat.
    package func setChatDraft(_ words: String) -> Bool {
        frontChat?.composer.text = words
        return frontChat != nil
    }

    private static func words(in view: NSView) -> [String] {
        guard !view.isHidden else { return [] }
        let own: [String] = if let field = view as? NSTextField { [field.stringValue] } else if let text = view as? NSTextView { [text.string] } else if let button = view as? SailButton { [button.busyWord ?? button.title] } else { [] }
        return own + view.subviews.flatMap(words)
    }

    /// The chat in front's signed-out line's Sign In pressed: false where no line in sight offers it.
    package func pressSignInOnTheLine() -> Bool {
        let row = model.focusedPane.flatMap { chats[$0.id] }?.rows.live.values.compactMap { $0 as? SignedOutRow }.first
        guard let button = row?.signIn, !button.isHidden else { return false }
        return button.sendAction(button.action, to: button.target)
    }

    /// The chat in front's conversation scrolled to its top: false with no chat in front.
    package func scrollChatToTop() -> Bool {
        guard let scroll = chatScroll else { return false }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        return true
    }

    /// The words of the newest row of the chat in front, joined: what the drive waits on as an
    /// answer streams.
    package var chatNewestWords: String {
        frontChat?.rows.live.max { $0.key < $1.key }.map { Self.words(in: $0.value).joined(separator: " ") } ?? ""
    }

    /// The focused chat's conversation, as the drive scrolls it.
    package var chatScroll: NSScrollView? {
        frontChat?.rows.scroll
    }
}
