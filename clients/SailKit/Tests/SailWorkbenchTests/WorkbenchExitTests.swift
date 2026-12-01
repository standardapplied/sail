#if LOCAL_HOST
import Foundation
import SailAPI
import SailWorkbench
import Testing

/// What a workbench stops on, and what it never stops on: each body runs in a process of its own,
/// so a stop fails its test by name.
@Suite struct WorkbenchExitTests {
    @Test func aBoundChatIsNeverBoundAgain() async {
        await #expect(processExitsWith: .failure) {
            var bench = Workbench()
            let pane = bench.newChat(in: Place.workspace(project: "harbor", name: "dock"), agent: AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan"))
            bench.bind(pane, to: "00000000-0000-7000-8000-000000000005")
            bench.bind(pane, to: "00000000-0000-7000-8000-000000000006")
        }
    }

    @Test func aBoundChatNeverChangesItsPlace() async {
        await #expect(processExitsWith: .failure) {
            var bench = Workbench()
            let start = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan")
            let pane = bench.newChat(in: Place.workspace(project: "harbor", name: "dock"), agent: start)
            bench.bind(pane, to: "00000000-0000-7000-8000-000000000005")
            bench.move(newChat: pane, to: Place.workspace(project: "harbor", name: "pier"), agent: start)
        }
    }

    /// Review 1, M1: the first message's answer comes after its tab was closed (⌘W mid-send): the
    /// bind binds nothing and the app goes on; the chat opened is left for a listing to adopt.
    @Test func aBindAfterItsTabClosedBindsNothing() async {
        await #expect(processExitsWith: .success) {
            var bench = Workbench()
            let start = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan")
            bench.newTab(session: "mac-1", place: .thisMac(folder: "/"))
            let pane = bench.newChat(in: Place.workspace(project: "harbor", name: "dock"), agent: start)
            guard let tab = bench.tab(holding: pane)?.id else { exit(2) }
            bench.closeTab(tab)
            bench.move(newChat: pane, to: Place.workspace(project: "harbor", name: "pier"), agent: start)
            let folded = bench.bind(pane, to: "00000000-0000-7000-8000-000000000005")
            exit(folded == nil && bench.panes[pane] == nil && bench.tabs.count == 1 ? 0 : 3)
        }
    }

    /// Review 1, M1: signed out mid-send, the runner panes go; the answer then binds nothing, and
    /// a twin a listing adopted meanwhile is left as it is.
    @Test func aBindAfterASignOutBindsNothing() async {
        await #expect(processExitsWith: .success) {
            var bench = Workbench()
            let start = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan")
            let dock = Place.workspace(project: "harbor", name: "dock")
            let pane = bench.newChat(in: dock, agent: start)
            bench.close(pane)
            let twin = ChatRow(
                name: "00000000-0000-7000-8000-000000000005", live: true, state: .known(.working), opener: "uday",
                agent: RunnerAgent(harness: "claude-code", display: "Claude Code", mode: "plan", login: "stored"), createdAt: Date(timeIntervalSince1970: 0)
            )
            let adopted = bench.adopt(listing: RunnerSessions(sessions: [], chats: [twin]), in: dock, for: "uday")
            let folded = bench.bind(pane, to: twin.name)
            exit(folded == nil && adopted.count == 1 && bench.panes[adopted[0]]?.session == twin.name ? 0 : 3)
        }
    }

    /// A kept chat that names no harness, a chat on this Mac, or one whose harness opens as a
    /// terminal is not whole: it is dropped and stops nothing, run in a process of its own so a stop
    /// fails this test by name.
    @Test func aKeptChatThatIsNotWholeNeverStopsTheApp() async {
        await #expect(processExitsWith: .success) {
            let dock = Place.workspace(project: "harbor", name: "dock")
            let claude = AgentStart(harness: "claude-code", display: "Claude Code", mode: "plan", form: .chat)
            let terminal = claude.opened(as: .terminal)
            let broken = Arrangement(tabs: [
                .init(name: nil, focused: "w", layout: .pane(session: "w", place: dock, agent: terminal, form: .chat)),
                .init(name: nil, focused: "v", layout: .pane(session: "v", place: dock, agent: claude, form: .terminal)),
                .init(name: nil, focused: "x", layout: .pane(session: "x", place: dock, form: .chat)),
                .init(name: nil, focused: "y", layout: .pane(session: "y", place: .thisMac(folder: "/"), agent: claude, form: .newChat)),
                .init(name: nil, focused: "z", layout: .pane(session: "z", place: dock, agent: claude, form: .chat)),
            ], selected: 0)
            let restored = Workbench.restore(broken, live: ["v", "w", "x", "y", "z"], home: "/")
            exit(restored.panes.values.map(\.session) == ["z"] && restored.tabs.count == 1 ? 0 : 3)
        }
    }
}
#endif
