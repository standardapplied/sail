import SailAPI
import SailDesign
import SailRenderer
import SailSurface
import SailTerminal
import SailTouch
import SailVT
import SailWorkbench
import UIKit

/// A terminal session of a workspace, on the phone: its cells from edge to edge inside the safe
/// area, drawn as the Mac draws them, the history under a finger. Where its connection stands is
/// said in one line over the cells while it is not attached, and how it ended once it has: the
/// line's box starts where the cells do, so it covers whole columns and no sliver of a glyph
/// stands beside it. The tab bar is away while it is in front, so every row is cells. It
/// asks for the keyboard as a restored tab does, never taking it from the person's other client,
/// since it types nothing yet: alone on the session it holds it, and its grid is the program's.
@MainActor
public final class TerminalScreen: UIViewController {
    public let session: String
    public let place: Place
    public let terminal: TerminalView
    public let banner: TouchBanner
    public let heading: BarTitle
    /// The session as this screen reaches it, once the screen has a size to open it at.
    public private(set) var link: TerminalSession?
    /// The listing asked after a refused attach, while it is out: what a drive awaits.
    public private(set) var asking: Task<Void, Never>?
    /// The title was tapped: the workspace's sessions.
    public var onSwitch: @MainActor () -> Void = {}

    private let tickets: any TicketSource
    private var ended = false

    /// Session `session` of `place`, called `name`, reached with `tickets` and drawn in `fonts`.
    public init(session: String, name: String, place: Place, tickets: any TicketSource, fonts: TerminalFonts, type: TouchType) throws(RenderError) {
        self.session = session
        self.place = place
        self.tickets = tickets
        terminal = try TerminalView(fonts: fonts)
        banner = TouchBanner(type: type)
        heading = BarTitle(name, type: type)
        super.init(nibName: nil, bundle: nil)
        title = name
        hidesBottomBarWhenPushed = true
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
        view.addSubview(terminal)
        view.addSubview(banner)
        let safe = view.safeAreaLayoutGuide, edge = CellMetrics.paddingPoints
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: safe.leadingAnchor), terminal.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: safe.topAnchor), terminal.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            banner.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: edge.x),
            banner.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -edge.x),
            banner.topAnchor.constraint(equalTo: safe.topAnchor, constant: edge.y),
        ])
        navigationItem.titleView = heading
        heading.addAction(UIAction { [unowned self] _ in onSwitch() }, for: .touchUpInside)
        terminal.onEvent = { [weak self] event in self?.handle(event) }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (screen: TerminalScreen, _) in
            screen.terminal.recolour(screen.traitCollection.look.palette)
        }
    }

    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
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
        let next = TerminalSession(attach: session, write: true, takes: false, door: .runner(tickets), screen: screen)
        link = next
        show(.connecting)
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
        guard case let .phase(phase) = event else { return }
        if case let .ended(.ticketRefused(refusal)) = phase, refusal.code == .known(.notFound) { return askWhy(phase) }
        show(phase)
    }

    private func show(_ phase: SessionPhase) {
        guard let line = RunnerLine.of(phase, in: place.label ?? place.names.name) else { return banner.hide() }
        banner.show(line.said, tone: line.warns ? .warning : .info, offer: line.reconnects ? RunnerLine.reconnectNow : nil) { [weak self] in self?.reconnect() }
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
            guard let said = RunnerReturn.of(session, listing) else { return show(phase) }
            banner.show(said.said, tone: .warning)
        }
    }
}
