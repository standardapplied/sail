import AppKit
import Observation
import SailAPI
import SailControls
import SailLook
import SailPanels
import SwiftUI

/// The Mac's sign-ins to harnesses, from a thread's note that the person's sign-in ended (WIRE.md 4u, K2c): a harness whose sign-in
/// the server drives (`sign_in_flow` `paste_code` or `device_code` in the agents' list, WIRE.md 4zk) is signed in to on a sheet over
/// the window (``GuidedSignInSheetView``) over the one model the phone draws too (``GuidedSignIns``); any other (`terminal`, none, or
/// one this app does not know) is said to sign in from a terminal, which the Mac does not open. The sheet comes as a sign-in is
/// held and goes as the model lets it go: done, Cancel, Escape, the person signed in as the agents' list says (`agent_auth.changed`),
/// or another person signed in (``endAll()``). The app's coming to the front, and leaving it, is told to the model, which asks about
/// a flow only while it is in front: whether it is as a sheet comes is read from ``isActive``, then followed by the app's word as it
/// comes to the front or leaves it. Nothing about the app being in front, a window being key or the sheet being in sight gates a
/// start, a code sent or a read as the app comes back; the sheet is put away only by the person, the model, or its window closing. A code the person copied is put on the pasteboard marked concealed and transient, so clipboard
/// managers neither show nor keep it, and taken off it as the sheet goes, where it is still what the pasteboard holds. The app
/// quitting with a sheet up takes the code off too and cancels the flow at the server, without holding the quit for the answer.
@MainActor
final class AgentSignInSheets {
    let guided: GuidedSignIns
    /// The sheet up, while one is.
    private(set) var panel: SignInPanel?
    var look: Look {
        didSet {
            guard look != oldValue else { return }
            panel?.host.rootView = root()
        }
    }

    /// Whether the app is in front now, read as a sheet comes; a test says.
    var isActive: @MainActor () -> Bool = { NSApplication.shared.isActive }
    /// Opens a sign-in's page in the person's browser; a test opens none.
    var open: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// The pasteboard Copy writes the code to.
    var pasteboard = NSPasteboard.general
    private let flows: @MainActor (String) -> Open<CompanyAgent.SignInFlow>?
    private let window: @MainActor () -> NSWindow?
    private let mono: MonoFaces
    private let serif: SerifFaces
    /// The pasteboard's count as Copy left it.
    private var copied: Int?
    private var watching: [any NSObjectProtocol] = []
    private let center: NotificationCenter
    /// The watch of the sheet's window closing, while a sheet is up.
    private var closing: (any NSObjectProtocol)?

    /// `client` is the API as the person signed in now, nil where the server is not asked; `listed` the agents' list's entry for a
    /// harness, as the store holds it; `window` the window its sheet stands on; `center` where the app says it came to the front,
    /// left it, or quits; `now` the clock a flow's end is told by.
    init(
        client: @escaping @MainActor () -> SailClient?, listed: @escaping @MainActor (String) -> CompanyAgent?, window: @escaping @MainActor () -> NSWindow?,
        look: Look, mono: MonoFaces, serif: SerifFaces, center: NotificationCenter = .default, now: @escaping @MainActor () -> Date = { Date() }
    ) {
        guided = GuidedSignIns(client: client, signedIn: { listed($0)?.signedIn == true }, now: now)
        flows = { listed($0)?.signInFlow }
        self.window = window
        self.look = look
        self.mono = mono
        self.serif = serif
        self.center = center
        follow()
        watching = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.guided.front(true) }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.guided.front(false) }
            },
            center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.quitting() }
            },
        ]
    }

    isolated deinit {
        for observer in watching + [closing].compactMap(\.self) { center.removeObserver(observer) }
    }

    /// Whether the server drives the sign-in to `harness`, so it is offered here.
    func guides(_ harness: String) -> Bool {
        Self.guides(flows(harness))
    }

    static func guides(_ flow: Open<CompanyAgent.SignInFlow>?) -> Bool {
        switch flow {
        case .known(.pasteCode)?, .known(.deviceCode)?: true
        case .known(.terminal)?, .unknown?, nil: false
        }
    }

    /// What the note that the person's sign-in of `harness` ended offers under it: Sign in where the server drives it, else a line
    /// saying it signs in from a terminal.
    func offer(_ harness: String) -> NoteOffer {
        Self.offer(harness, flow: flows(harness))
    }

    static func offer(_ harness: String, flow: Open<CompanyAgent.SignInFlow>?) -> NoteOffer {
        let named = EnvironmentWords.agent(harness)
        return guides(flow) ? .button(GuidedSignInWords.signIn, spoken: GuidedSignInWords.head(named)) : .line(AgentSignInWords.fromATerminal(named))
    }

    /// Signs the person in to `harness`, in thread `thread`'s computer: its sheet over the window, the one held shown again. Nothing
    /// where the server does not drive its sign-in.
    func signIn(to harness: String, thread: String?) {
        guard guides(harness), window() != nil else { return }
        guided.start(harness, named: EnvironmentWords.agent(harness), thread: thread, host: .app)
        present()
    }

    /// The agents' list read again: each harness it says the person is signed in to has its sheet, if one is up, closed.
    func heard(_ agents: CompanyAgents?) {
        for agent in agents?.agents ?? [] where agent.signedIn == true && guided.holds(agent.harness) { guided.signedIn(to: agent.harness) }
    }

    /// Another person signed in, or none: every sign-in forgotten, its sheet with it.
    func endAll() {
        guided.endAll()
    }

    private func present() {
        guard panel == nil, let shown = guided.shown, let window = window() else { return }
        let made = SignInPanel(root: root(), title: GuidedSignInWords.head(EnvironmentWords.agent(shown.harness)), harness: shown.harness)
        made.cancels = { [weak self] in
            guard let self, let flow = guided.flow(of: shown.harness), GuidedSheetFace(flow, sends: false)?.cancels != false else { return }
            guided.leave(shown.harness)
        }
        panel = made
        guided.front(isActive())
        closing = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowClosing(shown.harness) }
        }
        window.beginSheet(made)
    }

    /// The window under the sheet closes: its sign-in is put away, as Cancel would.
    private func windowClosing(_ harness: String) {
        guided.leave(harness)
    }

    /// The sheet's view, in the look and the faces the window is drawn in.
    private func root() -> AnyView {
        guard let harness = guided.shown?.harness ?? panel?.harness else { return AnyView(EmptyView()) }
        let view = GuidedSignInSheetView(model: guided, harness: harness, open: { [weak self] url in self?.open(url) }, copy: { [weak self] code in self?.copy(code) })
        return AnyView(view.environment(\.look, look).environment(\.mono, mono).environment(\.serif, serif))
    }

    /// The pasteboard types (nspasteboard.org) that tell clipboard managers and history not to show or keep what is copied.
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"), transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// `code` on the pasteboard as Copy puts it: concealed and transient.
    func copy(_ code: String) {
        let item = NSPasteboardItem()
        item.setString(code, forType: .string)
        item.setData(Data(), forType: Self.concealed)
        item.setData(Data(), forType: Self.transient)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        copied = pasteboard.changeCount
    }

    /// The code copied taken off the pasteboard, where it is still what the pasteboard holds.
    private func uncopy() {
        if let copied, pasteboard.changeCount == copied { pasteboard.clearContents() }
        copied = nil
    }

    /// The app quits: the code copied comes off the pasteboard and the flow shown is cancelled at the server, its answer not waited for.
    private func quitting() {
        uncopy()
        if let shown = guided.shown { guided.leave(shown.harness) }
    }

    /// The sheet ends as the model lets its sign-in go, and the code it copied leaves the pasteboard with it.
    private func follow() {
        withObservationTracking {
            _ = guided.shown
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.shownChanged()
                self.follow()
            }
        }
    }

    private func shownChanged() {
        guard let panel, guided.shown?.harness != panel.harness else { return }
        self.panel = nil
        if let closing { center.removeObserver(closing) }
        closing = nil
        panel.sheetParent?.endSheet(panel)
        panel.orderOut(nil)
        uncopy()
        present()
    }
}

/// A sign-in's sheet window: its SwiftUI view, sized as tall as what it holds; Escape and ⌘. put it away as Cancel does, while
/// Cancel may.
@MainActor
final class SignInPanel: NSPanel {
    let host: NSHostingController<AnyView>
    /// The harness it signs in to, named by its title.
    let harness: String
    var cancels: @MainActor () -> Void = {}

    init(root: AnyView, title: String, harness: String) {
        host = NSHostingController(rootView: root)
        host.sizingOptions = [.preferredContentSize]
        self.harness = harness
        super.init(contentRect: NSRect(x: 0, y: 0, width: Sheet.width, height: 1), styleMask: [.titled], backing: .buffered, defer: true)
        self.title = title
        contentViewController = host
    }

    override func cancelOperation(_: Any?) {
        cancels()
    }
}

/// The words of the Mac's sign-ins to agents, each once.
enum AgentSignInWords {
    /// Under the note of an agent whose sign-in the server cannot drive, where the Mac offers none: "Codex signs in from a terminal."
    static func fromATerminal(_ named: String) -> String {
        "\(named) signs in from a terminal."
    }
}
