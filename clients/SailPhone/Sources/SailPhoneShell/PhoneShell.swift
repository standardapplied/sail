import SailAPI
import SailDesign
import SailTouch
import UIKit

/// The app under its window: who is signed in decides what the window shows. No one, first run;
/// someone, or a session held and still being checked at a launch, Workspaces under its bar. It
/// wires the kit's flow, steps and desk to the screens and decides nothing else.
@MainActor
public final class PhoneShell {
    public let window: UIWindow
    public let flow: AccountFlow
    public let steps: WelcomeFlow
    public let desk: WorkspacesDesk
    public private(set) var firstRun: FirstRunScreen?
    public private(set) var workspaces: WorkspacesScreen?
    public private(set) var account: AccountSheet?
    /// The check of the session held at a launch: what a drive awaits.
    public private(set) var checking: Task<Void, Never>?

    private let device: Device
    private let type: TouchType
    private let open: OpenProjects

    public init(window: UIWindow, account: Account, defaults: UserDefaults, on device: Device, type: TouchType) {
        self.window = window
        self.device = device
        self.type = type
        open = OpenProjects(defaults)
        flow = AccountFlow(account: account, memory: SignInMemory(defaults))
        steps = WelcomeFlow(flow: flow, on: device)
        desk = WorkspacesDesk(model: WorkspacesModel(person: WorkspacesModel.Person(nil), on: device))
        flow.onStanding = { [unowned self] signedIn, byAPerson in standing(signedIn, byAPerson: byAPerson) }
        flow.onChecked = { [unowned self] answer, endedOn in steps.checked(answer, endedOn: endedOn) }
        desk.onExpanded = { [weak self] names in
            guard let self else { return }
            open.keep(names, of: desk.model.person)
        }
    }

    /// The launch: straight to Workspaces while a session held is checked, else first run.
    public func start() {
        window.tintColor = .ground { $0.accent }
        if flow.holdsASession() {
            showWorkspaces()
            checking = Task { await flow.refresh() }
        } else {
            showFirstRun()
        }
        window.makeKeyAndVisible()
    }

    /// Back in front: who is signed in is asked again, and the list with it.
    public func activated() {
        guard flow.standing != nil else { return }
        checking = Task {
            await flow.refresh()
            if flow.standing != nil { desk.askProjects() }
        }
    }

    private func standing(_ signedIn: SignedIn?, byAPerson: Bool) {
        guard let signedIn else { return signedOut() }
        let person = WorkspacesModel.Person(signedIn)
        if person.handle != desk.model.person.handle || person.controlPlane != desk.model.person.controlPlane {
            desk.era += 1
            desk.model = WorkspacesModel(person: person, on: device, expanded: open.last(of: person))
        } else {
            desk.model.person = person
        }
        desk.client = flow.client()
        if workspaces == nil { showWorkspaces() }
        workspaces?.show(person: flow.menuContent.name.first.map { String($0).uppercased() })
        desk.askProjects()
        if byAPerson { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    /// No one is signed in: the session's client and the list go with them, and no answer was kept
    /// (the kit's transports are ephemeral). What the device's memory keeps is the Mac's own: the
    /// address and the name for Welcome back, and which projects the person left open.
    private func signedOut() {
        desk.era += 1
        desk.client = nil
        desk.model = WorkspacesModel(person: WorkspacesModel.Person(nil), on: device)
        account = nil
        workspaces = nil
        guard let under = window.rootViewController, under.presentedViewController != nil else { return showSignedOut() }
        under.dismiss(animated: false) { [self] in showSignedOut() }
    }

    /// First run again, once nothing is over the window: a root changed under a sheet leaves the
    /// sheet's dimming over the new one, where it takes every tap.
    private func showSignedOut() {
        showFirstRun()
        steps.reset()
    }

    private func showFirstRun() {
        let screen = FirstRunScreen(steps: steps, type: type)
        firstRun = screen
        window.rootViewController = screen
    }

    private func showWorkspaces() {
        let screen = WorkspacesScreen(desk: desk, type: type)
        screen.onAccount = { [unowned self] in showAccount() }
        screen.onRefused = { [unowned self] in activated() }
        firstRun = nil
        workspaces = screen
        window.rootViewController = TouchBar.stack(screen, type: type)
    }

    private func showAccount() {
        guard let presenter = window.rootViewController, presenter.presentedViewController == nil else { return }
        let sheet = AccountSheet(flow: flow, on: device, type: type)
        account = sheet
        TouchSheet.present(sheet, from: presenter)
    }
}
