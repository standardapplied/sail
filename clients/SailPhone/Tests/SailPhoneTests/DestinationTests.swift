import SailAPI
import SailDesign
@testable import SailPhoneShell
import Testing

struct DestinationTests {
    @Test func theSideColumnListsInboxThenTerminalsThenAgents() {
        #expect(PhoneDestination.listed == [.inbox, .terminals, .agents])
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
        #expect(PhoneDestination.account.symbol == .person)
    }

    @Test func theThreeTabsAreHomeInboxAndTerminalsEachWithItsRoot() {
        #expect(PhoneTab.allCases == [.home, .inbox, .terminals])
        #expect(PhoneTab.allCases.map(\.root) == [.home, .inbox, .terminals])
        #expect(PhoneTab.allCases.map(\.title) == ["Home", "Inbox", "Terminals"])
        #expect(PhoneTab.home.symbol == .home)
    }

    @Test func onlySettingsIsPresented() {
        let presented: [PhoneDestination] = [.account]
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
        #expect(PersonAvatar.initials("Maya Okafor") == "MO")
        #expect(PersonAvatar.initials("maya") == "M")
        #expect(PersonAvatar.initials("Maya van der Berg") == "MV")
        #expect(PersonAvatar.initials("") == "")
    }
}
