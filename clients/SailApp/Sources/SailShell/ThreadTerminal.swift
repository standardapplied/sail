import AppKit
import SailAPI
import SailChat
import SailControls
import SailDesign
import SailLook
import SailSession
import SailSurface
import SailTerminal
import SailRenderer
import SailFiles
import SailTerminalView

/// What a thread's Terminal and Files are made with: whoever is signed in now and the API as them, this Mac's host and the
/// terminal's fonts, what Sign In does, what the app gives every files stage (the workbench's, as it holds them at each ask), and the
/// app's one pane per Cloud session (``CloudPanes``) and one Files per thread (``CloudFiles``), which every thread's terminal and
/// Files it makes borrow from, and the app's one watch of each thread's sandbox (``ThreadWatches``), which every terminal of the
/// thread tells and every pane of its sessions waits on.
struct ThreadMachine {
    let signedIn: @MainActor @Sendable () -> (handle: String, client: SailClient)?
    let host: LocalHost
    let fonts: TerminalFonts
    var onSignIn: @MainActor () -> Void = {}
    var files: @MainActor () -> FilesSupply = { .standard }
    var reconnectWait: @Sendable (Duration) async throws -> Void = Door.wallClock
    var panes = CloudPanes()
    var keptFiles = CloudFiles()
    var watches = ThreadWatches()
    /// How a hidden pane waits out what it does once hidden a while (``WhileHidden``): a test's clock.
    var hiddenWait: WhileHidden.Wait = { try await Task.sleep(for: $0) }
    /// Who hears what the Cloud sessions' terminals ask of the person (``TerminalAlerts``), each by its row's name
    /// (``SailPanels/CloudTerminalsModel/Row/id``).
    var alerts: TerminalAlerts?
}

/// The app's one watch of each thread's sandbox (``ComputerWatch``), made the first time a terminal of the thread asks for it and
/// shared by every terminal of the thread, wherever it shows, and by every pane of its sessions (their ``ThreadTickets``): whichever
/// place the store's word of the sandbox reaches tells it, so a reconnect waiting on it wakes even after its pane was lent from the
/// place that began it to another. Signing out, or another sign-in or company, lets every one go.
@MainActor
final class ThreadWatches {
    private var watches: [String: ComputerWatch] = [:]

    nonisolated init() {}

    /// Thread `thread`'s watch; made now where there is none, `current` saying whether the store's stream is live now with no gap
    /// and holds the thread.
    func watch(_ thread: String, current: @escaping @MainActor () -> Bool) -> ComputerWatch {
        if let made = watches[thread] { return made }
        let made = ComputerWatch(current: current)
        watches[thread] = made
        return made
    }

    /// No one is signed in, or another sign-in or company took the store's place: every watch let go.
    func endAll() {
        watches = [:]
    }
}

/// What a thread's terminal stands in (a thread's pane, Terminals): it has the thread's Files, where the terminal's drops and
/// ⌘-clicked paths go.
@MainActor
protocol ThreadTerminalHolder: AnyObject {
    /// Files dropped or pasted on a terminal of thread `thread`: uploaded into its session through the thread's Files, shown here.
    func upload(_ request: DropRequest, to thread: String)
    /// A path ⌘-clicked on `pane`, a terminal of thread `thread` whose shell is in `cwd`: opened in the thread's Files, shown here.
    func open(_ path: TerminalPath, cwd: String?, in thread: String, from pane: TerminalPane)
}

/// The session a person last had open in a thread's Terminal on this Mac, by thread and person, which opening it attaches to again
/// while it lives.
struct SessionMemory {
    let defaults: UserDefaults

    static func key(thread: String, person: String) -> String {
        "sail.thread.terminal.\(person).\(thread)"
    }

    func remembered(thread: String, person: String) -> String? {
        defaults.string(forKey: Self.key(thread: thread, person: person))
    }

    func keep(_ session: String, thread: String, person: String) {
        defaults.set(session, forKey: Self.key(thread: thread, person: person))
    }

    func forget(thread: String, person: String) {
        defaults.removeObject(forKey: Self.key(thread: thread, person: person))
    }
}

/// A thread's terminal, in its sandbox, one session shown at a time, every request of it the thread's alone. Opened on a running
/// sandbox it lists the person's live sessions there (`GET …/terminal/sessions`), an agent's among them, and asks the thread's
/// ticket to the one they last had open in this thread on this Mac (``SessionMemory``, forgotten once a listing finds it ended) where
/// no other client holds it, else to the newest no other client holds; with every one held elsewhere it opens nothing and says so,
/// offering New terminal and the session menu; only with none live does it ask the thread's ticket naming none, which attaches the
/// person's own free shell or opens a new one. Opened on a sandbox stopped or starting, as the store or the listing says it, it asks
/// that ticket alone, which starts it, as before. It says it connects meanwhile; what fails opens nothing and says
/// why with Try again. Its sessions are listed again as its session menu opens (``openSessions(from:)``), as its pane's session
/// ends, and as the store tells its sandbox newly running; the menu lists them newest first, the one shown checked, one another
/// client holds noted, then New terminal, which asks the thread for a new shell. Choosing another detaches the one shown, its
/// session left running, and attaches the chosen; one that ended meanwhile is said so in the pane's place, Try again opening as the
/// drawer does. Every answer is taken only while the terminal lives, the person who asked is signed in, and nothing was asked after
/// it: a slower earlier answer never replaces a later choice, and an answer for a person signed out since opens nothing. A session
/// whose program ends by itself (``Ending``) closes: its pane goes and what holds the terminal is told (``onClosed``), nothing said
/// in its place; one that ends otherwise offers what a runner tab's does: Close opens as the drawer does, Open again a new shell.
/// Ended, its panes are given back and their sessions live on at the host.
///
/// It owns no pane: each session's pane is the app's one (``CloudPanes``), made by the first terminal that attaches it and borrowed
/// by any other that shows it, moved there with its session, screen and scrollback, never attached twice. The panes it borrowed
/// stay with it, hidden while another shows (``panes``): choosing one again shows it as it was, asking nothing, parked at the host
/// while hidden (``TerminalPane``); one another terminal borrowed meanwhile comes back as this one shows it again, asking nothing;
/// one let go meanwhile (the least recent, memory short) is attached again as a choice does, and the one shown, let go while out
/// of sight, as it comes back into sight. Ended, it gives its panes back, still attached. Its reconnects wait for its sandbox to run (``ComputerWatch``), and its sandbox told
/// newly running has a waiting one try at once. A person's press for it (Try again, Open again, a session chosen) keeps the keys
/// for it; coming into sight it takes only keys no view holds (``arrived()``), so a store change takes none from where the person
/// left them.
@MainActor
final class ThreadTerminal: NSView, PaneBorrower {
    /// What the person asked the terminal for: what opening it does, a session of theirs they chose, or a new shell.
    /// `listed`: that session alone, where the listing holds it, else nothing, said ended; never the thread's own choice, whose
    /// ticket starts a stopped sandbox, which only a person's press for the thread's terminal may.
    enum Want: Equatable {
        case opening, session(String), listed(String), new

        /// The session it names, if it names one.
        var session: String? {
            switch self {
            case let .session(name), let .listed(name): name
            case .opening, .new: nil
            }
        }
    }

    let thread: String
    /// The pane shown, nil while none is.
    private(set) var pane: TerminalPane?
    /// Every pane it borrowed, by its session: the one shown and the ones it keeps hidden.
    private(set) var panes: [String: TerminalPane] = [:]
    /// The session the pane shown held when it was let go out of sight: attached again as the terminal comes back into sight.
    private var resumes: String?
    /// The session it went back to as it came into sight: one that ended meanwhile, shown elsewhere when its program ended, closes
    /// here too, as it would have had it been shown here.
    private var resumed: String?
    /// Told when a pane went from it without being asked: let go by the app, or borrowed by another terminal.
    var onLetGo: @MainActor () -> Void = {}
    /// Told, with its session's name, when the session it showed ended by its program's own end (`exit` typed, an agent run
    /// directly that finished): its pane gone, nothing said in its place, for what holds it to close it (``Ending``).
    var onClosed: @MainActor (String) -> Void = { _ in }
    /// What each pane's shell last said its folder is (OSC 7), or its host read it to be (SAILPT10 `Cwd`), by session: the later
    /// of the two. A host from before `Cwd` tells none, so a shell that says none is not followed.
    private var reported: [String: String] = [:]
    /// Told when the folder of the session shown may have changed: its shell said one, or another session shows.
    var onFolder: @MainActor () -> Void = {}
    /// Told, with its session's name, the program a pane's host reports in front (two empty names: the shell).
    var onProgram: @MainActor (_ session: String, _ argv0: String, _ argv1: String) -> Void = { _, _, _ in }

    /// Where the shell of the session shown last said it is, as it said it; nil before it said.
    var shownFolder: String? {
        pane.flatMap { reported[$0.name] }
    }
    /// What it says in the pane's place: why there is no terminal; and its title, or what it waits on.
    private(set) var said: EmptyState?
    private(set) var saidTitle: String?
    /// What stands in the pane's place while it waits (``wait(attaching:)``): the terminal's loader, or Sail's mark.
    private(set) var waiting: NSView?
    var look: Look {
        didSet {
            panes.values.forEach { $0.look = look }
            said?.look = look
            (waiting as? TerminalWait)?.look = look
            (waiting as? MarkLoader)?.look = look
            picker.look = look
        }
    }

    var now: @MainActor () -> Date = { Date() }
    /// Told when its sessions, or the one it shows, change.
    var onSessions: @MainActor () -> Void = {}

    private let machine: ThreadMachine
    private let memory: SessionMemory
    /// What it stands in, which has the thread's Files: where its panes' drops and ⌘-clicked paths go.
    private weak var holder: (any ThreadTerminalHolder)?
    private let mono: LabelFont
    private let titleFont: TitleFont
    /// What it asks for a session under way, or the last; and how many it asked, the newest the only one whose answer it takes.
    private(set) var asking: Task<Void, Never>?
    private var asks = 0
    /// The person's live sessions in the sandbox, newest first, as last listed; the listing under way, or the last; and how many
    /// were asked.
    private(set) var sessions: [ThreadSession] = []
    private(set) var listing: Task<Void, Never>?
    private var listings = 0
    /// The session the pane shows, as it was last listed; nil while it is not.
    private(set) var current: ThreadSession?
    /// Who the last ask was asked as, whose sessions it lists.
    private var person: String?
    /// It says every session of the person's is held elsewhere, and offers them in its menu with no pane shown.
    private var choosing = false
    /// The pane opened as a new shell, listed again once it attaches so the menu holds it.
    private weak var unlisted: TerminalPane?
    private var ended = false
    /// What it asks once the store tells its sandbox running, the person having asked while it did not run and there was no session
    /// view; nil, nothing.
    private(set) var awaited: Want?
    /// Whether its sandbox was told starting since a new shell began waiting for it: told none before then, it is not told yet.
    private var rose = false
    /// The sandbox as the store last told it.
    private var toldComputer: ChannelThread.Computer?
    /// The thread's sandbox as the store told it, which its reconnects wait on: the thread's one watch (``ThreadWatches``).
    let watch: ComputerWatch
    /// Its session menu, under the drawer header's session button.
    let picker: Picker

    /// `current` says whether the store's stream is live now with no gap (``ComputerWatch``).
    init(
        thread: String, machine: ThreadMachine, memory: SessionMemory, holder: any ThreadTerminalHolder, current: @escaping @MainActor () -> Bool, look: Look,
        mono: LabelFont, titleFont: TitleFont
    ) {
        self.thread = thread
        self.machine = machine
        self.memory = memory
        self.holder = holder
        watch = machine.watches.watch(thread, current: current)
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        picker = Picker(look: look, mono: mono)
        super.init(frame: .zero)
        picker.side = .under
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Opens it as the person signed in now, once until it ends: their remembered session where the app still holds its pane, else
    /// the thread's session the app holds, shown at once and borrowed, nothing asked but the listing; else on a running sandbox, their remembered session there, else the
    /// newest, else the thread's choice; else the thread's choice, which starts a stopped sandbox. Opened, it takes only keys no view
    /// holds (``arrived()``).
    func start() {
        guard !ended, asking == nil, pane == nil else { return }
        if let handle = machine.signedIn()?.handle, let name = memory.remembered(thread: thread, person: handle) ?? keptSession, machine.panes.holds(key(name)) {
            person = handle
            guard let kept = held(name) else { return resumes == name ? () : go(.opening) }
            show(kept, takingKeys: false)
            return relist()
        }
        go(.opening)
    }

    /// Whether this terminal, out of sight, leaves session `name` to the place showing it now: it takes it back only as it comes
    /// into sight (``resume()``), never off a screen the person is looking at.
    private func defers(_ name: String) -> Bool {
        guard isHiddenOrHasHiddenAncestor, machine.panes.isShown(key(name)) else { return false }
        resumes = name
        return true
    }

    /// The session of this thread whose pane the app keeps, the most recently shown: what this terminal opens on where the person
    /// remembers none here, as it is already open (Terminals' Open thread gives its pane back for this one).
    private var keptSession: String? {
        machine.panes.sessions.first { $0.thread == thread }?.session
    }

    /// `want` asked as the person signed in now, in place of anything asked before it: the pane shown hidden, kept, and connecting
    /// said meanwhile.
    private func go(_ want: Want) {
        guard !ended else { return }
        (resumes, awaited) = (nil, nil)
        guard let reached = machine.signedIn() else { return say(ShellError.host("Sign in to open a terminal in a sandbox.").description) }
        hidePane()
        (person, choosing) = (reached.handle, false)
        asks += 1
        asking?.cancel()
        wait(attaching: watch.running)
        let ask = asks
        asking = Task { [weak self] in await self?.reach(want, as: reached, ask: ask) }
    }

    /// What opens `want`, asked as `reached`, each answer taken only while ``still(_:_:)`` holds; the newest ask's outcome opened or
    /// said.
    private func reach(_ want: Want, as reached: (handle: String, client: SailClient), ask: Int) async {
        let outcome: Result<Opening, SailError>
        do throws(SailError) {
            outcome = .success(try await opening(want, as: reached, ask: ask))
        } catch {
            outcome = .failure(error)
        }
        guard !ended, ask == asks else { return }
        asking = nil
        guard machine.signedIn()?.handle == reached.handle else {
            return say(Self.unopened, body: "Someone else signed in while it was asked.", again: true)
        }
        switch outcome {
        case let .success(.ticket(ticket, row)): open(ticket, row: row, new: want == .new, as: reached.handle)
        case let .success(.kept(name)):
            if let kept = held(name) { show(kept, takingKeys: false) } else if resumes != name { go(.listed(name)) }
        case .success(.heldElsewhere): sayHeldElsewhere()
        case .failure(Self.endedMeanwhile):
            if case let .listed(name) = want, name == resumed, machine.panes.exited.contains(key(name)) {
                resumed = nil
                return onClosed(name)
            }
            if case .listed = want { sayChosenEnded() } else { say(ThreadWords.sessionEnded, body: ThreadWords.sessionEndedBody, again: true) }
        case let .failure(error):
            let named = switch want {
            case .session, .listed: true
            case .opening, .new: false
            }
            say(named ? ThreadWords.sessionRefused : Self.unopened, body: ChatWords.refusal(error) ?? error.description, again: true)
        }
    }

    /// What an ask came to: the thread's ticket, and the session it names as it was listed, where it was; or nothing to open, every
    /// session of the person's being held elsewhere.
    private enum Opening {
        case ticket(ThreadTerminalTicket, ThreadSession?)
        case heldElsewhere
        /// The session's pane is this app's already, kept: borrowed, nothing asked.
        case kept(String)
    }

    /// Why an ask stops between its requests: the terminal ended, another was asked, or another person signed in.
    private static let overtaken = SailError.unsendable("Another ask, or another person, took this one’s place.")
    /// A listed session's ticket refused as no session there: it ended between its listing and its ticket.
    private static let endedMeanwhile = SailError.refused(Refusal(code: .known(.notFound), message: ThreadWords.sessionEnded))

    private func opening(_ want: Want, as reached: (handle: String, client: SailClient), ask: Int) async throws(SailError) -> Opening {
        let plain = { [thread] () async throws(SailError) -> Opening in .ticket(try await reached.client.send(try .threadTerminalTicket(thread)), nil) }
        switch want {
        case .new:
            return .ticket(try await reached.client.send(try .threadTerminalTicket(thread, open: true)), nil)
        case let .session(name), let .listed(name):
            let cached = want == .session(name) && sessions.contains { $0.name == name }
            let listed = cached ? sessions : try await list(as: reached, ask: ask).sessions
            guard let row = listed.first(where: { $0.name == name }) else {
                if case .listed = want { throw Self.endedMeanwhile }
                return try await opening(.opening, as: reached, ask: ask)
            }
            if machine.panes.pane(key(row.name)) != nil { return .kept(row.name) }
            return .ticket(try await attach(row, as: reached.client), row)
        case .opening:
            guard watch.running else { return try await plain() }
            let listed = try await list(as: reached, ask: ask)
            guard listed.computer.state == .known(.running) else { return try await plain() }
            guard !listed.sessions.isEmpty else { return try await plain() }
            let remembered = memory.remembered(thread: thread, person: reached.handle), free = listed.sessions.filter { $0.attached <= heldHere($0.name) }
            let kept = free.first { machine.panes.holds(key($0.name)) }
            guard let row = free.first(where: { $0.name == remembered }) ?? kept ?? free.first else { return .heldElsewhere }
            if machine.panes.pane(key(row.name)) != nil { return .kept(row.name) }
            return .ticket(try await attach(row, as: reached.client), row)
        }
    }

    /// The thread's ticket to listed session `row`; refused as no session there, it ended meanwhile.
    private func attach(_ row: ThreadSession, as client: SailClient) async throws(SailError) -> ThreadTerminalTicket {
        do throws(SailError) {
            return try await client.send(try .threadTerminalTicket(thread, session: row.name))
        } catch let .refused(refusal) where refusal.code == .known(.notFound) {
            throw Self.endedMeanwhile
        }
    }

    /// Whether an answer to ask `ask`, asked as `handle`, is still wanted: the terminal lives, nothing was asked after it, and the
    /// person who asked is signed in.
    private func still(_ ask: Int, _ handle: String) -> Bool {
        !ended && ask == asks && machine.signedIn()?.handle == handle
    }

    /// The person's live sessions in the sandbox, newest first, listed for ask `ask` and taken as the terminal's sessions.
    private func list(as reached: (handle: String, client: SailClient), ask: Int) async throws(SailError) -> ThreadSessions {
        listings += 1
        let listing = listings
        let listed = try await reached.client.send(.threadSessions(thread))
        guard still(ask, reached.handle) else { throw Self.overtaken }
        if listing == listings { take(listed, as: reached.handle) }
        return listed
    }

    /// `listed`, asked as `handle`, as the person's sessions now: the one shown as listed, the menu said again while it is open, and the
    /// session remembered forgotten where a running sandbox's listing finds it no longer live.
    private func take(_ listed: ThreadSessions, as handle: String) {
        if listed.computer.state == .known(.running), let remembered = memory.remembered(thread: thread, person: handle),
           !listed.sessions.contains(where: { $0.name == remembered }) {
            memory.forget(thread: thread, person: handle)
        }
        sessions = listed.sessions
        if let pane, let row = sessions.first(where: { $0.name == pane.name }) { current = row }
        onSessions()
        if picker.isOpen { picker.relist(items) }
    }

    private func open(_ answer: ThreadTerminalTicket, row: ThreadSession?, new: Bool, as handle: String) {
        if let kept = held(answer.session) { return show(kept, takingKeys: false) }
        let tickets = ThreadTickets(thread: thread, handle: handle, first: answer.terminal, files: false, watch: watch, current: machine.signedIn)
        do throws(ShellError) {
            let pane = try TerminalPane(
                Pane.alone(session: answer.session, in: .workspace(project: answer.place.project, name: answer.place.workspace)),
                start: answer.start == .open ? .open : .attach, host: machine.host, runner: tickets, person: handle, fonts: machine.fonts,
                points: FontLadder.standard, mono: mono, look: look, reconnectWait: machine.reconnectWait
            )
            pane.terminal.whileHidden.wait = machine.hiddenWait
            machine.alerts?.follow(pane, as: CloudSession.id(thread: thread, session: answer.session))
            machine.panes.keep(pane, as: key(answer.session), by: self)
            take(pane)
            let earlier = (waiting as? TerminalWait)?.cover.loader
            unsay()
            pane.isHidden = false
            self.pane = pane
            memory.keep(answer.session, thread: thread, person: handle)
            current = row ?? sessions.first { $0.name == answer.session }
            unlisted = new ? pane : nil
            onSessions()
            pane.begin()
            earlier.map(pane.carryCover)
            arrived()
        } catch {
            say(error.description)
        }
    }

    /// Session `name` of this thread, as the app's panes know it.
    private func key(_ name: String) -> CloudPanes.Key {
        CloudPanes.Key(thread: thread, session: name)
    }

    /// The pane of session `name` this terminal holds, else the app's kept one borrowed from wherever it is: nil where the app holds
    /// none.
    private func held(_ name: String) -> TerminalPane? {
        if let mine = panes[name] { return mine }
        guard !defers(name) else { return nil }
        guard let borrowed = machine.panes.borrow(key(name), by: self) else { return nil }
        take(borrowed)
        return borrowed
    }

    /// `pane`, made here or borrowed, placed in this terminal and answering to it, hidden until it is shown: its session's events,
    /// Close and Open Again here; its drops and ⌘-clicked paths to the thread's Files where this terminal stands; the edit commands
    /// in its menu (closing it means nothing here, its session living on).
    private func take(_ pane: TerminalPane) {
        pane.wire(PaneWiring(
            onEvent: { [weak self] pane, event in self?.heard(event, from: pane) }, onSignIn: machine.onSignIn,
            onClose: { [weak self] _ in self?.again(.opening) }, onOpenAgain: { [weak self] _ in self?.again(.new) },
            onDrop: { [weak self] request in
                guard let self else { return }
                holder?.upload(request, to: thread)
            },
            onRefused: nil,
            menu: { TerminalPane.menu(closing: nil) },
            openPath: { [weak self] found, pane in
                guard let self else { return }
                holder?.open(found, cwd: reported[pane.name].flatMap { ReportedFolder.path($0, hostNames: nil) }, in: thread, from: pane)
            }
        ))
        pane.look = look
        pane.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        pane.frame = bounds
        if pane !== self.pane { pane.isHidden = true }
        addSubview(pane)
        panes[pane.name] = pane
    }

    /// A pane's session said something: its folder, followed; its program's own end, which closes it (the one shown told to what
    /// holds this terminal, ``onClosed``); for the pane shown, its session's other end or its new shell attaching, the sessions
    /// listed again.
    private func heard(_ event: SessionEvent, from shown: TerminalPane) {
        if let folder = SessionFolder.told(by: event) {
            let path = { (said: String) in ReportedFolder.path(said, hostNames: nil) ?? said }
            guard reported[shown.name].map(path) != path(folder) else { return }
            reported[shown.name] = folder
            if shown === pane { onFolder() }
            return
        }
        if case let .program(argv0, argv1) = event {
            return onProgram(shown.name, argv0, argv1)
        }
        if case let .phase(.ended(end)) = event, Ending.closes(end, lived: ContinuousClock.now - shown.opened) {
            return closed(shown)
        }
        guard shown === pane else { return }
        switch event {
        case .phase(.attached) where shown === unlisted:
            unlisted = nil
            relist()
        case let .phase(.ended(end)) where end != .closed: relist()
        default: break
        }
    }

    /// The person's live sessions listed again, for the menu and the header, while it offers them (a pane shown, or every session
    /// held elsewhere), as the person who last asked where they are signed in now: the newest listing's answer alone is taken, and
    /// only while the terminal lives and they are signed in.
    func relist() {
        guard !ended, pane != nil || choosing, let reached = machine.signedIn(), reached.handle == person else { return }
        listings += 1
        let listed = listings
        listing = Task { [weak self, thread] in
            let live: ThreadSessions
            do throws(SailError) {
                live = try await reached.client.send(.threadSessions(thread))
            } catch {
                return
            }
            guard let self, !ended, listed == listings, machine.signedIn()?.handle == reached.handle else { return }
            listing = nil
            take(live, as: reached.handle)
        }
    }

    /// The session menu, under `button`, its sessions listed again as it opens; pressed again while it is open, it closes.
    func openSessions(from button: SailButton) {
        guard !picker.isOpen else { return picker.close() }
        relist()
        picker.open(items, from: button, withKeys: NSApp.currentEvent?.type == .keyDown) { [weak self] index in self?.chose(index) }
    }

    /// What the drawer's header says of its session, and the session's name: what the one shown runs, as listed, or, the thread's
    /// choice not listed yet, a shell, which is all the thread's ticket opens or attaches; with every session held elsewhere, that
    /// one may be chosen; else nothing.
    var shown: (said: String, name: String?)? {
        guard let pane else { return choosing ? (ThreadWords.chooseSession, nil) : nil }
        return (current.map(ThreadWords.session) ?? ThreadWords.shell, pane.name)
    }

    /// The menu's rows: each live session, newest first, the one shown checked, one another client holds noted; then New terminal,
    /// apart.
    var items: [Picker.Item] {
        Self.items(sessions, showing: pane?.name, now: now(), heldHere: heldHere)
    }

    /// How many of session `name`'s attachments are this app's own: its one pane of it, kept by the app wherever it is lent or
    /// parked, which choosing it borrows, never another client's. A host that counts a parked one as none lists it free anyway.
    private func heldHere(_ name: String) -> Int {
        machine.panes.holds(key(name)) ? 1 : 0
    }

    static func items(_ sessions: [ThreadSession], showing: String?, now: Date, heldHere: (String) -> Int = { _ in 0 }) -> [Picker.Item] {
        sessions.map { row in
            let elsewhere = row.attached > heldHere(row.name) && row.name != showing
            return Picker.Item(MenuRow.Content(ThreadWords.session(row, now: now), detail: elsewhere ? ThreadWords.openElsewhere : nil, current: row.name == showing))
        } + [newTerminal]
    }

    /// New terminal, the menu's last row, apart under a divider.
    static let newTerminal = Picker.Item(MenuRow.Content(ThreadWords.newTerminal, lead: .icon(.plus), current: false), divided: true)

    /// The menu's row at `index`, among the rows it holds now, chosen: another session attached in place of the one shown, or a new
    /// shell; the one shown, nothing. A person's press, which keeps the keys for the terminal.
    func chose(_ index: Int) {
        let shown = items
        guard shown.indices.contains(index) else { return }
        pressed(index < sessions.count ? .session(sessions[index].name) : .new)
    }

    /// Session `name` attached in place of the one shown, as its row in Terminals' side panel chose it, held elsewhere or not, the
    /// sessions listed first where they are not yet; one no longer listed is said ended, nothing else opened in its place; the one
    /// shown, nothing. Not `takingKeys` (its row reached by the arrow keys, or Back), the keys stay where they are, and it takes them
    /// on arriving only where no view holds them (``arrived()``).
    func attach(_ name: String, takingKeys: Bool = true) {
        pressed(.listed(name), takingKeys: takingKeys)
    }

    /// `want` asked by a person's press, which keeps the keys for the terminal unless not `takingKeys`; the session shown asked
    /// again, nothing.
    private func pressed(_ want: Want, takingKeys: Bool = true) {
        if case let .session(name) = want, name == pane?.name { return }
        if case let .listed(name) = want, name == pane?.name { return }
        if let name = want.session, let kept = held(name) { return show(kept, takingKeys: takingKeys) }
        hidePane()
        if takingKeys { focus() }
        go(want)
    }

    /// `kept`, a pane it holds attached, shown in place of the one shown, as it was: nothing asked, and nothing asked before taken.
    /// Its session ended meanwhile, it says so as it did.
    private func show(_ kept: TerminalPane, takingKeys: Bool) {
        asks += 1
        asking?.cancel()
        asking = nil
        (choosing, resumes, awaited) = (false, nil, nil)
        if pane !== kept { pane?.isHidden = true }
        unsay()
        kept.isHidden = false
        pane = kept
        current = sessions.first { $0.name == kept.name }
        memory.keep(kept.name, thread: thread, person: kept.person)
        machine.panes.shown(key(kept.name))
        onSessions()
        onFolder()
        if takingKeys { focus() } else { arrived() }
    }

    /// Every session of the person's held elsewhere: nothing opened, said in the pane's place with New terminal, the menu offering
    /// them.
    private func sayHeldElsewhere() {
        offerNew(ThreadWords.heldElsewhere, body: ThreadWords.heldElsewhereBody)
        choosing = true
        onSessions()
    }

    /// The session chosen by name ended: said so, with New terminal in this thread; no Try again, which would open another
    /// session than the one chosen.
    private func sayChosenEnded() {
        offerNew(ThreadWords.sessionEnded, body: ThreadWords.chosenSessionEndedBody)
    }

    /// `title` and `body` in the pane's place, with New terminal.
    private func offerNew(_ title: String, body: String) {
        place(EmptyState(title: title, body: body, action: Kit.EmptyAction(ThreadWords.newTerminal) { [weak self] in self?.newTerminal() }, look: look, titleFont: titleFont))
    }

    /// New terminal in the pane's place, a person's press, which keeps the keys for the terminal.
    @objc private func newTerminal() {
        openNew()
    }

    /// A new session opened in the thread's sandbox and shown in place of the one shown: New terminal in its place, or Terminals'
    /// New terminal in this thread. Not `takingKeys`, the keys stay where they are.
    func openNew(takingKeys: Bool = true) {
        pressed(.new, takingKeys: takingKeys)
    }

    /// A new shell opened once the thread's sandbox runs, which was just asked to start: no ticket is asked before then, as the
    /// server refuses one of a sandbox starting. One that does not come to run says so in the pane's place, in the server's words
    /// (``heed()``).
    func openNewOnceRunning() {
        guard !ended else { return }
        guard !watch.running else { return openNew() }
        hidePane()
        focus()
        asks += 1
        asking?.cancel()
        (asking, choosing, resumes) = (nil, false, nil)
        hold(for: .new)
        heed()
    }

    /// `want` held until the sandbox runs, said meanwhile.
    private func hold(for want: Want) {
        (awaited, rose) = (want, false)
        wait(attaching: false)
    }

    /// The sandbox a new shell waits for, as it was last told: starting, waited on; failed, stopped, or none any more, the server
    /// asked how it stands and why, as what the store tells never says why and may be from before its start.
    private func heed() {
        guard awaited == .new, asking == nil, let told = watch.told else { return }
        switch told.state {
        case .known(.starting):
            rose = true
            if said != nil { wait(attaching: false) }
        case .known(.failed), .known(.stopped): readSandbox()
        case .known(.none): if rose { readSandbox() }
        case .known(.running), .unknown: break
        }
    }

    /// The sandbox read, for a new shell that waits on one told down: up after all, waited on; else said in the pane's place.
    private func readSandbox() {
        askSandbox({ [thread] client async throws(SailError) in
            let read = try await client.send(.threadComputer(thread))
            return (ChannelThread.Computer(read), read.reason)
        }, refused: { [weak self] error in
            if case let .refused(refusal) = error, refusal.code == .known(.conflict) { self?.say(.none(start: nil)) } else { self?.unread(error) }
        })
    }

    /// Start sandbox or Try again in the pane's place, a person's press for the terminal: its sandbox started again, and a new shell
    /// opened once it runs. Refused, the server's words stand in the pane's place.
    private func startSandbox() {
        guard asking == nil else { return }
        focus()
        hold(for: .new)
        askSandbox({ [thread] client async throws(SailError) in (try await client.send(try .startComputer(thread)).computer, nil) }, refused: { [weak self] error in
            self?.say(.failed(reason: nil, start: .refused(ChatWords.refusal(error) ?? error.description)))
        })
    }

    /// `asked` of the sandbox for a new shell that waits on it; its answer, while still wanted (``still(_:_:)``), taken as
    /// told, unless the store told a newer word meanwhile.
    private func askSandbox(
        _ asked: @escaping @MainActor (SailClient) async throws(SailError) -> (computer: ChannelThread.Computer, why: String?), refused: @escaping @MainActor (SailError) -> Void
    ) {
        guard let reached = machine.signedIn() else { return }
        asks += 1
        let ask = asks
        asking = Task { [weak self] in
            let answer: Result<(computer: ChannelThread.Computer, why: String?), SailError>
            do throws(SailError) {
                answer = .success(try await asked(reached.client))
            } catch {
                answer = .failure(error)
            }
            guard let self, still(ask, reached.handle) else { return }
            asking = nil
            switch answer {
            case let .success((computer, why)):
                if Self.older(computer, than: watch.told) { return told(watch.told) }
                switch computer.state {
                case .known(.failed): say(.failed(reason: why, start: nil))
                case .known(.stopped): say(.stopped(start: nil))
                case .known(.none): say(.none(start: nil))
                case .known(.starting), .known(.running), .unknown: told(computer)
                }
            case let .failure(error): refused(error)
            }
        }
    }

    /// How the sandbox stands could not be read while a new shell waits for it: said, with Try again; told running after all, the
    /// shell opens still.
    func unread(_ error: SailError) {
        guard awaited == .new, asking == nil else { return }
        say(Self.unopened, body: ChatWords.refusal(error) ?? error.description) { [weak self] in self?.startSandbox() }
    }

    /// The sandbox a new shell waited for is down: how it stands, in the pane's place, with what starts it.
    private func say(_ sandbox: SandboxSaid) {
        awaited = nil
        place(sandbox.state(in: .terminal, look: look, titleFont: titleFont) { [weak self] in self?.startSandbox() })
    }

    /// Why there is no terminal, in its place.
    private func say(_ why: String) {
        say("Sail can’t open this terminal", body: why, again: false)
    }

    private static let unopened = "Sail can’t open this thread’s terminal"

    /// `title` and `body` in the pane's place, with Try Again when `again`.
    private func say(_ title: String, body: String, again: Bool) {
        let press: @MainActor @Sendable () -> Void = { [weak self] in self?.tryAgain() }
        say(title, body: body, again: again ? press : nil)
    }

    /// `title` and `body` in the pane's place, with Try Again where `again` says what it does.
    private func say(_ title: String, body: String, again: (@MainActor @Sendable () -> Void)?) {
        place(EmptyState(title: title, body: body, action: again.map { Kit.EmptyAction(Said.tryAgain, press: $0) }, look: look, titleFont: titleFont))
    }

    /// `made` in the pane's place.
    private func place(_ made: EmptyState) {
        unsay()
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        (said, saidTitle) = (made, made.title)
        needsLayout = true
    }

    /// It waits, in the pane's place, by the standard (DESIGN-SYSTEM.md sections 3.3, 3.6 and 3.7): `attaching`, its ticket asked
    /// of a sandbox that runs, the terminal's own loader (``TerminalWait``), which the pane that comes goes on from; else its
    /// sandbox starting, Sail's mark with one line saying so (``MarkLoader``), which the terminal's loader takes over from once
    /// it attaches. Never words alone, and nothing at all for ``Look/Timing/skeletonDelay``.
    private func wait(attaching: Bool) {
        unsay()
        let made: NSView = attaching
            ? TerminalWait(to: Self.sandbox, fonts: machine.fonts, look: look)
            : MarkLoader(starting: ThreadWords.startingSandbox, waitsOn: ThreadWords.startingSandboxBody, look: look)
        made.frame = bounds
        addSubview(made)
        waiting = made
        saidTitle = attaching ? RunnerLine.connecting(to: Self.sandbox) : ThreadWords.startingSandbox
        needsLayout = true
    }

    /// What its terminal connects to, before the server says which sandbox that is.
    private static let sandbox = "this thread’s sandbox"

    private func unsay() {
        said?.removeFromSuperview()
        said = nil
        saidTitle = nil
        waiting?.removeFromSuperview()
        waiting = nil
    }

    /// The pane shown hidden and kept, its session left attached.
    private func hidePane() {
        guard let pane else { return }
        pane.isHidden = true
        self.pane = nil
        current = nil
        onSessions()
    }

    /// `pane`, its session over, detached and let go from the app's panes.
    private func drop(_ pane: TerminalPane) {
        guard panes[pane.name] === pane else { return }
        panes[pane.name] = nil
        reported[pane.name] = nil
        machine.panes.end(key(pane.name))
        guard pane === self.pane else { return }
        self.pane = nil
        current = nil
        onSessions()
    }

    /// `pane`'s program ended by itself: the pane let go for good, as its session is over; the one shown told to what holds this
    /// terminal, which closes it, nothing said in its place.
    private func closed(_ pane: TerminalPane) {
        let shown = pane === self.pane, name = pane.name
        if resumes == name { resumes = nil }
        if let person, memory.remembered(thread: thread, person: person) == name { memory.forget(thread: thread, person: person) }
        guard panes[name] === pane else { return }
        (panes[name], reported[name]) = (nil, nil)
        machine.panes.exit(key(name))
        guard shown else { return }
        (self.pane, current) = (nil, nil)
        onSessions()
        onClosed(name)
    }

    /// Its pane of `session` let go by the app, unasked (the least recent, memory short): detached already, its session living on
    /// at the host. The one shown, let go out of sight, is attached again as the terminal comes back into sight.
    func paneLetGo(_ session: String) {
        guard let kept = panes.removeValue(forKey: session) else { return }
        reported[session] = nil
        if kept === pane { lose(session) }
        onLetGo()
    }

    /// Its pane of `session` ended by the app, its thread or sandbox gone: let go for good, nothing shown again.
    func paneEnded(_ session: String) {
        if resumes == session { resumes = nil }
        guard let ended = panes.removeValue(forKey: session) else { return }
        reported[session] = nil
        if ended === pane {
            (pane, current) = (nil, nil)
            onSessions()
        }
        onLetGo()
    }

    /// `pane` borrowed by another terminal of this app, with its session and screen: no longer this one's. The one shown is borrowed
    /// back as this terminal comes back into sight.
    func paneTaken(_ pane: TerminalPane) {
        guard panes[pane.name] === pane else { return }
        panes[pane.name] = nil
        if pane === self.pane { lose(pane.name) }
        onLetGo()
    }

    /// The pane shown, of `session`, gone from this terminal: nothing shown, and that session shown again as it comes back into
    /// sight.
    private func lose(_ session: String) {
        (pane, current, resumes) = (nil, nil, session)
        onSessions()
    }

    /// Whether its pane of `session` is out of sight now; true for one it does not hold.
    func hides(_ session: String) -> Bool {
        panes[session]?.isHiddenOrHasHiddenAncestor ?? true
    }

    /// Back in sight with the session it showed let go or borrowed meanwhile: that session shown again, as its choice does,
    /// borrowed back where the app still holds its pane. Its holder says so as its place shows again, as an ancestor's unhiding
    /// is not told to every view.
    func resume() {
        guard !ended, pane == nil, asking == nil, let name = resumes, !isHiddenOrHasHiddenAncestor else { return }
        resumes = nil
        resumed = name
        pressed(.listed(name), takingKeys: false)
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        resume()
    }

    /// Try Again, a person's press for the terminal: the keys are kept for it as it is opened as the drawer opens, once its sandbox
    /// runs; never a new shell again, which a failure after the host made one would leave twice.
    @objc private func tryAgain() {
        focus()
        openOnceRunning()
    }

    /// The person asked for the terminal, which has no session view: asked now while the store tells its sandbox running, else once
    /// it does, saying it connects meanwhile, so no ticket is asked of a sandbox stopped or starting. One with its view reconnects as
    /// it waits (``ComputerWatch``).
    func openOnceRunning() {
        guard !ended, pane == nil, asking == nil else { return }
        guard !watch.running else { return go(.opening) }
        hold(for: .opening)
    }

    /// The store tells the thread's sandbox as it holds it now: a reconnect waiting for it to run asks once it does, at once, once,
    /// whichever terminal of the thread began it; a session of the thread in its wait between tries is rung to try now, wherever it
    /// is, hidden or parked too; a sandbox newly running has the sessions listed again; and a terminal the person asked for with no
    /// session view asks for one, or, where a new shell waits, says what became of the sandbox (``heed()``). A store that holds no
    /// such thread tells the thread's watch nothing: another place may hold it.
    func told(_ computer: ChannelThread.Computer?) {
        let newly = computer?.state == .known(.running) && (toldComputer?.state != .known(.running) || toldComputer?.since != computer?.since)
        toldComputer = computer
        if let computer, !Self.older(computer, than: watch.told), watch.tell(computer) { machine.panes.reconnect(thread: thread) }
        if newly { relist() }
        guard !ended, asking == nil, pane == nil, let awaited else { return }
        if watch.running { go(awaited) } else { heed() }
    }

    /// Whether `computer` is older word than `held`, as a read answered late after the store told a newer one: the thread's one
    /// watch keeps the newer.
    static func older(_ computer: ChannelThread.Computer, than held: ChannelThread.Computer?) -> Bool {
        guard let said = computer.since, let known = held?.since else { return false }
        return said < known
    }

    /// The person asked for the terminal, while it is shown: it takes the keys now; with no view yet (its ticket still asked), the
    /// keys go to no view, kept for it until it comes (``arrived()``).
    func focus() {
        guard !isHiddenOrHasHiddenAncestor else { return }
        window?.makeFirstResponder(pane?.terminal)
    }

    /// It came into sight: its view made, as its ticket is answered, or shown again as its sandbox runs. It takes the keys while it
    /// is shown and they are held by no view or in it, kept for it since the person asked for it, never from a view the person gave
    /// them to meanwhile, the composer beside it among them; so a terminal a store change brings takes nothing held elsewhere.
    func arrived() {
        resume()
        guard let pane, let window, !isHiddenOrHasHiddenAncestor else { return }
        let holder = KeyHolder.of(window.firstResponder) as? NSView
        guard holder == nil || holder?.isDescendant(of: self) == true else { return }
        window.makeFirstResponder(pane.terminal)
    }

    /// The Mac woke or reaches its network again: every session it holds waiting to try again tries now, reading its sandbox first.
    func reached() {
        watch.reached()
        machine.panes.reconnect(thread: thread)
    }

    /// The person signed in again: each session it holds, ended for want of their sign-in, attaches again when it is theirs.
    func signedInAgain() {
        let handle = machine.signedIn()?.handle
        for kept in panes.values where kept.person == handle {
            kept.signedInAgain()
        }
    }

    /// Close or Open Again on its ended session, a person's press for it: the pane let go, the keys kept for it, and `want` asked.
    private func again(_ want: Want) {
        if let pane { drop(pane) }
        focus()
        go(want)
    }

    /// Freed without ``end()``: every pane it still borrowed reclaimed by the app, parked, never left lent to no one.
    isolated deinit {
        guard !ended else { return }
        for name in panes.keys { machine.panes.reclaim(key(name)) }
    }

    /// The thread let go of it: nothing asked is used, its menu closes, and every pane it borrowed is given back to the app, parked,
    /// still attached.
    func end() {
        ended = true
        asking?.cancel()
        listing?.cancel()
        picker.close()
        for name in panes.keys { machine.panes.giveBack(key(name), by: self) }
        (panes, pane, resumes) = ([:], nil, nil)
    }

    override func layout() {
        super.layout()
        for kept in panes.values where kept.frame != bounds {
            kept.frame = bounds
        }
        if let waiting, waiting.frame != bounds { waiting.frame = bounds }
        if let said { ChannelsView.centre(said, in: bounds) }
    }
}

extension ChannelThread.Computer {
    /// The sandbox as its owner reads it alone.
    init(_ read: ThreadComputer) {
        self.init(kind: read.kind, state: read.state, templateVersion: read.templateVersion, templateCurrent: read.templateCurrent, since: read.since)
    }
}
