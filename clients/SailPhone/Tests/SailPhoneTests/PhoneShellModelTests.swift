import Foundation
import Observation
import SailAPI
@testable import SailPhoneShell
import Testing
import SailPhoneShellDemo

@MainActor
struct PhoneShellModelTests {
    private let me = FakeShell.me
    private var sail: String { me.channels[0].id }

    private func signedIn() -> PhoneShellModel {
        PhoneShellModel(phase: .signedIn(me))
    }

    private func defaults() -> UserDefaults {
        let name = "phone.shell.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func thread(_ id: String, _ title: String = "A thread") -> Recent {
        Recent(kind: .thread, place: id, title: title, subtitle: "# sail")
    }

    // MARK: The drawer's Recents

    @Test func showMoreHoldsWhileTheDrawerIsOutAndFoldsAgainOnceItIsPutAway() {
        let model = signedIn()
        model.openDrawer()
        model.unfoldRecents()
        #expect(model.recentsUnfolded)
        model.openDrawer()
        #expect(model.recentsUnfolded)
        model.closeDrawer()
        #expect(!model.recentsUnfolded)
        model.openDrawer()
        model.unfoldRecents()
        model.select(.inbox)
        #expect(!model.recentsUnfolded, "a place chosen puts the drawer away, and folds Recents with it")
        model.openDrawer()
        model.unfoldRecents()
        model.setDrawer(open: false)
        #expect(!model.recentsUnfolded)
    }

    // MARK: The thread looked at

    @Test func theThreadOnTopIsTheOneLookedAt() {
        let model = signedIn()
        #expect(model.visibleThread == nil)
        model.select(.thread("t-1"))
        #expect(model.visibleThread == "t-1")
        model.push(.subthread("t-2"))
        #expect(model.visibleThread == "t-2")
        model.openDrawer()
        #expect(model.visibleThread == "t-2", "the drawer leaves the page's words drawn")
        model.openSettings()
        #expect(model.visibleThread == nil, "Settings covers the page")
        model.dismissPresented()
        #expect(model.visibleThread == "t-2")
        model.selectTab(.inbox)
        #expect(model.visibleThread == nil)
    }

    @Test func aNewThreadBeingWrittenLooksAtNoThread() {
        let model = signedIn()
        model.select(.thread("t-1"))
        model.push(.newThread(channel: sail))
        #expect(model.visibleThread == nil)
        model.pop(.newThread(channel: sail))
        #expect(model.visibleThread == "t-1")
        model.signOut()
        #expect(model.visibleThread == nil)
    }

    // MARK: The shell's start

    @Test func startsSignedOutAtHomeWithTheDrawerShut() {
        let model = PhoneShellModel()
        #expect(model.me == nil)
        #expect(model.tab == .home)
        #expect(model.selection == .home)
        #expect(!model.isDrawerOpen)
    }

    @Test func nothingIsChosenOrOpenedWhileSignedOut() {
        let model = PhoneShellModel()
        model.select(.terminals)
        model.push(.thread("t"))
        model.openDrawer()
        #expect(model.tab == .home && model.path(of: .home).isEmpty)
        #expect(!model.isDrawerOpen)
    }

    // MARK: Tabs and paths

    @Test func aTabsRootChosenShowsThatTabAtItsRoot() {
        let model = signedIn()
        model.select(.terminals)
        #expect(model.tab == .terminals)
        #expect(model.selection == .terminals)
        model.select(.inbox)
        #expect(model.tab == .inbox)
        model.select(.home)
        #expect(model.tab == .home && model.selection == .home)
    }

    @Test func aThreadOpenedFromHomeIsTheOnlyPageOverHome() {
        let model = signedIn()
        model.select(.thread("t-1"))
        #expect(model.tab == .home)
        #expect(model.path(of: .home) == [.thread("t-1")])
        #expect(model.selection == .thread("t-1"))
    }

    @Test func aTerminalIsAPageOverTheTerminalsTab() {
        let model = signedIn()
        model.select(.terminal("x"))
        #expect(model.tab == .terminals)
        #expect(model.path(of: .terminals) == [.terminal("x")])
    }

    @Test func aPushLandsOnTheTabNamedAndOnTheTabShownWhereNoneIsNamed() {
        let model = signedIn()
        model.select(.inbox)
        model.push(.thread("t-1"))
        #expect(model.path(of: .inbox) == [.thread("t-1")])
        model.push(.subthread("t-2"), on: .terminals)
        #expect(model.path(of: .terminals) == [.subthread("t-2")])
        #expect(model.path(of: .home).isEmpty)
        model.push(.thread("t-1"))
        #expect(model.path(of: .inbox) == [.thread("t-1")], "a page already on top is not pushed again")
    }

    @Test func choosingTheThreadAlreadyOpenPopsWhatIsPushedOverIt() {
        let model = signedIn()
        model.select(.thread("t-1"))
        model.push(.subthread("t-2"))
        #expect(model.selection == .subthread("t-2"))
        model.select(.thread("t-1"))
        #expect(model.path(of: .home) == [.thread("t-1")])
    }

    @Test func aSubthreadThenTheParentFromRecentLandsOnTheParent() {
        let model = signedIn()
        model.select(.thread("t-1"))
        model.push(.subthread("t-2"))
        model.remember(thread("t-1"))
        model.openDrawer()
        model.select(model.recents[0].destination)
        #expect(model.tab == .home)
        #expect(model.path(of: .home) == [.thread("t-1")])
        #expect(!model.isDrawerOpen)
    }

    @Test func aPlaceOfRecentSwitchesToItsTabAndMakesItThePath() {
        let model = signedIn()
        model.select(.inbox)
        model.remember(Recent(kind: .terminal, place: "x", title: "claude", subtitle: "Terminal · sail-main"))
        model.remember(thread("t-1"))
        model.select(model.recents[1].destination)
        #expect(model.tab == .terminals && model.path(of: .terminals) == [.terminal("x")])
        model.select(model.recents[0].destination)
        #expect(model.tab == .home && model.path(of: .home) == [.thread("t-1")])
    }

    @Test func theTabShownTwiceComesBackToItsRoot() {
        let model = signedIn()
        model.select(.inbox)
        model.push(.thread("t-1"))
        model.selectTab(.inbox)
        #expect(model.path(of: .inbox).isEmpty)
        model.push(.thread("t-1"))
        model.selectTab(.home)
        #expect(model.tab == .home)
        #expect(model.path(of: .inbox) == [.thread("t-1")], "another tab keeps its pages")
    }

    @Test func aPageThatIsOnTopTakesItselfOffAndAnotherDoesNot() {
        let model = signedIn()
        model.select(.terminal("x"))
        model.pop(.terminal("y"))
        #expect(model.path(of: .terminals) == [.terminal("x")])
        model.pop(.terminal("x"))
        #expect(model.path(of: .terminals).isEmpty)
    }

    @Test func aStackReportingItsPathIsTheOneTruth() {
        let model = signedIn()
        model.select(.thread("t-1"))
        model.setPath([], of: .home)
        #expect(model.selection == .home)
    }

    @Test func theDrawerMayBeDrawnOutOnARootOnly() {
        let model = signedIn()
        #expect(model.canOpenDrawer)
        model.select(.thread("t-1"))
        #expect(!model.canOpenDrawer)
        model.selectTab(.inbox)
        #expect(model.canOpenDrawer)
    }

    // MARK: Presented pages

    @Test func settingsIsPresentedOverTheTabAndNotInItsPath() {
        let model = signedIn()
        model.select(.inbox)
        model.openDrawer()
        model.select(.account)
        #expect(model.presented == .account)
        #expect(model.tab == .inbox && model.path(of: .inbox).isEmpty)
        #expect(!model.isDrawerOpen)
        model.dismissPresented()
        #expect(model.presented == nil)
    }

    @Test func theirNameAtTheFootOpensSettingsAndPutsTheDrawerAway() {
        let model = signedIn()
        model.openDrawer()
        model.openSettings()
        #expect(model.presented == .settings)
        #expect(!model.isDrawerOpen)
        model.dismissPresented()
        model.select(.account)
        #expect(model.presented == .account, "Account, which a place may still ask for, is Settings on Account")
    }

    // MARK: The person's side

    @Test func aChannelThePersonIsNotInIsNotChosen() {
        let model = signedIn()
        model.select(.terminals)
        model.openDrawer()
        model.select(.channel("nowhere"))
        #expect(model.selection == .terminals)
        #expect(model.isDrawerOpen, "a refused choice leaves the drawer as it was")
    }

    @Test func aChannelLeftTakesItsPagesAwayAndAFresherMeKeepsThePlace() {
        let model = signedIn()
        model.select(.channel(sail))
        model.signedIn(Me(person: me.person, server: me.server, channels: me.channels, inboxOpen: 1))
        #expect(model.selection == .channel(sail))
        model.signedIn(Me(person: me.person, server: me.server, channels: [], inboxOpen: 0))
        #expect(model.selection == .home)
    }

    @Test func titlesNameThePage() {
        let model = signedIn()
        #expect(model.title == "Home")
        model.select(.terminals)
        #expect(model.title == "Terminals")
        model.select(.channel(sail))
        #expect(model.title == "# sail")
    }

    @Test func signingOutTakesWhatWasKeptForThePersonOffTheDevice() {
        let store = defaults()
        let model = PhoneShellModel(phase: .signedIn(me), defaults: store)
        model.keep(scope: "s1.maya")
        model.selectTab(.terminals)
        model.remember(thread("t-1"))
        #expect(store.data(forKey: Recents.key(scope: "s1.maya")) != nil && store.string(forKey: PhoneShellModel.tabKey(scope: "s1.maya")) != nil)
        model.signOut()
        #expect(store.data(forKey: Recents.key(scope: "s1.maya")) == nil && store.string(forKey: PhoneShellModel.tabKey(scope: "s1.maya")) == nil)
    }

    @Test func aSessionThatEndedKeepsWhatWasKeptForThePersonWhoComesBackAndLosesItToAnother() {
        let store = defaults()
        let model = PhoneShellModel(phase: .signedIn(me), defaults: store)
        model.keep(scope: "s1.maya")
        model.selectTab(.terminals)
        model.remember(thread("t-1"))
        model.signOut(forgetting: false)
        #expect(store.data(forKey: Recents.key(scope: "s1.maya")) != nil)
        model.signedIn(me)
        model.keep(scope: "s1.maya")
        #expect(model.recents.map(\.place) == ["t-1"] && model.tab == .terminals)
        model.signOut(forgetting: false)
        model.signedIn(me)
        model.keep(scope: "s1.noah")
        #expect(store.data(forKey: Recents.key(scope: "s1.maya")) == nil && store.string(forKey: PhoneShellModel.tabKey(scope: "s1.maya")) == nil)
    }

    @Test func searchesAreKeptForThePersonAtTheirServerNewestFirstAFewAndTakenOffAsTheySignOut() {
        let store = defaults()
        let model = PhoneShellModel(phase: .signedIn(me), defaults: store)
        model.keep(scope: "s1.maya")
        for index in 1 ... 10 { model.remember(search: "query \(index)") }
        model.remember(search: "  QUERY 9 ")
        model.remember(search: "   ")
        #expect(model.searches == ["QUERY 9", "query 10", "query 8", "query 7", "query 6", "query 5", "query 4", "query 3"])
        model.signedIn(me)
        model.keep(scope: "s1.noah")
        #expect(model.searches.isEmpty)
        model.keep(scope: "s1.maya")
        #expect(model.searches.first == "QUERY 9")
        model.signOut()
        #expect(model.searches.isEmpty && store.object(forKey: SearchRecents.key(scope: "s1.maya")) == nil)
    }

    @Test func aChannelsSearchOpensOnlyForAChannelOfThePersonsAndGoesWithIt() {
        let model = PhoneShellModel(phase: .signedIn(me))
        model.push(.search(channel: "nowhere"))
        #expect(model.path(of: .home).isEmpty)
        model.push(.search(channel: sail))
        model.push(.search(channel: nil))
        #expect(model.path(of: .home) == [.search(channel: sail), .search(channel: nil)])
        model.signedIn(Me(person: me.person, server: me.server, channels: [], inboxOpen: 0))
        #expect(model.path(of: .home).isEmpty)
    }

    @Test func clearingTheSearchesTakesThemOffTheDevice() {
        let store = defaults()
        let model = PhoneShellModel(phase: .signedIn(me), defaults: store)
        model.keep(scope: "s1.maya")
        model.remember(search: "northwind")
        #expect(store.stringArray(forKey: SearchRecents.key(scope: "s1.maya")) == ["northwind"])
        model.forgetSearches()
        #expect(model.searches.isEmpty && store.object(forKey: SearchRecents.key(scope: "s1.maya")) == nil)
    }

    @Test func signingOutResetsEverythingButWhatIsKeptForThePerson() {
        let model = PhoneShellModel(phase: .signedIn(me), defaults: defaults())
        model.keep(scope: "s.p")
        model.select(.thread("t-1"))
        model.remember(thread("t-1"))
        model.select(.account)
        model.openDrawer()
        model.signOut()
        #expect(model.me == nil && model.tab == .home && model.presented == nil && model.recents.isEmpty)
        #expect(!model.isDrawerOpen)
    }

    @Test func theDrawerOpensAndShuts() {
        let model = signedIn()
        model.setDrawer(open: true)
        #expect(model.isDrawerOpen)
        model.setDrawer(open: false)
        #expect(!model.isDrawerOpen)
    }

    // MARK: A regular width

    @Test func aRegularWidthShowsTheFirstPageOfTheTabAsItsDetailAndTheRestPushedOverIt() {
        let model = signedIn()
        model.select(.thread("t-1"))
        model.push(.subthread("t-2"))
        #expect(model.firstPage == .thread("t-1") && model.pushedOverFirst == [.subthread("t-2")])
        model.setPushedOverFirst([])
        #expect(model.path(of: .home) == [.thread("t-1")])
        model.select(.inbox)
        model.show(.thread("t-3"), on: .inbox)
        model.push(.subthread("t-4"))
        #expect(model.firstPage == .thread("t-3") && model.pushedOverFirst == [.subthread("t-4")])
        #expect(model.pinning == .inbox)
    }

    @Test func aRegularWidthGivesHomeWithNothingOpenWayToTheInboxWithoutKeepingItAndCompactGetsHomeBack() {
        let store = defaults()
        let model = PhoneShellModel(phase: .signedIn(me), defaults: store)
        model.keep(scope: "s1.maya")
        model.settleForRegular()
        #expect(model.tab == .inbox)
        #expect(store.string(forKey: PhoneShellModel.tabKey(scope: "s1.maya")) == nil, "the width's choice is not the person's")
        model.settleForCompact()
        #expect(model.tab == .home)
        model.settleForRegular()
        model.selectTab(.terminals)
        model.settleForCompact()
        #expect(model.tab == .terminals, "a tab the person chose stays")
        model.select(.thread("t-1"))
        model.settleForRegular()
        #expect(model.tab == .home, "a thread open is a page of Home")
    }

    @Test func aWidthChangeCarriesAnOpenThreadOrTerminalAcrossWithExactlyOnePageOnTop() {
        let model = signedIn()
        for (tab, page) in [(PhoneTab.inbox, PhoneDestination.thread("t-1")), (.terminals, .terminal("x"))] {
            model.selectTab(tab)
            model.show(page, on: tab)
            for _ in 0 ..< 2 {
                // The same path is the compact stack's pushed page and the regular detail's first page.
                #expect(model.path(of: tab) == [page] && model.firstPage == page)
                let onTop = PhoneTab.allCases.flatMap { tab in model.path(of: tab).map { model.isOnTop($0, in: tab) } }.filter { $0 }
                #expect(onTop.count == 1)
                model.settleForRegular()
                model.settleForCompact()
            }
        }
    }

    @Test func backFromASubthreadPushedOverAThreadBesideTheListLeavesTheParentOnTop() {
        let model = signedIn()
        model.selectTab(.inbox)
        model.show(.thread("a"), on: .inbox)
        model.push(.subthread("b"))
        #expect(!model.isOnTop(.thread("a"), in: .inbox) && model.isOnTop(.subthread("b"), in: .inbox))
        model.setPushedOverFirst([])
        #expect(model.isOnTop(.thread("a"), in: .inbox))
    }

    // MARK: Choosing a tab's root

    @Test func aRootChosenThatIsNotTheTabShownShowsThatTabWithItsPageAndTheTabShownPopsToItsRoot() {
        let model = signedIn()
        model.selectTab(.inbox)
        model.show(.thread("a"), on: .inbox)
        model.selectTab(.terminals)
        model.select(.inbox)
        #expect(model.tab == .inbox && model.path(of: .inbox) == [.thread("a")], "a tab switch keeps what the tab had open")
        model.select(.inbox)
        #expect(model.path(of: .inbox).isEmpty, "the tab already shown comes back to its root")
    }

    // MARK: A path holds a page once

    @Test func aPagePushedThatIsAlreadyInThePathGoesBackToIt() {
        let model = signedIn()
        model.select(.thread("a"))
        model.push(.subthread("b"))
        model.push(.thread("a"))
        #expect(model.path(of: .home) == [.thread("a")])
        model.push(.subthread("b"))
        model.push(.subthread("c"))
        model.push(.subthread("b"))
        #expect(model.path(of: .home) == [.thread("a"), .subthread("b")])
    }

    // MARK: Presented pages

    @Test func choosingAPageDismissesWhatIsPresented() {
        let model = signedIn()
        model.select(.account)
        #expect(model.presented != nil)
        model.select(.thread("t-new"))
        #expect(model.presented == nil && model.path(of: .home) == [.thread("t-new")])
        model.select(.account)
        model.select(.inbox)
        #expect(model.presented == nil)
    }

    @Test func whileANewThreadIsBeingWrittenThePageUnderItIsNotOnTop() {
        let model = signedIn()
        model.select(.thread("a"))
        model.push(.newThread(channel: nil))
        #expect(!model.isOnTop(.thread("a"), in: .home))
        model.pop(.newThread(channel: nil))
        #expect(model.isOnTop(.thread("a"), in: .home))
        model.select(.account)
        #expect(model.isOnTop(.thread("a"), in: .home), "Settings does not use the store")
    }

    // MARK: What is kept

    @Test func recentsAreNewestFirstOneToAPlaceAndCappedAtEight() {
        let model = signedIn()
        for number in 1...10 { model.remember(thread("t-\(number)", "Thread \(number)")) }
        #expect(model.recents.count == Recents.cap)
        #expect(model.recents.first?.place == "t-10")
        #expect(model.recents.last?.place == "t-3")
        model.remember(thread("t-5", "Renamed"))
        #expect(model.recents.first?.title == "Renamed")
        #expect(model.recents.count == Recents.cap)
        #expect(model.recents.filter { $0.place == "t-5" }.count == 1)
    }

    @Test func aThreadAndATerminalOfTheSameIdAreTwoPlaces() {
        let model = signedIn()
        model.remember(thread("x"))
        model.remember(Recent(kind: .terminal, place: "x", title: "claude", subtitle: "Terminal"))
        #expect(model.recents.count == 2)
    }

    @Test func recentsAreKeptPerServerAndPerson() {
        let store = defaults()
        let model = PhoneShellModel(phase: .signedIn(me), defaults: store)
        model.keep(scope: "s1.maya")
        model.remember(thread("t-1"))
        model.keep(scope: "s1.noah")
        #expect(model.recents.isEmpty)
        model.remember(thread("t-2"))
        model.keep(scope: "s1.maya")
        #expect(model.recents.map(\.place) == ["t-1"])
        let again = PhoneShellModel(phase: .signedIn(me), defaults: store)
        again.keep(scope: "s1.noah")
        #expect(again.recents.map(\.place) == ["t-2"])
    }

    @Test func theTabLastShownIsRestoredForThePersonAndForNoOneElse() {
        let store = defaults()
        let model = PhoneShellModel(phase: .signedIn(me), defaults: store)
        model.keep(scope: "s1.maya")
        model.selectTab(.terminals)
        let again = PhoneShellModel(phase: .signedIn(me), defaults: store)
        again.keep(scope: "s1.maya")
        #expect(again.tab == .terminals)
        let other = PhoneShellModel(phase: .signedIn(me), defaults: store)
        other.keep(scope: "s1.noah")
        #expect(other.tab == .home)
    }

    @Test func aScopeAlreadyHeldChangesNothing() {
        let model = PhoneShellModel(phase: .signedIn(me), defaults: defaults())
        model.keep(scope: "s1.maya")
        model.selectTab(.inbox)
        model.keep(scope: "s1.maya")
        #expect(model.tab == .inbox)
    }

    @Test func nothingIsWrittenWithoutDefaults() {
        let model = signedIn()
        model.keep(scope: "s1.nodefaults")
        model.remember(thread("t-1"))
        model.selectTab(.inbox)
        #expect(model.recents.count == 1, "it is held while the app runs")
        #expect(UserDefaults.standard.data(forKey: Recents.key(scope: "s1.nodefaults")) == nil)
        #expect(UserDefaults.standard.string(forKey: PhoneShellModel.tabKey(scope: "s1.nodefaults")) == nil)
    }
}

@MainActor
struct PhoneShellOnTopTests {
    private func model() -> PhoneShellModel {
        PhoneShellModel(phase: .signedIn(FakeShell.me))
    }

    @Test func aThreadUnderHomeAndAnotherUnderTheInboxAreNeverBothOnTop() {
        let model = model()
        model.push(.thread("home"), on: .home)
        model.push(.thread("inbox"), on: .inbox)
        #expect(model.tab == .home)
        #expect(model.isOnTop(.thread("home"), in: .home))
        #expect(!model.isOnTop(.thread("inbox"), in: .inbox))
        model.selectTab(.inbox)
        #expect(!model.isOnTop(.thread("home"), in: .home))
        #expect(model.isOnTop(.thread("inbox"), in: .inbox))
    }

    @Test func aSubthreadPushedCoversItsParentAndPoppingGivesItBack() {
        let model = model()
        model.select(.thread("a"))
        model.push(.subthread("b"))
        #expect(!model.isOnTop(.thread("a"), in: .home))
        #expect(model.isOnTop(.subthread("b"), in: .home))
        model.pop(.subthread("b"))
        #expect(model.isOnTop(.thread("a"), in: .home))
    }

    @Test func aThreadChosenFromRecentThatIsTheRootPopsAndIsOnTop() {
        let model = model()
        model.select(.thread("a"))
        model.push(.subthread("b"))
        model.select(.thread("a"))
        #expect(model.isOnTop(.thread("a"), in: .home))
        #expect(!model.isOnTop(.subthread("b"), in: .home))
    }

    @Test func aDrawerOrASheetOverTheAppDoesNotChangeWhatIsOnTop() {
        let model = model()
        model.select(.thread("a"))
        model.openDrawer()
        #expect(model.isOnTop(.thread("a"), in: .home))
        model.select(.account)
        #expect(model.isOnTop(.thread("a"), in: .home))
    }
}

@MainActor
struct PhoneShellObservationTests {
    @Test func aPagePushedIsSeenByWhatReadsThePath() async {
        let model = PhoneShellModel(phase: .signedIn(FakeShell.me))
        let told = Told()
        withObservationTracking { _ = model.path(of: .inbox) } onChange: { told.set() }
        model.push(.thread("t-1"), on: .inbox)
        #expect(told.value)
    }
}

private final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool { lock.withLock { flag } }

    func set() {
        lock.withLock { flag = true }
    }
}
