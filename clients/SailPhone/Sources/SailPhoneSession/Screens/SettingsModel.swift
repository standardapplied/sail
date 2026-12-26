import Foundation
import Observation
import SailAPI
import UIKit

/// Settings' state on the phone: what each of its rows says, from who is signed in (the same words the Mac's user menu says, from
/// SailKit's ``UserMenuContent``), whether the system lets Sail notify the person, the server and the app's version; and the two ways
/// out of the server, Change server and Sign out, each asked first, busy in place while under way, a refusal said under its card.
@MainActor @Observable
final class SettingsModel {
    /// A way out of the server.
    enum Leaving: Equatable, Sendable {
        case signOut, changeServer
    }

    /// Whether the system lets Sail notify the person, nil until it has said.
    private(set) var permission: NoticePermission?
    /// The way out under way, nil while none is.
    private(set) var leaving: Leaving?
    /// Why the last way out was refused, said under its card; nothing while none was.
    private(set) var refusal: [String] = []
    /// The way out whose question is up.
    var asking: Leaving?
    /// Account is pushed over Settings.
    var showsAccount = false

    @ObservationIgnored let app: PhoneApp
    /// What leaves the server as the person asked: signs out (and for Change server asks for an address again); the refusal's lines,
    /// none when it worked.
    @ObservationIgnored var leave: @MainActor (Leaving) async -> [String]
    @ObservationIgnored let version: String?

    init(app: PhoneApp, version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) {
        self.app = app
        self.version = version
        leave = { [weak app] way in
            guard let app else { return [] }
            return way == .signOut ? app.signOut() : app.changeServer()
        }
    }

    /// Who is signed in, as the user menu names them.
    var name: String { app.flow.menuContent.name }
    /// The server signed in at, as the person typed it.
    var host: String { app.flow.standing?.controlPlane.named ?? "" }

    /// What the Notifications row says: whether the system lets Sail notify the person; nothing until it has said.
    var notices: String? {
        permission.map(Self.said)
    }

    static func said(_ permission: NoticePermission) -> String {
        permission == .allowed ? "On" : "Off"
    }

    /// Where the Notifications row goes: the system's own settings of Sail's notifications.
    static let noticeSettings = URL(string: UIApplication.openNotificationSettingsURLString)

    /// Whether a way out may be asked: none is under way, and no other act of the person's holds the account.
    var canLeave: Bool {
        leaving == nil && !app.flow.isActing
    }

    /// Reads again whether the system lets Sail notify the person: as Settings shows, and each time the app comes back to the front
    /// (the person may have changed it in the system's settings).
    func readPermission() async {
        permission = await app.notices.permission()
    }

    /// Asks the question of `way` first.
    func ask(_ way: Leaving) {
        guard canLeave else { return }
        asking = way
    }

    /// Leaves as `way` says, its question answered: busy in place while under way; its refusal said under its card where it failed.
    /// Signed out, the shell puts Settings away.
    func confirm(_ way: Leaving) async {
        guard canLeave else { return }
        asking = nil
        refusal = []
        leaving = way
        let lines = await leave(way)
        leaving = nil
        refusal = lines
    }

    /// The launch's step of Settings, shown once as it shows: a frame of it.
    func show(_ launch: SettingsLaunch?) {
        switch launch?.signOut {
        case .asking?: asking = .signOut
        case .underWay?: leaving = .signOut
        case .pressed?: Task { await confirm(.signOut) }
        case nil: break
        }
    }
}
