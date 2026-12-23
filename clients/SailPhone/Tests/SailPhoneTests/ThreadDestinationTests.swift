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

    @Test func aNewThreadIsAPageOfHomeInAChannelThePersonIsInOrInNone() {
        let model = model()
        model.select(.thread("t-1"))
        model.select(.newThread(channel: nil))
        #expect(model.presented == nil)
        #expect(model.tab == .home && model.path(of: .home) == [.newThread(channel: nil)])
        model.select(.newThread(channel: "c-infra"))
        #expect(model.path(of: .home) == [.newThread(channel: "c-infra")])
        model.select(.newThread(channel: "not-mine"))
        #expect(model.path(of: .home) == [.newThread(channel: "c-infra")])
    }

    @Test func aNewThreadFromAChannelIsPushedOverItAndItsBackGoesThere() {
        let model = model()
        model.select(.channel("c-infra"))
        model.push(.newThread(channel: "c-infra"))
        #expect(model.presented == nil)
        #expect(model.path(of: .home) == [.channel("c-infra"), .newThread(channel: "c-infra")])
        #expect(model.isOnTop(.newThread(channel: "c-infra"), in: .home))
        #expect(!model.isOnTop(.channel("c-infra"), in: .home))
    }

    @Test func aStartedThreadTakesTheNewThreadsPlaceSoBackGoesWhereThePersonWasBefore() {
        let model = model()
        model.select(.channel("c-infra"))
        model.push(.newThread(channel: "c-infra"))
        model.replace(.newThread(channel: "c-infra"), with: .thread("t-new"))
        #expect(model.path(of: .home) == [.channel("c-infra"), .thread("t-new")])
        #expect(model.visibleThread == "t-new")
        model.pop(.thread("t-new"))
        #expect(model.selection == .channel("c-infra"))
    }

    @Test func aStartedThreadTakesTheNewThreadsPlaceWhileAnotherTabIsShown() {
        let model = model()
        model.select(.channel("c-infra"))
        model.push(.newThread(channel: "c-infra"))
        model.selectTab(.inbox)
        #expect(model.holds(.newThread(channel: "c-infra")))
        model.replace(.newThread(channel: "c-infra"), with: .thread("t-new"))
        #expect(model.tab == .inbox && model.path(of: .inbox).isEmpty)
        #expect(model.path(of: .home) == [.channel("c-infra"), .thread("t-new")])
        #expect(!model.holds(.newThread(channel: "c-infra")))
    }

    @Test func aNewThreadNoLongerOnTopIsNotReplaced() {
        let model = model()
        model.select(.channel("c-infra"))
        model.push(.newThread(channel: "c-infra"))
        model.pop(.newThread(channel: "c-infra"))
        #expect(!model.holds(.newThread(channel: "c-infra")))
        model.replace(.newThread(channel: "c-infra"), with: .thread("t-new"))
        #expect(model.path(of: .home) == [.channel("c-infra")])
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
