import AppKit
import SailAPI
import SailChat
import SailControls
import SailLook
import SailSession
import SailSurface
import SailTerminal
import SailRenderer
import SailTerminalView
import SailWorkbench
import Synchronization

/// What a thread's Terminal is made with: whoever is signed in now and the API as them, this Mac's host and the terminal's fonts,
/// what Sign In does, and how a workspace is opened in Sessions.
struct ThreadMachine {
    let signedIn: @MainActor @Sendable () -> (handle: String, client: SailClient)?
    let host: LocalHost
    let fonts: TerminalFonts
    var onSignIn: @MainActor () -> Void = {}
    var openInSessions: @MainActor (_ project: String, _ name: String) -> Void = { _, _ in }
    var reconnectWait: @Sendable (Duration) async throws -> Void = Door.wallClock
}

/// A thread's terminal tickets, asked by the thread alone as the person who opened it, never by a project or a workspace: the
/// first, the one the terminal opened on; after it, a reconnect's to the session it holds, or a new one's when it opens again, each
/// asked only once its computer runs (``ComputerWatch``), since a ticket starts a stopped computer and only a person's press may.
final class ThreadTickets: TicketSource {
    let thread: String
    let handle: String
    private let current: @MainActor @Sendable () -> (handle: String, client: SailClient)?
    private let first: Mutex<TerminalTicket?>
    private let watch: ComputerWatch

    init(
        thread: String, handle: String, first: TerminalTicket, watch: ComputerWatch,
        current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?
    ) {
        self.thread = thread
        self.handle = handle
        self.first = Mutex(first)
        self.watch = watch
        self.current = current
    }

    func ticket(for request: TicketRequest) async throws(SailError) -> TerminalTicket {
        if let first = first.withLock({ held in
            defer { held = nil }
            return held
        }) { return first }
        guard let signedIn = await current() else { throw .signIn(.signedOut) }
        guard signedIn.handle == handle else { throw .signIn(.another(owner: handle, signedIn: signedIn.handle)) }
        try await watch.runs(thread, client: signedIn.client)
        switch request {
        case let .attach(session): return try await signedIn.client.send(try .threadTerminalTicket(thread, session: session)).terminal
        case .open: return try await signedIn.client.send(try .threadTerminalTicket(thread, open: true)).terminal
        case .files: throw .unsendable("A thread's files open in Sessions.")
        }
    }
}

/// A thread's computer as the store last told it, which its terminal's reconnects wait on: a ticket starts a stopped computer, so
/// one is asked only once the computer runs, never by itself on a stopped one (an idle stop, a wake after one) nor into a start
/// under way, which the server refuses. What it asks is counted (WIRE.md section 4e, "a reconnect asks one more"): a reconnect
/// while the computer is held running and the store's stream has been live with no gap (``SessionStore/liveWithoutGap``), and
/// the Mac has not woken or reached its network again since the computer was last read, asks its ticket alone, the store's word
/// being the server's as it stands; after a gap or a wake that word may be stale (a stop told while the Mac slept, not heard yet),
/// so the thread is read first (`GET …/computer`, which starts nothing), and the reconnect asks two. A running told since a wait
/// began is newer than what the wait saw and is taken as it is. A wait ends only on a computer told running since later than what
/// was seen, so it never asks again for the same word: it waits on the stream, never on a clock.
@MainActor
final class ComputerWatch {
    private var held: ChannelThread.Computer?
    private var waiting: [Int: (after: Date?, resume: CheckedContinuation<Void, Never>)] = [:]
    private var made = 0
    /// Whether the store's stream is live now with no gap.
    private let current: @MainActor () -> Bool
    /// How many times the Mac woke or reached its network again, and how many of those a read of the computer begun after them
    /// has answered: a wake while a read is in flight is not answered by it.
    private var wakes = 0, readThrough = 0

    init(current: @escaping @MainActor () -> Bool) {
        self.current = current
    }

    /// Whether a reconnect waits for the computer to run.
    var waits: Bool {
        !waiting.isEmpty
    }

    /// The store tells the thread's computer as it holds it now; nil, it holds none. Answers whether it is newly running with no
    /// reconnect waiting for it: one that waited asks its ticket now, so a ring of the session as well would only have a failure of
    /// that ticket ask again at once, outside the session's waits.
    @discardableResult
    func tell(_ computer: ChannelThread.Computer?) -> Bool {
        let was = held
        held = computer
        var resumed = false
        for (id, wait) in waiting where Self.runs(computer, after: wait.after) {
            waiting[id] = nil
            wait.resume.resume()
            resumed = true
        }
        return !resumed && computer?.state == .known(.running) && (was?.state != .known(.running) || was?.since != computer?.since)
    }

    /// The Mac woke or reaches its network again: the next reconnect reads the computer before it trusts the store's word.
    func reached() {
        wakes += 1
    }

    /// Whether the store last told it running.
    var running: Bool {
        held?.state == .known(.running)
    }

    /// Returns once thread `id`'s computer runs, as the store's live word, `client`'s read or the store's telling says; thrown, the
    /// read's failure (the session tries again as its waits say) or that the wait was let go.
    func runs(_ id: String, client: SailClient) async throws(SailError) {
        var told = false
        while true {
            guard !Task.isCancelled else { throw .unsendable("The thread let go of its terminal.") }
            let known = held
            var after = known?.since
            if known?.state == .known(.running) {
                if told || wakes == readThrough && current() { return }
                let seen = wakes
                let read: ThreadComputer?
                do throws(SailError) {
                    read = try await client.send(.threadComputer(id))
                } catch let .refused(refusal) where refusal.code == .known(.conflict) {
                    read = nil
                }
                readThrough = max(readThrough, seen)
                if read?.state == .known(.running) { return }
                after = read?.since ?? known?.since
            }
            await wait(after: after)
            told = true
        }
    }

    /// Waits until the computer is told running since later than `after`; at once when it is so already.
    private func wait(after: Date?) async {
        guard !Self.runs(held, after: after) else { return }
        made += 1
        let id = made
        await withTaskCancellationHandler {
            await withCheckedContinuation { resume in
                if Task.isCancelled { resume.resume() } else { waiting[id] = (after, resume) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.letGo(id) }
        }
    }

    private func letGo(_ id: Int) {
        waiting.removeValue(forKey: id)?.resume.resume()
    }

    private static func runs(_ computer: ChannelThread.Computer?, after: Date?) -> Bool {
        guard let computer, computer.state == .known(.running) else { return false }
        guard let after else { return true }
        return computer.since.map { $0 > after } ?? false
    }
}

/// A thread's one terminal, in its computer, asked of the thread alone: the server says which session it attaches to (the
/// person's own newest shell there that no client holds, never an agent's) or opens, and where it runs. One request opens it,
/// saying it connects meanwhile; one that fails opens nothing and says why with Try Again. A session that ends offers what a runner
/// tab's does, and Close starts it again so. Ended, its pane is detached and its session lives on at the host, for the next one.
/// Its reconnects wait for its computer to run (``ComputerWatch``), and its computer told newly running has a waiting one try at
/// once. A person's press for it (Try Again, Open Again) keeps the keys for it; coming into sight it takes only keys no view holds
/// (``arrived()``), so a store change takes none from where the person left them.
@MainActor
final class ThreadTerminal: NSView {
    let thread: String
    private(set) var pane: TerminalPane?
    /// What it says in the pane's place: connecting, or why there is no terminal; and its title.
    private(set) var said: EmptyState?
    private(set) var saidTitle: String?
    var look: Look {
        didSet {
            pane?.look = look
            said?.look = look
        }
    }

    private let machine: ThreadMachine
    private let mono: LabelFont
    private let titleFont: TitleFont
    /// The ticket asked of the thread under way, or the last.
    private(set) var asking: Task<Void, Never>?
    private var ended = false
    /// The person asked for it while its computer did not run and it had no session view: it asks its ticket once the store tells
    /// the computer running.
    private var opensOnceRunning = false
    /// The thread's computer as the store told it, which its reconnects wait on.
    let watch: ComputerWatch

    /// `current` says whether the store's stream is live now with no gap (``ComputerWatch``).
    init(thread: String, machine: ThreadMachine, current: @escaping @MainActor () -> Bool, look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.thread = thread
        self.machine = machine
        watch = ComputerWatch(current: current)
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Asks the thread, as the person signed in now, for a ticket to its terminal, then opens or attaches as the answer says;
    /// once until it ends, and nothing once it ended or another person signed in meanwhile. Opened, it takes only keys no view holds
    /// (``arrived()``).
    func start() {
        guard !ended, asking == nil, pane == nil else { return }
        guard let reached = machine.signedIn() else { return say(ShellError.host("Sign in to open a terminal in a workspace.").description) }
        say(RunnerLine.connecting(to: "this thread’s computer"), body: "", again: false)
        asking = Task { [weak self, thread] in
            let answer: Result<ThreadTerminalTicket, SailError>
            do throws(SailError) {
                answer = .success(try await reached.client.send(try .threadTerminalTicket(thread)))
            } catch {
                answer = .failure(error)
            }
            guard let self, !ended else { return }
            asking = nil
            guard machine.signedIn()?.handle == reached.handle else {
                return say("Sail can’t open this thread’s terminal", body: "Someone else signed in while it was asked.", again: true)
            }
            switch answer {
            case let .success(ticket): open(ticket, as: reached.handle)
            case let .failure(error): say("Sail can’t open this thread’s terminal", body: ChatWords.refusal(error) ?? error.description, again: true)
            }
        }
    }

    private func open(_ answer: ThreadTerminalTicket, as handle: String) {
        let place = Place.workspace(project: answer.place.project, name: answer.place.workspace)
        let tickets = ThreadTickets(thread: thread, handle: handle, first: answer.terminal, watch: watch, current: machine.signedIn)
        do throws(ShellError) {
            let pane = try TerminalPane(
                Pane.alone(session: answer.session, in: place), start: answer.start == .open ? .open : .attach, host: machine.host,
                runner: tickets, person: handle, fonts: machine.fonts, points: FontLadder.standard, mono: mono, look: look,
                reconnectWait: machine.reconnectWait
            )
            pane.onSignIn = machine.onSignIn
            pane.onClose = { [weak self] (_: TerminalPane) in self?.again() }
            pane.onOpenAgain = { [weak self] (_: TerminalPane) in self?.again() }
            pane.frame = bounds
            unsay()
            addSubview(pane)
            self.pane = pane
            pane.begin()
            arrived()
        } catch {
            say(error.description)
        }
    }

    /// Why there is no terminal, in its place.
    private func say(_ why: String) {
        say("Sail can’t open this terminal", body: why, again: false)
    }

    /// `title` and `body` in the pane's place, with Try Again when `again`.
    private func say(_ title: String, body: String, again: Bool) {
        unsay()
        let action = again ? [SailButton(ChatWords.tryAgain, kind: .secondary, look: look, target: self, action: #selector(tryAgain))] : []
        let made = EmptyState(icon: .terminal, title: title, body: body, actions: action, look: look, titleFont: titleFont)
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        said = made
        saidTitle = title
        needsLayout = true
    }

    private func unsay() {
        said?.removeFromSuperview()
        said = nil
        saidTitle = nil
    }

    /// Try Again, a person's press for the terminal: the keys are kept for it as it is asked again, once its computer runs.
    @objc private func tryAgain() {
        focus()
        openOnceRunning()
    }

    /// The person asked for the terminal, which has no session view: asked now while the store tells its computer running, else once
    /// it does, saying it connects meanwhile, so no ticket is asked of a computer stopped or starting. One with its view reconnects as
    /// it waits (``ComputerWatch``).
    func openOnceRunning() {
        guard !ended, pane == nil, asking == nil else { return }
        guard !watch.running else { return start() }
        opensOnceRunning = true
        say(RunnerLine.connecting(to: "this thread’s computer"), body: "", again: false)
    }

    /// The store tells the thread's computer as it holds it now: a reconnect waiting for it to run asks once it does, at once, once;
    /// a session in its wait between tries is rung to try now; and a terminal the person asked for with no session view asks its
    /// ticket.
    func told(_ computer: ChannelThread.Computer?) {
        if watch.tell(computer) { pane?.reconnect() }
        guard opensOnceRunning, watch.running else { return }
        opensOnceRunning = false
        start()
    }

    /// The person asked for the terminal, while it is shown: it takes the keys now; with no view yet (its ticket still asked), the
    /// keys go to no view, kept for it until it comes (``arrived()``).
    func focus() {
        guard !isHiddenOrHasHiddenAncestor else { return }
        window?.makeFirstResponder(pane?.terminal)
    }

    /// It came into sight: its view made, as its ticket is answered, or shown again as its computer runs. It takes the keys while it
    /// is shown and they are held by no view or in it, kept for it since the person asked for it, never from a view the person gave
    /// them to meanwhile, the composer beside it among them; so a terminal a store change brings takes nothing held elsewhere.
    func arrived() {
        guard let pane, let window, !isHiddenOrHasHiddenAncestor else { return }
        let holder = KeyHolder.of(window.firstResponder) as? NSView
        guard holder == nil || holder?.isDescendant(of: self) == true else { return }
        window.makeFirstResponder(pane.terminal)
    }

    /// The Mac woke or reaches its network again: a session waiting to try again tries now, reading its computer first.
    func reached() {
        watch.reached()
        pane?.reconnect()
    }

    /// The person signed in again: its session, ended for want of their sign-in, attaches again
    /// when it is theirs.
    func signedInAgain() {
        guard let pane, machine.signedIn()?.handle == pane.person else { return }
        pane.signedInAgain()
    }

    /// Close or Open Again on its ended session, a person's press for it: the pane let go, the keys kept for it, and the terminal
    /// started again, as it was first.
    private func again() {
        pane?.detach()
        pane?.removeFromSuperview()
        pane = nil
        focus()
        start()
    }

    /// The thread let go of it: the ticket asked is not used, and the pane is detached, its session left running.
    func end() {
        ended = true
        asking?.cancel()
        pane?.detach()
    }

    override func layout() {
        super.layout()
        if let pane, pane.frame != bounds { pane.frame = bounds }
        if let said { ChannelsView.centre(said, in: bounds) }
    }
}
