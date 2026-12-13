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

/// What a thread's Terminal and Files are made with: whoever is signed in now and the API as them, this Mac's host and the
/// terminal's fonts, what Sign In does, and what the app gives every files stage (the workbench's, as it holds them at each ask).
struct ThreadMachine {
    let signedIn: @MainActor @Sendable () -> (handle: String, client: SailClient)?
    let host: LocalHost
    let fonts: TerminalFonts
    var onSignIn: @MainActor () -> Void = {}
    var files: @MainActor () -> FilesSupply = { .standard }
    var reconnectWait: @Sendable (Duration) async throws -> Void = Door.wallClock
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
        let tickets = ThreadTickets(thread: thread, handle: handle, first: answer.terminal, files: false, watch: watch, current: machine.signedIn)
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
