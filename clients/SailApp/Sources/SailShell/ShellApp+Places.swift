import AppKit
import SailAccount
import SailAPI
import SailControls
import SailFiles
import SailLook
import SailPanels
import SailRenderer
import SailSession
import SailTerminal
import SailTerminalView


/// Where the window is and how it moves: the section and the destination shown, landing, the places visited and Back and Forward
/// through them, the jump field's places, and the keys' resting place.
extension ShellApp {
    /// Whether no one is signed in and no held session is being checked: the side panel offers Terminals alone, and the welcome
    /// shows in the canvas while Terminals is not chosen.
    var welcoming: Bool {
        flow.standing == nil && !waiting
    }

    /// The side panel and its place shown, or the Account: the jump field shut first when that changes, so what shows takes the
    /// keys as it would. Signed out, the side panel and its place: the welcome takes the keys while it shows.
    package func show(_ section: Section) {
        let section = welcoming ? .work : section
        if section != self.section { jumpField.shut() }
        model.section = section
        channels.signedOut = welcoming
        channels.isHidden = section != .work
        accountPane.isHidden = section != .account
        account.shows(section == .account)
        sayNews(atOnce: true)
        if channels.welcomes {
            welcome.claimKeys()
        } else if section == .account {
            account.shown()
        } else {
            channels.shown()
        }
        placeChanged()
        reportViewedThread()
    }

    /// The side panel and the place chosen in it shown.
    package func showWork() {
        show(.work)
    }

    /// A destination chosen on the rail, shown in the card, the jump field shut first.
    package func show(_ destination: Destination) {
        jumpField.shut()
        showWork()
        channels.show(destination)
    }

    /// What the place shows changed, or the terminals: the Window menu lists the terminals again, the window lands once the
    /// person's channels are read, and the history and the band follow once settled.
    func placeChanged() {
        showTheCompany()
        listTerminals()
        landWhenRead()
        settleSoon()
    }

    /// The thread whose conversation is drawn on screen, told to the server so it sends no push for it and keeps its words: on every
    /// change of the place, of what the pane shows, and of the window's being on screen, never of its being key (WIRE.md section 4s).
    /// The store tells only a change.
    func reportViewedThread() {
        channels.store?.focus(thread: channels.viewedThread)
    }

    /// Where the window lands for `channels`, the person's channels' ids as read: the channel they last had open on this Mac
    /// (`last`) while it is still theirs, else their Inbox (rule 20).
    package static func landing(last: String?, channels: [String]) -> WindowPlace {
        guard let last, channels.contains(last) else { return .inbox(nil) }
        return .channel(last, part: .threads, thread: nil)
    }

    /// Landing, once the person's channels are read: the place ``landing(last:channels:)`` names, shown.
    func landWhenRead() {
        guard landing, !welcoming, let me = sessions?.me else { return }
        landing = false
        guard section == .work, channels.inboxChosen else { return }
        show(Self.landing(last: lastChannel, channels: me.channels.map(\.id)))
    }

    /// Where the channel the person last had open is kept on this Mac: one person on one control plane.
    package static func lastChannelKey(plane: String, handle: String) -> String {
        "sail.lastChannel \(plane) \(handle)"
    }

    var lastChannelKey: String? {
        guard let standing = flow.standing else { return nil }
        return Self.lastChannelKey(plane: standing.controlPlane.named, handle: standing.fde)
    }

    /// The channel the person last had open on this Mac, nil for none.
    var lastChannel: String? {
        lastChannelKey.flatMap(defaults.string(forKey:))
    }

    /// Where the window is now: the Account, or the place the side panel chose; nil while the welcome shows.
    package var currentPlace: WindowPlace? {
        section == .account ? .account : channels.place
    }

    /// The place shown read on the next turn, once the action that moved it is done: so a choice
    /// made in steps (the inbox left, then a thread opened) is visited once, where it ends.
    func settleSoon() {
        guard !settling else { return }
        settling = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    /// The place shown visited (``History/visit(_:)``), its words kept, a channel kept as the last one open, and the band told
    /// where the window is and where it can go. While a question about unsaved text is up over the window, what it shows to ask
    /// is no visit: its answer moves the window on, or puts back what showed; a save it began, still under way with the question
    /// gone, leaves the person moving the window as ever.
    package func settle() {
        settling = false
        defer { channels.movedByItself = false }
        if let place = currentPlace {
            if !(asking && (channels.window ?? window).attachedSheet != nil) {
                if channels.movedByItself { model.history.replace(place) } else { model.history.visit(place) }
            }
            called[place] = Called(words: words(of: place), restricted: restricted(place))
            if case let .channel(id, _, _) = place, let key = lastChannelKey { defaults.set(id, forKey: key) }
        }
        called = called.filter { place, _ in history.entries.contains(place) && !gone(place) }
        showTheBand()
        showTheTitle()
    }

    /// The window named for what it shows (``windowTitle(company:place:)``), as the place is called now.
    func showTheTitle() {
        window.title = Self.windowTitle(company: model.company.name, place: currentPlace.map(words(of:)) ?? [])
    }

    /// What the window is called where macOS names it (Mission Control, ⌘`, the Window menu and the Dock's list; its title bar
    /// draws none): the company, then the place shown as the place's words say it, outermost first, "·" between ("Acme · # app ·
    /// Launch checklist", "Acme · Terminals · zsh"); the app's name alone where no place shows (the welcome).
    package static func windowTitle(company: String, place words: [String]) -> String {
        words.isEmpty ? title : ([company] + words).joined(separator: " · ")
    }

    /// What the store says of a thread: gone (a read of it refused as not found or forbidden, or
    /// its channel's list read without it), held (a row of its channel's list, or the thread open),
    /// or not known (its channel not read this launch).
    package enum ThreadKnown: Equatable {
        case held(ChannelThread), gone, unknown
    }

    /// What the store says of thread `thread` of channel `id`.
    package func known(_ thread: String, in id: String) -> ThreadKnown {
        guard let store = channels.store else { return .unknown }
        if store.gone(thread: thread) { return .gone }
        if let row = store.threads[id]?.first(where: { $0.id == thread }) ?? store.thread.flatMap({ $0.id == thread ? $0 : nil }) { return .held(row) }
        return store.threads[id] == nil ? .unknown : .gone
    }

    /// The places whose words are remembered: what a test reads.
    package var remembered: Set<WindowPlace> {
        Set(called.keys)
    }

    /// The thread `place` shows, and its channel: a channel's thread, or one an item of the Inbox opened.
    static func thread(of place: WindowPlace) -> (channel: String, thread: String)? {
        switch place {
        case let .channel(id, _, thread?): (id, thread)
        case let .inbox(open?): (open.channel, open.thread)
        case .channel, .inbox, .tasks, .terminals, .cloudTerminal, .configure, .account: nil
        }
    }

    /// Whether `place` shows a thread the store knows gone.
    func gone(_ place: WindowPlace) -> Bool {
        guard let (id, thread) = Self.thread(of: place) else { return false }
        return known(thread, in: id) == .gone
    }

    /// Whether `place` shows a thread only some of its channel see, as the store holds it now.
    func restricted(_ place: WindowPlace) -> Bool {
        guard let (id, thread) = Self.thread(of: place), case let .held(row) = known(thread, in: id) else { return false }
        return row.visibility != .known(.channel)
    }

    /// The remembered title of the thread `place` shows, where it may still be said: not gone, and
    /// held by the store or, of a channel not read this launch, one every member of the channel sees,
    /// the person still among them.
    func title(of place: WindowPlace) -> String? {
        guard let (id, thread) = Self.thread(of: place) else { return nil }
        switch known(thread, in: id) {
        case let .held(row): return ThreadWords.title(row.title)
        case .gone: return nil
        case .unknown:
            guard let remembered = called[place], !remembered.restricted, remembered.words.count == 2,
                  channels.store?.me?.channels.contains(where: { $0.id == id }) == true
            else { return nil }
            return remembered.words.last
        }
    }

    /// What of `place` the window can show now (``History/go(_:_:)``): a terminal still open (Terminals with none only while none
    /// is), whoever is signed in; and only while someone is, a channel still the person's (a thread of it the store knows gone, the
    /// channel alone), their inbox (a thread an item opened that is gone or of a channel no longer theirs, the Inbox alone), Tasks
    /// and Configure once the person is read, and the account.
    package func restorable(_ place: WindowPlace) -> WindowPlace? {
        if case .terminals = place {} else if flow.standing == nil { return nil }
        switch place {
        case let .channel(id, part, _):
            guard channels.store?.me?.channels.contains(where: { $0.id == id }) == true else { return nil }
            return gone(place) ? .channel(id, part: part, thread: nil) : place
        case let .inbox(open):
            guard let me = channels.store?.me else { return nil }
            guard let open, me.channels.contains(where: { $0.id == open.channel }), !gone(place) else { return .inbox(nil) }
            return place
        case .tasks, .configure:
            return channels.store?.me == nil ? nil : place
        case let .terminals(session):
            guard let session else { return terminals.model.terminals.isEmpty ? place : nil }
            return terminals.model.terminal(session) != nil ? place : nil
        case let .cloudTerminal(session):
            return channels.store?.me != nil && channels.terminalsPanel.cloudRow(session.id) != nil ? place : nil
        case .account:
            return place
        }
    }

    /// Shows `place` by the paths a click takes: the side panel's, then the place's own (a channel's
    /// row, its switch and its thread's row; a terminal's row), with their guards. A guard's question answered by keeping what is
    /// shown moves nothing, what showed before shown again, and tells `kept`.
    package func show(_ place: WindowPlace, otherwise kept: @escaping @MainActor () -> Void = {}) {
        switch place {
        case let .channel(id, part, thread):
            let before = section
            showWork()
            channels.go(to: id, part: part, thread: thread, otherwise: { [weak self] in
                if let self, before != section { show(before) }
                kept()
            })
        case let .inbox(open):
            let before = section
            showWork()
            channels.showInbox(open, otherwise: { [weak self] in
                if let self, before != section { show(before) }
                kept()
            })
        case .tasks:
            showWork()
            channels.showTasks()
        case let .terminals(session):
            showWork()
            channels.showTerminals()
            if let session { terminals.choose(session) }
        case let .cloudTerminal(session):
            showWork()
            channels.openTerminal(session)
        case let .configure(page, open):
            showWork()
            channels.showConfigure(page, open: open, otherwise: kept)
        case .account:
            show(.account)
        }
    }

    /// A notification that the terminal listed under `terminal` wants the person was clicked: the app and its window brought to
    /// the front, and the terminal shown.
    func openFromNotice(_ terminal: String) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        showTerminal(terminal)
    }

    /// The terminal listed under `terminal` shown in Terminals: one of this Mac's by its session, a Cloud session by its row; one
    /// no longer listed shows Terminals alone.
    package func showTerminal(_ terminal: String) {
        if terminals.model.terminal(terminal) != nil {
            show(.terminals(terminal))
        } else if let row = channels.terminalsPanel.cloudRow(terminal) {
            show(.cloudTerminal(row.place))
        } else {
            show(.terminals(nil))
        }
    }

    /// The title of the terminal listed under `terminal` as its row says it: one of this Mac's by its row's title, a Cloud
    /// session's with where it is (`# channel › thread · session`); nil for one not listed.
    package func title(ofTerminal terminal: String) -> String? {
        if let row = terminals.rows.first(where: { $0.session == terminal }) { return row.title }
        return channels.terminalsPanel.words(of: terminal).map { words in
            let place = [words.channel, words.thread].compactMap(\.self).joined(separator: " \(ShellWords.between) ")
            return words.session.isEmpty ? place : "\(place) · \(words.session)"
        }
    }

    /// Go ▸ Back (⌘[) and the band's Back.
    @objc func goBack(_: Any?) {
        go(-1)
    }

    /// Go ▸ Forward (⌘]) and the band's Forward.
    @objc func goForward(_: Any?) {
        go(1)
    }

    /// The nearest place `step` away the window can show, shown, once what was shown last has
    /// settled; nothing while a sheet asks or a question about unsaved text is not yet answered (a
    /// save it began still under way). Kept by a guard's question, it is gone to no longer.
    func go(_ step: Int) {
        if settling { settle() }
        guard window.attachedSheet == nil, !asking, let place = model.history.go(step, restorable) else { return }
        let going = model.history.pending
        show(place, otherwise: { [weak self] in self?.model.history.cancelPending(going) })
        settleSoon()
    }

    /// What `place` is called, outermost first, as the place line says it: "# app", "Fix the flaky
    /// upload test"; "Terminals", "zsh"; the names as they are now, else as last shown.
    package func words(of place: WindowPlace) -> [String] {
        let store = channels.store
        switch place {
        case let .channel(id, part, thread):
            guard let name = store?.me?.channels.first(where: { $0.id == id })?.name else { return Array(called[place]?.words.prefix(1) ?? []) }
            let channel = "# \(name)"
            if part != .threads { return [channel, part.said] }
            guard thread != nil else { return [channel] }
            return [channel] + (title(of: place).map { [$0] } ?? [])
        case .inbox:
            return [InboxWords.inbox] + (title(of: place).map { [$0] } ?? [])
        case .tasks:
            return [BoardWords.tasks]
        case let .configure(page, open):
            let opened = open.flatMap { channels.configurePages.title(of: page, open: $0) ?? called[place]?.words.last }
            return [FoundationWords.configure, page.title] + (opened.map { [$0] } ?? [])
        case let .terminals(session):
            return [TerminalsWords.terminals] + (session.flatMap { session in terminals.rows.first { $0.session == session }?.title }.map { [$0] } ?? [])
        case let .cloudTerminal(session):
            return [TerminalsWords.terminals] + (channels.terminalsPanel.cloudRow(session.id).map { [$0.title] } ?? [])
        case .account:
            return [RailWords.account]
        }
    }

    /// The band offers Back and Forward where they lead somewhere.
    func showTheBand() {
        model.canGoBack = !asking && history.can(-1, restorable)
        model.canGoForward = !asking && history.can(1, restorable)
    }

    /// Go ▸ Jump to Place (⌘K) and a click on the place line: the line turned into the jump field,
    /// or, open already, its words chosen to be typed over.
    @objc func jump(_: Any?) {
        guard window.attachedSheet == nil else { return }
        if settling { settle() }
        jumpField.open()
    }

    /// Every place the jump field can list, as the app holds them now: the person's channels, their inbox, Tasks and Configure's
    /// pages, the threads held of the open channel, then the threads visited, and this Mac's terminals, which need no sign-in. No search of the server: none
    /// exists yet.
    package func jumpTargets() -> [JumpTarget] {
        var targets: [JumpTarget] = []
        if let store = channels.store, let me = store.me {
            targets += me.channels.map { JumpTarget(.channel, $0.name, place: .channel($0.id, part: channels.parts[$0.id] ?? .threads, thread: nil)) }
            targets.append(JumpTarget(.channel, InboxWords.inbox, place: .inbox(nil)))
            targets.append(JumpTarget(.channel, BoardWords.tasks, place: .tasks))
            targets += ConfigurePage.allCases.map { JumpTarget(.channel, $0.title, context: FoundationWords.configure, place: .configure($0)) }
            if let open = store.openChannel, let name = me.channels.first(where: { $0.id == open })?.name {
                targets += (store.threads[open] ?? []).filter { known($0.id, in: open) != .gone }.map { JumpTarget(.thread, ThreadWords.title($0.title), context: "# \(name)", place: .channel(open, part: .threads, thread: $0.id)) }
            }
        }
        for place in history.entries.reversed() {
            guard case .channel(_, _, _?) = place, restorable(place) == place, let title = title(of: place), let channel = words(of: place).first else { continue }
            targets.append(JumpTarget(.thread, title, context: channel, place: place))
        }
        targets += terminals.rows.map { JumpTarget(.terminal, $0.title, context: TerminalsWords.terminals, place: .terminals($0.session)) }
        return targets
    }

    /// The places visited, newest first, that the window can still show, the one shown left out:
    /// what the jump field lists before anything is typed.
    package func recentTargets() -> [JumpTarget] {
        var seen: Set<WindowPlace> = currentPlace.map { [$0] } ?? []
        return history.recent(History.cap).compactMap { visited -> JumpTarget? in
            guard let place = restorable(visited), seen.insert(place).inserted else { return nil }
            let said = words(of: place)
            guard let title = said.last else { return nil }
            let context = said.count > 1 ? said.dropLast().joined(separator: " \(ShellWords.between) ") : nil
            return switch place {
            case let .channel(_, _, thread): JumpTarget(thread == nil ? .channel : .thread, title, context: context, place: place)
            case let .inbox(open): JumpTarget(open == nil ? .channel : .thread, title, context: context, place: place)
            case .tasks, .configure: JumpTarget(.channel, title, context: context, place: place)
            case .terminals, .cloudTerminal: JumpTarget(.terminal, title, context: context, place: place)
            case .account: nil
            }
        }
    }

    /// A place the jump field listed, gone to: exactly that place, by the paths Back takes.
    package func jump(to target: JumpTarget) {
        show(target.place)
        settleSoon()
    }

    /// Whether the window can still show exactly `target`'s place: not a channel left, a thread
    /// gone or a terminal closed since it was listed.
    package func shows(_ target: JumpTarget) -> Bool {
        restorable(target.place) == target.place
    }

    /// Where the keys rest in what shows: the chosen terminal in Terminals, Tasks' board, the welcome's field.
    var restingResponder: NSResponder? {
        guard section == .work else { return nil }
        if channels.welcomes { return welcome.field?.field }
        if channels.tasksChosen { return channels.tasksPane }
        guard channels.terminalsChosen else { return nil }
        return terminals.chosen?.terminal
    }

    /// Account (⌘,), from the app's menu or the user menu: the Account pane.
    @objc public func showAccount(_: Any?) {
        show(.account)
    }

    /// The Appearance chosen last, taken before the window shows, so it opens in that look.
    static func takeRememberedAppearance(
        from defaults: UserDefaults, into set: (NSAppearance?) -> Void = { NSApplication.shared.appearance = $0 }
    ) {
        set(Appearance.stored(in: defaults).appearance)
    }

    /// Appearance chosen: kept for the next launch, and the app's from now (System, the Mac's, which
    /// the app follows as it changes).
    func choose(_ appearance: Appearance) {
        appearance.store(in: defaults)
        model.theme = appearance
        setAppearance(appearance.appearance)
    }

    func chose(_ item: UserMenuContent.Item) {
        switch item {
        case .account: show(.account)
        case .signIn:
            show(.work)
            channels.showWelcome()
            welcome.claimKeys()
        case .changeServer: changeServer(nil)
        case .signOut: signOut(nil)
        }
    }
}
