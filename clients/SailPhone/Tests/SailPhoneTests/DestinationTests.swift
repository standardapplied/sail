import SailDesign
@testable import SailPhoneShell
import Testing

struct DestinationTests {
    @Test func theSideColumnListsInboxThenTerminals() {
        #expect(PhoneDestination.listed == [.inbox, .terminals])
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

    @Test func onlySettingsAndANewThreadArePresented() {
        let presented: [PhoneDestination] = [.account, .newThread(channel: nil)]
        let pages: [PhoneDestination] = [.home, .inbox, .terminals, .channel("c"), .thread("t"), .subthread("t"), .terminal("x")]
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
