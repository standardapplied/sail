@testable import SailPhoneShell
import SailTouchLook
import Testing

struct RegularLayoutTests {
    @Test func aListPageFoldsTheColumnAwayInAWindowTooNarrowForThree() {
        #expect(!RegularLayout.pinsSideColumn(for: .inbox, width: 744))
        #expect(!RegularLayout.pinsSideColumn(for: .terminals, width: 920))
        #expect(!RegularLayout.pinsSideColumn(for: .inbox, width: 999))
    }

    @Test func aListPageHasTheColumnBesideItInAWindowThatHoldsThree() {
        #expect(RegularLayout.pinsSideColumn(for: .inbox, width: 1000))
        #expect(RegularLayout.pinsSideColumn(for: .terminals, width: 1194))
    }

    @Test func everyOtherPageHasTheColumnBesideItAtAnyRegularWidth() {
        for destination in [PhoneDestination.channel("c"), .thread("t"), .account, .newThread(channel: nil)] {
            #expect(RegularLayout.pinsSideColumn(for: destination, width: 744))
            #expect(RegularLayout.pinsSideColumn(for: destination, width: 920))
        }
    }

    @Test func theColumnIsTheSidebarsUsualWidthAndLeavesRoomInANarrowWindow() {
        #expect(RegularLayout.sideWidth(window: 1194) == 320)
        #expect(RegularLayout.sideWidth(window: 744) == 297)
        #expect(RegularLayout.sideWidth(window: 600) == 280)
    }

    @Test func aListPageSplitsFromTheNarrowestWidthAndItsListIsTheLeftHalf() {
        #expect(!PageSplit.splits(width: 639))
        #expect(PageSplit.splits(width: 640))
        #expect(PageSplit.listWidth(page: 920) == 460)
        #expect(PageSplit.listWidth(page: 744) == 372)
        #expect(PageSplit.listWidth(page: 833) == 416)
    }
}
