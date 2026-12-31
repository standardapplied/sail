import Observation
import SailPhoneSession
import SailPhoneShell
import SwiftUI

public extension TerminalsHub {
    /// The hub of the app `app`: the person signed in as the app's account says, their feed followed as sessions come and go, the
    /// drawer's count told to the shell, and the application's coming and going heard. `links` makes the way sessions are reached from
    /// who is signed in: the device's runner doors by default, a demo's scripted shells where the app is run on the recorded wire.
    convenience init(
        app: PhoneApp, links: @MainActor (_ reach: @escaping @MainActor @Sendable () -> Reach?) -> any TerminalLinks = { LiveTerminalLinks(current: $0) }
    ) {
        let reach: @MainActor @Sendable () -> Reach? = { [weak app] in
            guard let app, let standing = app.flow.standing, let client = app.flow.client() else { return nil }
            return Reach(handle: (try? standing.whoami.get())?.fde ?? standing.fde, client: client)
        }
        let shell = app.shell
        self.init(links: links(reach), reach: reach, onWanting: { [weak shell] in shell?.setTerminalsNeedYou($0) })
        listenToApplication()
        follow(app)
    }

    /// The Terminals destination for `LiveScreens.Destinations`: the list alone; the terminal a row opens is a page of the shell's path.
    /// `launch` is what the one who composes the app asks it to open with: nothing, for the app itself.
    func destination(launch: TerminalsLaunch = TerminalsLaunch()) -> AnyView {
        AnyView(TerminalsScreen(hub: self, launch: launch))
    }

    /// One terminal session's destination for `LiveScreens.Destinations`: a page the shell pushes over the list, by the row's id.
    func session(_ id: String, launch: TerminalsLaunch = TerminalsLaunch()) -> AnyView {
        AnyView(TerminalPage(hub: self, id: id, keyboardUp: launch.keyboard))
    }

    /// A new workspace's form, a page the shell pushes over the list, which becomes the workspace's terminal.
    func newWorkspace(_ session: PhoneSession, launch: TerminalsLaunch = TerminalsLaunch()) -> AnyView {
        AnyView(NewWorkspaceScreen(session: session, hub: self, launch: launch.workspace))
    }

    private func follow(_ app: PhoneApp) {
        bind(app.session)
        withObservationTracking {
            _ = app.session
        } onChange: { [weak self, weak app] in
            Task { @MainActor in
                guard let self, let app else { return }
                self.follow(app)
            }
        }
    }
}
