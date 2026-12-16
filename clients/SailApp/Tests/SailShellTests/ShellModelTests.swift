import AppKit
import Foundation
import Observation
import Synchronization
import SailAPI
import SailControls
import SailKitTestSupport
import SailLook
import SailSession
@testable import SailShell
import Testing

/// The shell's model, the window's one state, with no window: the destinations offered, the side panel each destination lays and
/// ⌘\'s rules, the divider's width kept, the rows the arrow keys walk, the theme and the account's menu, and that an agent's words
/// re-evaluate no part of the SwiftUI shell.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ShellModelTests {
    static func model() -> (ShellModel, UserDefaults) {
        let defaults = Support.defaults()
        return (ShellModel(defaults: defaults), defaults)
    }

    /// Signed out, Terminals alone is offered and no company is said; signed in, every destination and the company.
    @Test func signedOutOffersTerminalsOnly() {
        let (model, _) = Self.model()
        model.company = Company.named("Harbor Works")
        #expect(model.offered == [.terminals] && model.railCompany == nil)
        model.signedIn = true
        #expect(model.offered == [.home, .inbox, .tasks, .terminals, .configure] && model.railCompany == Company.named("Harbor Works"))
    }

    /// Each destination lays its side panel but Tasks, whose board takes the whole card; the Account and the welcome none, the rail
    /// choosing nothing there.
    @Test(arguments: Destination.allCases)
    func eachDestinationLaysItsOwnSidePanel(_ destination: Destination) {
        let (model, _) = Self.model()
        model.destination = destination
        #expect(model.chosen == destination && model.showsSidePanel == (destination != .tasks))
        model.section = .account
        #expect(model.chosen == nil && !model.showsSidePanel)
        model.section = .work
        model.welcoming = true
        #expect(model.welcomes == (destination != .terminals) && model.chosen == (destination == .terminals ? .terminals : nil))
    }

    /// ⌘\ hides the side panel and shows it again where one shows; off, with why, under the welcome, in the account and while a sheet asks,
    /// where it changes nothing.
    @Test func sidebarCommandRules() {
        let (model, _) = Self.model()
        #expect(model.sidebarCommand == ShellModel.SidebarCommand(hides: true, reason: nil))
        model.toggleSidePanel()
        #expect(model.sidePanelHidden && !model.showsSidePanel && model.sidebarCommand == ShellModel.SidebarCommand(hides: false, reason: nil))
        model.sheetUp = true
        #expect(model.sidebarCommand == .off(ShellWords.sheetOpen))
        model.toggleSidePanel()
        #expect(model.sidePanelHidden, "⌘\\ acted under a sheet")
        model.sheetUp = false
        model.toggleSidePanel()
        model.destination = .inbox
        #expect(model.sidebarCommand == ShellModel.SidebarCommand(hides: true, reason: nil), "the Inbox lays its side panel")
        model.welcoming = true
        #expect(model.sidebarCommand == .off(ShellWords.noSidebar))
        model.toggleSidePanel()
        #expect(!model.sidePanelHidden, "⌘\\ acted under the welcome")
        model.welcoming = false
        model.destination = .terminals
        model.section = .account
        #expect(model.sidebarCommand == .off(ShellWords.accountHasNoSidebar))
    }

    /// In Tasks ⌘\ is off, saying why, and changes nothing: no side panel shows, and the one put away elsewhere stays put away.
    @Test func sidebarCommandIsOffInTasks() {
        let (model, _) = Self.model()
        model.toggleSidePanel()
        model.destination = .tasks
        #expect(model.sidebarCommand == .off(ShellWords.hasNoSidebar(Destination.tasks.title)) && !model.showsSidePanel)
        model.toggleSidePanel()
        #expect(model.sidePanelHidden, "⌘\\ acted in Tasks")
        model.destination = .home
        #expect(model.sidebarCommand == ShellModel.SidebarCommand(hides: false, reason: nil) && !model.showsSidePanel)
    }

    /// A drag of the divider widens the side panel in whole points from where it began, toward the trailing side, mirrored right
    /// to left, between its least and most; it is kept on this Mac only once the drag ends; a nudge is kept at once; a double-click
    /// puts the standard back and keeps nothing; one kept as no number is the standard.
    @Test(arguments: [false, true])
    func theDividerDragsAndKeepsTheWidth(rightToLeft: Bool) {
        let (model, defaults) = Self.model()
        let toTrailing = rightToLeft ? -1.0 : 1.0
        #expect(model.sidePanelWidth == 232)
        model.dragSidePanel(from: 232, by: 55.6 * toTrailing, rightToLeft: rightToLeft)
        #expect(model.sidePanelWidth == 288 && defaults.object(forKey: ShellModel.sidePanelKey) == nil, "kept before the drag ended")
        model.dragSidePanel(from: 232, by: -500 * toTrailing, rightToLeft: rightToLeft)
        #expect(model.sidePanelWidth == 200)
        model.dragSidePanel(from: 232, by: 900 * toTrailing, rightToLeft: rightToLeft)
        #expect(model.sidePanelWidth == 360)
        model.keepSidePanelWidth()
        #expect(ShellModel(defaults: defaults).sidePanelWidth == 360)
        model.nudgeSidePanel(-1)
        #expect(model.sidePanelWidth == 360 - DividerMeasure.nudge && ShellModel(defaults: defaults).sidePanelWidth == 360 - DividerMeasure.nudge)
        model.resetSidePanel()
        #expect(model.sidePanelWidth == 232 && defaults.object(forKey: ShellModel.sidePanelKey) == nil)
        defaults.set(Double.nan, forKey: ShellModel.sidePanelKey)
        #expect(ShellModel(defaults: defaults).sidePanelWidth == 232)
    }

    /// ↑ and ↓ in a side panel's list choose the row before or after the one chosen, held at the ends, the first or the last with
    /// none chosen.
    @Test func theArrowKeysWalkTheRows() {
        let ids = ["a", "b", "c"]
        #expect(ListKeys.next(after: "b", by: 1, in: ids) == "c" && ListKeys.next(after: "b", by: -1, in: ids) == "a")
        #expect(ListKeys.next(after: "c", by: 1, in: ids) == "c" && ListKeys.next(after: "a", by: -1, in: ids) == "a")
        #expect(ListKeys.next(after: nil, by: 1, in: ids) == "a" && ListKeys.next(after: "gone", by: -1, in: ids) == "c" && ListKeys.next(after: nil, by: 1, in: []) == nil)
    }

    /// Every value a part of the SwiftUI shell reads: the rail's, the band's, the card's and the side panels'.
    static func readEverything(_ shell: ShellApp) {
        let model = shell.model, channels = shell.channels.channelsPanel, terminals = shell.channels.terminalsPanel
        _ = (model.look, model.destination, model.section, model.welcoming, model.signedIn, model.company, model.namesCompany, model.inboxCount)
        _ = (model.account, model.theme, model.admin, model.logo, model.canGoBack, model.canGoForward, model.sidePanelHidden, model.sidePanelWidth)
        _ = (model.sheetUp, channels.rows, channels.chosen, channels.newThreadOff, channels.createsChannels, terminals.mac, terminals.rows, terminals.chosen)
        _ = (channels.keysAsked, terminals.keysAsked, shell.channels.configure.chosen, shell.channels.configure.keysAsked, shell.channels.configurePages.channels)
    }

    /// The performance rule: an agent's streaming words, written to the channels' stream, reach the shell by the store and the
    /// panes' change path (the store, ``ChannelsView/changed(_:)``, the app's place, the band's Back and Forward) and change no
    /// value the shell's views read, so none of them is evaluated again: no observation of them is told, word after word.
    @Test func anAgentsWordsReevaluateNoPartOfTheShell() async throws {
        let (shell, desk, _) = try ChannelsViewTests.shell()
        let agents = ThreadPaneTests.agents, turn = ThreadPaneTests.turn
        let answers: [String: (name: String, folder: String, seq: Int)] = [
            "GET /v1/me": ("me", "wire", 0), "GET /v1/channels/\(agents)/threads?limit=50": ("channel-threads-ask", "wire", 0),
            "GET /v1/channels/\(agents)/members": ("channel-members-agents", "wire-next", 0), "GET /v1/inbox?limit=50": ("inbox", "wire", 0),
            "GET /v1/threads/\(turn)": ("thread-turn-open", "wire", 9), "GET /v1/threads/\(turn)/messages?limit=50": ("thread-messages-turn", "wire", 9),
        ]
        let handled = Told()
        let answering = Task { @MainActor in
            while let asked = await desk.asked.next() {
                defer { handled.count() }
                guard let answer = answers[asked.line] else { continue }
                asked.answer(try Wire.answer(answer.name, in: answer.folder, seq: answer.seq) { body in
                    if asked.line == "GET /v1/me" {
                        body["person"] = ["id": ThreadPaneTests.ada, "name": "Ada Lovelace"]
                        body["channels"] = [["id": agents, "name": "agents", "agents_paused": false, "unread": true]]
                    }
                    if asked.line.hasSuffix("/messages?limit=50") { ThreadPaneTests.turnOpen(&body) }
                })
            }
        }
        defer { answering.cancel() }
        shell.flow.show(AccountModelTests.someone)
        let stream = try #require(await desk.opened.next())
        stream.write(Wire.hello(), Wire.live(cursor: 0))
        try #require(await Support.until(10) { shell.sessions?.me != nil })
        shell.show(.channel(agents, part: .threads, thread: turn))
        try #require(await Support.until(10) { shell.sessions?.spoken != nil }, "the thread with its agent speaking never opened")
        let quiet = { () -> Bool in
            let asked = desk.requests.withLock { $0.filter { !$0.hasPrefix("OPEN ") }.count }
            guard let store = shell.sessions, handled.times == asked else { return false }
            return store.threads[agents] != nil && store.members[agents] != nil && store.thread?.id == turn && shell.model.inboxCount == store.me?.inboxNeedsYou ?? 0
        }
        try #require(await Support.until(10) { quiet() }, "a read the shell observes was never answered")
        shell.settle()
        var said = shell.sessions?.spoken?.text ?? ""
        for (index, word) in [" and", " more", " words"].enumerated() {
            let told = Told()
            withObservationTracking { Self.readEverything(shell) } onChange: { told.count() }
            said += word
            stream.write(try Wire.frame("words") { $0["index"] = index + 1; $0["text"] = word })
            try #require(await Support.until(10) { shell.sessions?.spoken?.text == said }, "the words never came")
            shell.settle()
            #expect(told.times == 0, "the words “\(word)” re-evaluated the shell")
        }
        let told = Told()
        withObservationTracking { Self.readEverything(shell) } onChange: { told.count() }
        shell.choose(destination: .inbox)
        #expect(told.times == 1, "choosing the Inbox told nothing: the observation reads nothing")
    }

    /// The shell lets go of the app that owns it: no view of the window holds the app, so an app let go is released with its
    /// window, its rail, its band and its side panels.
    @Test func theShellHoldsNoAppAlive() throws {
        weak var released: ShellApp?
        try autoreleasepool {
            let shell = try Support.shell(.light)
            shell.flow.show(AccountModelTests.someone)
            shell.showWork()
            shell.window.displayIfNeeded()
            released = shell
        }
        #expect(released == nil, "something the app owns keeps it alive")
    }

    /// The Appearance chosen is kept and taken at the next launch: Light and Dark the app's own, System none of its own, the Mac's.
    @Test func theThemeIsRememberedAndTaken() throws {
        let shell = try Support.shell(.light)
        var set: [NSAppearance.Name?] = [], taken: NSAppearance.Name?? = .none
        shell.setAppearance = { set.append($0?.name) }
        #expect(Appearance.stored(in: shell.defaults) == .auto && shell.model.theme == .auto && Appearance.auto.said == "System")
        for (appearance, name) in [(Appearance.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
            shell.theme(appearance)
            ShellApp.takeRememberedAppearance(from: shell.defaults) { taken = .some($0?.name) }
            #expect(set.last == .some(name) && taken == .some(name) && shell.model.theme == appearance, "\(appearance) was not set and taken")
        }
        shell.theme(.auto)
        ShellApp.takeRememberedAppearance(from: shell.defaults) { taken = .some($0?.name) }
        #expect(set.last == .some(nil) && taken == .some(nil) && shell.model.theme == .auto, "System set an appearance of the app's own")
    }

    /// The account's menu says the control plane's state as checks start and end: signed out, Sign in; Checking during the first
    /// check, its ways out offered; out of reach once it ends; reconnecting while it is asked again; out of reach again.
    @Test func theAccountsMenuFollowsTheChecks() async throws {
        let defaults = Support.defaults()
        defaults.set("http://127.0.0.1:7979", forKey: SignInMemory.addressKey)
        let transport = OutOfReach()
        let shell = try ShellApp(
            fonts: LookTests.fonts, helper: nil, look: .light, passkeys: { _ in Signs(sheet: nil) }, connect: { _ in transport },
            vault: OneSession(fde: "uday"), defaults: defaults
        )
        #expect(shell.model.account == .signedOut && shell.model.account.items == [.signIn])
        let check = Task { await shell.flow.refresh() }
        await transport.arrived(1, during: check)
        #expect(shell.model.account == .checking, "during the first check the menu says \(shell.model.account)")
        transport.answer()
        await check.value
        #expect(shell.model.account.plane == .unreachable && shell.model.account.items == [.account, .changeServer, .signOut] && shell.model.account == shell.flow.menuContent)
        let again = Task { await shell.flow.refresh() }
        await transport.arrived(2, during: again)
        #expect(shell.model.account.plane == .reconnecting && shell.model.account == shell.flow.menuContent)
        transport.answer()
        await again.value
        #expect(shell.model.account.plane == .unreachable)
    }
}

/// How many times an observation was told of a change.
final class Told: Sendable {
    private let told = Mutex(0)

    var times: Int {
        told.withLock { $0 }
    }

    func count() {
        told.withLock { $0 += 1 }
    }
}
