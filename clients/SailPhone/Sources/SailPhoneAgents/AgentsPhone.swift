import SailPhoneSession
import SailPhoneShell
import SwiftUI

/// What the one who composes the app asks the agents' pages to open with. The app itself asks nothing.
public struct AgentsLaunch: Equatable, Sendable {
    /// An agent's page opens with Run now's question up.
    public var asksRunNow: Bool

    public init(asksRunNow: Bool = false) {
        self.asksRunNow = asksRunNow
    }
}

/// What the agents feature hands the app: the closures of ``LiveScreens/Destinations`` for the Agents page and an agent's page, which
/// it sets on the value it is given. `standing` says what the person may do, as their sign-in says it.
public enum AgentsPhone {
    @MainActor
    public static func install(
        into destinations: inout LiveScreens.Destinations, standing: @escaping @MainActor () -> AgentsStanding, launch: AgentsLaunch = AgentsLaunch()
    ) {
        destinations.agents = { context in AnyView(AgentsScreen(session: context.session, standing: standing)) }
        destinations.agent = { id, context in
            AnyView(AgentScreen(session: context.session, agent: id, standing: standing, asksRunNow: launch.asksRunNow))
        }
    }
}
