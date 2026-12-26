import SailPanels
import SailPhoneAgents
import SailPhoneSession
import SailPhoneShell
import SwiftUI

/// What the one who composes the app asks Configure's pages to open with. The app itself asks nothing.
public struct ConfigureLaunch: Equatable, Sendable {
    /// Skills opens with these words in its find field.
    public var finding: String?
    /// Configure holds every agent as it shows, as Pause all agents confirmed does.
    public var pausesAll: Bool

    public init(finding: String? = nil, pausesAll: Bool = false) {
        self.finding = finding
        self.pausesAll = pausesAll
    }
}

/// What Configure hands the app: the closures of ``LiveScreens/Destinations`` for Configure and the pages it opens, and for a channel's
/// Environment, which it sets on the value it is given. `standing` says what the person may do, as their sign-in says it.
public enum ConfigurePhone {
    @MainActor
    public static func install(
        into destinations: inout LiveScreens.Destinations, standing: @escaping @MainActor () -> AgentsStanding, launch: ConfigureLaunch = ConfigureLaunch()
    ) {
        destinations.configure = { place, context in
            switch place {
            case .home: AnyView(ConfigureScreen(session: context.session, standing: standing, pausesAll: launch.pausesAll))
            case .computers: AnyView(FoundationScreen(session: context.session, page: .computers))
            case .skills: AnyView(FoundationScreen(session: context.session, page: .skills, finding: launch.finding ?? ""))
            case .integrations: AnyView(FoundationScreen(session: context.session, page: .integrations))
            case let .skill(id): AnyView(SkillScreen(session: context.session, skill: id))
            }
        }
        destinations.environment = { channel, context in
            AnyView(EnvironmentScreen(session: context.session, channel: channel, name: context.me.channels.first { $0.id == channel }?.name))
        }
    }
}

extension ConfigurePanelModel.Page {
    /// Where its row goes.
    var place: ConfigurePlace {
        switch self {
        case .computers: .computers
        case .skills: .skills
        case .integrations: .integrations
        }
    }
}
