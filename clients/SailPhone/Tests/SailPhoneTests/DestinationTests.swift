import SailAPI
import SailDesign
@testable import SailPhoneShell
import SailTouchLook
import Testing

struct DestinationTests {
    @Test func theSideColumnListsInboxThenTerminalsThenSearchThenAgentsThenConfigure() {
        #expect(PhoneDestination.listed == [.inbox, .terminals, .search(channel: nil), .agents, .knowledge(.top(.company)), .configure(.home)])
        #expect(PhoneDestination.listed.map(\.title) == ["Inbox", "Terminals", "Search", "Agents", "Knowledge", "Configure"])
    }

    /// Configure, reached from the drawer or the side column, stands chosen while it or a page it opens shows; a channel's Environment
    /// is only for a channel the person is in, pushed over Home.
    @MainActor
    @Test func configureStandsChosenWhileItsPagesShowAndAnEnvironmentNeedsItsChannel() {
        let me = Me(person: .init(id: "p", name: "P"), server: .init(id: "s"), channels: [Channel(id: "c", name: "deals", agentsPaused: false, unread: nil)], inboxOpen: 0)
        let model = PhoneShellModel(phase: .signedIn(me))
        model.select(.configure(.home))
        model.push(.configure(.skills))
        model.push(.configure(.skill("s")))
        #expect(model.isListed(.configure(.home)) && !model.isListed(.agents))
        #expect(model.pushedOverFirst == [.configure(.skills), .configure(.skill("s"))])
        model.select(.environment("gone"))
        #expect(model.isListed(.configure(.home)), "an Environment of a channel the person is not in opens nothing")
        model.select(.environment("c"))
        #expect(!model.isListed(.configure(.home)) && model.firstPage == .environment("c"))
        #expect(PhoneDestination.configure(.skill("s")).title == "Skill" && PhoneDestination.environment("c").symbol == .environment)
        model.select(.newAgent(channel: "gone"))
        #expect(model.firstPage == .environment("c"), "no page of a channel the person is not in")
        model.select(.channelSetup("c"))
        #expect(model.firstPage == .channelSetup("c") && model.firstPage?.title == "Channel setup")
    }

    /// A new workspace is written over Terminals, and becomes its terminal in place, so Back goes to the list.
    @MainActor
    @Test func aNewWorkspaceIsAPageOfTerminalsThatItsTerminalReplaces() {
        let me = Me(person: .init(id: "p", name: "P"), server: .init(id: "s"), channels: [], inboxOpen: 0)
        let model = PhoneShellModel(phase: .signedIn(me))
        model.select(.newWorkspace)
        #expect(model.tab == .terminals && model.path(of: .terminals) == [.newWorkspace] && model.title == "New workspace")
        model.replace(.newWorkspace, with: .terminal("t/app"))
        #expect(model.path(of: .terminals) == [.terminal("t/app")])
    }

    /// Search is a tab of its own: chosen, it shows its root; a channel's search is still a page over Home.
    @MainActor
    @Test func searchIsATabAndAChannelsSearchIsAPageOverHome() {
        let me = Me(person: .init(id: "p", name: "P"), server: .init(id: "s"), channels: [.init(id: "c", name: "sail", agentsPaused: false, unread: false)], inboxOpen: 0)
        let model = PhoneShellModel(phase: .signedIn(me))
        model.select(.search(channel: nil))
        #expect(model.tab == .search && model.path(of: .search).isEmpty && model.selection == .search(channel: nil))
        #expect(model.isListed(.search(channel: nil)))
        model.push(.thread("t"))
        #expect(model.path(of: .search) == [.thread("t")])
        model.selectTab(.search)
        #expect(model.path(of: .search).isEmpty, "the tab chosen again comes back to its root")
        model.select(.search(channel: "c"))
        #expect(model.tab == .home && model.path(of: .home) == [.search(channel: "c")])
        model.select(.unread)
        #expect(model.tab == .home && model.path(of: .home) == [.unread])
    }

    /// A regular width reaches the Agents page from its side column, which stands chosen while the page, or an agent's over it, shows.
    @MainActor
    @Test func theSideColumnsAgentsRowStandsChosenWhileThePageShows() {
        let me = Me(person: .init(id: "p", name: "P"), server: .init(id: "s"), channels: [], inboxOpen: 0)
        let model = PhoneShellModel(phase: .signedIn(me))
        #expect(!model.isListed(.agents))
        model.select(.agents)
        #expect(model.isListed(.agents) && !model.isListed(.inbox))
        model.push(.agent("a"))
        #expect(model.isListed(.agents))
        model.select(.inbox)
        #expect(!model.isListed(.agents) && model.isListed(.inbox))
    }

    @Test func eachDestinationHasAnSFSymbol() {
        #expect(PhoneDestination.inbox.symbol == .inbox)
        #expect(PhoneDestination.terminals.symbol == .terminals)
        #expect(PhoneDestination.channel("x").symbol == .hash)
        #expect(PhoneDestination.account.symbol == .person && PhoneDestination.settings.symbol == .person)
        #expect(PhoneDestination.settings.title == "Settings")
    }

    @Test func theFourTabsAreHomeInboxTerminalsAndSearchEachWithItsRoot() {
        #expect(PhoneTab.allCases == [.home, .inbox, .terminals, .search])
        #expect(PhoneTab.allCases.map(\.root) == [.home, .inbox, .terminals, .search(channel: nil)])
        #expect(PhoneTab.allCases.map(\.title) == ["Home", "Inbox", "Terminals", "Search"])
        #expect(PhoneTab.search.symbol == .lens)
        #expect(PhoneTab.home.symbol == .home)
    }

    @Test func onlySettingsIsPresented() {
        let presented: [PhoneDestination] = [.settings, .account]
        let pages: [PhoneDestination] = [.home, .inbox, .terminals, .channel("c"), .thread("t"), .subthread("t"), .terminal("x"), .newThread(channel: nil)]
        #expect(presented.allSatisfy { $0.isPresented })
        #expect(!pages.contains { $0.isPresented })
    }

    @Test func aThreadAndItsSubthreadNameTheSameThread() {
        #expect(PhoneDestination.thread("t").thread == "t")
        #expect(PhoneDestination.subthread("t").thread == "t")
        #expect(PhoneDestination.terminal("t").thread == nil)
    }

    @Test func initialsAreTheFirstLettersOfTheFirstTwoWords() {
        #expect(Initials.of("Maya Okafor") == "MO")
        #expect(Initials.of("maya") == "M")
        #expect(Initials.of("Maya van der Berg") == "MV")
        #expect(Initials.of("") == "")
    }

    /// A disc's initials are set at the ramp's step that fills it, one way for every disc: the drawer's person keeps the small step's
    /// 13, a row's avatar and a message's author the ramp's least, the Account page's head the hero's 28.
    @Test func initialsAreSetAtTheRampsStepThatFillsTheirDisc() {
        let sides = [Look.Size.touchRowAvatar, Look.Size.avatar, TouchIcon.tile, TouchIcon.heroAvatar]
        #expect(sides.map(Initials.points) == [11, 11, 13, 28])
    }
}
