import AppKit
import SailAPI
import SailChat
import SailControls
import SailWorkbench

/// Every live session of the person's as a tab, and where a new one opens: ⌘T a tab like the one
/// in front, the strip's + New session, a Chat person with nothing open a new chat in their last
/// workspace. A sweep (``SessionsSweep``) adopts each live session of the person's that no tab
/// holds, terminal or chat, as a last tab: once the restore is done, at each sign-in, and when
/// Sessions shows and the last sweep is a minute old.
extension WorkbenchView {
    /// Sweeps the running workspaces of whoever is signed in now for their live sessions, each
    /// listing adopted as it lands; the sweep under way is cancelled, and this one asks nothing
    /// until it has ended, so no more than ``SessionsSweep/inFlight`` requests are ever in flight.
    func sweepSessions() {
        guard arranged, let person = signedIn()?.handle, let client = chatClient() else { return }
        let number = sweep.start(at: now()), last = model.lastWorkspace(for: person), before = sweeping
        before?.cancel()
        sweptFor = person
        sweeping = Task { [weak self] in
            await before?.value
            let whole = await SessionsSweep.run(for: person, through: client, first: last) { [weak self] list in
                await self?.listed(list, sweep: number, for: person)
            } rounded: { [weak self] in
                await self?.rounded(sweep: number, for: person)
            } found: { [weak self] place, listing in
                await self?.adopt(listing, in: place, sweep: number, for: person)
            }
            self?.swept(number, whole: whole)
        }
    }

    /// The workspaces of a project, of sweep `number` for `person`: noted while that sweep is the
    /// newest and `person` still signed in, a tab in a thread's computer of theirs called by its thread's title.
    private func listed(_ list: WorkspaceList, sweep number: Int, for person: String) {
        guard sweep.takes(number), signedIn()?.handle == person else { return }
        sweep.listed(list, for: person)
        if model.titled(list, for: person) { apply() }
        showBar()
        landWhenAnswered()
    }

    /// Sweep `number`'s first round is over, every project's workspaces listing answered or failed:
    /// noted while that sweep is the newest and `person` still signed in.
    private func rounded(sweep number: Int, for person: String) {
        guard sweep.takes(number), signedIn()?.handle == person else { return }
        sweep.rounded()
        landWhenAnswered()
    }

    /// Sweep `number` ended, `whole` when every listing answered: while it is the newest, what it
    /// found is what the + and the bar's menu go by.
    private func swept(_ number: Int, whole: Bool) {
        guard sweep.takes(number) else { return }
        sweep.ended(whole: whole)
        showBar()
        landWhenAnswered()
    }

    /// The sweep under way cancelled, none of its answers taken: on sign-out, and while the window
    /// is off screen (``away(_:)``) or the view out of it. The next showing sweeps again.
    func stopSweeping() {
        sweeping?.cancel()
        sweep.stop()
    }

    /// The window off screen (hidden, minimised, closed) or back: a workspace's files are followed
    /// and the sessions swept only while it is on screen; back with Sessions shown, a sweep that
    /// stopped, or one a minute old, runs again, so a landing it held goes on.
    func away(_ away: Bool) {
        connectFiles(away: away)
        if away { return stopSweeping() }
        if !isHidden { sweepWhenStale() }
    }

    /// `person` signed in, or no one: their sessions swept unless the last sweep was theirs already;
    /// no one, the sweep and the landing under way stopped, and the empty card says what it says
    /// with no one signed in.
    func sweepFor(_ person: String?) {
        guard let person else {
            sweptFor = nil
            landing = nil
            empty = nil
            stopSweeping()
            return apply()
        }
        if person != sweptFor { sweepSessions() }
    }

    /// Workspace `place`'s `listing`, of sweep `number` for `person`: adopted while that sweep is
    /// the newest and `person` still signed in.
    func adopt(_ listing: RunnerSessions, in place: Place, sweep number: Int, for person: String) {
        guard sweep.takes(number), signedIn()?.handle == person else { return }
        sweep.answered(place)
        let before = TabMenu(model), made = model.adopt(listing: listing, in: place, for: person, beside: held, closed: closedHere)
        open(made)
        if !made.isEmpty || TabMenu(model) != before { apply() }
        landWhenAnswered()
    }

    /// The views of panes `made`, attached; a pane whose view cannot be made closed.
    func open(_ made: [PaneID]) {
        let size = points
        for id in made {
            if let pane = model.panes[id], !opened(pane, start: .attach, points: size) { model.close(id) }
        }
    }

    /// Sessions shown: swept again when the last sweep is a minute old or more.
    func sweepWhenStale() {
        if sweep.due(at: now()) { sweepSessions() }
    }

    /// ⌘T: a tab like the one in front (``Workbench/likeFront(chatFirst:agent:hostNames:isFolder:home:)``),
    /// a terminal of this Mac's where a new tab of it opens; with nothing in front, or for a Chat
    /// person with no chat in front, where they land (``land(asked:)``), so a Chat person's ⌘T never
    /// opens a terminal.
    func openLikeFront() {
        guard let front = model.focusedPane, front.converses || preference != .chat else { return land(asked: true) }
        switch model.likeFront(chatFirst: false, agent: nil, hostNames: [Self.hostName], isFolder: Self.isFolder, home: locals.home) {
        case let .newChat(place, agent): openChat(agent, in: place)
        case let .terminal(place, agent): openTab(in: place.onRunner ? place : newPlace(), agent: agent)
        }
    }

    /// Where a person lands, with nothing open or `asked` (⌘T, the empty card): a Chat person in a
    /// new chat in the workspace the sweep under way names (``landWhenAnswered()``): one chat at
    /// most, whichever workspace agents read answers first opening it; anyone else, or with no one
    /// signed in, in a shell of this Mac's, unasked only once its shells are listed: else the empty
    /// card, nothing attached to a host that did not answer. A Chat person lands unasked once: with
    /// a landing under way, or its answer said in the empty card, only an ask lands them again, so
    /// this Mac's shells listed late never take away a refusal before Try Again is pressed; the card
    /// is shown again all the same, hidden as it was while this Mac's kept shells were awaited.
    func land(asked: Bool) {
        guard preference == .chat, signedIn() != nil else {
            guard asked || thisMacListed else {
                empty = nil
                return apply()
            }
            return openTab(in: newPlace())
        }
        guard asked || (landing == nil && empty == nil) else { return apply() }
        landing = Landing(asked: asked)
        landWhenAnswered()
    }

    /// The landing under way, once the newest sweep can say where (``SessionsSweep/landing(last:at:)``),
    /// unasked only while no tab is open: a new chat there, else the empty card saying why; until
    /// then the empty card says the sessions are being listed (``waitToLand()``).
    func landWhenAnswered() {
        guard let under = landing, !under.opening else { return }
        guard under.asked || model.tabs.isEmpty, preference == .chat, let person = signedIn()?.handle else { return endLanding(under) }
        guard let answer = sweep.landing(last: model.lastWorkspace(for: person), at: now()) else { return waitToLand() }
        guard case let .workspace(place) = answer else {
            landing = nil
            return sayEmpty(answer == .none ? .noWorkspace : .unlisted)
        }
        landing?.opening = true
        chatAgent(in: place, keeping: nil) { [weak self] read in
            guard let self, let under = landing, under.opening else { return }
            guard under.asked || model.tabs.isEmpty, preference == .chat, signedIn()?.handle == person else { return endLanding(under) }
            landing = nil
            switch read {
            case let .chats(agent): openChat(agent, in: place)
            case .nothingChats: sayEmpty(.nothingChats(place))
            case let .failed(error): sayEmpty(.unread(ChatWords.refusal(error) ?? error.description))
            }
        }
    }

    /// Landing `under` ends with nothing opened or said, its person no longer one who lands so: the
    /// empty card says what it says for them with nothing open, never that sessions are still
    /// being listed, and an asked one's ask to show ends with it, or it would refuse every later Open.
    private func endLanding(_ under: Landing) {
        landing = nil
        empty = nil
        if under.asked { dropAsk() }
        apply()
    }

    /// The landing waits: the card says the sessions are being listed, woken to look again once the
    /// wait for the first round is out (``SessionsSweep/waitLeft(at:)``); past it, with New Chat too,
    /// so a person whose workspaces have not answered yet has something to press; an ask to show
    /// waits no longer than that either, the tabs there shown.
    private func waitToLand() {
        landingWake?.invalidate()
        guard let left = sweep.waitLeft(at: now()), left > 0 else {
            sayEmpty(sweep.startedAt == nil ? .listing : .stillListing)
            return showAsked()
        }
        landingWake = Timer.scheduledTimer(withTimeInterval: left, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.landWhenAnswered() }
        }
        sayEmpty(.listing)
    }

    /// A landing under way: whether the person asked for it, and whether it is opening its chat,
    /// its workspace's agents being read.
    struct Landing {
        var asked: Bool
        var opening = false
    }

    /// Where a new session of the person's goes with no tab of a workspace in front
    /// (``SessionsSweep/workspace(last:)``).
    var workspace: Place? {
        sweep.workspace(last: model.lastWorkspace(for: signedIn()?.handle))
    }

    /// The strip's +: New session for the workspace of the tab in front, else the person's
    /// (``workspace``); with no one signed in or no workspace known, a Chat person's Workspaces,
    /// anyone else's shell.
    func plusPressed() {
        let front = model.focusedPane.map(\.place).flatMap { $0.onRunner ? $0 : nil }
        guard signedIn() != nil, let place = front ?? workspace else {
            return preference == .chat ? onWorkspaces() : openTab(in: newPlace())
        }
        onNewSession(place, strip.add)
    }

    /// What the bar's workspace picker lists for new chat `pane`: the person's own workspaces,
    /// running first (``SessionsSweep/choices``), its own among them.
    func workspaceChoices(for pane: Pane) -> [Place] {
        sweep.choices.contains(pane.place) ? sweep.choices : [pane.place] + sweep.choices
    }

    /// The bar's workspace pop-up pressed: the new chat in front's workspaces as "harbor · dock"
    /// in the picker under it, its own checked, each choice naming the pane; pressed again, closed.
    /// It closes as another pane comes in front (``showBar()``).
    @objc func openWorkspaces(_: Any?) {
        if barPicker.anchor === bar.workspace { return barPicker.close() }
        guard let pane = model.focusedPane, pane.form == .newChat else { return }
        let places = workspaceChoices(for: pane)
        let items = places.map { Picker.Item(MenuRow.Content("\($0.names.project) · \($0.names.name)", current: $0 == pane.place)) }
        workspacesPane = pane.id
        barPicker.open(items, from: bar.workspace, withKeys: NSApp.currentEvent?.type == .keyDown) { [weak self] index in self?.choseWorkspace(places[index], for: pane.id) }
    }

    /// A choice of the bar's workspace picker: new chat `id` moves to `place`.
    func choseWorkspace(_ place: Place, for id: PaneID) {
        guard let pane = model.panes[id], pane.form == .newChat, place != pane.place else { return }
        move(id, to: place)
    }

    /// New chat `id` moved to workspace `place`, its draft kept and its field given the keys, as
    /// that workspace's agents say it chats there (``chatAgent(in:keeping:then:)``); where nothing
    /// chats, the agents cannot be read, or once its first message was sent, it stays, the first
    /// two saying so in one line. Only the newest choice for the pane moves it.
    func move(_ id: PaneID, to place: Place) {
        moves = moves.filter { model.panes[$0.key] != nil }
        moves[id, default: 0] += 1
        let number = moves[id]
        chatAgent(in: place, keeping: model.panes[id]?.agent) { [weak self] read in
            guard let self, moves[id] == number, model.panes[id]?.form == .newChat else { return }
            switch read {
            case let .chats(agent):
                model.move(newChat: id, to: place, agent: agent)
                if let view = chats[id] { unmake(view) }
                if let pane = model.panes[id], makeChat(pane) == nil { model.close(id) }
                apply()
                if model.focusedPane?.id == id { chats[id]?.focusField() }
            case .nothingChats: chats[id]?.conversation.moveRefused(EmptyCard.nothingChats(place).words)
            case let .failed(error): chats[id]?.conversation.moveRefused(ChatWords.refusal(error) ?? error.description)
            }
        }
    }

    /// What a workspace's agents said of a new chat there: how it starts, that nothing chats there,
    /// or that they could not be read.
    enum ChatRead {
        case chats(AgentStart)
        case nothingChats
        case failed(SailError)
    }

    /// `then` with how a new chat starts in workspace `place`, read from its agents: `kept`'s
    /// harness and mode where offered there, else the person's starts', else its first chat harness
    /// in its default mode; nothing chats where none is offered; failed when they cannot be read.
    private func chatAgent(in place: Place, keeping kept: AgentStart?, then: @escaping @MainActor (ChatRead) -> Void) {
        guard let client = chatClient() else { return then(.failed(.signIn(.signedOut))) }
        var remembered = memory()
        if let kept { remembered.remember(kept) }
        let names = place.names, starts = remembered
        Task {
            do throws(SailError) {
                let agents = try await client.send(.agents(workspace: names.name, project: names.project))
                guard case let .start(agent) = NewSession(agents, memory: starts, preference: .chat).readiness else { return then(.nothingChats) }
                then(.chats(agent))
            } catch {
                then(.failed(error))
            }
        }
    }

    /// The empty card's words and button for `empty`, shown until a tab opens. It answers an ask to
    /// show with no tab open, or once no landing is under way: with tabs open a landing that still
    /// waits may yet open its chat, and one that ended opens none, so the tabs there are shown.
    func sayEmpty(_ empty: EmptyCard) {
        self.empty = empty
        apply()
        if model.tabs.isEmpty || landing == nil { showAsked() }
    }

    /// What the empty card says while no tab is open: nothing open, by how the person works, or
    /// where a Chat person's landing is: listing, or why it opened no chat.
    enum EmptyCard: Equatable {
        case noTerminal, noChat, noWorkspace, listing, stillListing, unlisted
        case nothingChats(Place)
        case unread(String)

        var words: String {
            switch self {
            case .noTerminal: "No terminal is open"
            case .noChat: "No chat is open"
            case .noWorkspace: "You have no workspace yet"
            case .listing, .stillListing: "Listing your sessions"
            case .unlisted: "Couldn’t list your workspaces"
            case let .nothingChats(place): "Nothing chats in \(place.names.project) · \(place.names.name)"
            case let .unread(words): words
            }
        }

        /// The button under the words; none while listing, until the landing's wait is out.
        var button: String? {
            switch self {
            case .noTerminal: "New Terminal"
            case .noChat, .stillListing: "New Chat"
            case .noWorkspace, .nothingChats: "Workspaces"
            case .unlisted, .unread: ChatWords.tryAgain
            case .listing: nil
            }
        }
    }

    /// What the empty card says now.
    var emptySaid: EmptyCard {
        empty ?? (preference == .chat ? .noChat : .noTerminal)
    }

    /// The empty card's button: a tab like ⌘T's, Workspaces, or Try Again: swept again and landed.
    @objc func emptyPressed() {
        switch emptySaid {
        case .noTerminal, .noChat, .stillListing: newTab(nil)
        case .noWorkspace, .nothingChats: onWorkspaces()
        case .unlisted, .unread:
            sweepSessions()
            land(asked: true)
        case .listing: break
        }
    }
}
