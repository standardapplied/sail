import Foundation
import Observation
import SailAPI
import UIKit

/// Settings' state on the phone: what each of its rows says, from who is signed in (the same words the Mac's user menu says, from
/// SailKit's ``UserMenuContent``), whether the system lets Sail notify the person (and the system's question, asked in place where it
/// has not been), the server and the app's version; and the two ways out of the server, Change server and Sign out, each asked first,
/// busy in place while under way, a refusal said under that way's own card.
@MainActor @Observable
final class SettingsModel {
    /// A way out of the server.
    enum Leaving: Equatable, Sendable {
        case signOut, changeServer
    }

    /// What the Notifications row stands for: the system's leave, its question not asked yet, or a build that takes no pushes.
    enum Notices: Equatable, Sendable {
        case on, off, notAsked, unavailable
    }

    /// What a tap on the Notifications row does: the system's question asked in place, the system's settings of Sail's opened, or
    /// nothing (no row to press, or nothing said yet).
    enum NoticeTap: Equatable, Sendable {
        case ask, openSettings, nothing
    }

    /// What the Notifications row stands for, nil until the system has said.
    private(set) var notices: Notices?
    /// The system is asking the person to let Sail notify them.
    private(set) var askingSystem = false
    /// The way out under way, nil while none is.
    private(set) var leaving: Leaving?
    /// The way out last refused, under whose card ``refusal`` is said; nil while none was.
    private(set) var refused: Leaving?
    /// Why ``refused`` was refused; nothing while none was.
    private(set) var refusal: [String] = []
    /// The way out whose question is up.
    var asking: Leaving?
    /// Account is pushed over Settings.
    var showsAccount = false

    @ObservationIgnored let app: PhoneApp
    /// What leaves the server as the person asked: signs out (and for Change server asks for an address again); the refusal's lines,
    /// none when it worked.
    @ObservationIgnored var leave: @MainActor (Leaving) async -> [String]
    /// What asks the system to let Sail notify the person: the phone's notifications, which ask for the push token once allowed; what
    /// the person chose.
    @ObservationIgnored var askSystem: @MainActor () async -> NoticePermission
    @ObservationIgnored let version: String?

    init(app: PhoneApp, version: String? = SettingsModel.appVersion) {
        self.app = app
        self.version = version
        leave = { [weak app] way in
            guard let app else { return [] }
            return way == .signOut ? app.signOut() : app.changeServer()
        }
        askSystem = { [weak app] in await app?.notices.askToNotify() ?? .denied }
    }

    /// The app's version, as its bundle names it: read once.
    static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    /// Who is signed in, as the user menu names them.
    var name: String { app.flow.menuContent.name }
    /// The server signed in at, as the person typed it.
    var host: String { app.flow.standing?.controlPlane.named ?? "" }

    /// What the Notifications row says, nothing until the system has said.
    var noticesSaid: String? {
        notices.map(Self.said)
    }

    static func said(_ notices: Notices) -> String {
        switch notices {
        case .on: "On"
        case .off, .notAsked: "Off"
        case .unavailable: "Unavailable"
        }
    }

    var noticeTap: NoticeTap {
        switch notices {
        case .on?, .off?: .openSettings
        case .notAsked?: .ask
        case .unavailable?, nil: .nothing
        }
    }

    static func notices(_ permission: NoticePermission) -> Notices {
        switch permission {
        case .allowed: .on
        case .denied: .off
        case .notDetermined: .notAsked
        }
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
        guard app.notices.takesPushes else {
            notices = .unavailable
            return
        }
        notices = Self.notices(await app.notices.permission())
    }

    /// Asks the system, in place, to let Sail notify the person: busy while it asks, then what they chose.
    func askToNotify() async {
        guard noticeTap == .ask, !askingSystem else { return }
        askingSystem = true
        let chosen = await askSystem()
        askingSystem = false
        notices = Self.notices(chosen)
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
        refused = nil
        leaving = way
        let lines = await leave(way)
        leaving = nil
        refusal = lines
        refused = lines.isEmpty ? nil : way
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
