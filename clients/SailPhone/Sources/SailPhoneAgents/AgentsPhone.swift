import SailPanels
import SailPhoneSession
import SailPhoneShell
import SwiftUI

/// What the one who composes the app asks the agents' pages to open with. The app itself asks nothing.
public struct AgentsLaunch: Equatable, Sendable {
    /// An agent's page opens with Run now's question up.
    public var asksRunNow: Bool
    /// The Agents page holds every agent as it shows, as Pause all agents confirmed does.
    public var pausesAll: Bool

    public init(asksRunNow: Bool = false, pausesAll: Bool = false) {
        self.asksRunNow = asksRunNow
        self.pausesAll = pausesAll
    }
}

/// How the agents' pages read what the person may do: now, and again when it may have changed.
struct AgentsReading {
    let standing: @MainActor () -> AgentsStanding
    let refresh: @MainActor () async -> Void
}

/// What the agents feature hands the app: the closures of ``LiveScreens/Destinations`` for the Agents page and an agent's page, which
/// it sets on the value it is given. `standing` says what the person may do, as their sign-in says it.
public enum AgentsPhone {
    @MainActor
    public static func install(
        into destinations: inout LiveScreens.Destinations, standing: @escaping @MainActor () -> AgentsStanding,
        refreshStanding: @escaping @MainActor () async -> Void = {}, launch: AgentsLaunch = AgentsLaunch()
    ) {
        let reading = AgentsReading(standing: standing, refresh: refreshStanding)
        destinations.agents = { context in AnyView(AgentsScreen(session: context.session, reading: reading, pausesAll: launch.pausesAll)) }
        destinations.agent = { id, context in
            AnyView(AgentScreen(session: context.session, agent: id, reading: reading, asksRunNow: launch.asksRunNow))
        }
    }
}

extension AgentWords {
    /// What an act's button says while the person's write is on its way.
    public static let resuming = "Resuming", pausing = "Pausing", starting = "Starting"
    public static let pausingAll = "Pausing all agents", resumingAll = "Resuming all"
}
