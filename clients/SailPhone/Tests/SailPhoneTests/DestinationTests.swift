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

    @Test func initialsAreTheFirstLettersOfTheFirstTwoWords() {
        #expect(PersonAvatar.initials("Maya Okafor") == "MO")
        #expect(PersonAvatar.initials("maya") == "M")
        #expect(PersonAvatar.initials("Maya van der Berg") == "MV")
        #expect(PersonAvatar.initials("") == "")
    }
}
