import AppKit
import SailAPI
import SailChat
import SailControls
import SailFiles
import SailLook
import SailSession
import SailTerminalWire

/// The thread a channel's list opened, in the third column of the Channels section: its header (``ThreadHeader``), its
/// conversation (``ThreadConversation``) and the chat's own composer at its foot, as the store's ``ThreadScreen`` says them. Each is
/// drawn again only for what touched it: the header for the thread, the conversation for its messages, the speaking line alone for
/// the agent's words. Return sends while no turn of the agent's is open, and queues the reply after its step while one is (the
/// composer's own Send or Queue says which); Stop stops the turn. What the person wrote is kept for each thread while the app runs.
/// The thread is marked read to its newest message while it is shown, the window is key and that message is in sight, and again as
/// newer ones come while that holds. The owner's Terminal and Files open in a pane beside the conversation, from the header's
/// buttons or View ▸ Show Terminal and Show Files, which close it again, as its own header's Close does (``ThreadSideHeader``);
/// its tabs switch between them, and after them it says the template version the computer was made from while a newer one is
/// current, live as the thread is told it (``standing``). Where the thread is narrower than ``besideLeast`` the pane takes the conversation's place, and
/// its header's Back closes it. Opening Terminal gives it the keys; closing the pane, or switching it to Files, gives them to the
/// composer where they were held in the pane or by no view, and leaves them where they were elsewhere; nothing hidden holds them.
/// Opening Files gives the keys to their tree, or the file in front of it (kept on no view until the first ticket is answered).
/// Terminal is in the thread's computer (``ThreadTerminal``), asked of the thread
/// alone, made the first time it is chosen and kept while the thread stays open, so choosing it again asks nothing; it ends when
/// another thread or none is shown, the store is replaced or no longer asks, or the pane leaves its window. Files are the
/// computer's files (``ThreadFiles``), asked of the thread alone the first time they show on a running computer and kept while the
/// thread stays open, so choosing them again asks nothing: the tree, and a file opened from it over the tree, edited, saved and
/// compared there; they end when another thread or none is shown, the store is replaced, the computer is gone, or the pane leaves its
/// window, a file's unsaved text asking first wherever a person leaves it (``askToLeave(then:otherwise:)``) and kept where nothing
/// can ask (``letGoFiles(gone:)``): shown only to its owner, over all of the pane, until saved or discarded. Terminal and Files say
/// the computer in their place while it is not there to open (``ComputerSaid``): none yet, or failed, why, each offering Start
/// Computer; being made or started; and stopped, offering Start Computer, in Files (a files ticket never starts it) and in a
/// Terminal made before it stopped, whose reconnects wait for it to run, as Files' tickets do (``ComputerWatch``). So the header's buttons open them whatever the computer, and are off, saying why, only while Sail does not
/// ask the server, when both say the connection's word in their place. A person's choice of Terminal on a stopped computer starts
/// it, by its ticket where no terminal is made, else by a start, and a Terminal so opened stays through the start it begins; nothing
/// else asks a ticket or a start of a stopped computer. The keys follow one rule: a person's gesture
/// for the Terminal (choosing it on a computer a terminal comes from, Start Computer or Try Again pressed in it, Try Again or Open
/// Again on it) gives it the keys where it shows, else gives them to no view, kept for it; a terminal coming into sight (made, or
/// shown again as its computer runs) takes them only where no view holds them or they are already in it, never from a view the
/// person gave them to (``ThreadTerminal/arrived()``); kept on no view for one that then does not come (its start refused, its
/// computer failed), they go to the composer. With no thread it says to choose one; a thread let go while open says it is
/// gone. New Thread writes a new thread here: an optional title over the composer, its
/// first message in it. One that failed and made nothing is sent again as it was under the same client id, and with other words
/// is another thread, under another. One on its way, or that may be the server's (``SessionStore/Outgoing/mayBeTaken``), keeps
/// the words it was sent with, which cannot be changed, and Send asks again under the same client id, so no second thread is
/// made. Words sent are no draft from then on: they are the attempt's, in the store. Left (another thread or channel, New Thread
/// again, another sign-in), one on its way or that may be the server's is the store's to ask again
/// (``SessionStore/discard(_:)``), and one that made nothing stays as it is; either keeps its row in the list, and choosing that
/// row writes it here again, the person's to send (``SessionStore/attend(_:)``).
/// While the thread is not ``SessionStore/writable`` (its read has not answered, or the store no longer asks the server) nothing is
/// sent from it and it is not marked read: the composer keeps what is typed with Send and Stop off, and an ask's card takes no
/// press; once the store no longer asks, New Thread sends nothing either. A thread whose read failed while its rows are held says
/// so in a banner over them, with Try Again where asking again may mend it. Its header says the thread's task (``ThreadTask``): its
/// stage and claimant in words, and on ⋯ what the person may do with it (``TaskOffer``) as its own fields allow, Add to Board off
/// the board; a write of it is in flight on ⋯, offering nothing until it is answered, and its
/// failure is said in a banner under the header as a new thread's row says one: refused, in the server's words with Discard; or not
/// known, with Ask Again. A store made again for another person lets go of what this one wrote.
@MainActor
package final class ThreadPane: NSView {
    /// How many times its header was made or told its state, and its screen derived whole from the store.
    package struct Draws: Equatable {
        package var header = 0, screens = 0
    }

    /// What it shows.
    package enum Showing: Equatable {
        case none
        case thread(String)
        case gone
        /// A new thread being written in the channel; the client id it was sent under, once it was.
        case composing(channel: String, sent: ClientID?)
    }

    /// The least it is ever laid in: the conversation's least, in which its owner's header leaves nothing overlapping
    /// (``ThreadHeader/least``).
    package static let least = 360.0
    /// The least the pane beside the conversation is, a terminal's useful width, and the most it grows to, half the thread up to it.
    package static let sideLeast = 360.0, sideMost = 480.0
    /// The least it shows Terminal or Files beside the conversation, each at its least; narrower, they take the conversation's
    /// place.
    package static let besideLeast = least + sideLeast

    /// The store of the person signed in; another lets go of what was drawn from this one.
    var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            closeKeptOfAnother()
            screen = nil
            endComputer()
            letGoFiles()
            showKept()
        }
    }
    /// What the owner's Terminal is made with; nil, none is.
    var machine: ThreadMachine?
    /// The thread's Terminal, once made, in its computer.
    private(set) var computer: (thread: String, terminal: ThreadTerminal?)?
    /// How the Terminal a person opened on a stopped computer starts it; nil, it starts nothing.
    private var startsComputer: Starting?
    /// The thread's Files, once asked, in its computer.
    var files: ThreadFiles?
    /// The Files kept past their thread with unsaved text (``letGoFiles(gone:)``).
    var kept: KeptFiles?
    /// The Files' file is being asked about: they show in their part whatever would be said in its place, and their part opens
    /// while the header's buttons are off.
    private(set) var revealing = false
    /// The folder each workspace's tree was rooted at, by its key, while the app runs.
    var filesRoots: [String: FileName] = [:]
    var now: @MainActor () -> Date = { Date() }
    /// Whether `window` is one the person is looking at: its key one. A test, which orders none in, says.
    var seen: @MainActor (NSWindow?) -> Bool = { $0?.isKeyWindow == true }
    var look: Look {
        didSet { relook() }
    }

    package private(set) var showing = Showing.none {
        didSet {
            guard case let .composing(channel, sent?) = oldValue, showing != oldValue else { return }
            leave(sent, in: channel)
        }
    }
    package private(set) var header: ThreadHeader?
    package let conversation: ThreadConversation
    private(set) var composer: ComposerView
    /// A new thread's title, while one is written.
    package let title: SailTextField
    /// What the pane says in place of a thread: choose one, gone, or its computer; and its title.
    package private(set) var state: EmptyState?
    package private(set) var stated: String?
    /// The part open in the pane beside the conversation, Terminal or Files; the conversation while none is.
    package private(set) var part = ThreadPart.conversation
    /// The header of the pane beside the conversation, while one is open.
    package private(set) var sideHeader: ThreadSideHeader?
    package private(set) var draws = Draws()
    /// What the person wrote and did not send, by thread; a new thread's by its channel.
    package private(set) var drafts: [String: String] = [:]
    /// Whose words ``drafts`` are: the person of the store they were written under.
    private var writer: String?
    /// Why the thread's read failed while its rows are held, over them.
    package private(set) var banner: Banner?
    private var warned: SailError?
    /// What became of a write of the thread's task that failed, under the header.
    package private(set) var taskNote: Banner?
    private var noted: WriteOutcome?
    /// The composer was made in a look before the one shown, while it was hidden.
    private var composerStale = false
    private(set) var screen: ThreadScreen?
    let mono: LabelFont
    let titleFont: TitleFont

    init(look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        conversation = ThreadConversation(look: look, mono: mono)
        composer = ComposerView(ink: ChatInk(look: look, mono: mono))
        title = SailTextField(label: nil, placeholder: ThreadWords.title, look: look, mono: mono)
        super.init(frame: .zero)
        for view: NSView in [conversation, composer, title] {
            addSubview(view)
        }
        wire()
        conversation.onSteps = { [weak self] id in self?.store?.toggle(steps: id) }
        conversation.onAnswer = { [weak self] id, answer in self?.store?.answer(ask: id, with: answer) }
        conversation.onTryAgain = { [weak self] id in self?.store?.retry(id) }
        conversation.onTop = { [weak self] in self?.store?.older() }
        conversation.onMoved = { [weak self] in self?.markRead() }
        say(.choose)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override package var isFlipped: Bool {
        true
    }

    private func wire() {
        composer.onSend = { [weak self] text in self?.send(text) }
        composer.onStop = { [weak self] in self?.store?.interrupt() }
        composer.onDraft = { [weak self] text in
            guard let self, let key = draftKey, attempt == nil else { return }
            drafts[key] = text
        }
    }

    /// The key the composer's words are kept under now.
    private var draftKey: String? {
        switch showing {
        case let .thread(id): id
        case let .composing(channel, _): "\u{0}" + channel
        case .none, .gone: nil
        }
    }

    /// What a change of the store's touched, drawn again: the header for the thread, the conversation for its messages and for the
    /// connection (whether an ask can be answered), the speaking line alone for the agent's words.
    func changed(_ changed: SessionStore.Changed) {
        if keysKept, KeyHolder.of(window?.firstResponder) is NSView { keysKept = false }
        if let person = store?.me?.person.id, person != writer {
            if writer != nil { drafts = [:] }
            writer = person
        }
        closeKeptOfAnother()
        if case .composing = showing { return composed() }
        if changed == .spoken, let store, case let .thread(id) = showing, store.openThread == id { return conversation.speak(store.speakingLine()) }
        draws.screens += 1
        guard let store, let screen = store.threadScreen(now: now()) else {
            if case .thread = showing { clear(gone: true) }
            return
        }
        let fresh = showing != .thread(screen.id)
        if fresh { open(screen.id) }
        if fresh || !changed.isDisjoint(with: [.thread, .board, .connection]) { drawHeader(screen) }
        if fresh || !changed.isDisjoint(with: [.messages, .connection]) {
            conversation.show(screen.lines)
        } else if changed.contains(.spoken) {
            conversation.speak(store.speakingLine())
        }
        if fresh || !changed.isDisjoint(with: [.thread, .messages, .connection]) { offer(screen) }
        self.screen = screen
        sideHeader?.standing = standing
        showComputer()
        showFiles()
        say(screen.head == nil ? screen.failed.map { .failed($0) } : partSaid)
        warn(screen.head == nil || !conversationShows ? nil : screen.failed)
        settleKeys()
        markRead()
    }

    /// Thread `id` shown in place of what was: its draft in the composer, nothing beside the conversation.
    private func open(_ id: String) {
        showing = .thread(id)
        closeSide()
        if files?.thread != id { letGoFiles() }
        header?.removeFromSuperview()
        header = nil
        composer.text = drafts[id] ?? ""
        needsLayout = true
    }

    /// No thread: the pane says to choose one, or that the one open is gone.
    func clear(gone: Bool = false) {
        guard showing != .none || gone else { return }
        let was = showing
        showing = gone ? .gone : .none
        closeSide()
        endComputer()
        letGoFiles(gone: gone && was != .none)
        header?.removeFromSuperview()
        header = nil
        screen = nil
        showKept()
        conversation.show([])
        warn(nil)
        note(nil)
        say(gone ? .gone : .choose)
    }

    private func drawHeader(_ screen: ThreadScreen) {
        guard let facts = screen.head else { return }
        draws.header += 1
        if header?.facts != facts {
            header?.removeFromSuperview()
            let made = ThreadHeader(facts, look: look, mono: mono)
            made.onOpen = { [weak self] part in _ = self?.toggle(part) }
            made.onTask = { [weak self] offer in
                guard let self, case let .thread(id) = showing else { return }
                store?.act(offer, on: id)
            }
            made.open = part == .conversation ? nil : part
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            header = made
            needsLayout = true
        }
        let thread = store?.thread.flatMap { $0.id == screen.id ? $0 : nil }
        let stage = thread?.task.flatMap { if case let .known(stage) = $0.stage { stage } else { nil } }
        header?.status = Status(screen.state, stage: stage)
        header?.off = store?.asks != true ? .notConnected(store.flatMap { ChannelConnection($0.connection).said }) : nil
        header?.task = task(screen.id)
        if part != .conversation, header?.facts.beside.contains(part) != true { choose(.conversation) }
        note(store?.outcome(ofTask: screen.id).flatMap(WriteOutcome.init))
    }

    /// Thread `id`'s task as its header says it to the person, once the thread is read: the stage and claimant of its task while it
    /// is on the board in a stage the app knows; what they may do with it while the store asks the server, and a write of it under
    /// way. It offers exactly what the task's own fields allow: whether the tasks it waits for are done, and whether another waits
    /// for it, only the board knows, so Claim, Drop and Take Off the Board are offered here and the server's words refuse them where
    /// those say no (the board's card, which knows, withholds them).
    private func task(_ id: String) -> ThreadTask? {
        guard let store, let thread = store.thread, thread.id == id, let me = store.me?.person.id else { return nil }
        let said = thread.task.flatMap { task -> String? in
            guard case let .known(stage) = task.stage else { return nil }
            return BoardWords.staged(stage, claimant: task.claimant.map { store.name(of: $0, in: thread.channelID) ?? SessionStore.someone })
        }
        let offers = store.writable ? TaskOffer.offered(thread.task, me: me, blocked: false, waitedOn: false) : []
        return ThreadTask(said: said, offers: offers, busy: store.busy(task: id))
    }

    /// What the composer offers: Send or Queue while the person may post, Stop while a turn they may stop is open, and the server's
    /// refusal of the last stop on the line above it, or else why the agent's controls are absent for a person who may not direct
    /// it; while an ask waits on the person, its card's button is the one primary.
    private func offer(_ screen: ThreadScreen) {
        let composer = screen.composer
        let offers = Composer(verb: composer.canPost ? composer.sendOrQueue ? .queue : .send : nil, stop: composer.canInterrupt ? .stop : nil, changes: false)
        let line = composer.refused.flatMap(ChatWords.refusal).map { (words: $0, tone: Tint(look.error), tip: String?.none) }
            ?? (composer.commentsOnly ? (words: ThreadWords.commentsOnly, tone: look.textSecondary, tip: String?.none) : nil)
        let asked = screen.lines.contains { if case let .ask(ask) = $0.facts { ask.state.open && !ask.buttons.isEmpty } else { false } }
        self.composer.show(offers, placeholder: ThreadWords.reply, answering: asked, queued: [], line: line, ended: nil)
    }

    /// The person sent `text`: a reply, queued after the agent's step while its turn is open; or a new thread's first message.
    private func send(_ text: String) {
        guard let store, ComposerBox.hasWords(text) else { return }
        switch showing {
        case .thread:
            store.post(text, when: screen?.composer.sendOrQueue == true ? .afterThisStep : .now)
        case let .composing(channel, _):
            let named = title.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), titled = named.isEmpty ? nil : named
            if let attempt, attempt.failed == nil || attempt.mayBeTaken || attempt.text == text && attempt.into == .channel(channel, title: titled) {
                store.retry(attempt.clientID)
            } else {
                guard let started = store.startThread(in: channel, text: text, title: titled) else { return }
                if let attempt { store.discard(attempt.clientID) }
                drafts["\u{0}" + channel] = nil
                showing = .composing(channel: channel, sent: started)
            }
            return composed()
        case .none, .gone: return
        }
        composer.text = ""
    }

    /// The thread is marked read to its newest message while it is shown in a key window and that message is in sight; the store
    /// decides whether a mark goes (``SessionStore/read(thread:through:)``).
    private func markRead() {
        guard let store, let screen, case .thread = showing, let newest = screen.newest, conversationShows, !isHiddenOrHasHiddenAncestor, seen(window), conversation.newestInSight else { return }
        store.read(thread: screen.id, through: newest)
    }

    /// The window became key, or the pane came into sight: what is in sight is read.
    func cameIntoSight() {
        markRead()
    }

    /// `part` opened beside the conversation, or the pane beside it closed (the conversation). Terminal chosen on a stopped computer
    /// whose terminal is made starts it, as a ticket would for one not made (``showComputer(pressed:)``). Terminal, on a computer a
    /// terminal comes from, keeps the keys for it, and Files on a running computer for them (``keepKeysForPart()``); anything else
    /// gives them to the composer where they were held in the pane beside the conversation or by no view, and leaves them where they
    /// were elsewhere. Only a part the header offers opens, and only while Sail asks the server or its Files' file is asked about
    /// (``revealing``), from its button, the menu or the pane's tabs alike. Not `pressed`, it is no person's gesture (the part a
    /// question showed the Files over, put back): it starts nothing, and keys held in the side go to the part where it shows, else
    /// to the composer.
    func choose(_ part: ThreadPart, pressed: Bool = true) {
        guard part != self.part, part == .conversation || header.map({ $0.facts.beside.contains(part) && ($0.off == nil || revealing) }) == true else { return }
        let keysInSide = keysInTheSide
        (keysOwed, keysKept) = (false, false)
        self.part = part
        placeSide()
        if showComputer(pressed: pressed && part == .terminal), case let .thread(id) = showing {
            store?.startComputer(thread: id)
            computer?.terminal?.openOnceRunning()
        }
        showFiles()
        say(partSaid)
        guard pressed else {
            if keysInSide {
                if part == .terminal, let terminal = computer?.terminal, !terminal.isHiddenOrHasHiddenAncestor { terminal.focus() } else { _ = focusComposer() }
            }
            return markRead()
        }
        switch part {
        case .terminal: if screen?.computer.map({ Self.keepsTerminal($0.state) }) == true { keepKeysForPart() }
        case .files: if screen?.computer?.state == .running { keepKeysForPart() } else if keysInSide { _ = focusComposer() }
        case .conversation: if keysInSide { _ = focusComposer() }
        }
        markRead()
    }

    /// A person asked for the Terminal or the Files in this gesture, on a computer they come from: the keys go to the part where it
    /// shows (the Files' tree or the file in front of it), else to no view, kept for it until it comes into sight
    /// (``ThreadTerminal/arrived()``, ``ThreadFiles/arrived()``) unless the person gives them elsewhere.
    private func keepKeysForPart() {
        guard part != .conversation, !isHiddenOrHasHiddenAncestor, let window else { return }
        if part == .terminal, let terminal = computer?.terminal, !terminal.isHidden {
            terminal.focus()
        } else if part == .files, let files, !files.isHidden, files.front != nil {
            files.focus()
        } else {
            window.makeFirstResponder(nil)
        }
        keysKept = !(KeyHolder.of(window.firstResponder) is NSView)
    }

    /// The keys were given to no view for the part a gesture asked for, which has not come yet.
    private var keysKept = false

    /// The wait for a terminal the keys were kept for ended with none coming (a start of its computer refused or not known, the
    /// computer failed or gone), as a change of the store's is drawn: the keys go to the composer while no view holds them. A view
    /// holding them ends the wait as well (looked at before the change is drawn, which may hide it); a terminal still coming (shown,
    /// its computer starting, or a start of it on its way) keeps them waiting.
    func settleKeys() {
        guard keysKept else { return }
        if KeyHolder.of(window?.firstResponder) is NSView { return keysKept = false }
        guard !terminalComing, !filesComing, !isHiddenOrHasHiddenAncestor else { return }
        keysKept = false
        _ = focusComposer()
    }

    /// Terminal is open and its terminal shows or is still to come: its computer starting, or a start of it on its way.
    private var terminalComing: Bool {
        guard part == .terminal, let held = screen?.computer else { return false }
        return saying == nil || held.state == .starting || held.start == .underWay
    }

    /// Files are open and their tree is still to come: their first ticket asked, or their computer starting or a start of it on its
    /// way.
    private var filesComing: Bool {
        guard part == .files, let held = screen?.computer else { return false }
        return files?.asking != nil || held.state == .starting || held.start == .underWay
    }

    /// `part` opened beside the conversation, or closed where it is open, as its header's button and View ▸ Show Terminal and Show
    /// Files do: whether it did. One the header offers opens while Sail asks the server, whatever the computer; an open one always
    /// closes.
    package func toggle(_ part: ThreadPart) -> Bool {
        guard part != .conversation, offers(part).enabled else { return false }
        choose(self.part == part ? .conversation : part)
        return true
    }

    /// Whether `part` can be opened or closed beside the conversation now, whether it is open, and why it cannot be where Sail does
    /// not ask the server: the owner's, while the thread is read.
    package func offers(_ part: ThreadPart) -> (enabled: Bool, open: Bool, why: String?) {
        guard part != .conversation, case .thread = showing, let header, header.facts.beside.contains(part) else { return (false, false, nil) }
        let open = self.part == part, free = open || header.off == nil
        return (free, open, free ? nil : header.off?.said(part))
    }

    /// The Files shown in their part over what would be said in its place while their file is asked about (``revealing``), or no
    /// longer.
    func reveal(_ on: Bool) {
        guard revealing != on else { return }
        revealing = on
        say(partSaid)
        showFiles()
    }

    /// The keys are held in the pane beside the conversation, or by no view of the window: they then go to the composer as the
    /// pane closes or Files take Terminal's place.
    private var keysInTheSide: Bool {
        guard let window else { return false }
        guard let holder = KeyHolder.of(window.firstResponder) as? NSView else { return true }
        return [computer?.terminal, files, sideHeader, saying?.isThePart == true ? state : nil].compactMap(\.self).contains { holder.isDescendant(of: $0) }
    }

    /// The pane beside the conversation stands in its place, not beside it: the thread is narrower than ``besideLeast``.
    package var inPlace: Bool {
        part != .conversation && Double(bounds.width) < Self.besideLeast
    }

    /// The conversation shows: nothing is open beside it, or what is stands beside it.
    package var conversationShows: Bool {
        part == .conversation || !inPlace
    }

    /// The pane beside the conversation as ``part`` says: its header made, or told its part and whether it stands in the
    /// conversation's place; or let go with nothing open. What shows in each place is said again, and the header's button of the
    /// part open held.
    private func placeSide() {
        header?.open = part == .conversation ? nil : part
        if part == .conversation {
            closeSide()
        } else if let sideHeader {
            sideHeader.part = part
            sideHeader.inPlace = inPlace
        } else if let header {
            let made = ThreadSideHeader(header.facts.beside, part: part, inPlace: inPlace, look: look)
            made.standing = standing
            made.onChoose = { [weak self] part in self?.choose(part) }
            made.onClose = { [weak self] in self?.choose(.conversation) }
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            sideHeader = made
        }
        shows(saying)
        warn(screen?.head == nil || !conversationShows ? nil : screen?.failed)
        needsLayout = true
        needsDisplay = true
        superview?.needsLayout = true
    }

    /// Where the open thread's computer stands beside its channel's template, as the thread last told it (`template_current`, told
    /// again by `computer.changed`), for the pane beside the conversation's header to say: to the thread's owner alone, whose
    /// computer it is; nil for anyone else.
    package var standing: TemplateStanding? {
        guard let screen, let store, let thread = store.thread, thread.id == screen.id, thread.owner == store.me?.person.id else { return nil }
        return thread.computer.standing
    }

    /// Nothing beside the conversation: the pane's header let go, and the threads beside the thread given back their width.
    private func closeSide() {
        part = .conversation
        (keysOwed, keysKept) = (false, false)
        header?.open = nil
        sideHeader?.removeFromSuperview()
        sideHeader = nil
        needsDisplay = true
        superview?.needsLayout = true
    }

    /// The composer held the keys as the pane beside the conversation took its place, so they are owed to it when it shows again.
    private var keysOwed = false

    /// The thread made narrower or wider than ``besideLeast`` while a part is open: it moves into the conversation's place, or
    /// beside it again. Keys the hidden composer held go to the terminal shown in its place, and back to the composer once it
    /// shows again, where nothing else took them meanwhile.
    override package func setFrameSize(_ newSize: NSSize) {
        let was = inPlace, held = composerHoldsKeys
        super.setFrameSize(newSize)
        guard inPlace != was else { return }
        let given = computer?.terminal.flatMap { $0.pane?.terminal }
        placeSide()
        if inPlace, held {
            keysOwed = true
            if part == .terminal { computer?.terminal?.focus() } else if part == .files { files?.focus() }
        } else if !inPlace, keysOwed {
            keysOwed = false
            let holder = window.flatMap { KeyHolder.of($0.firstResponder) as? NSView }
            if holder == nil || given.map({ holder?.isDescendant(of: $0) == true }) == true || files.map({ holder?.isDescendant(of: $0) == true }) == true { _ = focusComposer() }
        }
        markRead()
    }

    /// What the part chosen says in its place: nothing for the conversation, or for Terminal and Files in a computer running (which
    /// say their own connecting or refusal), for Terminal starting once it was made in it, or stopped while the Terminal a person
    /// opened on it starts it; else its computer, as its owner is told it; and that there is none, with nothing offered, where nothing can be
    /// asked of it; and the connection's word in place of any of that while Sail no longer asks the server.
    /// Something is said in the part's place: what is open beside the conversation does not show.
    var partIsSaid: Bool {
        partSaid != nil
    }

    private var partSaid: Said? {
        guard part != .conversation, !(revealing && part == .files) else { return nil }
        guard let store, store.asks else { return .notConnected(store.flatMap { ChannelConnection($0.connection).said }, in: part) }
        guard let held = screen?.computer, machine != nil else { return .noComputer }
        switch held.state {
        case .none: return .computer(.none(start: held.start), in: part)
        case .starting: return part == .terminal && computer?.thread == screen?.id && computer?.terminal != nil ? nil : .computer(.starting, in: part)
        case .running: return nil
        case .stopped: return part == .terminal && startsComputer != nil && computer?.terminal != nil ? nil : .computer(.stopped(start: held.start), in: part)
        case let .failed(reason): return .computer(.failed(reason: reason, start: held.start), in: part)
        }
    }

    /// Terminal chosen in the thread's computer: made and started the first time it is running, or stopped when a person chose it
    /// (`pressed`), which its ticket starts; and shown, but where its computer is said in its place. Chosen by a person on a stopped
    /// computer whose terminal is made, it stays shown through the start that choice asks, and answers true: the caller asks it,
    /// outside this pass. One made for another thread, while the store no longer asks, or once the computer is none or failed, is
    /// ended first; one made stays while the computer starts or stops, told the computer as the store holds it, and a start of a
    /// stopped one refused or not known says so in its place. Coming into sight, made or shown again, it takes only keys no view
    /// holds (``ThreadTerminal/arrived()``).
    @discardableResult
    private func showComputer(pressed: Bool = false) -> Bool {
        guard let screen, let store, let machine, let held = screen.computer, store.asks, Self.keepsTerminal(held.state) else {
            endComputer()
            return false
        }
        if self.computer.map({ $0.thread != screen.id }) == true { endComputer() }
        if self.computer == nil { self.computer = (screen.id, nil) }
        startsComputer = startsComputer?.after(held)
        let told = store.thread.flatMap { $0.id == screen.id ? $0.computer : nil }
        let restarts = part == .terminal && pressed && held.state == .stopped && self.computer?.terminal != nil && startsComputer == nil
        if restarts { startsComputer = .byStart }
        if part == .terminal, self.computer?.terminal == nil, held.state == .running || held.state == .stopped && pressed {
            let id = screen.id
            let made = ThreadTerminal(
                thread: id, machine: machine, current: { [weak self] in self?.store?.holdsCurrent(thread: id) == true }, look: look, mono: mono, titleFont: titleFont
            )
            place(made)
            self.computer?.terminal = made
            startsComputer = held.state == .stopped ? .byTicket : nil
            made.told(told)
            made.start()
        }
        guard let terminal = self.computer?.terminal else { return false }
        terminal.told(told)
        let hidden = terminal.isHidden, hides = part != .terminal || partSaid != nil
        if hides, !hidden, let window, (KeyHolder.of(window.firstResponder) as? NSView)?.isDescendant(of: terminal) == true, !focusComposer() {
            window.makeFirstResponder(nil)
        }
        terminal.isHidden = hides
        if hidden, !terminal.isHidden { terminal.arrived() }
        return restarts
    }

    /// How the Terminal a person opened on a stopped computer starts it: by its ticket, none made before; or by a start asked with
    /// the press of Terminal on it with its terminal made, which the store holds as its newest start of the computer from then on.
    /// It ends once the computer is no longer stopped, and the start's way on that start's failure; a failure the store remembers
    /// of a start before the press (Files' Start Computer refused) is no failure of a ticket's way.
    private enum Starting: Equatable {
        case byTicket, byStart

        /// It as the computer `held` now leaves it.
        func after(_ held: ThreadComputerFacts) -> Self? {
            guard held.state == .stopped else { return nil }
            switch (self, held.start) {
            case (.byStart, .refused?), (.byStart, .unconfirmed?): return nil
            default: return self
            }
        }
    }

    /// The thread's Files let go as their thread goes from sight (the store let go, the thread gone, its computer gone or in a state
    /// not known): ended, unless their file holds unsaved text, which is never lost unasked. Then they are kept (``KeptFiles``):
    /// whose (the person who opened them, by their sign-in), of which thread, why, and the computer as it stood, their connection
    /// ended and their file saying in its line why it cannot be saved now. Kept, they are shown only to their owner, signed in now,
    /// over all of the pane (``showKept()``), and closed unseen as soon as another person is signed in; a store let go for the same
    /// person's sign-in has the owner's thread opened again once, and the file follows it only if its computer is the one it was
    /// kept from; a thread or computer gone, or changed meanwhile, is never followed again. A close, a sign-out and a quit ask
    /// first, Discard or Cancel, naming that it cannot be saved.
    func letGoFiles(gone: Bool = false) {
        guard let files, files.unsavedFile != nil, let owner = files.tickets?.handle else { return endFiles() }
        let why: KeptFiles.Why = gone ? .gone : store == nil || store?.connection == .signedOut || store?.asks != true ? .signedOut : .notConnected
        if var held = kept {
            if why == .gone { held.why = .gone }
            kept = held
        } else {
            kept = KeptFiles(owner: owner, thread: files.thread, why: why, since: store?.thread.flatMap { $0.id == files.thread ? $0.computer.since : nil })
        }
        files.keep(kept?.words ?? ThreadWords.keptGone)
        showKept()
    }

    /// The kept Files closed with their text.
    func closeKept() {
        kept = nil
        endFiles()
    }

    /// The kept Files closed unseen when another person than their owner is signed in now.
    func closeKeptOfAnother() {
        guard let kept, let now = machine?.signedIn()?.handle, now != kept.owner else { return }
        closeKept()
    }

    /// The kept file over all of the pane, in front of the part and anything said (which ``shows(_:)`` hides), while its owner is
    /// signed in now; hidden while no one is or the one signed in is not known to be its owner.
    func showKept() {
        shows(saying)
    }

    /// The kept file placed as ``showKept()`` says. Shown, it takes keys left in a view it hides.
    private func placeKept() {
        guard let files, kept != nil else { return }
        let shown = keptShows
        if files.isHidden == shown { files.isHidden = !shown }
        if shown {
            if subviews.last !== files { addSubview(files, positioned: .above, relativeTo: nil) }
            let holder = window.flatMap { KeyHolder.of($0.firstResponder) as? NSView }
            if holder == nil || holder?.isHiddenOrHasHiddenAncestor == true || holder?.isDescendant(of: files) == false && holder?.isDescendant(of: self) == true { files.focus() }
        }
        needsLayout = true
    }

    /// The kept file stands over all of the pane: kept, and its owner is the one signed in now.
    var keptShows: Bool {
        guard let kept, files != nil else { return false }
        return machine?.signedIn()?.handle == kept.owner
    }

    /// The kept thread to open again, once, for its owner signed in again: only Files kept because the store was let go.
    func keptToReopen() -> String? {
        guard let held = kept, held.why == .signedOut, !held.reopened, keptShows else { return nil }
        kept?.reopened = true
        return held.thread
    }

    /// The Mac woke or reaches its network again: the thread's terminal tries at once.
    func reached() {
        computer?.terminal?.reached()
        files?.reached()
    }

    /// The person signed in again: the thread's terminal, ended for want of their sign-in, attaches
    /// again.
    func signedInAgain() {
        closeKeptOfAnother()
        showKept()
        computer?.terminal?.signedInAgain()
    }

    /// Whether a computer in `state` keeps the thread's Terminal: running or stopped, which its ticket starts, or starting, as a
    /// Terminal opened on a stopped one starts it.
    private static func keepsTerminal(_ state: ThreadComputerFacts.State) -> Bool {
        switch state {
        case .running, .stopped, .starting: true
        case .none, .failed: false
        }
    }

    /// Start Computer, and Try Again after a failure: the open thread's computer made or started; pressed in Terminal, a gesture for
    /// it, which keeps the keys for the terminal that comes.
    @objc func startComputer() {
        guard case let .thread(id) = showing else { return }
        keepKeysForPart()
        store?.startComputer(thread: id)
    }

    /// `view` laid where the conversation is, in the pane's direction.
    func place(_ view: NSView) {
        view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        view.frame = partFrame
        addSubview(view)
    }

    /// The thread's Terminal ended and let go: nothing it made is asked again.
    private func endComputer() {
        startsComputer = nil
        guard let made = computer else { return }
        computer = nil
        made.terminal?.end()
        made.terminal?.removeFromSuperview()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            endComputer()
            endFiles()
        }
    }

    /// What the conversation says, line by line: a message's words, the person's own while it is sent or after it was not, the
    /// agent's as it speaks, folded work's line and its steps while open, a quiet line, New, and an ask's eyebrow and standing.
    package var said: [String] {
        conversation.lines.map { line in
            switch line.facts {
            case let .message(.said(_, _, text, _)): text
            case let .message(.mine(text, .pending)): text + ", sending"
            case let .message(.mine(text, .sent)): text
            case let .message(.mine(text, .unconfirmed)): text + ", not confirmed"
            case let .message(.mine(text, .failed)): text + ", not sent"
            case let .message(.speaking(_, text, _)): text + ", speaking"
            case let .message(.steps(steps)): ([steps.said] + steps.lines.map(\.words)).joined(separator: ", ")
            case let .message(.line(text)): text
            case .message(.new): ThreadWords.new
            case let .ask(ask): [ask.about, Self.standing(ask.state)].joined(separator: ": ") + (ask.refused.map { ", " + $0 } ?? "")
            }
        }
    }

    private static func standing(_ state: AskState) -> String {
        switch state {
        case .open: "open"
        case .sending: "sending"
        case let .answered(words), let .withdrawn(words): words
        }
    }

    /// What the composer says on the line above it; nothing, "".
    package var composerLine: String {
        composer.notice.isHidden ? "" : composer.notice.stringValue
    }

    /// The composer's field holds the keys: it is the window's first responder, or the field editor of it.
    package var composerHoldsKeys: Bool {
        KeyHolder.isFirst(composer.field)
    }

    /// The composer's field takes the keys; false where it cannot, as where it or the pane is hidden.
    package func focusComposer() -> Bool {
        !composer.isHiddenOrHasHiddenAncestor && window?.makeFirstResponder(composer.field) == true
    }

    /// The newest shown button of the conversation titled `title`, or the line of the newest folded work ("steps"); the
    /// banner's action before them.
    package func clickable(_ title: String) -> NSView? {
        if let action = banner?.action, action.title == title { return action }
        for line in conversation.lines.reversed() {
            guard let view = conversation.views[line.key] else { continue }
            if title == "steps", let row = view as? MessageRow, let fold = row.fold { return fold }
            let buttons = ((view as? AskCard)?.buttons ?? []) + [(view as? MessageRow)?.again].compactMap(\.self)
            if let button = buttons.first(where: { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }) { return button }
        }
        return nil
    }

    /// A new thread written in `channel`: its title, empty, over the composer, which takes its first message; or the one sent
    /// as `sent` that the store still holds, written here again with its words.
    func compose(in channel: String, sent: ClientID? = nil) {
        showing = .composing(channel: channel, sent: sent)
        if let sent { store?.attend(sent) }
        closeSide()
        endComputer()
        endFiles()
        screen = nil
        warn(nil)
        note(nil)
        header?.removeFromSuperview()
        let made = ThreadHeader(ThreadHeaderFacts(title: ChannelWords.newThread), look: look, mono: mono)
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        header = made
        let words = attempt.map { post in (title: { if case let .channel(_, title?) = post.into { title } else { "" } }(), text: post.text) }
        title.field.stringValue = words?.title ?? ""
        composer.text = words?.text ?? drafts["\u{0}" + channel] ?? ""
        conversation.show([])
        composed()
        window?.makeFirstResponder(composer.field)
    }

    /// The new thread sent that the store still holds as the person's own: on its way, refused, or not known.
    private var attempt: SessionStore.Outgoing? {
        guard case let .composing(channel, sent?) = showing else { return nil }
        return store?.starting(in: channel).first { $0.clientID == sent }
    }

    /// The new thread sent as `sent` in `channel` is no longer the one written: one on its way or that may be started is the
    /// store's to ask again, and one that made nothing stays as its row, until the person lets it go there. The composer takes
    /// words again.
    private func leave(_ sent: ClientID, in channel: String) {
        if let post = store?.starting(in: channel).first(where: { $0.clientID == sent }), post.failed == nil || post.mayBeTaken { store?.discard(sent) }
        lock(nil)
    }

    /// The title and the composer hold the words `sent` was sent with and take no others; nil, they take words.
    private func lock(_ sent: SessionStore.Outgoing?) {
        title.isEnabled = sent == nil
        composer.field.isEditable = sent == nil
        guard let sent, case let .channel(_, titled) = sent.into else { return }
        title.field.stringValue = titled ?? ""
        if composer.text != sent.text { composer.text = sent.text }
    }

    /// The new thread as it stands: written; on its way or maybe the server's, its words locked; or refused, nothing made, with
    /// the reason. Send sends one that failed again.
    private func composed() {
        guard case let .composing(_, sent) = showing else { return }
        let post = attempt, refused = post.map { $0.failed != nil && !$0.mayBeTaken } ?? false
        lock(refused ? nil : post)
        let said = post?.failed != nil && !refused ? ThreadWords.notKnownStarted : post?.failed.flatMap(ChatWords.refusal)
        let line = said.map { (words: $0, tone: Tint(look.error), tip: String?.none) }
        let verb: Composer.Verb? = store?.asks == true && (sent == nil || post?.failed != nil) ? .send : nil
        composer.show(Composer(verb: verb, stop: nil, changes: false), placeholder: ThreadWords.firstMessage, answering: false, queued: [], line: line, ended: nil)
        say(nil)
    }

    /// The thread started as `clientID` exists now: it is the one shown, and nothing is being written.
    func started(_ clientID: ClientID) {
        guard case let .composing(channel, sent) = showing, sent == clientID else { return }
        drafts["\u{0}" + channel] = nil
        composer.text = ""
        showing = .none
    }

    /// The new thread written, if any: its channel and the client id it was sent under.
    var starting: (channel: String, sent: ClientID)? {
        if case let .composing(channel, sent?) = showing { (channel, sent) } else { nil }
    }

    private enum Said: Equatable {
        case choose, gone, noComputer
        case notConnected(String?, in: ThreadPart)
        case computer(ComputerSaid, in: ThreadPart)
        case failed(SailError)

        /// It is said by the part open beside the conversation, in the pane's place, not in the conversation's.
        var isThePart: Bool {
            switch self {
            case .noComputer, .notConnected, .computer: true
            case .choose, .gone, .failed: false
            }
        }
    }

    private var saying: Said?

    /// What the pane says in place of its conversation, made again only when that changes; nil, the conversation shows.
    private func say(_ what: Said?) {
        defer { shows(what) }
        guard what != saying || state == nil && what != nil else { return }
        saying = what
        state?.removeFromSuperview()
        if case let .computer(said, part)? = what {
            return put(said.state(in: part, look: look, titleFont: titleFont, target: self, action: #selector(startComputer)))
        }
        let words: (icon: LineIcon, title: String, body: String, action: SailButton?)? = switch what {
        case nil, .computer?: nil
        case .choose?: (.chat, ChannelsView.chooseAThread, "", nil)
        case .gone?: (.chat, ThreadWords.gone, "", nil)
        case .noComputer?: (.terminal, ThreadWords.noComputer, ThreadWords.noComputerBody, nil)
        case let .notConnected(word, part)?: (part == .files ? .folder : .terminal, ThreadWords.notConnected(part, word), "", nil)
        case let .failed(error)?:
            (.cloudOff, ThreadWords.unread, error.description, error.mayTryAgain ? SailButton("Try Again", kind: .secondary, look: look, target: self, action: #selector(tryAgain)) : nil)
        }
        guard let words else { return (stated, state) = (nil, nil) }
        put(EmptyState(icon: words.icon, title: words.title, body: words.body, actions: [words.action].compactMap(\.self), look: look, titleFont: titleFont))
    }

    /// `made` is what the pane says, in its direction, its title what it is said to say.
    private func put(_ made: EmptyState) {
        stated = made.title.stringValue
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        state = made
    }

    /// The conversation shown, unless the pane says something in its place or the pane beside it took its place; the composer with
    /// it while there is a thread to write in; the title while a new thread is written.
    private func shows(_ what: Said?) {
        let thread = (what?.isThePart ?? true) && !keptShows
        conversation.isHidden = !thread || !conversationShows
        state?.isHidden = keptShows
        header?.isHidden = keptShows
        let hidden = !thread || showing == .none || showing == .gone || !conversationShows
        if !hidden, composerStale { remakeComposer() }
        composer.isHidden = hidden
        title.isHidden = !isComposing || keptShows
        needsLayout = true
        placeKept()
    }

    /// The banner over the rows saying why the thread's read failed, made again only when that changes.
    private func warn(_ error: SailError?) {
        guard error != warned else { return }
        warned = error
        banner?.removeFromSuperview()
        banner = error.map { error in
            let again = error.mayTryAgain ? SailButton("Try Again", kind: .secondary, size: .small, look: look, target: self, action: #selector(tryAgain)) : nil
            let made = Banner(.error, title: ThreadWords.unread, line: error.description, action: again, look: look)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            return made
        }
        needsLayout = true
    }

    /// The banner under the header saying what became of a write of the thread's task that failed, made again only when that
    /// changes.
    private func note(_ outcome: WriteOutcome?) {
        guard outcome != noted else { return }
        noted = outcome
        taskNote?.removeFromSuperview()
        taskNote = outcome.map { outcome in
            let made: Banner = switch outcome {
            case let .refused(words):
                Banner(.error, title: words, bold: false, action: SailButton(ThreadWords.discard, kind: .secondary, size: .small, look: look, target: self, action: #selector(discardTask)), look: look)
            case .unconfirmed:
                Banner(.warning, title: BoardWords.notConfirmed, line: BoardWords.notKnown, action: SailButton(ThreadWords.askAgain, kind: .secondary, size: .small, look: look, target: self, action: #selector(retryTask)), look: look)
            }
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            return made
        }
        needsLayout = true
    }

    @objc private func discardTask() {
        guard case let .thread(id) = showing else { return }
        store?.discard(task: id)
    }

    @objc private func retryTask() {
        guard case let .thread(id) = showing else { return }
        store?.retry(task: id)
    }

    private var isComposing: Bool {
        if case .composing = showing { true } else { false }
    }

    @objc private func tryAgain() {
        guard case let .thread(id) = showing else { return }
        store?.retry(.thread(id))
    }

    /// Each part painted in the look where it is; the composer, made in its look, is made again now while it shows, else when it
    /// next does, so a change of look lays out and makes nothing that does not show.
    private func relook() {
        conversation.look = look
        computer?.terminal?.look = look
        files?.look = look
        title.look = look
        header?.look = look
        sideHeader?.look = look
        state?.look = look
        banner?.look = look
        taskNote?.look = look
        if composer.isHidden { composerStale = true } else { remakeComposer() }
        needsDisplay = true
    }

    /// The composer made again in the look, keeping its words, the keys and what it offers.
    private func remakeComposer() {
        composerStale = false
        let text = composer.text, held = KeyHolder.isFirst(composer.field), hidden = composer.isHidden
        composer.removeFromSuperview()
        composer = ComposerView(ink: ChatInk(look: look, mono: mono))
        composer.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        composer.isHidden = hidden
        addSubview(composer)
        wire()
        composer.text = text
        if isComposing { composed() } else if let screen { offer(screen) }
        if held { window?.makeFirstResponder(composer.field) }
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            for view: NSView in [conversation, composer, title, header, sideHeader, state, banner, taskNote, computer?.terminal, files].compactMap(\.self) {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let height = Double(bounds.height), top = ThreadHeaderMeasure.height, talk = places.talk, start = Double(talk.minX), width = Double(talk.width)
        header?.frame = NSRect(x: start, y: 0, width: width, height: top)
        if let sideHeader, let side = places.side { sideHeader.frame = NSRect(x: Double(side.minX), y: Double(side.minY), width: Double(side.width), height: top) }
        let column = ChatColumn(pane: width), room = ComposerView.room
        let composerHeight = composer.isHidden ? 0 : composer.fit(column.width + 2 * room)
        composer.frame = NSRect(x: start + column.start - room, y: height - composerHeight, width: column.width + 2 * room, height: composerHeight)
        var body = NSRect(x: start, y: top, width: width, height: max(0, height - top - composerHeight))
        for banner in [taskNote, banner].compactMap(\.self) {
            banner.frame = NSRect(x: start + column.start, y: Double(body.minY) + Look.Space.m, width: column.width, height: banner.height(width: column.width))
            body = NSRect(x: start, y: Double(banner.frame.maxY), width: width, height: max(0, height - Double(banner.frame.maxY) - composerHeight))
        }
        if !title.isHidden {
            let field = Double(title.intrinsicContentSize.height)
            title.frame = NSRect(x: start + column.start, y: top + Look.Space.l, width: column.width, height: field)
            body = NSRect(x: start, y: Double(title.frame.maxY), width: width, height: max(0, height - Double(title.frame.maxY) - composerHeight))
        }
        if conversation.frame != body { conversation.frame = body }
        if let terminal = computer?.terminal, terminal.frame != partFrame { terminal.frame = partFrame }
        if let files, files.frame != (keptShows ? bounds : partFrame) { files.frame = keptShows ? bounds : partFrame }
        guard let state else { return }
        ChannelsView.centre(state, in: saying?.isThePart == true ? partFrame : NSRect(x: start, y: top, width: width, height: max(0, height - top - composerHeight)))
    }

    /// What the drive reads of the thread's Terminal: its pane; and the button its place offers.
    package var terminalShown: TerminalPane? {
        computer?.terminal?.pane
    }

    package var stateAction: NSButton? {
        state?.actions.first
    }

    /// Where the conversation and the pane beside it stand: the conversation the whole pane while nothing is open beside it, or
    /// while what is open stands in its place under its header and under the banner of a task's write, which stays in sight; else
    /// the pane beside it at the trailing side, half the thread between ``sideLeast`` and ``sideMost``, leaving the conversation at
    /// least ``least``.
    package var places: (talk: NSRect, side: NSRect?) {
        let width = Double(bounds.width), height = Double(bounds.height), top = ThreadHeaderMeasure.height
        guard part != .conversation else { return (bounds, nil) }
        guard !inPlace else {
            let under = taskNote.map { top + 2 * Look.Space.m + $0.height(width: ChatColumn(pane: width).width) } ?? top
            return (bounds, NSRect(x: 0, y: under, width: width, height: max(0, height - under)))
        }
        let side = min(width - Self.least, Self.sideMost, max(Self.sideLeast, (width / 2).rounded())), talk = width - side
        return (reading(NSRect(x: 0, y: 0, width: talk, height: height)), reading(NSRect(x: talk, y: 0, width: side, height: height)))
    }

    /// Where Terminal and Files stand: the pane beside the conversation under its header, or, while none is open, the whole pane
    /// under the thread's header.
    private var partFrame: NSRect {
        let top = ThreadHeaderMeasure.height, side = places.side ?? NSRect(x: 0, y: 0, width: Double(bounds.width), height: Double(bounds.height))
        return NSRect(x: Double(side.minX), y: Double(side.minY) + top, width: Double(side.width), height: max(0, Double(side.height) - top))
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// The surface, and a hairline down the pane beside the conversation's edge while it stands beside it.
    override package func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
        guard !inPlace, let side = places.side else { return }
        NSColor(look.separator).setFill()
        let edge = userInterfaceLayoutDirection == .rightToLeft ? Double(side.maxX) - Look.hairline : Double(side.minX)
        NSRect(x: edge, y: 0, width: Look.hairline, height: Double(bounds.height)).fill()
    }
}
