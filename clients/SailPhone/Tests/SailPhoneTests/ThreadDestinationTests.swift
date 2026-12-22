import SailAPI
import Testing
@testable import SailPhoneShell
import SailPhoneShellDemo

@MainActor
struct ThreadDestinationTests {
    private func model() -> PhoneShellModel {
        PhoneShellModel(phase: .signedIn(FakeShell.me))
    }

    @Test func aThreadIsAPlaceTheShellShowsWithoutKnowingIt() {
        let model = model()
        model.select(.thread("t-1"))
        #expect(model.selection == .thread("t-1"))
        model.select(.channel("c-sail"))
        #expect(model.selection == .channel("c-sail"))
    }

    @Test func aNewThreadIsPresentedInAChannelThePersonIsInOrInNoneAndLeavesThePageAsItWas() {
        let model = model()
        model.select(.thread("t-1"))
        model.select(.newThread(channel: nil))
        #expect(model.presented == .newThread(channel: nil))
        #expect(model.selection == .thread("t-1"))
        model.select(.newThread(channel: "c-infra"))
        #expect(model.presented == .newThread(channel: "c-infra"))
        model.select(.newThread(channel: "not-mine"))
        #expect(model.presented == .newThread(channel: "c-infra"))
    }

    @Test func choosingAThreadPutsTheDrawerAway() {
        let model = model()
        model.openDrawer()
        model.select(.thread("t-1"))
        #expect(!model.isDrawerOpen)
    }

    @Test func aThreadStaysWhenThePersonIsReadAgain() {
        let model = model()
        model.select(.thread("t-1"))
        model.signedIn(FakeShell.me)
        #expect(model.selection == .thread("t-1"))
    }

    @Test func theNewPlacesHaveWordsAndSymbols() {
        #expect(PhoneDestination.thread("t").title == "Thread")
        #expect(PhoneDestination.newThread(channel: nil).title == "New thread")
        #expect(!PhoneDestination.thread("t").symbol.rawValue.isEmpty)
    }
}
