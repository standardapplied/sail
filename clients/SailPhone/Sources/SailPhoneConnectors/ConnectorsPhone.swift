import SailAPI
import SailPanels
import SailPhoneSession
import SailPhoneShell
import SailSession
import SwiftUI

/// What the one who composes the app asks the connectors' and machines' pages to open with, for frames. The app itself asks nothing.
public struct ConnectorsLaunch: Equatable, Sendable {
    /// A connector's page opens its tool's pick, by the tool's name.
    public var picking: String?
    /// A connector's page tests it as it shows.
    public var tests = false
    /// A connector's page asks to delete it as it shows.
    public var asksDelete = false
    /// A connector's page, or a new OAuth connector's, starts its sign-in as it shows.
    public var signsIn = false
    /// A new connector's form opens with these words in its name and its first field filled where it needs one.
    public var typed: String?
    /// Enroll opens on this kind with this name and enrolls it as it shows, for the token's sheet.
    public var enrolls: String?
    public var enrollsCloud = false
    /// A machine's page asks to revoke it as it shows.
    public var asksRevoke = false

    public init() {}
}

/// The catalog read once and kept while the person is in Configure's connector pages, so the page that adds one of it reads nothing
/// again.
@MainActor
@Observable
final class ConnectorsHub {
    private(set) var catalog: PluginCatalog?

    func hold(_ catalog: PluginCatalog) {
        self.catalog = catalog
    }
}

/// What the connectors' and machines' pages hand the app: Configure's places of a connector, its form, the catalog and a new
/// connector, an OAuth app, a machine and an enrolment, drawn over what Configure's own pages draw. `standing` says what the person may
/// do, as their sign-in says it; `presenter` makes what shows a provider's sign-in page (a web authentication session).
public enum ConnectorsPhone {
    @MainActor
    public static func install(
        into destinations: inout LiveScreens.Destinations, standing: @escaping @MainActor () -> AgentsStanding,
        presenter: @escaping @MainActor () -> any WebSignInPresenter = { WebAuthPresenter() }, launch: ConnectorsLaunch = ConnectorsLaunch()
    ) {
        let configure = destinations.configure
        let hub = ConnectorsHub()
        destinations.configure = { place, context in
            let session = context.session
            switch place {
            case let .connector(id):
                return AnyView(ConnectorScreen(session: session, id: id, standing: standing, presenter: presenter, launch: launch))
            case let .editConnector(id):
                return AnyView(ConnectorEditScreen(session: session, mode: .edit(id), standing: standing, launch: launch))
            case let .catalog(channel):
                return AnyView(ConnectorCatalogScreen(session: session, hub: hub, home: channel, standing: standing))
            case let .addConnector(plugin, channel):
                return AnyView(ConnectorAddScreen(session: session, hub: hub, plugin: plugin, home: channel, standing: standing, presenter: presenter, launch: launch))
            case let .oauthApp(provider):
                return AnyView(OAuthAppScreen(session: session, provider: Connector.Provider(rawValue: provider) ?? .googleWorkspace, standing: standing))
            case let .runner(id):
                return AnyView(RunnerScreen(session: session, id: id, standing: standing, launch: launch))
            case .enroll:
                return AnyView(RunnerEnrollScreen(session: session, standing: standing, launch: launch))
            case .home, .compute, .skills, .connectors, .templates, .template, .newTemplate, .templateChange, .skill, .newSkill, .skillText, .skillHistory, .skillVersion:
                return configure(place, context)
            }
        }
    }
}
