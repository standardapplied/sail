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
    /// What a skill's pages open with.
    public var skill = SkillLaunch()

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
        let drafts = SkillDrafts()
        destinations.configure = { place, context in
            switch place {
            case .home: AnyView(ConfigureScreen(session: context.session, standing: standing, pausesAll: launch.pausesAll))
            case .compute: AnyView(FoundationScreen(session: context.session, page: .compute))
            case .skills: AnyView(FoundationScreen(session: context.session, page: .skills, finding: launch.finding ?? "", adds: SkillAdds.scopes(standing())))
            case .connectors: AnyView(FoundationScreen(session: context.session, page: .connectors))
            case let .skill(id): AnyView(SkillScreen(session: context.session, page: .open(id), standing: standing, drafts: drafts, launch: launch.skill))
            case let .newSkill(scope): AnyView(SkillScreen(session: context.session, page: .new(scope), standing: standing, drafts: drafts, launch: launch.skill))
            case let .skillText(key): SkillAdds.text(key, drafts: drafts, context: context, standing: standing)
            case let .skillHistory(id): AnyView(SkillHistoryScreen(session: context.session, skill: id))
            case let .skillVersion(id, version):
                AnyView(SkillVersionScreen(session: context.session, skill: id, version: version, standing: standing, launch: launch.skill))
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
        case .compute: .compute
        case .skills: .skills
        case .connectors: .connectors
        }
    }
}
