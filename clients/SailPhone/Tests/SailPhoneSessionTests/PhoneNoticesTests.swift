import Foundation
import SailAPI
import SailKitTestSupport
import SailPhoneShell
import Testing
@testable import SailPhoneSession
import SailPhoneShellDemo

/// The phone's notifications: the permission, the token, a silent push, a tap and a button, and a notification while the app is in front.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct PhoneNoticesTests {
    private static let token = Data((0 ..< 32).map { UInt8($0 * 8) })
    private static let thread = "00000000-0000-7000-8000-000000000101"

    private final class Host: PushHost {
        var viewedThread: String?
        let client: SailClient?

        init(client: SailClient?) {
            self.client = client
        }

        func signedInClient() async -> SailClient? { client }
    }

    @MainActor
    private final class Time {
        var now = ContinuousClock.now
    }

    private struct Bench {
        let desk = StreamDesk()
        let time = Time()
        let center = FakeNoticeCenter()
        let shell: PhoneShellModel
        let notices: PhoneNotices
        let host: Host

        @MainActor
        init(signedIn: Bool = true, environment: PushEnvironment? = .development, hostClient: Bool = true) {
            shell = signedIn ? PhoneShellModel(phase: .signedIn(FakeShell.me)) : PhoneShellModel()
            let desk = desk
            let client = SailClient(transport: desk, token: "tok")
            let registration = DeviceRegistration(id: "iphone", app: "sh.standardapplied.sail", environment: environment)
            let time = time
            notices = PhoneNotices(center: center, registration: registration, badge: IconBadge(center: center), shell: shell, now: { time.now })
            host = Host(client: hostClient ? client : nil)
            notices.host = host
        }

        var client: SailClient { SailClient(transport: desk, token: "tok") }
    }

    // MARK: The permission and the token

    @Test func theCategoriesAreTheSystemsFromTheStart() {
        let bench = Bench()
        #expect(bench.center.categories == PushCategory.all)
    }

    @Test func thePersonIsAskedOnceAfterSigningInAndThePhoneAsksForATokenIfTheyAllow() async throws {
        let bench = Bench()
        #expect(bench.center.asked == 0, "asked before anyone signed in")
        bench.notices.personReady(client: bench.client, scope: "s.ada")
        #expect(await Support.eventually { bench.center.remoteAsked == 1 })
        bench.notices.personReady(client: bench.client, scope: "s.ada")
        bench.notices.personReady(client: bench.client, scope: "s.bob")
        await bench.notices.settled()
        #expect(bench.center.asked == 1 && bench.center.remoteAsked == 1)
    }

    @Test func aPersonWhoRefusesIsNotAskedForATokenOrAskedAgain() async throws {
        let bench = Bench()
        bench.center.grants = false
        bench.notices.personReady(client: bench.client, scope: "s.ada")
        await bench.notices.settled()
        #expect(bench.center.asked == 1 && bench.center.remoteAsked == 0)
        let again = Bench()
        again.center.permissionNow = .denied
        again.notices.personReady(client: again.client, scope: "s.ada")
        await again.notices.settled()
        #expect(again.center.asked == 0 && again.center.remoteAsked == 0)
    }

    @Test func aPersonWhoAlreadyAllowedIsNotAskedButTheTokenIsAskedFor() async throws {
        let bench = Bench()
        bench.center.permissionNow = .allowed
        bench.notices.personReady(client: bench.client, scope: "s.ada")
        #expect(await Support.eventually { bench.center.remoteAsked == 1 })
        #expect(bench.center.asked == 0)
    }

    @Test func aBuildWithNoPushEntitlementAsksForNothingAndShowsNoPrompt() async throws {
        let bench = Bench(environment: nil)
        #expect(bench.center.permissionNow == .notDetermined)
        bench.notices.personReady(client: bench.client, scope: "s.ada")
        await bench.notices.settled()
        #expect(bench.center.asked == 0 && bench.center.remoteAsked == 0 && bench.center.posted.isEmpty, "a prompt would have been shown")
        bench.notices.tokenArrived(Self.token)
        bench.notices.cameToFront()
        await bench.notices.settled()
        #expect(bench.desk.asked.count == 0 && bench.center.asked == 0 && bench.center.remoteAsked == 0)
    }

    @Test func theTokenIsRegisteredAsLowercaseHexForThePersonSignedIn() async throws {
        let bench = Bench()
        bench.notices.tokenArrived(Self.token)
        bench.notices.personReady(client: bench.client, scope: "s.ada")
        let asked = try #require(await bench.desk.asked.next())
        let sent = try sentObject(asked)
        #expect(sent["token"] as? String == "0008101820283038404850586068707880889098a0a8b0b8c0c8d0d8e0e8f0f8" && sent["environment"] as? String == "development")
        #expect(asked.line == "PUT /v1/me/devices/iphone")
        asked.reply(.failure(.unreachable("down")))
    }

    @Test func signingOutRemovesThePhoneAndAnEndedSessionDoesNot() async throws {
        let bench = Bench()
        bench.notices.personLeft(removing: bench.client)
        let removed = try #require(await bench.desk.asked.next())
        #expect(removed.line == "DELETE /v1/me/devices/iphone")
        removed.answer(HTTPResponse(status: 204, headers: [:], body: Data()))
        bench.notices.personLeft(removing: nil)
        await bench.notices.settled()
        #expect(bench.desk.asked.count == 0)
    }

    // MARK: A person leaving

    @Test func aPersonWhoSignsOutTakesTheirAlertsTheTokenAndAnyPendingTapWithThem() async throws {
        let bench = Bench()
        bench.center.permissionNow = .allowed
        bench.notices.personReady(client: bench.client, scope: "s.ada")
        await bench.notices.settled()
        #expect(bench.center.remoteAsked == 1)
        bench.center.held = [try PushGoldens.notice("approval"), DeliveredNotice(identifier: "not-sails", payload: nil)]
        bench.notices.personLeft(removing: bench.client)
        try #require(await bench.desk.asked.next()).answer(HTTPResponse(status: 204, headers: [:], body: Data()))
        await bench.notices.settled()
        #expect(bench.center.remoteTakenBack == 1 && bench.center.removed == ["inbox:00000000-0000-7000-8000-000000000100"])
        bench.notices.personReady(client: bench.client, scope: "s.bob")
        await bench.notices.settled()
        #expect(bench.center.remoteAsked == 2, "the next person's phone asks for a token again")
    }

    @Test func aTapMadeWhileSignedOutLandsNoOneOnThePreviousPersonsThread() async throws {
        let bench = Bench(signedIn: false)
        await bench.notices.tapped(PushTap(.open, payload: try PushGoldens.decoded("mention")))
        bench.notices.personLeft(removing: nil)
        await bench.notices.settled()
        bench.shell.signedIn(FakeShell.me)
        bench.notices.shellReady()
        #expect(bench.shell.selection == .home)
    }

    // MARK: A silent push

    @Test func aWithdrawalTakesTheAlertOffTheScreenAndSetsTheBadge() async throws {
        let bench = Bench()
        bench.center.held = [try PushGoldens.notice("approval"), try PushGoldens.notice("terminal-attention")]
        await bench.notices.received(try PushGoldens.decoded("withdraw"))
        #expect(bench.center.removed == ["inbox:00000000-0000-7000-8000-000000000100"])
        await bench.notices.received(PushPayload(kind: .withdraw, inboxID: "x", badge: 4))
        #expect(await Support.eventually { bench.center.badges == [1, 4] }, "a push's count is set whatever the icon was last told")
    }

    @Test func anAlertIsNoWithdrawal() async throws {
        let bench = Bench()
        bench.center.held = [try PushGoldens.notice("approval")]
        await bench.notices.received(try PushGoldens.decoded("approval"))
        #expect(bench.center.removed.isEmpty && bench.center.badges.isEmpty)
    }

    // MARK: In front

    @Test func aNotificationForTheThreadLookedAtIsNotShown() throws {
        let bench = Bench()
        bench.host.viewedThread = Self.thread
        #expect(!bench.notices.shows(try PushGoldens.decoded("approval")))
        #expect(bench.notices.shows(PushPayload(kind: .mention, threadID: "another")))
        bench.host.viewedThread = nil
        #expect(bench.notices.shows(try PushGoldens.decoded("approval")))
        #expect(bench.notices.shows(PushPayload(kind: .waits)))
    }

    // MARK: A tap

    @Test func aTapOpensTheThread() async throws {
        let bench = Bench()
        await bench.notices.tapped(PushTap(.open, payload: try PushGoldens.decoded("mention")))
        #expect(bench.shell.selection == .thread(Self.thread) && bench.shell.tab == .home)
    }

    @Test func aTapOnATerminalOpensItInTerminals() async throws {
        let bench = Bench()
        await bench.notices.tapped(PushTap(.open, payload: try PushGoldens.decoded("terminal-attention")))
        #expect(bench.shell.selection == .terminal("\(Self.thread)/app-claude") && bench.shell.tab == .terminals)
    }

    @Test func aTapWithNoThreadOpensTheInbox() async {
        let bench = Bench()
        await bench.notices.tapped(PushTap(.open, payload: PushPayload(kind: .waits)))
        #expect(bench.shell.selection == .inbox && bench.shell.tab == .inbox)
    }

    @Test func aTapThatLaunchedTheAppLandsOnceTheShellShowsSomeoneAndOnlyOnce() async throws {
        let bench = Bench(signedIn: false)
        await bench.notices.tapped(PushTap(.open, payload: try PushGoldens.decoded("mention")))
        #expect(bench.shell.selection == .home)
        bench.shell.signedIn(FakeShell.me)
        bench.notices.shellReady()
        #expect(bench.shell.selection == .thread(Self.thread))
        bench.shell.select(.inbox)
        bench.notices.shellReady()
        #expect(bench.shell.selection == .inbox)
    }

    // MARK: A button

    @Test(arguments: [("allow", "allow"), ("allow_always", "allow_always"), ("deny", "deny")])
    func aButtonAnswersTheAskAsTheInboxDoes(button: String, decision: String) async throws {
        let bench = Bench()
        let payload = try PushGoldens.decoded("approval")
        let pressing = Task { await bench.notices.tapped(PushTap(.button(button), payload: payload)) }
        let asked = try #require(await bench.desk.asked.next())
        #expect(asked.line == "POST /v1/threads/\(Self.thread)/messages/\(Self.thread)%2E2:answer")
        let sent = try sentObject(asked)
        #expect(sent["decision"] as? String == decision && sent["client_id"] is String && sent["message"] == nil)
        asked.answer(try Wire.answer("ask-answered", in: "wire-next", seq: 1))
        await pressing.value
        #expect(bench.center.posted.isEmpty)
    }

    @Test func aButtonThatCouldNotBeSentSaysSoAndOpensTheThread() async throws {
        let bench = Bench()
        let payload = try PushGoldens.decoded("approval")
        let pressing = Task { await bench.notices.tapped(PushTap(.button("allow"), payload: payload)) }
        try #require(await bench.desk.asked.next()).reply(.failure(.unreachable("down")))
        await pressing.value
        #expect(bench.center.posted == [LocalNotice(title: "Could not send your answer", body: "Open the thread to answer it.", threadID: Self.thread)])
        let local = bench.center.posted[0]
        let thread = try #require(local.threadID)
        let opened = try #require(PushPayload(userInfo: ["sail": ["kind": "local", "thread_id": thread]]))
        #expect(opened.destination == .thread(Self.thread))
    }

    @Test func aButtonWithNoOneSignedInSaysSoToo() async throws {
        let bench = Bench(hostClient: false)
        await bench.notices.tapped(PushTap(.button("deny"), payload: try PushGoldens.decoded("approval")))
        #expect(bench.center.posted.count == 1 && bench.desk.asked.count == 0)
    }

    @Test func aButtonTheAskDoesNotOfferWritesNothingAndOpensTheThread() async throws {
        let bench = Bench()
        await bench.notices.tapped(PushTap(.button("allow_always"), payload: try PushGoldens.decoded("ask-choices")))
        #expect(bench.desk.asked.count == 0 && bench.center.posted.isEmpty && bench.shell.selection == .thread(Self.thread))
    }

    // MARK: What the server took back, found on coming to the front

    @Test func anAlertOfAnItemNoLongerOpenIsTakenOffTheScreenWhenTheAppComesToTheFront() async throws {
        let bench = Bench()
        bench.center.held = [try PushGoldens.notice("approval"), try PushGoldens.notice("mention")]
        bench.notices.cameToFront()
        let asked = try #require(await bench.desk.asked.next())
        #expect(asked.line == "GET /v1/inbox?limit=\(PhoneNotices.reconcileLimit)")
        asked.answer(try Wire.answer("inbox", seq: 1) { $0["items"] = [] })
        await bench.notices.settled()
        #expect(bench.center.removed.count == 2)
    }

    @Test func theInboxIsReadAtMostOnceInHalfAMinute() async throws {
        let bench = Bench()
        bench.center.held = [try PushGoldens.notice("approval")]
        bench.notices.cameToFront()
        try #require(await bench.desk.asked.next()).answer(try Wire.answer("inbox", seq: 1) { $0["items"] = [] })
        await bench.notices.settled()
        bench.notices.cameToFront()
        await bench.notices.settled()
        #expect(bench.desk.asked.count == 0)
        bench.time.now += .seconds(31)
        bench.notices.cameToFront()
        try #require(await bench.desk.asked.next()).answer(try Wire.answer("inbox", seq: 2) { $0["items"] = [] })
        await bench.notices.settled()
    }

    @Test func aPageWithAnItemThatIsNotOpenHoldsEveryOpenOneWhateverFollowsIt() async throws {
        let bench = Bench()
        bench.center.held = [try PushGoldens.notice("approval")]
        bench.notices.cameToFront()
        let asked = try #require(await bench.desk.asked.next())
        asked.answer(try Wire.answer("inbox", seq: 1) { page in
            var items = page["items"] as? [[String: Any]] ?? []
            for index in items.indices { items[index]["state"] = "snoozed" }
            page["items"] = items
            page["next"] = "inbox.MQ"
        })
        await bench.notices.settled()
        #expect(bench.center.removed == ["inbox:00000000-0000-7000-8000-000000000100"])
    }

    // MARK: Allowed in Settings later

    @Test func aPersonWhoAllowsNotificationsInSettingsGivesTheAppATokenOnComingToTheFront() async throws {
        let bench = Bench()
        bench.center.grants = false
        bench.notices.personReady(client: bench.client, scope: "s.ada")
        await bench.notices.settled()
        #expect(bench.center.remoteAsked == 0)
        bench.center.permissionNow = .allowed
        bench.notices.cameToFront()
        await bench.notices.settled()
        #expect(bench.center.remoteAsked == 1)
        bench.notices.tokenArrived(Self.token)
        try #require(await bench.desk.asked.next()).reply(.failure(.unreachable("down")))
        bench.notices.cameToFront()
        await bench.notices.settled()
        #expect(bench.center.remoteAsked == 1, "asked again with a token held")
    }

    @Test func nothingIsAskedWhereNoAlertIsDelivered() async throws {
        let bench = Bench()
        bench.notices.cameToFront()
        await bench.notices.settled()
        #expect(bench.desk.asked.count == 0)
    }

    @Test func aListOfOnlyOpenItemsThatHasMoreJudgesNothing() async throws {
        let bench = Bench()
        bench.center.held = [try PushGoldens.notice("approval")]
        bench.notices.cameToFront()
        try #require(await bench.desk.asked.next()).answer(try Wire.answer("inbox", seq: 1) { $0["next"] = "inbox.MQ" })
        await bench.notices.settled()
        #expect(bench.center.removed.isEmpty, "judged on a list that may hold more open items")
    }
}

// MARK: The count on the icon

@MainActor
struct IconBadgeTests {
    @Test func theStoresCountIsToldOnceAndNothingIsTheIconsWordForNone() async {
        let center = FakeNoticeCenter()
        let badge = IconBadge(center: center)
        badge.show(0)
        badge.show(3)
        badge.show(3)
        badge.show(0)
        badge.show(-2)
        await badge.settled()
        #expect(center.badges == [3, 0])
    }

    @Test func theLastCountWantedIsTheLastTold() async {
        let center = FakeNoticeCenter()
        let badge = IconBadge(center: center)
        for count in [1, 2, 3, 4, 5] { badge.show(count) }
        await badge.settled()
        #expect(center.badges == [1, 2, 3, 4, 5])
    }

    /// The system sets the icon from a push too, so what was told last proves nothing of what it says.
    @Test func aCountAPushCarriesAndTheAppComingToTheFrontSetTheIconWhateverWasToldBefore() async {
        let center = FakeNoticeCenter()
        let badge = IconBadge(center: center)
        badge.show(2)
        badge.set(2)
        badge.set(2)
        badge.showAgain()
        await badge.settled()
        #expect(center.badges == [2, 2, 2, 2])
        badge.show(2)
        await badge.settled()
        #expect(center.badges.count == 4, "the store's own count did not change")
        badge.set(0)
        badge.show(3)
        await badge.settled()
        #expect(center.badges == [2, 2, 2, 2, 0, 3])
    }
}
