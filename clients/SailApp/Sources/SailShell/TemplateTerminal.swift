import AppKit
import SailAPI
import SailControls
import SailLook
import SailRenderer
import SailSurface
import SailTerminal
import SailTerminalView

/// Which template a ``TemplateTerminal`` is the terminal of: a channel's, asked of the channel (``ChannelTemplateDoor``), or a named
/// one, asked by its slug (``NamedTemplateDoor``): the ticket it opens on, the tickets its reconnects ask, and who hears a press.
@MainActor
protocol TemplateDoor: AnyObject {
    func ticket() throws(SailError) -> Endpoint<ThreadTerminalTicket>
    func tickets(
        handle: String, first: TerminalTicket, current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?
    ) -> any TicketSource
    /// A person pressed for the terminal.
    func pressed()
    /// The Mac woke or reaches its network again.
    func reached()
}

/// A channel's template: its reconnects wait on the channel's Environment as its owner tells it (``TemplateWatch``).
@MainActor
final class ChannelTemplateDoor: TemplateDoor {
    let channel: String
    let watch: TemplateWatch

    init(channel: String, current: @escaping @MainActor () -> Bool) {
        self.channel = channel
        watch = TemplateWatch(current: current)
    }

    func ticket() throws(SailError) -> Endpoint<ThreadTerminalTicket> {
        try .templateTerminalTicket(channel: channel)
    }

    func tickets(
        handle: String, first: TerminalTicket, current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?
    ) -> any TicketSource {
        TemplateTickets(channel: channel, handle: handle, first: first, watch: watch, current: current)
    }

    func pressed() {
        watch.press()
    }

    func reached() {
        watch.reached()
    }
}

/// A named template: each reconnect reads the template first (``NamedTemplateTickets``), and a ticket starts one that stopped only
/// where the person pressed since the last.
@MainActor
final class NamedTemplateDoor: TemplateDoor {
    let slug: String
    private let me: String
    private var press = false

    init(slug: String, me: String) {
        self.slug = slug
        self.me = me
    }

    func ticket() throws(SailError) -> Endpoint<ThreadTerminalTicket> {
        try .namedTemplateTerminalTicket(slug)
    }

    func tickets(
        handle: String, first: TerminalTicket, current: @escaping @MainActor @Sendable () -> (handle: String, client: SailClient)?
    ) -> any TicketSource {
        NamedTemplateTickets(slug: slug, handle: handle, me: me, first: first, pressed: { [weak self] in self?.spend() ?? false }, current: current)
    }

    private func spend() -> Bool {
        defer { press = false }
        return press
    }

    func pressed() {
        press = true
    }

    func reached() {}
}

/// The terminal into a template, its editor's alone, asked of its channel or by its slug (``TemplateDoor``): the server says which
/// session it attaches to or opens, and where. It asks a ticket only when its owner tells it to (``start()``), which its owner does for a person's press
/// alone on a template that stopped; one request opens it, the terminal's loader standing meanwhile, and one that fails opens nothing and says
/// why in the server's words with Try Again. A channel's reconnects wait on its ``TemplateWatch``, which its owner tells the
/// channel's Environment (``tell(_:me:)``): a ticket is asked only once that word is current and says the edit is this person's and
/// running, or stopped and pressed for (``pressed()``). A session that ends offers what a runner tab's does, and Close and Open Again start
/// it again, each a person's press (``onPress``). It takes the keys where a person
/// asked for it (``focus()``); coming into sight it takes only keys no view holds (``arrived()``).
@MainActor
package final class TemplateTerminal: NSView {
    private let door: any TemplateDoor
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
    /// What a channel's reconnects wait on: its Environment as its owner tells it. None for a named template.
    var watch: TemplateWatch? {
        (door as? ChannelTemplateDoor)?.watch
    }

    private let mono: LabelFont
    private let titleFont: TitleFont
    /// The ticket asked of the channel under way, or the last.
    package private(set) var asking: Task<Void, Never>?
    private var ended = false

    convenience init(
        channel: String, machine: ThreadMachine, current: @escaping @MainActor () -> Bool, look: Look, mono: LabelFont, titleFont: TitleFont
    ) {
        self.init(door: ChannelTemplateDoor(channel: channel, current: current), machine: machine, look: look, mono: mono, titleFont: titleFont)
    }

    init(door: any TemplateDoor, machine: ThreadMachine, look: Look, mono: LabelFont, titleFont: TitleFont) {
        self.door = door
        self.machine = machine
        self.look = look
        self.mono = mono
        self.titleFont = titleFont
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Asks for the person signed in now, for a ticket to its template's terminal, then opens or attaches as the answer
    /// says; nothing while one is asked or its pane stands, once it ended, or where another person signed in meanwhile.
    func start() {
        guard !ended, asking == nil, pane == nil else { return }
        guard let reached = machine.signedIn() else { return say(TemplateWords.cantOpen, body: ShellError.host("Sign in to open this terminal.").description, again: false) }
        wait()
        asking = Task { [weak self, door] in
            let answer: Result<ThreadTerminalTicket, SailError>
            do throws(SailError) {
                answer = .success(try await reached.client.send(try door.ticket()))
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
        let tickets = door.tickets(handle: handle, first: answer.terminal, current: machine.signedIn)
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
        watch?.tell(environment, me: me)
    }

    /// A person pressed for the terminal on the edit as it is told now: where it stopped, its reconnects may ask a ticket, which
    /// starts it, while it is told that same stopped edit.
    func pressed() {
        door.pressed()
    }

    /// The Mac woke or reaches its network again: the next reconnect reads the Environment first, and a session waiting to try
    /// again tries now.
    func reached() {
        door.reached()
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
