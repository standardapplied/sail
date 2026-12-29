import AppKit
import SailAPI
import SailControls
import SailLook
import SailRenderer
import SailSurface
import SailTerminal
import SailTerminalView

/// The terminal into a channel's template, its editor's alone, asked of the channel: the server says which session it attaches to
/// or opens, and where. It asks a ticket only when its owner tells it to (``start()``), which its owner does for a person's press
/// alone on a template that stopped; one request opens it, the terminal's loader standing meanwhile, and one that fails opens nothing and says
/// why in the server's words with Try Again. Its reconnects wait on its ``TemplateWatch``, which its owner tells the channel's
/// Environment (``tell(_:me:)``): a ticket is asked only once that word is current and says the edit is this person's and running,
/// or stopped and pressed for (``pressed()``). A session that ends offers what a runner tab's does, and Close and Open Again start
/// it again, each a person's press (``onPress``). It takes the keys where a person
/// asked for it (``focus()``); coming into sight it takes only keys no view holds (``arrived()``).
@MainActor
package final class TemplateTerminal: NSView {
    let channel: String
    package private(set) var pane: TerminalPane?
    /// What it says in the pane's place: why there is no terminal; and its title, or what it connects to.
    package private(set) var said: EmptyState?
    package private(set) var saidTitle: String?
    /// The terminal's loader in the pane's place, while its ticket is asked (``TerminalWait``).
    private(set) var waiting: TerminalWait?
    var look: Look {
        didSet {
            pane?.look = look
            said?.look = look
            waiting?.look = look
        }
    }

    /// A person pressed for the terminal here (Try Again, Close or Open Again), before it is asked.
    var onPress: @MainActor () -> Void = {}

    private let machine: ThreadMachine
    /// What its reconnects wait on: the channel's Environment as its owner tells it.
    let watch: TemplateWatch
    private let mono: LabelFont
    private let titleFont: TitleFont
    /// The ticket asked of the channel under way, or the last.
    package private(set) var asking: Task<Void, Never>?
    private var ended = false

    init(
        channel: String, machine: ThreadMachine, current: @escaping @MainActor () -> Bool, look: Look, mono: LabelFont, titleFont: TitleFont
    ) {
        self.channel = channel
        self.machine = machine
        watch = TemplateWatch(current: current)
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Asks the channel, as the person signed in now, for a ticket to its template's terminal, then opens or attaches as the answer
    /// says; nothing while one is asked or its pane stands, once it ended, or where another person signed in meanwhile.
    func start() {
        guard !ended, asking == nil, pane == nil else { return }
        guard let reached = machine.signedIn() else { return say(TemplateWords.cantOpen, body: ShellError.host("Sign in to open this terminal.").description, again: false) }
        wait()
        asking = Task { [weak self, channel] in
            let answer: Result<ThreadTerminalTicket, SailError>
            do throws(SailError) {
                answer = .success(try await reached.client.send(try .templateTerminalTicket(channel: channel)))
            } catch {
                answer = .failure(error)
            }
            guard let self, !ended else { return }
            asking = nil
            guard machine.signedIn()?.handle == reached.handle else { return say(TemplateWords.cantOpen, body: TemplateWords.anotherSignedIn, again: true) }
            switch answer {
            case let .success(ticket): open(ticket, as: reached.handle)
            case let .failure(error): say(TemplateWords.cantOpen, body: TemplateWords.refusal(error).joined(separator: " "), again: true)
            }
        }
    }

    private func open(_ answer: ThreadTerminalTicket, as handle: String) {
        let place = Place.workspace(project: answer.place.project, name: answer.place.workspace)
        let tickets = TemplateTickets(channel: channel, handle: handle, first: answer.terminal, watch: watch, current: machine.signedIn)
        do throws(ShellError) {
            let pane = try TerminalPane(
                Pane.alone(session: answer.session, in: place), start: answer.start == .open ? .open : .attach, host: machine.host,
                runner: tickets, person: handle, fonts: machine.fonts, points: FontLadder.standard, mono: mono, look: look,
                reconnectWait: machine.reconnectWait
            )
            pane.wire(PaneWiring(
                onEvent: { _, _ in }, onSignIn: machine.onSignIn, onClose: { [weak self] _ in self?.again() }, onOpenAgain: { [weak self] _ in self?.again() },
                onDrop: { [weak pane] _ in _ = pane?.tell(TemplateWords.noDrops) }, onRefused: nil, menu: { TerminalPane.menu(closing: nil) }, openPath: nil
            ))
            pane.frame = bounds
            let earlier = waiting?.cover.loader
            unsay()
            addSubview(pane)
            self.pane = pane
            pane.begin()
            earlier.map(pane.carryCover)
            arrived()
        } catch {
            say(TemplateWords.cantOpen, body: error.description, again: false)
        }
    }

    /// `title` and `body` in the pane's place, with Try Again when `again`.
    private func say(_ title: String, body: String, again: Bool) {
        unsay()
        let action = again ? Kit.EmptyAction(Said.tryAgain) { [weak self] in self?.tryAgain() } : nil
        let made = EmptyState(title: title, body: body, action: action, look: look, titleFont: titleFont)
        made.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        addSubview(made)
        said = made
        saidTitle = title
        needsLayout = true
    }

    /// Its ticket is asked: the terminal's own loader in the pane's place (DESIGN-SYSTEM.md section 3.6, "Every wait": Template
    /// terminal), nothing for ``Look/Timing/skeletonDelay``, then `connecting to the template` typed; the pane that comes goes on
    /// from it.
    private func wait() {
        unsay()
        let made = TerminalWait(to: TemplateWords.theTemplate, fonts: machine.fonts, look: look)
        made.frame = bounds
        addSubview(made)
        waiting = made
        saidTitle = TemplateWords.connecting
        needsLayout = true
    }

    private func unsay() {
        said?.removeFromSuperview()
        said = nil
        saidTitle = nil
        waiting?.removeFromSuperview()
        waiting = nil
    }

    /// Try Again, a person's press for the terminal: the keys are kept for it as it is asked again.
    @objc private func tryAgain() {
        onPress()
        pressed()
        focus()
        start()
    }

    /// Close or Open Again on its ended session, a person's press for it: the pane let go, the keys kept for it, and the terminal
    /// asked again, as it was first.
    private func again() {
        onPress()
        pressed()
        pane?.detach()
        pane?.removeFromSuperview()
        pane = nil
        focus()
        start()
    }

    /// The person asked for the terminal, while it is shown: it takes the keys now; with no view yet (its ticket still asked), the
    /// keys go to no view, kept for it until it comes (``arrived()``).
    func focus() {
        guard !isHiddenOrHasHiddenAncestor else { return }
        window?.makeFirstResponder(pane?.terminal)
    }

    /// Its view came, as its ticket is answered: it takes the keys while it is shown and they are held by no view or in it, kept
    /// for it since the person asked for it, never from a view the person gave them to meanwhile.
    func arrived() {
        guard let pane, let window, !isHiddenOrHasHiddenAncestor else { return }
        let holder = KeyHolder.of(window.firstResponder) as? NSView
        guard holder == nil || holder?.isDescendant(of: self) == true else { return }
        window.makeFirstResponder(pane.terminal)
    }

    /// The channel's Environment as the store holds it now, and who is signed in (`me`, their id): told on every change of the
    /// store, so a reconnect waiting for the server's word goes on once it is current.
    func tell(_ environment: ChannelEnvironment?, me: String?) {
        watch.tell(environment, me: me)
    }

    /// A person pressed for the terminal on the edit as it is told now: where it stopped, its reconnects may ask a ticket, which
    /// starts it, while it is told that same stopped edit.
    func pressed() {
        watch.press()
    }

    /// The Mac woke or reaches its network again: the next reconnect reads the Environment first, and a session waiting to try
    /// again tries now.
    func reached() {
        watch.reached()
        pane?.reconnect()
    }

    /// The person signed in again: its session, ended for want of their sign-in, attaches again when it is theirs.
    func signedInAgain() {
        guard let pane, machine.signedIn()?.handle == pane.person else { return }
        pane.signedInAgain()
    }

    /// Its owner let go of it: the ticket asked is not used, and the pane is detached, its session left to the host.
    func end() {
        ended = true
        asking?.cancel()
        pane?.detach()
    }

    override package func layout() {
        super.layout()
        if let pane, pane.frame != bounds { pane.frame = bounds }
        if let waiting, waiting.frame != bounds { waiting.frame = bounds }
        if let said { ChannelsView.centre(said, in: bounds) }
    }
}
