import AppKit
import SailAPI
import SailChat
import SailControls
import SailFiles
import SailLook
import SailPanels
import SailSession
import SailTerminalWire

/// The thread a channel's list opened, in the third column of the Channels section: its header line (``ThreadHeader``), its
/// conversation (``ThreadConversation``) and the chat's own composer at its foot, as the store's ``ThreadScreen`` says them; its title
/// and its controls are its header's (``ThreadActions``, at the header row's trailing end). Each is drawn again
/// only for what touched it: the header and its controls for the thread, the conversation for its messages, the speaking line
/// alone for the agent's words. Return sends while no turn of the agent's is open, and queues the reply after its step while one is
/// (the composer's own Send or Queue says which); Stop stops the turn. What the person wrote is kept for each thread while the app
/// runs. The thread is marked read to its newest message while it is shown, the window is key and that message is in sight, and
/// again as newer ones come while that holds.
///
/// The owner's Files and Terminal are drawers at the conversation's trailing side, closed until the person opens one: from the
/// header's buttons or View ▸ Show Files and Show Terminal, which close a drawer that shows, as its own header's Close does
/// (``DrawerHeader``), and bring forward one that is open but set aside. Both may be open: Files nearer the conversation, Terminal at
/// the far edge, at single hairlines, each resized by the divider at its leading edge (``PaneDivider``) to a width this person keeps
/// on this Mac; which are open is the thread's own for this launch, as the person left it, and opens with it again. Where the thread
/// is too narrow the drawers shrink, then the one opened last stands beside the conversation alone, the other set aside while there
/// is no room for it, then it stands in the conversation's place (``ThreadDrawers``), its header's Back closing every drawer. Each
/// drawer's header says, after its name, the template version the computer was made from while a newer one is current, live as the
/// thread is told it (``standing``). Terminal's Expand makes it take the whole canvas right of the side panel, over the channel's
/// header, the threads, the conversation and Files (``expanded``): the same terminal, never a second connection; Collapse, the
/// same button, or View ▸ Collapse Terminal puts everything back, the keys where they were; Escape is the terminal's. Leaving the
/// thread, or closing Terminal, ends it.
///
/// The keys follow one rule: a person's gesture for a drawer (opening Terminal on a computer a terminal comes from, or Files on one
/// that runs, Start sandbox or Try again pressed in it, Try again or Open Again on its terminal, Expand) gives it the keys where it
/// shows (the terminal, or the Files' tree or the file in front of it), else gives them to no view, kept for it; a terminal or a
/// tree coming into sight (made, or shown again as its computer runs) takes them only where no view holds them or they are already
/// in it, never from a view the person gave them to (``ThreadTerminal/arrived()``, ``ThreadFiles/arrived()``); kept on no view for
/// one that then does not come (its start refused, its computer failed), they go to the composer. Closing a drawer, or one going out
/// of sight (set aside, said in its place), gives the keys it held, or that no view held, to the composer, or where the composer does
/// not show to the drawer in its place, which holds them for the composer until the conversation shows again; elsewhere they stay. A drawer taking the conversation's place as the thread narrows takes the
/// keys the composer held, which go back to it as the conversation shows again where nothing else took them meanwhile. Nothing
/// hidden holds them.
///
/// Terminal is in the thread's computer (``ThreadTerminal``), asked of the thread alone, made the first time its drawer shows on a
/// running computer (or a stopped one the person opened it on, which its ticket starts) and kept while the thread stays open, so
/// opening it again asks nothing; it ends when another thread or none is shown, the store is replaced or no longer asks, the
/// computer is none or failed, or the pane leaves its window. Files are the computer's files (``ThreadFiles``), asked of the thread
/// alone the first time their drawer shows on a running computer and kept while the thread stays open, so opening them again asks
/// nothing: the tree, and a file opened from it over the tree, edited, saved and compared there; they end when another thread or
/// none is shown, the store is replaced, the computer is gone, or the pane leaves its window, a file's unsaved text asking first
/// wherever a person leaves it (``askToLeave(then:otherwise:)``) and kept where nothing can ask (``letGoFiles(gone:)``): shown only to
/// its owner, over all of the pane, until saved or discarded. Closing either drawer leaves them as they are. The session the
/// Terminal shows ending by its program's own end (`exit`, an agent run directly that finished) closes the drawer, as its Close
/// does; opening it again opens the thread's terminal as at first. Each drawer says the
/// computer in its place while it is not there to open (``SandboxSaid``): none yet, or failed, why, each offering Start sandbox;
/// being made or started; and stopped, offering Start sandbox, in Files (a files ticket never starts it) and in a Terminal made
/// before it stopped, whose reconnects wait for it to run, as Files' tickets do (``ComputerWatch``). So the header's buttons open them
/// whatever the computer, and are off, saying why, only while Sail does not ask the server, when both drawers say the connection's
/// word in their place. A person's opening of Terminal on a stopped computer starts it, by its ticket where no terminal is made,
/// else by a start, and a Terminal so opened stays through the start it begins; nothing else asks a ticket or a start of a stopped
/// computer.
///
/// With no thread it says to choose one; a thread let go while open says it is gone. New Thread writes a new thread here: an
/// optional title over the composer, its first message in it. One that failed and made nothing is sent again as it was under the
/// same client id, and with other words is another thread, under another. One on its way, or that may be the server's
/// (``SessionStore/Outgoing/mayBeTaken``), keeps the words it was sent with, which cannot be changed, and Send asks again under the
/// same client id, so no second thread is made. Words sent are no draft from then on: they are the attempt's, in the store. Left
/// (another thread or channel, New Thread again, another sign-in), one on its way or that may be the server's is the store's to ask
/// again (``SessionStore/discard(_:)``), and one that made nothing stays as it is; either keeps its row in the list, and choosing that
/// row writes it here again, naming whom it was sent naming, the person's to send (``SessionStore/attend(_:)``).
/// While the thread is not ``SessionStore/writable`` (its read has not answered, or the store no longer asks the server) nothing is
/// sent from it and it is not marked read: the composer keeps what is typed with Send and Stop off, and an ask's card takes no
/// press; once the store no longer asks, New Thread sends nothing either. A thread whose read failed while its rows are held says
/// so in a banner over them, with Try again where asking again may mend it. Its header line says what it is doing: its agent's
/// state, its task's stage and claimant, and its agent; the header's ⋯ offers what the person may do with its task (``TaskOffer``) as
/// its own fields allow, Add to Board off the board, in flight, offering nothing, while a write of it is under way; and, to its owner,
/// Stop sandbox while it runs and Delete sandbox while it is stopped, each off and saying so while it is under way. Delete sandbox
/// asks first in a sheet over what Sail finds the computer would lose (``DeleteSandboxSheet``), its look let go however the sheet
/// ends; a delete refused because what it holds changed asks again over the new look. A write of the task, a stop or a delete that
/// failed is said in a banner under the header line, as a new thread's row says one: refused, in the server's words with Discard; or
/// not known, with Ask again. A store made again for another person lets go of what this one wrote and of the drawers it had open.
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

    /// The least it is ever laid in: the conversation's least.
    package static let least = ThreadDrawers.conversationLeast
    /// The defaults keys each drawer's width is remembered under.
    static let remembered: [ThreadPart: String] = [.files: "thread.files.width", .terminal: "thread.terminal.width"]

    /// The store of the person signed in; another lets go of what was drawn from this one.
    var store: SessionStore? {
        didSet {
            guard store !== oldValue else { return }
            if let held = agentsHeld { oldValue?.unwatchCompanyAgents(held) }
            agentsHeld = nil
            signIns.endAll()
            closeKeptOfAnother()
            screen = nil
            endComputer()
            letGoFiles()
            showKept()
            withdrawDelete()
        }
    }
    /// What the owner's Terminal is made with; nil, none is. It keeps the app's Files with unsaved text that no place holds.
    var machine: ThreadMachine? {
        didSet { machine?.keptFiles.keeper = self }
    }
    /// The thread's Terminal, once made, in its computer.
    private(set) var computer: (thread: String, terminal: ThreadTerminal?)?
    /// How the Terminal a person opened on a stopped computer starts it; nil, it starts nothing.
    private var startsComputer: Starting?
    /// The thread's Files, once asked, in its computer.
    var files: ThreadFiles?
    /// The Files kept past their thread with unsaved text (``letGoFiles(gone:)``).
    var kept: KeptFiles?
    /// The Files' file is being asked about: they show in their drawer whatever would be said in its place, and their drawer opens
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
    /// Terminal took the whole canvas, or gave it back: what holds the pane lays it again.
    var onExpanded: @MainActor () -> Void = {}
    /// What it shows changed (a thread, a new one written, nothing): what holds the pane shows the channel's header only where no
    /// thread's stands in its place.
    var onShowing: @MainActor () -> Void = {}
    /// The channel's button in the thread's header pressed: channel `id`'s page shown.
    var onChannel: @MainActor (String) -> Void = { _ in }
    /// A thread to be opened from this one: the thread a sub-thread was started from (its header), or a sub-thread (Inspect and
    /// Take over, in the conversation), by its id.
    var onThread: @MainActor (String) -> Void = { _ in }
    /// A sub-thread to be taken over, by its id: its agent's turn stopped, and it opened with the keys in its composer.
    var onTakeOver: @MainActor (String) -> Void = { _ in }
    /// Whether the person asked for less motion, which a drawer opening follows; a test gives one of its own.
    var motion = Motion.shared
    /// The drawer the person is closing, while it is put away: its views leave by its leg (``leaving(_:)``).
    private var closing: ThreadPart?
    /// Where the conversation's column stood across the pane before a drawer opened or closed beside it, and which: it glides from
    /// there once laid out at its new place (``glideColumn()``).
    private var columnStood: (x: Double, opening: Bool)?

    package private(set) var showing = Showing.none {
        didSet {
            if showing != oldValue { onShowing() }
            guard case let .composing(channel, sent?) = oldValue, showing != oldValue else { return }
            leave(sent, in: channel)
        }
    }
    package private(set) var header: ThreadHeader?
    package let conversation: ThreadConversation
    /// The conversation's skeleton while the thread is read, over the conversation's foot.
    let loader: ThreadLoader
    let composer: ComposerView
    /// The agents that wait behind the open turn, between the conversation and the composer.
    package let queue: ThreadQueueBar
    /// A new thread's title, while one is written.
    package let title: SailTextField
    /// What the pane says in place of a thread: choose one, gone, or its read failed; and its title.
    package private(set) var state: EmptyState?
    package private(set) var stated: String?
    /// The drawers open, in the order the person opened them, the newest last; none while only the conversation is.
    package private(set) var drawers: [ThreadPart] = []
    /// The drawers each thread had open as the person left it, by thread, for this launch.
    private var opened: [String: [ThreadPart]] = [:]
    /// The width each drawer was dragged to, as remembered.
    private var chosen: [ThreadPart: Double]
    /// Terminal takes the whole canvas.
    package private(set) var expanded = false
    /// What held the keys as Terminal took the whole canvas, which they go back to as it gives it back.
    private weak var keysBeforeExpanding: NSView?
    /// Each drawer's header and the divider at its leading edge.
    package let drawerHeaders: [ThreadPart: DrawerHeader]
    package let dividers: [ThreadPart: PaneDivider]
    /// What each open drawer says in its place, and its title.
    private var drawerSaid: [ThreadPart: (said: DrawerSaid, view: NSView)] = [:]
    /// The thread's controls in its header row.
    package let actions: ThreadActions
    package private(set) var draws = Draws()
    /// What the person wrote and did not send, by thread; a new thread's by its channel (``Mentions/Draft``, the one shape a
    /// draft is kept in): the picks as they are made, the composer's own words when they are asked for (``keepDraft()``), never
    /// as each key lands.
    private var keptDrafts: [String: Mentions.Draft] = [:]
    /// The key the composer's words changed under since they were last kept.
    private var unkeptDraft: String?
    /// Link's sheet while it asks.
    private var linking: LinkSheet?
    /// The sign-ins a note that the person's sign-in of an agent ended offers, on their sheet over the window.
    private(set) lazy var signIns = AgentSignInSheets(
        client: { [weak self] in
            guard let self, store?.asks == true else { return nil }
            return machine?.signedIn()?.client
        },
        listed: { [weak self] harness in self?.store?.companyAgents?.list?.agents.first { $0.harness == harness } },
        window: { [weak self] in self?.window }, look: look, mono: MonoFaces(mono), serif: SerifFaces(titleFont)
    )
    /// The store's agents' list held while a note may offer Sign in (``ThreadScreen/asksSignIn``): the hold's token.
    private var agentsHeld: Int?
    /// A hold of the agents' list is being asked of the store (``holdAgents(_:)``).
    private var watchingAgents = false

    /// Each draft's words, as Markdown.
    package var drafts: [String: String] {
        keepDraft()
        return keptDrafts.mapValues(\.markdown)
    }

    /// Whom each draft's picks from the `@` list name, where it has any.
    var mentioned: [String: [Mentions.Pick]] {
        keptDrafts.compactMapValues { $0.picks.isEmpty ? nil : $0.picks }
    }
    /// The composer's `@` list, and whom its words name.
    let agents: ComposerAgents
    /// Whose words ``drafts`` are: the person of the store they were written under.
    private var writer: String?
    /// Why the thread's read failed while its rows are held, over them.
    package private(set) var banner: Banner?
    private var warned: SailError?
    /// What became of a write of the thread's task, or a stop or delete of its computer, that failed, under the header line.
    package private(set) var taskNote: Banner?
    private var noted: Noted?
    /// Delete sandbox's sheet while it is up: whose thread, and the sheet.
    package private(set) var deleting: (thread: String, asked: DeleteSandboxSheet)?
    /// The thread whose computer's delete was confirmed while the store no longer asked the server, which sent nothing: said under
    /// the header line until Discard, or until the store asks again.
    private var unsent: String?
    /// The composer was painted in a look before the one shown, while it was hidden.
    private var composerStale = false
    private(set) var screen: ThreadScreen?
    let mono: LabelFont
    let titleFont: TitleFont
    /// The session the person last had open in each thread's Terminal, which it opens on again.
    let sessionMemory: SessionMemory

    init(look: Look, mono: LabelFont, titleFont: TitleFont, defaults: UserDefaults) {
        self.look = look
        sessionMemory = SessionMemory(defaults: defaults)
        self.mono = mono
        self.titleFont = titleFont
        conversation = ThreadConversation(look: look, mono: mono)
        loader = ThreadLoader(look: look)
        composer = ComposerView(ink: ChatInk(look: look, mono: mono), defaults: defaults)
        queue = ThreadQueueBar(look: look, mono: mono)
        agents = ComposerAgents(look: look, mono: mono)
        title = SailTextField(label: nil, placeholder: ThreadWords.title, look: look, mono: mono)
        actions = ThreadActions()
        var headers: [ThreadPart: DrawerHeader] = [:], dividers: [ThreadPart: PaneDivider] = [:], chosen: [ThreadPart: Double] = [:]
        for part in ThreadDrawers.order {
            guard let span = part.drawer, let key = Self.remembered[part] else { continue }
            let remembered = RememberedWidth(key: key, span: span, defaults: defaults)
            headers[part] = DrawerHeader(part, look: look)
            dividers[part] = PaneDivider(remembered, edge: .leading, label: ThreadWords.width(of: part.said), look: look)
            chosen[part] = remembered.width
        }
        drawerHeaders = headers
        self.dividers = dividers
        self.chosen = chosen
        super.init(frame: .zero)
        loader.clock = { [weak self] in self?.now() ?? Date() }
        for view: NSView in [conversation, loader, queue, composer, title] {
            addSubview(view)
        }
        for part in ThreadDrawers.order {
            guard let header = headers[part], let divider = dividers[part] else { continue }
            header.isHidden = true
            divider.isHidden = true
            header.onClose = { [weak self] in self?.closeFromHeader(part) }
            header.onExpand = { [weak self] in self?.toggleExpanded() }
            header.onSessions = { [weak self] button in self?.computer?.terminal?.openSessions(from: button) }
            divider.width = { [weak self] in
                guard let self else { return 0 }
                return (laid.span(of: part)?.width ?? 0) - (part == .files ? fileBeside ?? 0 : 0)
            }
            divider.onResize = { [weak self] width in self?.resize(part, to: width) }
            addSubview(header)
            addSubview(divider)
        }
        wire()
        actions.onOpen = { [weak self] part in _ = self?.toggle(part) }
        actions.onTask = { [weak self] offer in
            guard let self, case let .thread(id) = showing else { return }
            store?.act(offer, on: id)
        }
        actions.onComputer = { [weak self] offer in self?.chose(offer) }
        conversation.onSteps = { [weak self] id in self?.store?.toggle(steps: id) }
        conversation.onAnswer = { [weak self] id, answer in self?.store?.answer(ask: id, with: answer) }
        conversation.onTryAgain = { [weak self] id in self?.store?.retry(id) }
        conversation.onInspect = { [weak self] id in self?.onThread(id) }
        conversation.onTakeOver = { [weak self] id in self?.onTakeOver(id) }
        conversation.onTop = { [weak self] in self?.store?.older() }
        conversation.offer = { [weak self] harness in self?.signIns.offer(harness) }
        conversation.onSignIn = { [weak self] harness in self?.signIns.signIn(to: harness, thread: self?.screen?.id) }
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
        queue.onAsk = { [weak self] offer, agent in self?.store?.queue(offer, agent: agent) }
        composer.onDraft = { [weak self] in
            guard let self, let key = draftKey, attempt == nil else { return }
            unkeptDraft = key
        }
        composer.onLink = { [weak self] current, answer in self?.askLink(current, answer) }
        agents.attach(composer, look: look)
        agents.onPicks = { [weak self] picks in
            guard let self, let key = draftKey, attempt == nil else { return }
            keptDrafts[key, default: Mentions.Draft()].picks = picks
        }
        agents.onRefusal = { [weak self] in
            guard let self, let screen, showing == .thread(screen.id) else { return }
            offer(screen)
        }
    }

    /// The composer's words kept as the draft they changed under, where they changed since they were last kept.
    private func keepDraft() {
        guard let key = unkeptDraft else { return }
        unkeptDraft = nil
        keptDrafts[key, default: Mentions.Draft()].markdown = composer.text
    }

    /// The draft under `key` let go, what the composer holds with it.
    private func dropDraft(_ key: String) {
        keepDraft()
        keptDrafts[key] = nil
    }

    /// `draft` in the composer in place of what it held, which is kept first where it is a draft: its picks, then its words, in
    /// which they stand again; Link's sheet, asking of the words that go, is withdrawn unanswered.
    private func fill(_ draft: Mentions.Draft = Mentions.Draft()) {
        linking?.sheet.withdraw()
        keepDraft()
        agents.restore(draft.picks)
        composer.text = draft.markdown
    }

    /// Link's sheet over the window, holding `current`, the address the words are linked to: `answer` hears the address the
    /// person gives, or nil to remove the link.
    private func askLink(_ current: URL?, _ answer: @escaping @MainActor (URL?) -> Void) {
        guard linking == nil, let window else { return }
        let asked = LinkSheet(current: current, look: look, mono: mono, titleFont: titleFont)
        linking = asked
        asked.ask(on: window, ended: { [weak self] in self?.linking = nil }, answer: answer)
    }

    /// The key the composer's words are kept under now.
    private var draftKey: String? {
        switch showing {
        case let .thread(id): id
        case let .composing(channel, _): "\u{0}" + channel
        case .none, .gone: nil
        }
    }

    /// What a change of the store's touched, drawn again: the header and the header's controls for the thread, the conversation for its
    /// messages and for the connection (whether an ask can be answered), the speaking line alone for the agent's words.
    func changed(_ changed: SessionStore.Changed) {
        if keysKept, KeyHolder.of(window?.firstResponder) is NSView { keysKept = false }
        takeWriter()
        closeKeptOfAnother()
        if case .composing = showing {
            holdAgents(false)
            return composed()
        }
        if changed == .spoken, let store, case let .thread(id) = showing, store.openThread == id { return conversation.speak(store.speakingLine()) }
        draws.screens += 1
        guard let store, let screen = store.threadScreen(now: now()) else {
            if case .thread = showing { clear(gone: true) }
            return
        }
        let fresh = showing != .thread(screen.id)
        if fresh { open(screen.id) }
        self.screen = screen
        holdAgents(screen.asksSignIn)
        if changed.contains(.agents) { signIns.heard(store.companyAgents?.list) }
        if fresh || !changed.isDisjoint(with: [.thread, .children, .board, .connection]) { drawHeader(screen) }
        if fresh || !changed.isDisjoint(with: [.messages, .children, .connection, .agents]) {
            conversation.show(screen.lines)
        } else if changed.contains(.spoken) {
            conversation.speak(store.speakingLine())
        }
        if fresh || !changed.isDisjoint(with: [.threads, .thread, .messages, .connection]) { offer(screen) }
        for header in drawerHeaders.values {
            header.standing = standing
        }
        refreshDrawers()
        loader.reading(screen.head == nil && screen.failed == nil, conversation: conversation)
        say(screen.head == nil ? screen.failed.map { .failed($0) } : nil)
        warn(screen.head == nil || !conversationShows ? nil : screen.failed)
        settleKeys()
        markRead()
        if let writesIn, fresh || writesIn == screen.id {
            self.writesIn = nil
            if writesIn == screen.id { _ = focusComposer() }
        }
    }

    /// The agents' list held while the thread shown may offer Sign in under a note, which it does only while the person is signed out
    /// still; let go after. One hold at a time: the store tells its change of the list from inside the watch, which draws the pane
    /// again and asks here again before the first token is kept, so a hold under way asks nothing more.
    private func holdAgents(_ asks: Bool) {
        guard let store, !watchingAgents else { return }
        if asks, agentsHeld == nil {
            watchingAgents = true
            agentsHeld = store.watchCompanyAgents()
            watchingAgents = false
        }
        if !asks, let held = agentsHeld {
            store.unwatchCompanyAgents(held)
            agentsHeld = nil
        }
    }

    /// What is written here is the person's signed in now: what another wrote (their drafts, the picks in them, the drawers they had
    /// open) let go before anything of it is shown, as a change is drawn or a new thread is written.
    private func takeWriter() {
        guard let person = store?.me?.person.id, person != writer else { return }
        if writer != nil { (keptDrafts, unkeptDraft, opened) = ([:], nil, [:]) }
        writer = person
    }

    /// Thread `id` shown in place of what was: its draft in the composer, no drawer and no controls until its header is read,
    /// when the drawers it had open this launch open again.
    private func open(_ id: String) {
        showing = .thread(id)
        closeSide()
        forgetActions()
        if files?.thread != id { letGoFiles() }
        header?.removeFromSuperview()
        header = nil
        keepDraft()
        fill(keptDrafts[id] ?? Mentions.Draft())
        needsLayout = true
        withdrawDelete()
    }

    /// No thread: the pane says to choose one, or that the one open is gone.
    func clear(gone: Bool = false) {
        guard showing != .none || gone else { return }
        let was = showing
        showing = gone ? .gone : .none
        closeSide()
        forgetActions()
        endComputer()
        letGoFiles(gone: gone && was != .none)
        if gone, case let .thread(id) = was { endKept(of: id) }
        header?.removeFromSuperview()
        header = nil
        screen = nil
        holdAgents(false)
        showKept()
        conversation.show([])
        showQueue([])
        loader.reading(false, conversation: conversation)
        warn(nil)
        note(nil)
        say(gone ? .gone : .choose)
        withdrawDelete()
    }

    /// The header line and the header's controls for the thread read: the header made again for other facts, its drawers then opened as
    /// the thread had them this launch, the person offered only theirs.
    private func drawHeader(_ screen: ThreadScreen) {
        guard let facts = screen.head else { return }
        draws.header += 1
        if header?.facts != facts {
            let reopens = header == nil
            header?.removeFromSuperview()
            let made = ThreadHeader(facts, look: look, mono: mono, actions: actions)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made, positioned: .below, relativeTo: drawerHeaders[.files])
            header = made
            needsLayout = true
            let offered = (reopens ? opened[screen.id] ?? [] : drawers).filter(facts.drawers.contains)
            if offered != drawers { setDrawers(offered) }
        }
        header?.members = screen.members
        let thread = store?.thread.flatMap { $0.id == screen.id ? $0 : nil }
        if let header, let channel = thread?.channelID { crumb(header, channel) }
        showParent()
        let stage = thread?.task.flatMap { if case let .known(stage) = $0.stage { stage } else { nil } }
        let task = task(screen.id)
        header?.status = Status(screen.state, stage: stage)
        header?.said = [Status(screen.state, stage: nil)?.said, task?.words, agent(of: thread)].compactMap(\.self).joined(separator: " · ")
        actions.drawers = facts.drawers
        actions.off = partsOff
        actions.task = task
        actions.computer = computerItems(screen)
        note(noted(screen.id))
        showLook()
    }

    /// The header of a sub-thread names the thread it was started from, by its title where the store holds it, which opens that
    /// thread; any other names none.
    private func showParent() {
        guard let store, let header, store.thread?.id == screen?.id else { return }
        let parent = store.openParent
        header.parent = parent.map { $0.title ?? SubThreadWords.parent }
        header.onParent = { [weak self] in
            if let parent { self?.onThread(parent.id) }
        }
    }

    /// The person took over thread `id` (``onTakeOver``): once it shows, the keys go to its composer; another thread shown
    /// first, they stay where they are.
    func writeIn(_ id: String) {
        writesIn = id
    }

    private var writesIn: String?

    /// What the conversation says of how long ago, said again as of now: a block of sub-threads says how long each has worked.
    func sayAges() {
        guard let store, let screen = store.threadScreen(now: now()), showing == .thread(screen.id), screen.lines != self.screen?.lines else { return }
        self.screen = screen
        conversation.show(screen.lines)
    }

    /// `header` led by channel `id`, `# app`, which goes to the channel's page; none where the person's channels do not name it.
    private func crumb(_ header: ThreadHeader, _ id: String) {
        header.channel = store?.me?.channels.first { $0.id == id }.map { "\(ChannelRow.sign) \($0.name)" }
        header.onChannel = { [weak self] in self?.onChannel(id) }
    }

    /// The header's controls say nothing of the thread shown before.
    private func forgetActions() {
        actions.drawers = []
        actions.task = nil
        actions.computer = []
    }

    /// The thread's agent as its header line says it: "Claude, for Ada"; nil where it has none.
    private func agent(of thread: ChannelThread?) -> String? {
        guard let store, let thread, let agent = thread.agent else { return nil }
        let named = { (id: String) in store.name(of: id, in: thread.channelID) ?? SessionStore.someone }
        return ChannelWords.agent(named(agent.id), for: named(agent.forPerson))
    }

    /// Why Files and Terminal cannot be opened now: Sail no longer asks the server.
    private var partsOff: ThreadPartsOff? {
        store?.asks != true ? .notConnected(store.flatMap { ChannelConnection($0.connection).said }) : nil
    }

    /// Thread `id`'s task as the header's ⋯ and the header line say it to the person, once the thread is read: the stage and claimant
    /// of its task while it is on the board in a stage the app knows; what they may do with it while the store asks the server, and
    /// a write of it under way. It offers exactly what the task's own fields allow: whether the tasks it waits for are done, and
    /// whether another waits for it, only the board knows, so Claim, Drop and Take Off the Board are offered here and the server's
    /// words refuse them where those say no (the board's card, which knows, withholds them).
    private func task(_ id: String) -> ThreadTask? {
        guard let store, let thread = store.thread, thread.id == id, let me = store.me?.person.id else { return nil }
        let said = thread.task.flatMap { task -> String? in
            guard case let .known(stage) = task.stage else { return nil }
            return BoardWords.staged(stage, claimant: task.claimant.map { store.name(of: $0, in: thread.channelID) ?? SessionStore.someone })
        }
        let offers = store.writable ? TaskOffer.offered(thread.task, me: me, blocked: false, waitedOn: false) : []
        return ThreadTask(said: said, offers: offers, busy: store.busy(task: id))
    }

    /// What the thread's owner may do with its computer from ⋯ (V8 rule 16, ``SandboxItem/offered(running:stopped:ending:free:)``):
    /// Stop while it runs and Delete while it is stopped, while the person may write in the thread and no start of it is on its way;
    /// a stop or delete under way, off, until the thread is told its computer after it. None for anyone else, whom the screen tells
    /// no computer.
    private func computerItems(_ screen: ThreadScreen) -> [SandboxItem] {
        guard let store, let held = screen.computer else { return [] }
        let ending: SandboxOffer? = store.outcome(ofComputerEnd: screen.id) == .underWay ? store.computerEnds[screen.id].map { $0.verb == .stop ? .stop : .delete } : nil
        return SandboxItem.offered(running: held.state == .running, stopped: held.state == .stopped, ending: ending, free: store.writable && held.start != .underWay)
    }

    /// The owner chose `offer` of the thread's computer: a stop is sent at once, losing nothing; a delete is asked first, over what
    /// Sail finds the computer holds.
    private func chose(_ offer: SandboxOffer) {
        guard case let .thread(id) = showing, let store else { return }
        switch offer {
        case .stop: store.stopComputer(thread: id)
        case .delete: askToDelete(id)
        }
    }

    /// Delete sandbox's sheet on the window over the look at what thread `id`'s computer holds, which it asks: Delete sandbox sends
    /// the delete with that look's word; Look again, where the look failed, asks another; Cancel, the default, deletes nothing. The
    /// look is let go however the sheet ends, by the store that asked it: a delete lets it go as it is sent, and one the store did not
    /// send, as it no longer asks the server, lets it go here and is said under the header line in the connection's word. Withdrawn
    /// (``withdrawDelete()``), the sheet tells the store nothing: the store lets the look go as its thread is no longer the open one,
    /// so no change of the store's is drawn while the pane is let go.
    private func askToDelete(_ id: String) {
        guard deleting == nil, let window, let store else { return }
        let asked = DeleteSandboxSheet(look: look, titleFont: titleFont, mono: mono)
        asked.onLookAgain = { [weak store] in store?.lookAtComputer(thread: id) }
        deleting = (id, asked)
        store.lookAtComputer(thread: id)
        showLook()
        asked.sheet.ask(on: window) { [weak self, weak store] confirmed in
            guard let self, deleting?.asked === asked else { return }
            deleting = nil
            guard let store else { return }
            guard confirmed, let confirm = asked.confirms else { return store.endLook() }
            store.deleteComputer(thread: id, confirm: confirm)
            guard store.computerEnds[id] == nil else { return }
            store.endLook()
            unsent = id
            note(noted(id))
        }
    }

    /// Look again on a delete refused because what the computer holds changed since its owner looked: the refusal let go, and the
    /// sheet asked again over a new look.
    @objc private func lookAgain() {
        guard case let .thread(id) = showing else { return }
        store?.discard(computerEnd: id)
        askToDelete(id)
    }

    /// The sheet says the look as the store holds it now; while the store no longer asks the server (a look whose failure ended it
    /// among them), the connection's word in its place, Delete sandbox off.
    private func showLook() {
        guard let deleting, let store else { return }
        if let word = store.closed {
            let facts = DeleteLook.failed(word + ".")
            if facts != deleting.asked.facts { deleting.asked.show(facts) }
            return
        }
        guard let look = store.computerLook, look.thread == deleting.thread else { return }
        let facts: DeleteLook = if let holdings = look.holdings {
            .looked(holdings)
        } else if let error = look.failed {
            .failed(ChatWords.refusal(error) ?? error.description)
        } else {
            .looking
        }
        if facts != deleting.asked.facts { deleting.asked.show(facts) }
    }

    /// The sheet ended unanswered, last as the pane lets go of what it showed, its state whole: its thread is no longer the one
    /// shown, or the store let go.
    private func withdrawDelete() {
        guard let deleting else { return }
        self.deleting = nil
        deleting.asked.sheet.withdraw()
    }

    /// What became of a failed write the thread's banner says, the computer's first.
    private func noted(_ id: String) -> Noted? {
        guard let store else { return nil }
        if let unsent {
            if unsent == id, let word = store.closed { return Noted(of: .computer(.delete(confirm: "")), outcome: .refused(SandboxWords.notDeleted(word))) }
            self.unsent = nil
        }
        if let end = store.computerEnds[id], let outcome = store.outcome(ofComputerEnd: id).flatMap(WriteOutcome.init) {
            let changed = if case .delete = end.verb, case let .refused(refusal)? = end.failed { refusal.code == .known(.workspaceHoldsWork) } else { false }
            return Noted(of: .computer(end.verb), outcome: outcome, changed: changed)
        }
        return store.outcome(ofTask: id).flatMap(WriteOutcome.init).map { Noted(of: .task, outcome: $0) }
    }

    /// What the composer offers: Send or Queue while the person may post, Stop while a turn they may stop is open, and the server's
    /// refusal of the last stop on the line above it, or else why an agent their words name is not added, or why the agent's
    /// controls are absent for a person who may not direct it; while an ask waits on the person, its card's button is the one
    /// primary; whom its `@` list offers as the thread and its channel's members stand; and its placeholder, which says who hears
    /// a plain message (``placeholder(in:commentsOnly:)``).
    private func offer(_ screen: ThreadScreen) {
        showQueue(screen.queue)
        let thread = store?.thread.flatMap { $0.id == screen.id ? $0 : nil }
        if let thread { agents.show(store, in: thread.channelID, thread: thread) } else { agents.hide() }
        let composer = screen.composer
        let offers = Composer(verb: composer.canPost ? composer.sendOrQueue ? .queue : .send : nil, stop: composer.canInterrupt ? .stop : nil)
        let quiet = agents.refusal ?? (composer.commentsOnly ? ThreadWords.commentsOnly : nil)
        let line = composer.refused.flatMap(ChatWords.refusal).map { (words: $0, tone: Tint(look.error), tip: String?.none) }
            ?? quiet.map { (words: $0, tone: look.textSecondary, tip: String?.none) }
        let asked = screen.lines.contains { if case let .ask(ask) = $0.facts { ask.state.open && !ask.buttons.isEmpty } else { false } }
        self.composer.show(offers, placeholder: placeholder(in: thread, commentsOnly: composer.commentsOnly), answering: asked, line: line)
    }

    /// `rows`, the agents that wait behind the open turn, over the composer; none, the rows go and the conversation takes
    /// their room.
    private func showQueue(_ rows: [ThreadQueueRow]) {
        guard rows != queue.rows else { return }
        queue.rows = rows
        queue.isHidden = composer.isHidden || rows.isEmpty
        needsLayout = true
    }

    /// What the composer says before the person writes in `thread`: where its agent hears them, the agent's name
    /// (``answering(_:in:)``); else its channel, and that `@` brings an agent in where nobody would answer and the person's
    /// mention would add one (``bringsAgent(to:in:)``); Reply until the channel is read. A person whose reply is a comment is not
    /// told the agent hears.
    private func placeholder(in thread: ChannelThread?, commentsOnly: Bool) -> String {
        guard let thread, let channel = store?.me?.channels.first(where: { $0.id == thread.channelID }) else { return ThreadWords.reply }
        if !commentsOnly, let agent = answering(thread.agent?.id, in: channel) { return ThreadWords.message(agent: agent) }
        return ThreadWords.message(channel.name, bringsAgent: bringsAgent(to: thread, in: channel))
    }

    /// Whether the person's `@` would bring an agent into `thread`, where nobody answers a plain message: no agent takes part,
    /// its channel has no default agent and its agents are not paused, and it offers an agent the thread takes from the person
    /// (``AgentReach/takes(_:asksFirst:)``).
    private func bringsAgent(to thread: ChannelThread, in channel: Channel) -> Bool {
        guard thread.agent == nil, (thread.agents ?? []).isEmpty, channel.defaultAgent == nil, !channel.agentsPaused else { return false }
        let reach = AgentReach(thread: AgentReach.Thread(thread), me: store?.me?.person.id)
        return (store?.members[channel.id] ?? []).contains { $0.kind == .known(.agent) && !$0.left && reach.takes($0.id, asksFirst: $0.asksFirst == true) }
    }

    /// What the composer says before the person writes a new thread of `channel`: where the channel's default agent answers
    /// (``answering(_:in:)``), that it does; else that this is the first message.
    private func firstPlaceholder(in channel: String) -> String {
        guard let held = store?.me?.channels.first(where: { $0.id == channel }), let agent = answering(held.defaultAgent, in: held) else { return ThreadWords.firstMessage }
        return ThreadWords.firstMessage(held.name, agent: agent)
    }

    /// The name of `agent` where it answers a plain message in `channel`: the name the channel's members give it, while the
    /// channel offers it and its agents are not paused; nil where it does not, or the members are not read yet.
    private func answering(_ agent: String?, in channel: Channel) -> String? {
        guard let agent, !channel.agentsPaused else { return nil }
        return store?.members[channel.id]?.first { $0.id == agent && $0.kind == .known(.agent) && !$0.left }?.name
    }

    /// The thread's channel, or its members, changed and nothing of the thread did: what the composer offers and says is drawn
    /// again, as its placeholder names the channel's default agent and the thread's by the members' names.
    func channelChanged() {
        if case .composing = showing { return composed() }
        guard let screen, showing == .thread(screen.id) else { return }
        offer(screen)
        showParent()
    }

    /// The person sent `text`, the composer's Markdown, naming whom its words mention and no one else
    /// (``ComposerAgents/mentions(in:)``): a reply, queued
    /// after the agent's step while its turn is open; or a new thread's first message, sent again under its client id while the
    /// words, the title and the names are the attempt's.
    private func send(_ text: String) {
        guard let store, ComposerBox.hasWords(text) else { return }
        let mentions = agents.mentions(in: composer.words)
        switch showing {
        case let .thread(id):
            guard store.post(text, when: screen?.composer.sendOrQueue == true ? .afterThisStep : .now, mentions: mentions) != nil else { return }
            dropDraft(id)
        case let .composing(channel, _):
            let named = title.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), titled = named.isEmpty ? nil : named
            if let attempt, attempt.failed == nil || attempt.mayBeTaken || attempt.text == text && attempt.into == .channel(channel, title: titled) && attempt.mentions == mentions {
                store.retry(attempt.clientID)
            } else {
                guard let started = store.startThread(in: channel, text: text, title: titled, mentions: mentions) else { return }
                if let attempt { store.discard(attempt.clientID) }
                dropDraft("\u{0}" + channel)
                showing = .composing(channel: channel, sent: started)
            }
            return composed()
        case .none, .gone: return
        }
        fill()
    }

    /// The thread is marked read to its newest message while it is shown in a key window and that message is in sight; the store
    /// decides whether a mark goes (``SessionStore/read(thread:through:)``).
    private func markRead() {
        guard let store, let screen, case .thread = showing, let newest = screen.newest, conversationShows, !isHiddenOrHasHiddenAncestor, seen(window), conversation.newestInSight else { return }
        store.read(thread: screen.id, through: newest)
    }

    /// The thread whose conversation is drawn on screen now: the one shown, with no drawer in its place, unhidden, in a window that
    /// shows (on screen, not in the Dock, not wholly covered). Key or not: the words are drawn either way, and the server holds its
    /// pushes for a thread, and its words for every other, by this (``SessionStore/focus(thread:)``). Nil where none is drawn.
    package var viewedThread: String? {
        guard case let .thread(id) = showing, conversationShows, !isHiddenOrHasHiddenAncestor, onScreen(window) else { return nil }
        return id
    }

    /// Whether `window` shows on screen now: ordered in, not miniaturised, not wholly covered or off the Space. A test, which orders none
    /// in, says.
    var onScreen: @MainActor (NSWindow?) -> Bool = { window in
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    /// The conversation was drawn at the last layout: when that changes (a drawer takes its place or gives it back, as the pane is
    /// resized), what is looked at is told again.
    private var conversationWasShown = false
    /// What is looked at may have changed.
    var onViewed: @MainActor () -> Void = {}

    /// The window became key, or the pane came into sight: what is in sight is read.
    func cameIntoSight() {
        markRead()
    }

    /// Where the conversation and the drawers stand across the pane now, as ``ThreadDrawers`` lays the drawers open at the widths the
    /// person chose; Terminal alone over all of it while it fills the canvas.
    package var laid: ThreadLaid {
        let width = Double(bounds.width)
        guard !expanded else { return ThreadLaid(conversation: 0, drawers: [ThreadLaid.Drawer(.terminal, width)]) }
        let laid = ThreadDrawers.laid(width: width, open: drawers, chosen: chosen)
        guard let file = fileBeside(in: laid) else { return laid }
        return ThreadLaid(
            conversation: laid.conversation - file, drawers: laid.drawers.map { $0.part == .files ? ThreadLaid.Drawer(.files, $0.width + file) : $0 }, inPlace: laid.inPlace
        )
    }

    /// How wide the file open in the Files stands beside their tree, the conversation the surface beside it
    /// (``FilesColumn/fileWidth(room:least:chosen:)``); nil where none stands there: no file in front, the Files not beside the
    /// conversation, Terminal filling the canvas, or no room, the file then over the tree.
    private var fileBeside: Double? {
        expanded ? nil : fileBeside(in: ThreadDrawers.laid(width: Double(bounds.width), open: drawers, chosen: chosen))
    }

    private func fileBeside(in laid: ThreadLaid) -> Double? {
        guard let files, files.standsAFile, laid.shows(.files), laid.inPlace == nil, !keptShows else { return nil }
        return FilesColumn.fileWidth(room: laid.conversation, least: ThreadDrawers.conversationLeast, chosen: files.fileChosen)
    }

    /// Whether `part`'s drawer shows: open, and not set aside for want of room.
    package func shows(_ part: ThreadPart) -> Bool {
        laid.shows(part)
    }

    /// The conversation shows: no drawer stands in its place, and Terminal does not fill the canvas.
    package var conversationShows: Bool {
        !expanded && laid.inPlace == nil
    }

    /// `part`'s drawer opened, or closed where it shows, as the header's button and View ▸ Show Files and Show Terminal do: whether it
    /// did. One the person is offered opens while Sail asks the server, whatever the computer, and one open but set aside comes
    /// forward; one that shows always closes.
    package func toggle(_ part: ThreadPart) -> Bool {
        guard part != .conversation, offers(part).enabled else { return false }
        if shows(part) { close(part) } else { openDrawer(part) }
        return true
    }

    /// Whether `part`'s drawer can be opened or closed now, whether it shows, and why it cannot be where Sail does not ask the server:
    /// the owner's, while the thread is read.
    package func offers(_ part: ThreadPart) -> (enabled: Bool, open: Bool, why: String?) {
        guard part != .conversation, case .thread = showing, let header, header.facts.drawers.contains(part) else { return (false, false, nil) }
        let open = shows(part), free = open || partsOff == nil
        return (free, open, free ? nil : partsOff?.said(part))
    }

    /// `part`'s drawer opened, the newest open (one open but set aside comes forward): only one the person is offered, and only while
    /// Sail asks the server or the Files' file is asked about (``revealing``). Terminal opened by a person (`pressed`) on a stopped
    /// computer whose terminal is made starts it, as a ticket would for one not made (``showComputer(pressed:)``); a person's opening
    /// of Terminal on a computer a terminal comes from, or of Files on a running one, keeps the keys for it (``keepKeys(for:)``). Files
    /// opened while Terminal fills the canvas give the canvas back first. Opening, it slides in from its trailing side
    /// (``slideIn(_:)``).
    func openDrawer(_ part: ThreadPart, pressed: Bool = true) {
        guard part != .conversation, !shows(part), header.map({ $0.facts.drawers.contains(part) && (partsOff == nil || revealing) }) == true else { return }
        (keysOwed, keysKept) = (false, false)
        if expanded { endExpansion() }
        standColumn(opening: true)
        setDrawers(drawers.filter { $0 != part } + [part])
        placeDrawers()
        if showComputer(pressed: pressed && part == .terminal), case let .thread(id) = showing {
            store?.startComputer(thread: id)
            computer?.terminal?.openOnceRunning()
        } else if part == .terminal, pressed {
            computer?.terminal?.openOnceRunning()
        }
        showFiles()
        sayDrawers()
        slideIn(part)
        rescueKeys()
        if pressed {
            switch part {
            case .terminal: if screen?.computer.map({ Self.keepsTerminal($0.state) }) == true { keepKeys(for: .terminal) }
            case .files: if screen?.computer?.state == .running { keepKeys(for: .files) }
            case .conversation: break
            }
        }
        markRead()
    }

    /// `part`'s drawer sliding into its place, its header, its divider and what it holds, ``ThreadDrawers/slide`` from the trailing
    /// side (the left right to left) and fading in, as the design moves a drawer that opens (``Look/Pane/drawer``); where the person
    /// asked for less motion, the fade alone.
    private func slideIn(_ part: ThreadPart) {
        guard shows(part) else { return }
        let content: NSView? = part == .terminal ? computer?.terminal : files
        let views = [drawerHeaders[part], dividers[part], content, drawerSaid[part]?.view].compactMap(\.self).filter { !$0.isHidden }
        for view in views {
            view.wantsLayer = true
        }
        Motion.slideIn(views.compactMap(\.layer), from: userInterfaceLayoutDirection == .rightToLeft ? -ThreadDrawers.slide : ThreadDrawers.slide, motion: motion)
    }

    /// `part`'s drawer closed, as the header's button, its header's Close and View ▸ Hide do: the keys it held, or that no view held, go
    /// to the composer, or where it does not show to the drawer in its place; held elsewhere they stay. Terminal closed gives back the
    /// canvas it filled.
    func close(_ part: ThreadPart) {
        guard drawers.contains(part) else { return }
        let held = keysIn([part])
        (keysOwed, keysKept) = (false, false)
        standColumn(opening: false)
        setDrawers(drawers.filter { $0 != part })
        closing = part
        refreshDrawers()
        closing = nil
        if held { giveKeysBack(leaving: part) }
        rescueKeys()
        markRead()
    }

    /// A drawer's header's Close, or its Back where it stands in the conversation's place, which closes every drawer: the
    /// conversation comes back, as its label says.
    private func closeFromHeader(_ part: ThreadPart) {
        guard drawerHeaders[part]?.inPlace == true else { return close(part) }
        for open in drawers.reversed() where open != part {
            close(open)
        }
        close(part)
    }

    /// The drawers `open`, no person's gesture (what a question about the Files' file put back): nothing starts, and keys held in a
    /// drawer that no longer shows go to the composer, or the drawer in its place.
    func show(drawers open: [ThreadPart]) {
        setDrawers(open)
        refreshDrawers()
        rescueKeys()
    }

    /// The drawers open now, kept as the thread's for this launch; the threads beside the thread laid again, as they give way to the
    /// drawers. Terminal no longer open gives back the canvas it filled, however it was closed.
    private func setDrawers(_ open: [ThreadPart]) {
        drawers = open
        if case let .thread(id) = showing { opened[id] = open }
        if expanded, !open.contains(.terminal) { endExpansion() }
        superview?.needsLayout = true
    }

    /// No drawer open, Terminal no longer filling the canvas, and the threads given back their width: another thread, none or a new
    /// one is shown, which open none of this one's.
    private func closeSide() {
        drawers = []
        if expanded { endExpansion() }
        (keysOwed, keysKept) = (false, false)
        placeDrawers()
        sayDrawers()
        superview?.needsLayout = true
    }

    /// The drawers as they lie, each told the computer and the person's choices: headers and dividers placed, Terminal and Files
    /// shown, made or hidden, and what each says in its place.
    private func refreshDrawers() {
        placeDrawers()
        showComputer()
        showFiles()
        sayDrawers()
    }

    /// Each drawer's header and divider as the drawers lie now: shown with its drawer, its header told whether it stands in the
    /// conversation's place and whether Terminal fills the canvas, its divider only beside the conversation; the header's buttons held
    /// for the drawers that show; what shows in the conversation's place said again.
    private func placeDrawers() {
        let laid = self.laid
        for part in ThreadDrawers.order {
            let shows = laid.shows(part)
            if let header = drawerHeaders[part] { Motion.show(header, shows, leaving: leaving(part)) }
            drawerHeaders[part]?.inPlace = laid.inPlace == part
            drawerHeaders[part]?.expanded = expanded && part == .terminal
            if let divider = dividers[part] { Motion.show(divider, shows && laid.inPlace == nil && !expanded, leaving: leaving(part)) }
        }
        actions.shown = Set(laid.drawers.map(\.part))
        shows(saying)
        warn(screen?.head == nil || !conversationShows ? nil : screen?.failed)
        needsLayout = true
        needsDisplay = true
    }

    /// `part`'s drawer dragged to `width`: kept as the person's choice, and the drawers laid again.
    private func resize(_ part: ThreadPart, to width: Double) {
        chosen[part] = width
        needsLayout = true
    }

    /// Expand or Collapse on Terminal's header, and View ▸ Expand Terminal: Terminal takes the whole canvas right of the side panel, a
    /// person's gesture for it, which keeps the keys for it on a computer a terminal comes from; or gives the canvas back, the keys
    /// going back to what held them before, where it still shows. What holds the pane lays it again (``onExpanded``).
    package func toggleExpanded() {
        guard expanded || shows(.terminal) else { return }
        if expanded {
            let back = keysBeforeExpanding
            endExpansion()
            refreshDrawers()
            if let back, back.window === window, !back.isHiddenOrHasHiddenAncestor { window?.makeFirstResponder(back) }
        } else {
            keysBeforeExpanding = window.flatMap { KeyHolder.of($0.firstResponder) as? NSView }
            expanded = true
            onExpanded()
            refreshDrawers()
            if screen?.computer.map({ Self.keepsTerminal($0.state) }) == true { keepKeys(for: .terminal) }
        }
        rescueKeys()
        markRead()
    }

    /// Terminal no longer fills the canvas: what held the keys before forgotten, and what holds the pane told.
    private func endExpansion() {
        expanded = false
        keysBeforeExpanding = nil
        onExpanded()
    }

    /// Whether Terminal can take the whole canvas now or give it back, and whether it fills it: View ▸ Expand Terminal's state.
    package var expands: (enabled: Bool, expanded: Bool) {
        (expanded || shows(.terminal), expanded)
    }

    /// A person asked for `part` in this gesture, on a computer it comes from: the keys go to it where it shows (the terminal, or the
    /// Files' tree or the file in front of it), else to no view, kept for it until it comes into sight (``ThreadTerminal/arrived()``,
    /// ``ThreadFiles/arrived()``) unless the person gives them elsewhere.
    private func keepKeys(for part: ThreadPart) {
        guard shows(part), !isHiddenOrHasHiddenAncestor, let window else { return }
        if part == .terminal, let terminal = computer?.terminal, !terminal.isHidden {
            terminal.focus()
        } else if part == .files, let files, !files.isHidden, files.front != nil {
            files.focus()
        } else {
            window.makeFirstResponder(nil)
        }
        keysKept = !(KeyHolder.of(window.firstResponder) is NSView)
    }

    /// The keys were given to no view for the drawer a gesture asked for, which has not come yet.
    private var keysKept = false

    /// The wait for a terminal or a tree the keys were kept for ended with none coming (a start of its computer refused or not known,
    /// the computer failed or gone, the Files' ticket refused), as a change of the store's is drawn: the keys go to the composer while
    /// no view holds them. A view holding them ends the wait as well (looked at before the change is drawn, which may hide it); a
    /// terminal or a tree still coming (shown, its computer starting, or a start of it on its way) keeps them waiting.
    func settleKeys() {
        guard keysKept else { return }
        if KeyHolder.of(window?.firstResponder) is NSView { return keysKept = false }
        guard !terminalComing, !filesComing, !isHiddenOrHasHiddenAncestor else { return }
        keysKept = false
        _ = focusComposer()
    }

    /// Terminal shows and its terminal shows or is still to come: its computer starting, or a start of it on its way.
    private var terminalComing: Bool {
        guard shows(.terminal), let held = screen?.computer else { return false }
        return !isSaid(.terminal) || held.state == .starting || held.start == .underWay
    }

    /// Files show and their tree is still to come: their first ticket asked, or their computer starting or a start of it on its way.
    private var filesComing: Bool {
        guard shows(.files), let held = screen?.computer else { return false }
        return files?.asking != nil || held.state == .starting || held.start == .underWay
    }

    /// The Files shown in their drawer over what would be said in its place while their file is asked about (``revealing``), or no
    /// longer.
    func reveal(_ on: Bool) {
        guard revealing != on else { return }
        revealing = on
        sayDrawers()
        showFiles()
    }

    /// The keys are held in one of `parts`' drawers (its terminal or files, its header, its divider, what it says in its place), or
    /// by no view of the window.
    private func keysIn(_ parts: [ThreadPart]) -> Bool {
        guard let window else { return false }
        guard let holder = KeyHolder.of(window.firstResponder) as? NSView else { return true }
        let views: [NSView?] = parts.flatMap { part -> [NSView?] in
            [part == .terminal ? computer?.terminal : files, drawerHeaders[part], dividers[part], drawerSaid[part]?.view]
        }
        return views.compactMap(\.self).contains { holder.isDescendant(of: $0) }
    }

    /// Keys a drawer gave up go to the composer, or, where it does not show, to the drawer in the conversation's place, which holds
    /// them for the composer until the conversation shows again (``keysOwed``), or to Terminal filling the canvas, unless that is
    /// `leaving`; else to no view.
    func giveKeysBack(leaving: ThreadPart? = nil) {
        guard !focusComposer() else { return }
        let front = expanded ? ThreadPart.terminal : laid.inPlace
        if let front, front != leaving, focus(front) {
            keysOwed = !expanded
            return
        }
        window?.makeFirstResponder(nil)
    }

    /// `part`'s terminal or files take the keys where they show: whether they did.
    @discardableResult
    private func focus(_ part: ThreadPart) -> Bool {
        let view: NSView? = part == .terminal ? computer?.terminal : files
        guard let view, !view.isHiddenOrHasHiddenAncestor else { return false }
        if part == .terminal { computer?.terminal?.focus() } else { files?.focus() }
        return (KeyHolder.of(window?.firstResponder) as? NSView)?.isDescendant(of: view) == true
    }

    /// Nothing hidden holds the keys: held in a view of the pane that no longer shows (a drawer set aside, closed or said in its
    /// place), they are given back (``giveKeysBack(leaving:)``).
    private func rescueKeys() {
        guard let window, let holder = KeyHolder.of(window.firstResponder) as? NSView, holder.isDescendant(of: self), holder.isHiddenOrHasHiddenAncestor else { return }
        giveKeysBack()
    }

    /// Where the open thread's computer stands beside its channel's template, as the thread last told it (`template_current`, told
    /// again by `computer.changed`), for its drawers' headers to say: to the thread's owner alone, whose computer it is; nil for anyone
    /// else.
    package var standing: TemplateStanding? {
        guard let screen, let store, let thread = store.thread, thread.id == screen.id, thread.owner == store.me?.person.id else { return nil }
        return thread.computer.standing
    }

    /// The composer held the keys as a drawer took the conversation's place, or would have had them but for it, so they are owed to
    /// it when it shows again.
    private var keysOwed = false

    /// The thread made narrower or wider while drawers are open, so that one more or one fewer shows, or one moves into the
    /// conversation's place or beside it again: the drawers placed again, and what is made shown or hidden. Keys the hidden composer
    /// held go to the drawer shown in its place, and back to the composer once it shows again, where nothing else took them
    /// meanwhile; keys a drawer set aside held go back (``rescueKeys()``). Nothing is made or started here, inside the layout pass
    /// that sizes the pane: a drawer coming into sight that was never made, and what each drawer says in its place, are made after
    /// it.
    override package func setFrameSize(_ newSize: NSSize) {
        let was = laid, held = composerHoldsKeys
        super.setFrameSize(newSize)
        let now = laid
        guard now.inPlace != was.inPlace || now.drawers.map(\.part) != was.drawers.map(\.part) else { return }
        let given: NSView? = was.inPlace.flatMap { $0 == .terminal ? computer?.terminal?.pane?.terminal : files }
        placeDrawers()
        showComputer(making: false)
        showFiles(making: false)
        DispatchQueue.main.async { [weak self] in
            self?.refreshDrawers()
            self?.rescueKeys()
        }
        if let inPlace = now.inPlace, was.inPlace == nil, held {
            keysOwed = true
            focus(inPlace)
        } else if now.inPlace == nil, was.inPlace != nil, keysOwed {
            keysOwed = false
            let holder = window.flatMap { KeyHolder.of($0.firstResponder) as? NSView }
            if holder == nil || given.map({ holder?.isDescendant(of: $0) == true }) == true { _ = focusComposer() }
        }
        rescueKeys()
        markRead()
    }

    /// What `part`'s drawer says in its place: nothing while it is closed or set aside, or for Terminal and Files in a computer running
    /// (which say their own connecting or refusal), for Terminal starting once it was made in it, or stopped while the Terminal a
    /// person opened on it starts it, or for Files over their file while it is asked about; else its computer, as its owner is told
    /// it; and that there is none, with nothing offered, where nothing can be asked of it; and the connection's word in place of any
    /// of that while Sail no longer asks the server.
    private func says(_ part: ThreadPart) -> DrawerSaid? {
        guard shows(part), !(revealing && part == .files) else { return nil }
        guard let store, store.asks else { return .notConnected(store.flatMap { ChannelConnection($0.connection).said }) }
        guard let held = screen?.computer, machine != nil else { return .noComputer }
        switch held.state {
        case .none: return .computer(.none(start: held.start))
        case .starting: return part == .terminal && computer?.thread == screen?.id && computer?.terminal != nil ? nil : .computer(.starting)
        case .running: return nil
        case .stopped: return part == .terminal && startsComputer != nil && computer?.terminal != nil ? nil : .computer(.stopped(start: held.start))
        case let .failed(reason): return .computer(.failed(reason: reason, start: held.start))
        }
    }

    /// Something is said in `part`'s drawer: its terminal or its files do not show.
    func isSaid(_ part: ThreadPart) -> Bool {
        says(part) != nil
    }

    /// What `part`'s drawer says in its place, while it says something in words with what to do.
    package func said(in part: ThreadPart) -> EmptyState? {
        drawerSaid[part]?.view as? EmptyState
    }

    /// What `part`'s drawer stands for in its place, in words, while something stands there: what it says, or what its loader
    /// waits on while the thread's sandbox starts.
    package func stated(in part: ThreadPart) -> String? {
        switch drawerSaid[part]?.view {
        case let said as EmptyState: said.title
        case let mark as MarkLoader: mark.starting
        case let tree as FilesSkeleton: tree.accessibilityLabel()
        default: nil
        }
    }

    /// The loader standing in `part`'s drawer, while one does: Sail's mark, or the tree's skeleton.
    package func loader(in part: ThreadPart) -> NSView? {
        drawerSaid[part].flatMap { $0.view is EmptyState ? nil : $0.view }
    }

    /// What stands in `part`'s drawer while the thread's sandbox starts, the wait's loader by the standard (DESIGN-SYSTEM.md
    /// sections 3.6 and 3.7): Sail's mark with one line saying what is starting in Terminal, which has no shape to draw before its
    /// terminal attaches; the tree's skeleton in Files, whose shape is known. So one mark at most stands on screen, whichever
    /// drawers show.
    private func starting(in part: ThreadPart) -> NSView {
        part == .files
            ? FilesSkeleton(said: ThreadWords.startingSandbox, waitsOn: ThreadWords.startingSandbox, look: look)
            : MarkLoader(starting: ThreadWords.startingSandbox, waitsOn: ThreadWords.startingSandboxBody, look: look)
    }

    /// The drawer in front: the one the person opened last that shows.
    package var front: ThreadPart? {
        drawers.last { shows($0) }
    }

    /// What a drawer says in its place: no computer for this person, the connection's word, or the computer as its owner is told it.
    private enum DrawerSaid: Equatable {
        case noComputer
        case notConnected(String?)
        case computer(SandboxSaid)
    }

    /// What each drawer says in its place, made again only where that changes.
    private func sayDrawers() {
        for part in ThreadDrawers.order {
            let now = says(part)
            guard now != drawerSaid[part]?.said else { continue }
            drawerSaid[part]?.view.removeFromSuperview()
            drawerSaid[part] = now.map { now in
                let made: NSView = switch now {
                case .noComputer: EmptyState(title: ThreadWords.noSandbox, body: ThreadWords.noSandboxBody, look: look, titleFont: titleFont)
                case let .notConnected(word): EmptyState(title: ThreadWords.notConnected(part, word), body: "", look: look, titleFont: titleFont)
                case .computer(.starting): starting(in: part)
                case let .computer(said):
                    said.state(in: part, look: look, titleFont: titleFont) { [weak self] in part == .files ? self?.startFromFiles() : self?.startFromTerminal() }
                }
                made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
                made.isHidden = keptShows
                addSubview(made, positioned: .below, relativeTo: drawerHeaders[.files])
                return (now, made)
            }
        }
        needsLayout = true
    }

    /// Terminal shown in the thread's computer: made and started the first time its drawer shows on a running computer, or a stopped
    /// one a person opened it on (`pressed`), which its ticket starts; and shown, but where its computer is said in its place or its
    /// drawer does not show. Opened by a person on a stopped computer whose terminal is made, it stays shown through the start that
    /// gesture asks, and answers true: the caller asks it, outside this pass. One made for another thread, while the store no longer
    /// asks, or once the computer is none or failed, is ended first; one made stays while the computer starts or stops, told the
    /// computer as the store holds it, and a start of a stopped one refused or not known says so in its place. A computer none ends
    /// every pane and Files of the thread the app keeps, wherever they show, only as the store holds the thread current (read, its
    /// stream live): what was held of a thread opened again, shown before its read answers, may be from before its computer was
    /// made, and is no word that it is gone. Coming into sight, made or shown again, it takes only keys no view holds
    /// (``ThreadTerminal/arrived()``); going from sight, the keys it held are given back (``giveKeysBack(leaving:)``). Not `making`
    /// (inside a layout pass), none is made: one made is only shown or hidden.
    @discardableResult
    private func showComputer(pressed: Bool = false, making: Bool = true) -> Bool {
        guard let screen, let store, let machine, let held = screen.computer, store.asks, Self.keepsTerminal(held.state) else {
            endComputer()
            if let screen, screen.computer?.state == ThreadComputerFacts.State.none, store?.holdsCurrent(thread: screen.id) == true { endKept(of: screen.id) }
            return false
        }
        if self.computer.map({ $0.thread != screen.id }) == true { endComputer() }
        if self.computer == nil { self.computer = (screen.id, nil) }
        startsComputer = startsComputer?.after(held)
        let told = store.thread.flatMap { $0.id == screen.id ? $0.computer : nil }
        let shows = shows(.terminal)
        let restarts = shows && pressed && held.state == .stopped && self.computer?.terminal != nil && startsComputer == nil
        if restarts { startsComputer = .byStart }
        if making, shows, self.computer?.terminal == nil, held.state == .running || held.state == .stopped && pressed {
            let id = screen.id
            let made = ThreadTerminal(
                thread: id, machine: machine, memory: sessionMemory, holder: self, current: { [weak self] in self?.store?.holdsCurrent(thread: id) == true }, look: look, mono: mono,
                titleFont: titleFont
            )
            made.now = { [weak self] in self?.now() ?? Date() }
            made.onSessions = { [weak self, weak made] in self?.drawerHeaders[.terminal]?.session = made?.shown }
            made.onClosed = { [weak self] _ in self?.close(.terminal) }
            place(made, in: .terminal)
            self.computer?.terminal = made
            startsComputer = held.state == .stopped ? .byTicket : nil
            made.told(told)
            made.start()
        }
        guard let terminal = self.computer?.terminal else { return false }
        terminal.told(told)
        let hidden = terminal.isHidden, hides = !shows || isSaid(.terminal)
        if hides, !hidden, let window, (KeyHolder.of(window.firstResponder) as? NSView)?.isDescendant(of: terminal) == true { giveKeysBack(leaving: .terminal) }
        Motion.show(terminal, !hides, leaving: leaving(.terminal))
        if hidden, !terminal.isHidden { terminal.arrived() }
        return restarts
    }

    /// How the Terminal a person opened on a stopped computer starts it: by its ticket, none made before; or by a start asked with
    /// the opening of Terminal on it with its terminal made, which the store holds as its newest start of the computer from then on.
    /// It ends once the computer is no longer stopped, and the start's way on that start's failure; a failure the store remembers
    /// of a start before the opening (Files' Start sandbox refused) is no failure of a ticket's way.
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
        guard let files, files.unsavedFile != nil, let owner = files.tickets?.handle else { return endFiles(parking: !gone && store?.asks == true) }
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
        machine?.keptFiles.shelterNext()
    }

    /// The kept Files closed unseen when another person than their owner is signed in now.
    func closeKeptOfAnother() {
        guard let kept, let now = machine?.signedIn()?.handle, now != kept.owner else { return }
        closeKept()
    }

    /// The kept file over all of the pane, in front of the drawers and anything said (which ``shows(_:)`` hides), while its owner is
    /// signed in now; hidden while no one is or the one signed in is not known to be its owner.
    func showKept() {
        shows(saying)
    }

    /// The kept file placed as ``showKept()`` says: shown, in front of all of the pane, taking keys left in a view it hides; followed
    /// again, back under the drawers' headers and dividers, where it holds no keys.
    private func placeKept() {
        guard let files else { return }
        guard kept != nil else {
            if let header = drawerHeaders[.files], let at = subviews.firstIndex(of: files), let under = subviews.firstIndex(of: header), at > under, !files.holdsKeys {
                addSubview(files, positioned: .below, relativeTo: header)
            }
            return
        }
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

    /// Start sandbox, and Try again after a failure, pressed in Terminal's drawer or in Files': the open thread's computer made or
    /// started; a gesture for that drawer, which keeps the keys for it.
    @objc private func startFromTerminal() {
        startComputer(for: .terminal)
    }

    @objc private func startFromFiles() {
        startComputer(for: .files)
    }

    func startComputer(for part: ThreadPart) {
        guard case let .thread(id) = showing else { return }
        keepKeys(for: part)
        store?.startComputer(thread: id)
    }

    /// `view` laid in `part`'s drawer, in the pane's direction, under the drawers' headers and dividers.
    func place(_ view: NSView, in part: ThreadPart) {
        view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        view.frame = body(of: part) ?? .zero
        addSubview(view, positioned: .below, relativeTo: drawerHeaders[.files])
    }

    /// Quitting: the thread's Terminal gives back every pane it borrowed, which the app then detaches, each session living on at
    /// the host.
    func detachTerminal() {
        computer?.terminal?.end()
    }

    /// Thread `thread` or its computer gone: every pane of its sessions and its Files the app keeps ended, wherever they are lent.
    private func endKept(of thread: String) {
        machine?.panes.end(thread: thread)
        machine?.keptFiles.end(thread: thread)
    }

    /// The thread's Terminal ended and let go: nothing it made is asked again.
    private func endComputer() {
        startsComputer = nil
        guard let made = computer else { return }
        computer = nil
        made.terminal?.end()
        made.terminal?.removeFromSuperview()
        drawerHeaders[.terminal]?.session = nil
    }

    /// Shown again (Terminals left for this thread): its Files borrowed back where Terminals took them meanwhile, and its terminal's
    /// session once the layout pass has shown its drawer.
    override package func viewDidUnhide() {
        super.viewDidUnhide()
        if files == nil, screen != nil { showFiles() }
        Task { @MainActor [weak self] in self?.computer?.terminal?.resume() }
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            endComputer()
            endFiles()
        }
    }

    /// What the conversation says, line by line: a message's words, the person's own while it is sent or after it was not, the
    /// agent's as it speaks, folded work's line and its steps while open, a quiet line, New, an ask's eyebrow and standing, and a
    /// block of sub-threads' head and each row's title and its state's word (how long it has worked is the clock's to say).
    package var said: [String] {
        conversation.lines.map { line in
            switch line.facts {
            case let .message(.said(_, _, text, _)): text
            case let .message(.mine(_, _, text, .pending, _)): text + ", sending"
            case let .message(.mine(_, _, text, .sent, _)): text
            case let .message(.mine(_, _, text, .unconfirmed, _)): text + ", not confirmed"
            case let .message(.mine(_, _, text, .failed, _)): text + ", not sent"
            case let .message(.speaking(_, text, _)): text + ", speaking"
            case let .message(.steps(steps)): ([steps.said] + steps.lines.map(\.words)).joined(separator: ", ")
            case let .message(.line(text)): text
            case .message(.new): ThreadWords.new
            case let .ask(ask): [ask.about, Self.standing(ask.state)].joined(separator: ": ") + (ask.refused.map { ", " + $0 } ?? "")
            case let .spawned(block): ([block.head] + block.rows.map { row in row.status.map { "\(row.title): \($0.said)" } ?? row.title }).joined(separator: ", ")
            }
        }
    }

    /// What the queued agents' rows say, row by row, while they show: a row's words; what it offers, a button under way by its
    /// word for that; and what failed of it.
    package var queueSaid: [String] {
        guard !queue.isHidden else { return [] }
        return queue.rows.map { row in
            let offers = row.offers.map { row.underWay == $0 ? $0.underWay : $0.title }.joined(separator: ", ")
            return row.words + (offers.isEmpty ? "" : ": " + offers) + (row.failed.map { " — " + $0 } ?? "")
        }
    }

    /// The words of each message whose row says it is a comment after its author's name.
    package var comments: [String] {
        conversation.lines.compactMap { line in
            guard let row = conversation.views[line.key] as? MessageRow, row.authorSaid?.contains(ThreadWords.comment) == true else { return nil }
            return row.drawn
        }
    }

    /// Each message's words as its row draws them, a mention as its member's name.
    package var drawn: [String] {
        conversation.lines.compactMap { (conversation.views[$0.key] as? MessageRow)?.drawn }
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

    /// The composer's field, which a person clicks into.
    package var composerField: NSTextView {
        composer.field
    }

    /// The composer as it stands, fact by fact: whether its formatting row shows, each format on or off as the row's button draws
    /// it (as the selection has it, while the row is hidden), whether the caret's line is in sight, its words, what each of its
    /// lines is, its Markdown, and what its placeholder says.
    package var composerFacts: [String] {
        let field = composer.field
        let formats = ComposerFormat.allCases.map { format in
            let on = composer.formatting ? composer.formatBar.button(format)?.held == true : field.has(format)
            return "\(format.label) \(on ? "on" : "off")"
        }
        return ["row \(composer.formatting ? "shown" : "hidden")"] + formats
            + ["caret \(field.caretInSight ? "in sight" : "out of sight")", "words \(field.words)", "lines \(field.composed.lines.map { "\($0.kind)" }.joined(separator: ", "))", "text \(composer.text)", "placeholder \(composer.placeholder.stringValue)"]
    }

    /// Whom the composer's `@` list offers, by name, while it shows; nil while none does.
    package var mentionList: [String]? {
        agents.listing?.rows.map(\.name)
    }

    /// The composer's button a person calls `title`: `@`, `Aa`, or a format of its row by its name; nil where it shows none.
    package func composerButton(_ title: String) -> NSView? {
        let named: [String: SailButton] = ["@": composer.mention, "Aa": composer.formats]
        let button = named[title] ?? ComposerFormat.allCases.first { $0.label == title }.flatMap(composer.formatBar.button)
        return button.flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0 }
    }

    /// Link's sheet while it asks.
    package var linkSheet: Sheet? {
        linking?.sheet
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
        takeWriter()
        showing = .composing(channel: channel, sent: sent)
        if let sent { store?.attend(sent) }
        closeSide()
        endComputer()
        endFiles(parking: store?.asks == true)
        screen = nil
        warn(nil)
        note(nil)
        header?.removeFromSuperview()
        let made = ThreadHeader(ThreadHeaderFacts(title: ChannelWords.newThread), look: look, mono: mono)
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        header = made
        crumb(made, channel)
        let words = attempt.map { post in (title: { if case let .channel(_, title?) = post.into { title } else { "" } }(), text: post.text) }
        title.field.stringValue = words?.title ?? ""
        keepDraft()
        fill(attempt.map { written($0, in: channel) } ?? keptDrafts["\u{0}" + channel] ?? Mentions.Draft())
        conversation.show([])
        showQueue([])
        composed()
        window?.makeFirstResponder(composer.field)
        withdrawDelete()
    }

    /// `attempt`, sent in `channel`, as the composer writes it again: whom it named, as picks again from the channel's members
    /// in the order it named them, and its words with each of them by name where the message carries their id. A new thread
    /// written again from its row names whom it was sent naming, whatever the channel's draft has picked since.
    private func written(_ attempt: SessionStore.Outgoing, in channel: String) -> Mentions.Draft {
        let members = store?.members[channel] ?? []
        let picks = attempt.mentions.compactMap { id in
            members.first { $0.id == id }.map { Mentions.Pick(id: $0.id, name: $0.name, agent: $0.kind == .known(.agent)) }
        }
        return Mentions.Draft(sent: attempt.text, picks: picks)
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
        guard let sent, case let .channel(channel, titled) = sent.into else { return }
        title.field.stringValue = titled ?? ""
        if composer.sent != sent.text { fill(written(sent, in: channel)) }
    }

    /// The new thread as it stands: written; on its way or maybe the server's, its words locked; or refused, nothing made, with
    /// the reason. Send sends one that failed again.
    private func composed() {
        guard case let .composing(channel, sent) = showing else { return }
        agents.show(store, in: channel, thread: nil)
        let post = attempt, refused = post.map { $0.failed != nil && !$0.mayBeTaken } ?? false
        lock(refused ? nil : post)
        let said = post?.failed != nil && !refused ? ThreadWords.notKnownStarted : post?.failed.flatMap(ChatWords.refusal)
        let line = said.map { (words: $0, tone: Tint(look.error), tip: String?.none) }
        loader.reading(false, conversation: conversation)
        let verb: Composer.Verb? = store?.asks == true && (sent == nil || post?.failed != nil) ? .send : nil
        composer.show(Composer(verb: verb, stop: nil), placeholder: firstPlaceholder(in: channel), answering: false, line: line)
        say(nil)
    }

    /// The thread started as `clientID` exists now: it is the one shown, and nothing is being written.
    func started(_ clientID: ClientID) {
        guard case let .composing(channel, sent) = showing, sent == clientID else { return }
        dropDraft("\u{0}" + channel)
        fill()
        showing = .none
    }

    /// The new thread written, if any: its channel and the client id it was sent under.
    var starting: (channel: String, sent: ClientID)? {
        if case let .composing(channel, sent?) = showing { (channel, sent) } else { nil }
    }

    private enum Said: Equatable {
        case choose, gone
        case failed(SailError)
    }

    private var saying: Said?

    /// What the pane says in place of its conversation, made again only when that changes; nil, the conversation shows.
    private func say(_ what: Said?) {
        defer { shows(what) }
        guard what != saying || state == nil && what != nil else { return }
        saying = what
        state?.removeFromSuperview()
        let again = Kit.EmptyAction(SailAPI.Said.tryAgain) { [weak self] in self?.tryAgain() }
        let words: (title: String, body: String, action: Kit.EmptyAction?)? = switch what {
        case nil: nil
        case .choose?: (ChannelsView.chooseAThread, "", nil)
        case .gone?: (ThreadWords.gone, "", nil)
        case let .failed(error)?: (ThreadWords.unread, error.description, error.mayTryAgain ? again : nil)
        }
        guard let words else { return (stated, state) = (nil, nil) }
        let made = EmptyState(title: words.title, body: words.body, action: words.action, look: look, titleFont: titleFont)
        stated = made.title
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        state = made
    }

    /// The conversation shown, unless the pane says something in its place or a drawer took its place; the composer with it while
    /// there is a thread to write in; the title while a new thread is written; the header line but while Terminal fills the canvas;
    /// all of it, and what the drawers say, under the kept file while it shows.
    private func shows(_ what: Said?) {
        let thread = what == nil && !keptShows
        conversation.isHidden = !thread || !conversationShows
        loader.isHidden = conversation.isHidden || !loader.stands
        state?.isHidden = keptShows
        header?.isHidden = keptShows || expanded
        taskNote?.isHidden = expanded
        for said in drawerSaid.values {
            said.view.isHidden = keptShows
        }
        let hidden = !thread || showing == .none || showing == .gone || !conversationShows
        if !hidden, composerStale { recolourComposer() }
        composer.isHidden = hidden
        queue.isHidden = hidden || queue.rows.isEmpty
        title.isHidden = !isComposing || keptShows
        needsLayout = true
        placeKept()
    }

    /// The banner over the rows saying why the thread's read failed, made again only when that changes.
    private func warn(_ error: SailError?) {
        guard error != warned else { return }
        warned = error
        banner?.leave()
        banner = error.map { error in
            let again = error.mayTryAgain ? SailButton(SailAPI.Said.tryAgain, kind: .secondary, size: .small, look: look, target: self, action: #selector(tryAgain)) : nil
            let made = Banner(.error, title: ThreadWords.unread, line: error.description, action: again, look: look)
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            addSubview(made)
            made.arrived()
            return made
        }
        needsLayout = true
    }

    /// A write that failed, said under the header line: of the thread's task, or a stop or delete of its computer; a delete refused
    /// because what the computer holds changed since its owner looked (`changed`).
    private struct Noted: Equatable {
        enum Of: Equatable {
            case task
            case computer(ComputerEnd.Verb)
        }

        let of: Of
        let outcome: WriteOutcome
        var changed = false

        /// What a write whose answer never came says it does not know.
        var notKnown: String {
            switch of {
            case .task: BoardWords.notKnown
            case .computer(.stop): SandboxWords.notKnownStopped
            case .computer(.delete): SandboxWords.notKnownDeleted
            }
        }
    }

    /// The banner under the header line saying what became of a write of the thread's task, or a stop or delete of its computer, that
    /// failed, made again only when that changes: refused, in the server's words with Discard, or, a delete refused because what the
    /// computer holds changed, with Look again, which asks over the new look; not known, with Ask again.
    private func note(_ noted: Noted?) {
        guard noted != self.noted else { return }
        self.noted = noted
        taskNote?.leave()
        taskNote = noted.map { noted in
            let made: Banner = switch noted.outcome {
            case let .refused(words):
                Banner(
                    .error, title: words, bold: false,
                    action: noted.changed
                        ? SailButton(SandboxWords.lookAgain, kind: .secondary, size: .small, look: look, target: self, action: #selector(lookAgain))
                        : SailButton(ThreadWords.discard, kind: .secondary, size: .small, look: look, target: self, action: #selector(discardTask)),
                    look: look
                )
            case .unconfirmed:
                Banner(.warning, title: BoardWords.notConfirmed, line: noted.notKnown, action: SailButton(ThreadWords.askAgain, kind: .secondary, size: .small, look: look, target: self, action: #selector(retryTask)), look: look)
            }
            made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            made.isHidden = expanded
            addSubview(made)
            made.arrived()
            return made
        }
        needsLayout = true
    }

    @objc private func discardTask() {
        guard case let .thread(id) = showing, let noted else { return }
        if unsent == id {
            unsent = nil
            return note(self.noted(id))
        }
        if noted.of == .task { store?.discard(task: id) } else { store?.discard(computerEnd: id) }
    }

    @objc private func retryTask() {
        guard case let .thread(id) = showing, let noted else { return }
        if noted.of == .task { store?.retry(task: id) } else { store?.retry(computerEnd: id) }
    }

    private var isComposing: Bool {
        if case .composing = showing { true } else { false }
    }

    @objc private func tryAgain() {
        guard case let .thread(id) = showing else { return }
        store?.retry(.thread(id))
    }

    /// Each part painted in the look where it is; the composer now while it shows, else when it next does, so a change of look
    /// paints nothing that does not show.
    private func relook() {
        conversation.look = look
        signIns.look = look
        loader.look = look
        queue.look = look
        computer?.terminal?.look = look
        files?.look = look
        title.look = look
        header?.look = look
        for part in ThreadDrawers.order {
            drawerHeaders[part]?.look = look
            dividers[part]?.look = look
            (drawerSaid[part]?.view as? EmptyState)?.look = look
            (drawerSaid[part]?.view as? MarkLoader)?.look = look
            (drawerSaid[part]?.view as? FilesSkeleton)?.look = look
        }
        state?.look = look
        banner?.look = look
        taskNote?.look = look
        deleting?.asked.look = look
        linking?.sheet.look = look
        if composer.isHidden { composerStale = true } else { recolourComposer() }
        needsDisplay = true
    }

    /// The composer and its `@` list repainted in the look where they stand, and what it says above it in that look's inks: its
    /// words, their selection, the keys and the list open kept, as a change of look changes colours only.
    private func recolourComposer() {
        composerStale = false
        composer.look = look
        agents.picker.look = look
        if isComposing { composed() } else if let screen { offer(screen) }
    }

    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            let drawn: [NSView?] = [conversation, queue, composer, title, header, state, banner, taskNote, computer?.terminal, files]
            for view in drawn.compactMap(\.self) + Array(drawerHeaders.values) as [NSView] + Array(dividers.values) as [NSView] + drawerSaid.values.map(\.view) {
                view.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            }
            needsLayout = true
        }
    }

    /// The conversation at the leading side, as wide as the drawers leave it, under its header line, its banners and a new thread's
    /// title, over the queued agents' rows and the composer; each drawer that shows, from the conversation outward, its header over its body (its terminal, its
    /// files, or what it says in their place), the divider centred on its leading edge; a drawer in the conversation's place under the
    /// header line and the banner of a write that failed, which stay in sight; Terminal over all of it while it fills the canvas.
    override package func layout() {
        super.layout()
        LayoutPasses.ran(in: self)
        let laid = self.laid, height = Double(bounds.height), top = HeaderMeasure.height, beside = fileBeside
        let shows = !expanded && laid.inPlace == nil
        if shows != conversationWasShown {
            conversationWasShown = shows
            onViewed()
        }
        files?.fileWidth = beside
        func x(_ edge: Double) -> Double {
            userInterfaceLayoutDirection == .rightToLeft ? Double(bounds.width) - edge - Look.hairline / 2 : edge + Look.hairline / 2
        }
        let talk = reading(NSRect(x: 0, y: 0, width: conversationShows ? laid.conversation : Double(bounds.width), height: height))
        let start = Double(talk.minX), width = Double(talk.width)
        header?.frame = NSRect(x: start, y: 0, width: width, height: top)
        let column = ChatColumn(pane: width), room = ComposerView.room
        composer.pane = height
        let composerHeight = composer.isHidden ? 0 : composer.fit(column.width + 2 * room)
        composer.frame = NSRect(x: start + column.start - room, y: height - composerHeight, width: column.width + 2 * room, height: composerHeight)
        let queueHeight = queue.isHidden ? 0 : queue.height(column.width), foot = composerHeight + queueHeight
        queue.frame = NSRect(x: start + column.start, y: height - foot, width: column.width, height: queueHeight)
        var body = NSRect(x: start, y: top, width: width, height: max(0, height - top - foot))
        for banner in [taskNote, banner].compactMap(\.self) where !banner.isHidden {
            banner.frame = NSRect(x: start + column.start, y: Double(body.minY) + Look.Space.m, width: column.width, height: banner.height(width: column.width))
            body = NSRect(x: start, y: Double(banner.frame.maxY), width: width, height: max(0, height - Double(banner.frame.maxY) - foot))
        }
        if !title.isHidden {
            let field = Double(title.intrinsicContentSize.height)
            title.frame = NSRect(x: start + column.start, y: top + Look.Space.l, width: column.width, height: field)
            body = NSRect(x: start, y: Double(title.frame.maxY), width: width, height: max(0, height - Double(title.frame.maxY) - foot))
        }
        if conversation.frame != body { conversation.frame = body }
        loader.place(in: body)
        for part in laid.drawers.map(\.part) {
            guard let drawer = drawerFrame(part) else { continue }
            drawerHeaders[part]?.frame = NSRect(x: Double(drawer.minX), y: Double(drawer.minY), width: Double(drawer.width), height: top)
            if let edge = laid.span(of: part)?.start {
                let tree = edge + (part == .files ? beside ?? 0 : 0)
                dividers[part]?.frame = PaneDivider.strip(at: x(tree), height: height)
                if part == .files { files?.place(fileDivider: beside.map { _ in x(edge) }, in: self, top: 0, height: height) }
            }
            if let said = drawerSaid[part]?.view, let inside = self.body(of: part) {
                switch said {
                case let said as EmptyState: ChannelsView.centre(said, in: inside)
                case is FilesSkeleton:
                    let rows = FilesPanel.rows(in: inside, rightToLeft: userInterfaceLayoutDirection == .rightToLeft).offsetBy(dx: inside.minX, dy: inside.minY)
                    if said.frame != rows { said.frame = rows }
                default: if said.frame != inside { said.frame = inside }
                }
            }
        }
        if let terminal = computer?.terminal, let inside = self.body(of: .terminal), terminal.frame != inside { terminal.frame = inside }
        if let files, let inside = keptShows ? bounds : self.body(of: .files), files.frame != inside { files.frame = inside }
        if beside == nil { files?.place(fileDivider: nil, in: self, top: 0, height: height) }
        if let state { ChannelsView.centre(state, in: NSRect(x: start, y: top, width: width, height: max(0, height - top - composerHeight))) }
        glideColumn()
    }

    /// How `part`'s views leave as they are hidden: by the drawer's way out (``Look/Pane/drawer``) while the person closes it in a
    /// window they see, lifted over the conversation, which has its room from the first frame; else at once.
    func leaving(_ part: ThreadPart) -> Leg? {
        guard closing == part, motion.sees(window) else { return nil }
        return Leg.of(.drawer, .pane, entering: false, toward: userInterfaceLayoutDirection == .rightToLeft ? -1 : 1, width: 0, reduced: motion.reduced)
    }

    /// Where the conversation's column stands now, kept for its glide as a drawer opens or closes beside it, where it shows in a
    /// window a person sees.
    private func standColumn(opening: Bool) {
        columnStood = conversationShows && !conversation.isHidden && motion.sees(window) ? (Double(conversation.frame.midX), opening) : nil
        // Laid out in this turn, or never: a layout later for another reason glides nothing.
        DispatchQueue.main.async { [weak self] in self?.columnStood = nil }
    }

    /// The conversation's column, laid out once at its new width, glides from where it stood with the drawer's timing (DESIGN-SYSTEM.md
    /// section 3.6): it and what stands on its column (the composer, the title, the banners, what it says in its place) drawn back
    /// where they were and moved to their place by a transform; at once where the person asked for less motion.
    private func glideColumn() {
        guard let stood = columnStood else { return }
        columnStood = nil
        let distance = stood.x - Double(conversation.frame.midX)
        guard distance != 0, conversationShows else { return }
        let leg = Leg.of(.drawer, .beside, entering: stood.opening, width: distance, reduced: motion.reduced)
        for view in [conversation, loader, queue, composer, title, taskNote, banner, state].compactMap(\.self) where !view.isHidden && !Motion.isLeaving(view) {
            view.wantsLayer = true
            if let layer = view.layer { Motion.play(leg, on: layer, carry: true, motion: motion) }
        }
    }

    /// Where `part`'s drawer stands in the pane while it shows, its header at its top: beside the conversation from top to foot; in
    /// the conversation's place under the header line and the banner of a write that failed; over all of the pane while Terminal
    /// fills the canvas.
    package func drawerFrame(_ part: ThreadPart) -> NSRect? {
        let laid = self.laid
        guard let span = laid.span(of: part) else { return nil }
        let height = Double(bounds.height), top = HeaderMeasure.height
        let under = laid.inPlace == nil ? 0 : taskNote.map { Double($0.frame.maxY) + Look.Space.m } ?? top
        return reading(NSRect(x: span.start, y: under, width: span.width, height: max(0, height - under)))
    }

    /// Where `part`'s terminal or files, or what its drawer says in their place, stand: its drawer under its header.
    func body(of part: ThreadPart) -> NSRect? {
        guard let drawer = drawerFrame(part) else { return nil }
        let top = HeaderMeasure.height
        return NSRect(x: Double(drawer.minX), y: Double(drawer.minY) + top, width: Double(drawer.width), height: max(0, Double(drawer.height) - top))
    }

    /// What the drive reads of the thread's Terminal: its pane; and the button the pane's place offers.
    package var terminalShown: TerminalPane? {
        computer?.terminal?.pane
    }

    /// What the drive reads of the thread's Terminal's session menu.
    package var sessionMenu: Picker? {
        computer?.terminal?.picker
    }

    package var stateAction: Kit.EmptyAction? {
        state?.action
    }

    /// `rect`, measured from the leading edge, where it stands in the reading direction.
    private func reading(_ rect: NSRect) -> NSRect {
        guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
        return NSRect(x: Double(bounds.width) - Double(rect.maxX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
    }

    /// The surface; the hairlines between the conversation and the drawers are their dividers'.
    override package func draw(_: NSRect) {
        NSColor(Tint(look.surface)).setFill()
        bounds.fill()
    }
}
