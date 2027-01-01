import SailPanels
import SailPhoneAgents
import SailPhoneSession
import Foundation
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
    /// What a channel's Setup opens with.
    public var setup = ChannelSetupLaunch()
    /// What the templates' pages open with.
    public var templates = TemplatesLaunch()

    public init(finding: String? = nil, pausesAll: Bool = false) {
        self.finding = finding
        self.pausesAll = pausesAll
    }
}

/// What Configure hands the app: the closures of ``LiveScreens/Destinations`` for Configure and the pages it opens, and for a channel's
/// Setup and Environment, which it sets on the value it is given. `standing` says what the person may do, as their sign-in says it.
public enum ConfigurePhone {
    @MainActor
    public static func install(
        into destinations: inout LiveScreens.Destinations, standing: @escaping @MainActor () -> AgentsStanding,
        server: @escaping @MainActor () -> URL? = { nil }, terminals: TemplateTerminals = .none, launch: ConfigureLaunch = ConfigureLaunch()
    ) {
        let drafts = SkillDrafts()
        let templates = TemplatePages(standing: standing, address: { server()?.host() ?? "" }, terminals: terminals)
        destinations.configure = { place, context in
            switch place {
            case .home: AnyView(ConfigureScreen(session: context.session, standing: standing, pausesAll: launch.pausesAll))
            case .compute: AnyView(FoundationScreen(session: context.session, page: .compute, standing: standing))
            case .skills: AnyView(FoundationScreen(session: context.session, page: .skills, finding: launch.finding ?? "", adds: SkillWriting.makes(standing())))
            case .connectors: AnyView(FoundationScreen(session: context.session, page: .connectors, standing: standing))
            case .templates: AnyView(TemplatesScreen(session: context.session, pages: templates, launch: launch.templates))
            case let .template(slug): AnyView(TemplateScreen(session: context.session, slug: slug, pages: templates, launch: launch.templates))
            case .newTemplate: AnyView(NewTemplateScreen(session: context.session, pages: templates, launch: launch.templates))
            case let .templateChange(slug): AnyView(TemplateChangeScreen(session: context.session, slug: slug, pages: templates, launch: launch.templates))
            case let .skill(id): AnyView(SkillScreen(session: context.session, page: .open(id), standing: standing, drafts: drafts, launch: launch.skill))
            case let .newSkill(scope): AnyView(SkillScreen(session: context.session, page: .new(scope), standing: standing, drafts: drafts, launch: launch.skill))
            case let .skillText(key): SkillAdds.text(key, drafts: drafts, context: context, standing: standing)
            case let .skillHistory(id): AnyView(SkillHistoryScreen(session: context.session, skill: id))
            case let .skillVersion(id, version):
                AnyView(SkillVersionScreen(session: context.session, skill: id, version: version, standing: standing, launch: launch.skill))
            case .connector, .editConnector, .catalog, .addConnector, .oauthApp, .runner, .enroll: LiveScreens.Destinations.placeholder(.configure(place), context)
            }
        }
        destinations.channelSetup = { channel, context in
            let name = context.me.channels.first { $0.id == channel }?.name
            return AnyView(ChannelSetupScreen(session: context.session, channel: channel, name: name, standing: standing, launch: launch.setup))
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

    /// Where a row of its list opens, by the row's id: a machine's page, a skill's, a connector's.
    func opened(_ id: String) -> ConfigurePlace {
        switch self {
        case .compute: .runner(id)
        case .skills: .skill(id)
        case .connectors: .connector(id)
        }
    }

    /// Where its "+" goes, for one standing as `standing`: Compute enrolls a machine (a Mac is any writer's), Connectors offers the
    /// catalog (the person's own are any writer's); nil where the person may add nothing here.
    func adds(_ standing: AgentsStanding) -> ConfigurePlace? {
        guard standing.writes, standing.unread == nil else { return nil }
        switch self {
        case .compute: return .enroll
        case .connectors: return .catalog()
        case .skills: return nil
        }
    }
}
