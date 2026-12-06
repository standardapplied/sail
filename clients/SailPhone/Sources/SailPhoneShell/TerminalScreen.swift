import SailAPI
import SailDesign
import SailRenderer
import SailSurface
import SailTerminal
import SailTerminalWire
import SailTouch
import SailVT
import SailWorkbench
import UIKit

/// A terminal session of a workspace, on the phone: its cells from edge to edge inside the safe
/// area and above the keyboard, drawn as the Mac draws them, the history under a finger. The tab
/// bar is away while it is in front, so every row is cells.
///
/// It says one line. A line that passes (connecting, reconnecting) lies over the cells' first
/// rows, on a ground that covers whole rows, so the program is told no size for a line that is
/// about to go. A line that stays (how the session ended, that it is gone, that the keyboard is
/// elsewhere) has room of its own above the cells and covers none of them.
///
/// Opening it asks for the session's keyboard as a restored tab does and never takes it from
/// the person's other client. A tap is the person asking to type: it takes the keyboard from
/// their own other client, as an attach they asked for does, and raises the phone's. While the
/// keyboard is with someone else, or free and not this person's to take by typing, the line says
/// so with Take Keyboard, as the Mac's pane does, and a tap raises nothing. A phone that watches
/// is shown what the Mac's watching pane is: the screen at the holder's grid whenever the host
/// says its size, from its top left, in the cells that fit.
///
/// A session the person just started is opened, not attached: the line says what starts until
/// it is there, and the keyboard is the opener's.
@MainActor
public final class TerminalScreen: UIViewController {
    /// How the screen comes to its session: one that runs, or a new one, a shell or `agent`.
    public enum Start: Equatable, Sendable {
        case attach
        case open(AgentStart?)
    }

    public let session: String
    public let place: Place
    public let terminal: TerminalView
    public let banner: TouchBanner
    public let heading: BarTitle
    /// Who holds the session's keyboard, as the host last said.
    public private(set) var keyboard: Keyboard
    /// The sheet asking whether to paste text that would run, while it is up.
    public private(set) weak var asks: AskSheet?
    /// The session as this screen reaches it, once the screen has a size to open it at.
    public private(set) var link: TerminalSession?
    /// The listing asked after a refused attach, while it is out: what a drive awaits.
    public private(set) var asking: Task<Void, Never>?
    /// The title was tapped: the workspace's sessions.
    public var onSwitch: @MainActor () -> Void = {}
    /// The session this screen opened is there: the workspace lists one more.
    public var onStarted: @MainActor () -> Void = {}

    private let start: Start
    private var started = false
    private let tickets: any TicketSource
    private let person: String
    private let type: TouchType
    private var ended = false
    /// What the session's phase says, and whether it stays; nil while attached.
    private var phaseLine: (line: RunnerLine, stays: Bool)?
    /// What a refused attach was found to be, from the workspace's listing.
    private var gone: String?
    /// Take Keyboard was pressed with no connection to ask over.
    private var notConnected = false
    private let veil = UIView()
    private var over = NSLayoutConstraint(), under = NSLayoutConstraint(), veiled = NSLayoutConstraint()
    private var resting = NSLayoutConstraint(), riding = NSLayoutConstraint(), kept = NSLayoutConstraint()

    /// Session `session` of `place`, called `name`, come to as `start` says, reached with
    /// `tickets` as `person` on `device` and drawn in `fonts`.
    public init(
        session: String, name: String, place: Place, start: Start = .attach, tickets: any TicketSource, person: String, on device: Device, fonts: TerminalFonts,
        type: TouchType
    ) throws(RenderError) {
        self.session = session
        self.start = start
        self.place = place
        self.tickets = tickets
        self.person = person
        self.type = type
        keyboard = Keyboard(on: device)
        terminal = try TerminalView(fonts: fonts)
        banner = TouchBanner(type: type)
        heading = BarTitle(name, type: type)
        super.init(nibName: nil, bundle: nil)
        title = name
        hidesBottomBarWhenPushed = true
        terminal.row = KeyRow(type: type)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("TerminalScreen is made in code")
    }

    /// The ways the device may be held while `window` shows what it shows: an iPad every way; an
    /// iPhone every way but upside down while a terminal heads the stack in front, and upright
    /// alone otherwise.
    public static func orientations(over window: UIWindow?) -> UIInterfaceOrientationMask {
        guard window?.traitCollection.userInterfaceIdiom != .pad else { return .all }
        let root = window?.rootViewController
        let front = ((root as? UITabBarController)?.selectedViewController ?? root) as? UINavigationController
        return front?.topViewController is TerminalScreen ? .allButUpsideDown : .portrait
    }

    override public func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ground { $0.palette.background }
        veil.backgroundColor = view.backgroundColor
        veil.translatesAutoresizingMaskIntoConstraints = false
        veil.isUserInteractionEnabled = false
        veil.isHidden = true
        [terminal, veil, banner].forEach(view.addSubview)
        let safe = view.safeAreaLayoutGuide, edge = CellMetrics.paddingPoints
        over = terminal.topAnchor.constraint(equalTo: safe.topAnchor)
        under = terminal.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: edge.y)
        veiled = veil.heightAnchor.constraint(equalToConstant: 0)
        resting = terminal.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        riding = terminal.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        kept = terminal.bottomAnchor.constraint(equalTo: view.topAnchor)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: safe.leadingAnchor), terminal.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            over, resting,
            banner.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: edge.x),
            banner.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -edge.x),
            banner.topAnchor.constraint(equalTo: safe.topAnchor, constant: edge.y),
            veil.leadingAnchor.constraint(equalTo: safe.leadingAnchor), veil.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            veil.topAnchor.constraint(equalTo: safe.topAnchor), veiled,
        ])
        navigationItem.titleView = heading
        heading.addAction(UIAction { [unowned self] _ in onSwitch() }, for: .touchUpInside)
        terminal.onEvent = { [weak self] event in self?.handle(event) }
        terminal.onTap = { [weak self] in self?.tapped() }
        terminal.onKeys = { [weak self] _ in self?.settle() }
        terminal.confirmPaste = { [weak self] question, answer in self?.ask(question, answer) ?? answer(false) }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (screen: TerminalScreen, _) in
            screen.terminal.recolour(screen.traitCollection.look.palette)
        }
    }

    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        veil.isHidden = banner.isHidden || under.isActive
        let covered = veil.isHidden ? 0 : terminal.metrics.wholeRows(covering: Double(banner.frame.maxY - terminal.frame.minY))
        if veiled.constant != covered { veiled.constant = covered }
        begin()
    }

    override public func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        navigationController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        guard isMovingFromParent || navigationController == nil else { return }
        end()
    }

    /// The screen is left for good (popped, replaced, or its person signed out): its connection is
    /// closed, and it opens none again.
    public func end() {
        ended = true
        terminal.detach()
        link?.close()
        link = nil
    }

    /// Attaches the session at the grid the screen holds, once it has a size.
    private func begin() {
        guard !ended, link == nil, terminal.bounds.width > 0, terminal.bounds.height > 0 else { return }
        let palette = traitCollection.look.palette
        guard let screen = try? Screen(size: terminal.fits, scrollbackBytes: TerminalSession.historyBytes, palette: palette) else {
            return banner.show(Said.sentence("the terminal screen could not be made"), tone: .error)
        }
        let size = TerminalSize(columns: Int32(terminal.fits.columns), rows: Int32(terminal.fits.rows))
        let next = switch start {
        case .attach: TerminalSession(attach: session, write: true, takes: false, door: .runner(tickets), screen: screen)
        case let .open(agent): TerminalSession(open: place.sessionCreate(session: session, size: size, agent: agent), door: .runner(tickets), screen: screen)
        }
        link = next
        if case let .open(agent?) = start, let label = place.label {
            phaseLine = (RunnerLine(said: NewSessionWords.starting(agent, in: label), warns: false, reconnects: false), false)
            say()
        } else {
            show(.connecting)
        }
        terminal.recolour(palette)
        terminal.attach(next)
        next.start()
    }

    /// The app is in front again, or the network came back: the session proves its connection, or
    /// tries again at once where it was waiting to.
    public func reconnect() {
        link?.reconnectNow()
    }

    private func handle(_ event: SessionEvent) {
        switch event {
        case let .phase(phase):
            if case let .ended(.ticketRefused(refusal)) = phase, refusal.code == .known(.notFound) { return askWhy(phase) }
            show(phase)
        case let .writerChanged(writer, yours):
            keyboard.writerChanged(to: writer, yours: yours, me: person)
            notConnected = false
            if keyboard.needsOpener { learnOpener() }
            say()
        default: break
        }
    }

    private func show(_ phase: SessionPhase) {
        var stays = false
        if case .ended = phase { stays = true }
        terminal.inert = stays
        if phase == .attached { notConnected = false }
        if phase == .attached, start != .attach, !started {
            started = true
            onStarted()
        }
        phaseLine = RunnerLine.of(phase, in: place.label ?? place.names.name).map { ($0, stays) }
        say()
    }

    /// The one line, by what matters most: how the session ended; then where the connection
    /// stands; then who holds the keyboard. A line that stays takes its own room above the cells.
    private func say() {
        if let gone {
            banner.show(gone, tone: .warning)
        } else if let phaseLine {
            let line = phaseLine.line
            banner.show(line.said, tone: line.warns ? .warning : .info, offer: line.reconnects ? RunnerLine.reconnectNow : nil) { [weak self] in self?.reconnect() }
        } else if notConnected {
            banner.show(Keyboard.notConnected, tone: .warning)
        } else if let said = keyboard.said {
            banner.show(said, offer: Keyboard.take) { [weak self] in self?.takeKeyboard() }
        } else {
            banner.hide()
        }
        let stays = !banner.isHidden && (gone != nil || phaseLine?.stays ?? true)
        if stays != under.isActive {
            (stays ? over : under).isActive = false
            (stays ? under : over).isActive = true
        }
        view.setNeedsLayout()
    }

    /// A sheet goes over the screen (one that asks, the workspace's sessions): the system takes
    /// the keyboard from under a terminal that holds the keys for as long as it is up, and gives
    /// it back as it leaves. The cells are held from this moment, before the system touches the
    /// keyboard, until the sheet says it has gone, so the program hears no size for a question.
    override public func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
        if let sheet = viewControllerToPresent as? any PartingSheet {
            sheet.onGone = { [weak self, weak viewControllerToPresent] in self?.settle(without: viewControllerToPresent) }
            if terminal.holdsKeys { end(on: .held) }
        }
        super.present(viewControllerToPresent, animated: flag, completion: completion)
    }

    /// The keys came or left, or the sheet `gone` has gone: the cells end where the screen as it
    /// stands now says. A sheet that has just gone may still be named as over the screen.
    private func settle(without gone: UIViewController? = nil) {
        let over = presentedViewController
        end(on: CellsFoot(keys: terminal.holdsKeys, covered: over != nil && over !== gone))
    }

    private func end(on foot: CellsFoot) {
        let next = switch foot {
        case .screen: resting
        case .keyboard: riding
        case .held: kept
        }
        guard !next.isActive else { return }
        if next === kept { kept.constant = terminal.frame.maxY }
        NSLayoutConstraint.deactivate([resting, riding, kept].filter { $0 !== next })
        next.isActive = true
        view.setNeedsLayout()
    }

    /// The terminal was tapped: the person asks to type here. Their own other client gives the
    /// keyboard up to them, and the phone's is raised once that was asked; anyone else's is taken
    /// only by Take Keyboard, and nothing is raised.
    private func tapped() {
        if keyboard.takenByAsking { return takeKeyboard() }
        guard keyboard.said == nil else { return }
        _ = terminal.becomeFirstResponder()
    }

    /// Take Keyboard: asked of the host, the phone's keyboard raised for what comes; with no
    /// connection attached, said why it cannot be yet.
    private func takeKeyboard() {
        notConnected = link?.takeWrite() != true
        if notConnected { say() } else { _ = terminal.becomeFirstResponder() }
    }

    /// Who opened this session, from its workspace's listing, so a keyboard no one holds is said
    /// to anyone else, whose typing does not take it.
    private func learnOpener() {
        let names = place.names
        Task { [weak self, tickets, session] in
            let listing = try? await tickets.sessions(in: names.project, workspace: names.name)
            guard let self else { return }
            if let opener = listing?.sessions.first(where: { $0.name == session })?.opener {
                keyboard.opener = opener
            } else {
                keyboard.openerNotLearned()
            }
            say()
        }
    }

    /// A paste that would run is asked first, in the Mac's words, on a sheet.
    private func ask(_ question: PasteQuestion, _ answer: @escaping @MainActor (Bool) -> Void) {
        let sheet = AskSheet(question.question, detail: PasteQuestion.detail, action: PasteQuestion.action, type: type, answer: answer)
        asks = sheet
        TouchSheet.present(sheet, from: self)
    }

    /// A session the runner would not attach is said from its workspace's listing, as the Mac
    /// says it: ended in the host's words, or no longer on the runner; the refusal's own words
    /// where the listing tells nothing.
    private func askWhy(_ phase: SessionPhase) {
        let names = place.names
        asking = Task { [weak self, tickets, session] in
            let listing: Result<RunnerSessions, SailError>
            do throws(SailError) {
                listing = .success(try await tickets.sessions(in: names.project, workspace: names.name))
            } catch {
                listing = .failure(error)
            }
            guard let self else { return }
            gone = RunnerReturn.of(session, listing)?.said
            show(phase)
        }
    }
}
