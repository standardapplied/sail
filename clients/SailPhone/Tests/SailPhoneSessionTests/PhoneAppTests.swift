import Foundation
import SailAPI
import SailKitTestSupport
import SailAccount
import SailPhoneShell
import SailSession
import Testing
@testable import SailPhoneSession
@testable import SailPhoneSessionDemo

/// The demo server, except the phone's device registrations, which a test's desk answers.
private struct Routing: Transport {
    let desk: StreamDesk
    let demo: any Transport

    func send(_ request: HTTPRequest) async throws(SailError) -> HTTPResponse {
        request.path.hasPrefix("/v1/me/devices") ? try await desk.send(request) : try await demo.send(request)
    }

    func open(_ request: HTTPRequest) async throws(SailError) -> HTTPStream {
        try await demo.open(request)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PhoneAppTests {
    private func app(signedOut: Bool = false, health: DemoServer.Health = .ok, _ launch: PhoneLaunch = PhoneLaunch(), passkeys: DemoPasskeys = DemoPasskeys()) -> PhoneApp {
        let (environment, _) = PhoneEnvironment.demo(goldens: Support.goldens, health: health, signedOut: signedOut, passkeys: passkeys, reachWithin: .seconds(1), suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)")
        return PhoneApp(environment: environment, launch: launch)
    }

    @Test func aSubthreadLaunchedIsPushedOverItsThread() async {
        let app = app(PhoneLaunch(place: .subthread(of: "t-1", "t-2")))
        await app.launchApp()
        #expect(await Support.eventually { app.shell.me != nil })
        #expect(app.shell.path(of: .home) == [.thread("t-1"), .subthread("t-2")])
    }

    @Test func theShellIsToldWhoseRecentsAreKeptAndWhereTheServerIs() async {
        let app = app()
        await app.launchApp()
        #expect(await Support.eventually { app.shell.me != nil })
        app.shell.remember(Recent(kind: .thread, place: "t-1", title: "A", subtitle: "# sail"))
        #expect(app.shell.recents.count == 1)
        #expect(app.shell.serverAddress?.isEmpty == false)
        _ = app.signOut()
        #expect(app.shell.recents.isEmpty && app.shell.serverAddress == nil)
    }

    /// The person's read failing at launch leaves the launch's wait standing, its failure the store's for the screen to say, and
    /// no shell; the mark it draws holds where the launch asked.
    @Test func aPersonNotReadAtLaunchLeavesTheWaitSayingWhy() async {
        let (environment, _) = PhoneEnvironment.demo(
            goldens: Support.goldens, launch: .down, signedOut: false, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)"
        )
        let app = PhoneApp(environment: environment, launch: PhoneLaunch(markHeld: 0.45))
        await app.launchApp()
        #expect(await Support.eventually { app.session?.store.failed[.me] != nil })
        #expect(app.phase == .signedIn && app.shell.me == nil && app.markHeld == 0.45)
        let failed = app.session?.store.failed[.me]
        #expect(failed.map { AccountPage.lines($0, at: DemoServer.host) } == ["Sail cannot reach \(DemoServer.host)."])
    }

    @Test func aHeldSessionLaunchesIntoTheShellWithTheLivePerson() async {
        let app = app(PhoneLaunch(place: .channel(named: "infra"), drawer: true))
        #expect(app.phase == .launching)
        await app.launchApp()
        #expect(await Support.eventually { app.shell.me != nil })
        #expect(app.phase == .signedIn)
        #expect(app.signIns == 0, "a session found held is no sign-in a person just made: it is not felt")
        #expect(app.shell.me?.server.name == "Harbor Works")
        #expect(app.shell.channel?.name == "infra")
        #expect(app.shell.isDrawerOpen)
    }

    @Test func signingOutLetsTheSessionAndTheShellGo() async {
        let app = app()
        await app.launchApp()
        #expect(await Support.eventually { app.shell.me != nil })
        #expect(app.signOut().isEmpty)
        #expect(app.phase == .welcome)
        #expect(app.session == nil)
        #expect(app.shell.me == nil)
        #expect(app.welcome.welcome.screen == .back)
    }

    @Test func noSessionShowsTheWelcomeAtOnce() async {
        let app = app(signedOut: true)
        await app.launchApp()
        #expect(app.phase == .welcome)
        #expect(app.welcome.welcome.screen == .address)
        #expect(app.welcome.address == Account.defaultServer)
        #expect(app.welcome.canContinue)
    }

    @Test func aFirstRunReachesSailsOwnServerOverHTTPS() throws {
        let plane = try ControlPlane(address: Account.defaultServer)
        #expect(plane.description == "https://sail.standardapplied.com")
        #expect(plane.named == Account.defaultServer)
    }

    @Test func aClearedAddressShowsThePlaceholderAndCannotContinue() async {
        let app = app(signedOut: true)
        await app.launchApp()
        app.welcome.address = ""
        #expect(!app.welcome.canContinue)
        #expect(Welcome.addressField.placeholder == "sail.example.com")
    }

    @Test func aReturningDeviceShowsItsOwnServerAndChangePutsItInTheField() async {
        let app = app()
        await app.launchApp()
        #expect(await Support.eventually { app.shell.me != nil })
        _ = app.signOut()
        #expect(app.welcome.welcome.screen == .back)
        #expect(app.welcome.welcome.host == DemoServer.host)
        app.welcome.change()
        #expect(app.welcome.welcome.screen == .address)
        #expect(app.welcome.address == DemoServer.host)
    }

    @Test func enrollThatFindsThePasskeyAlreadyHeldOffersSignInAsItsPrimary() async throws {
        let held = try #require(DemoWelcome.state("enroll-already-held", on: .iPhone(.faceID)))
        let passkeys = DemoPasskeys()
        let app = app(signedOut: true, PhoneLaunch(welcome: held), passkeys: passkeys)
        await app.launchApp()
        #expect(app.welcome.welcome.screen == .ticket)
        #expect(app.welcome.holdsPasskey)
        #expect(app.welcome.ticket.isEmpty)
        #expect(app.welcome.canContinue)
        #expect(app.welcome.welcome.refusal?.sentence(on: .iPhone(.faceID)) == "This iPhone already has your passkey.")
        #expect(WelcomeWords.title(app.welcome.welcome, holdsPasskey: app.welcome.holdsPasskey) == "Already enrolled")
        app.welcome.primary()
        #expect(app.welcome.welcome.stage == .signingIn)
        #expect(!app.welcome.holdsPasskey)
        #expect(await Support.eventually { app.phase == .signedIn })
        #expect(passkeys.asked == 1)
    }

    @Test func aLaunchedWelcomeStateIsShownAsTheStepsWouldLeaveIt() async throws {
        let change = try #require(DemoWelcome.state("change", on: .iPhone(.faceID)))
        let app = app(signedOut: true, PhoneLaunch(welcome: change))
        await app.launchApp()
        #expect(app.welcome.welcome.screen == .address)
        #expect(app.welcome.address == DemoServer.host)
    }

    @Test func anAddressIsReachedThenAPasskeySignsIn() async {
        let passkeys = DemoPasskeys()
        let app = app(signedOut: true, passkeys: passkeys)
        await app.launchApp()
        app.welcome.address = "sail.harbor.example"
        #expect(app.welcome.canContinue)
        app.welcome.primary()
        #expect(app.welcome.isBusy)
        #expect(await Support.eventually { app.welcome.welcome.screen == .ticket })
        app.welcome.other()
        #expect(await Support.eventually { app.phase == .signedIn })
        #expect(await Support.eventually { app.shell.me != nil })
        #expect(passkeys.asked == 1)
        #expect(app.signIns == 1, "a sign-in the person made is felt, once")
        #expect(app.flow.standing?.controlPlane.named == "sail.harbor.example")
    }

    @Test func aTicketCreatesAPasskeyAndSignsIn() async {
        let app = app(signedOut: true)
        await app.launchApp()
        app.welcome.address = "sail.harbor.example"
        app.welcome.primary()
        #expect(await Support.eventually { app.welcome.welcome.screen == .ticket })
        #expect(!app.welcome.canContinue)
        app.welcome.ticket = "enroll-ticket-1234"
        app.welcome.primary()
        #expect(app.welcome.ticket.isEmpty)
        #expect(await Support.eventually { app.phase == .signedIn })
    }

    @Test func aServerThatIsDownIsSaidInTheWelcome() async {
        let app = app(signedOut: true, health: .down)
        await app.launchApp()
        app.welcome.address = "sail.harbor.example"
        app.welcome.primary()
        #expect(await Support.eventually { !app.welcome.welcome.said.isEmpty })
        #expect(app.welcome.welcome.said.first?.contains("cannot reach") == true)
        #expect(app.welcome.welcome.screen == .address)
        #expect(!app.welcome.isBusy)
    }

    @Test func aServerThatDoesNotAnswerGivesUpWithinTheLimit() async {
        let app = app(signedOut: true, health: .hangs)
        await app.launchApp()
        app.welcome.address = "sail.harbor.example"
        app.welcome.primary()
        #expect(app.welcome.welcome.stage == .connecting)
        #expect(await Support.eventually(5) { !app.welcome.welcome.said.isEmpty })
    }

    @Test func aCancelledPasskeyChangesNothing() async {
        let passkeys = DemoPasskeys()
        let app = app(signedOut: true, passkeys: passkeys)
        await app.launchApp()
        app.welcome.address = "sail.harbor.example"
        app.welcome.primary()
        #expect(await Support.eventually { app.welcome.welcome.screen == .ticket })
        passkeys.answer(.cancel)
        app.welcome.other()
        #expect(await Support.eventually { !app.welcome.isBusy })
        #expect(app.phase == .welcome)
    }

    @Test func theAccountScreenReadsThePasskeysOfThePerson() async {
        let app = app()
        await app.launchApp()
        #expect(await Support.eventually { app.shell.me != nil })
        let model = AccountScreenModel(app: app)
        await model.load()
        #expect(model.passkeyRows.map(\.label) == ["Sail for iPhone", "Sail for Mac"])
        #expect(model.passkeyRows.map(\.trailing) == ["This iPhone", nil])
        #expect(model.passkeyRows.allSatisfy { $0.added.hasPrefix("Added ") })
        #expect(!model.passkeys.waiting)
        #expect(model.subtitle == "@uday · Admin")
        #expect(model.ending?.said.hasPrefix("Signed in · 29 days") == true)
        #expect(!model.offersSignInAgain)
    }

    /// The passkeys' read resolves where there is no one to ask as: no rows, never a skeleton that stands forever.
    @Test func thePasskeysReadResolvesWhereNoOneIsSignedIn() async {
        let (environment, _) = PhoneEnvironment.demo(goldens: Support.goldens, signedOut: true, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: suite())
        let app = PhoneApp(environment: environment)
        let model = AccountScreenModel(app: app)
        await model.load()
        #expect(!model.passkeys.waiting && model.passkeyRows.isEmpty && model.passkeys.failure == nil)
    }

    /// A session that ends within three days is said in the error ink's words and offers Sign in again.
    @Test func aSessionEndingSoonOffersSignInAgain() async {
        let (environment, _) = PhoneEnvironment.demo(goldens: Support.goldens, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: suite(), lasts: 2 * 86_400 + 60)
        let app = PhoneApp(environment: environment)
        await app.launchApp()
        #expect(await Support.eventually { app.shell.me != nil })
        let model = AccountScreenModel(app: app)
        #expect(model.ending?.soon == true && model.offersSignInAgain)
    }

    // MARK: Settings

    private func suite() -> String {
        "sh.standardapplied.sail.demo.test.\(UUID().uuidString)"
    }

    /// Settings over the app as signed in on the demo, its notifications `center`'s, on a build that takes pushes where `pushes`; open
    /// over the app where `open`.
    private func settings(
        center: any NoticeCenter = NoNoticeCenter(), pushes: Bool = true, refusesSignOut: Bool = false, open: Bool = true
    ) async -> SettingsModel {
        let (environment, _) = PhoneEnvironment.demo(
            goldens: Support.goldens, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: suite(), refusesSignOut: refusesSignOut, notices: center,
            pushEnvironment: pushes ? .development : nil
        )
        let app = PhoneApp(environment: environment)
        await app.launchApp()
        _ = await Support.eventually { app.shell.me != nil }
        if open { app.shell.openSettings() }
        return SettingsModel(app: app, version: "0.84.22")
    }

    /// Settings' rows say who is signed in, where, the app's version, and the notifications as the system allows them: nothing until
    /// it has said; On or Off, which open the system's settings of Sail's; Off where the system has not asked yet, which asks in
    /// place; and Unavailable, no button, where the build takes no pushes at all.
    @Test func settingsRowsSayWhoWhereTheVersionAndTheNotifications() async {
        let model = await settings(center: NoNoticeCenter(permission: .allowed))
        #expect(model.app.shell.me != nil)
        #expect(model.name == model.app.flow.menuContent.name && !model.name.isEmpty)
        #expect(model.host == DemoServer.host && model.version == "0.84.22")
        #expect(model.notices == nil && model.noticeTap == .nothing, "nothing is said before the system says")
        await model.readPermission()
        #expect(model.notices == .on && model.noticeTap == .openSettings)
        let off = await settings(center: NoNoticeCenter(permission: .denied))
        await off.readPermission()
        #expect(off.notices == .off && off.noticeTap == .openSettings)
        let notAsked = await settings(center: NoNoticeCenter(permission: .notDetermined))
        await notAsked.readPermission()
        #expect(notAsked.notices == .notAsked && notAsked.noticeTap == .ask)
        let unavailable = await settings(center: NoNoticeCenter(permission: .allowed), pushes: false)
        await unavailable.readPermission()
        #expect(unavailable.notices == .unavailable && unavailable.noticeTap == .nothing)
        let said = [SettingsModel.Notices.notAsked, .off, .on, .unavailable].map(SettingsModel.said)
        #expect(said == ["Off", "Off", "On", "Unavailable"])
        #expect(SettingsModel.noticeSettings != nil)
    }

    /// Where the system has not asked, a tap asks in place through the notifications (which ask for a token once allowed), busy while
    /// the system asks, then says what the person chose.
    @Test func notificationsNotAskedAskInPlaceThenSayWhatWasChosen() async {
        let center = FakeNoticeCenter()
        center.grants = false
        let model = await settings(center: center)
        _ = await Support.eventually { center.asked > 0 }
        center.permissionNow = .notDetermined
        center.grants = true
        await model.readPermission()
        #expect(model.notices == .notAsked)
        let gate = Gate()
        let ask = model.askSystem
        model.askSystem = {
            await gate.wait()
            return await ask()
        }
        let asking = Task { await model.askToNotify() }
        #expect(await Support.eventually { model.askingSystem })
        let tokensAsked = center.remoteAsked
        gate.open()
        await asking.value
        #expect(!model.askingSystem && model.notices == .on && model.noticeTap == .openSettings)
        #expect(center.remoteAsked == tokensAsked + 1, "allowed, the phone asks for its push token as at sign-in")
    }

    /// Sign out asks first; while it is under way it is busy and nothing else leaves; it signs out, and Settings goes with the shell.
    @Test func signOutAsksThenIsBusyWhileUnderWayThenSignsOut() async {
        let model = await settings()
        #expect(model.app.shell.presented == .settings)
        let gate = Gate()
        let leave = model.leave
        model.leave = { way in
            await gate.wait()
            return await leave(way)
        }
        model.ask(.signOut)
        #expect(model.asking == .signOut && model.leaving == nil)
        let confirmed = Task { await model.confirm(.signOut) }
        #expect(await Support.eventually { model.leaving == .signOut })
        #expect(model.asking == nil && !model.canLeave)
        model.ask(.changeServer)
        #expect(model.asking == nil, "nothing else leaves while Sign out is under way")
        gate.open()
        await confirmed.value
        #expect(model.leaving == nil && model.refusal.isEmpty && model.refused == nil)
        #expect(model.app.phase == .welcome && model.app.shell.presented == nil)
    }

    /// A way out the device refuses is said under its own card in the vault's words, and the person stays signed in with Settings up.
    @Test func aWayOutRefusedIsSaidUnderItsOwnCardAndThePersonStays() async {
        let model = await settings(refusesSignOut: true)
        await model.confirm(.signOut)
        #expect(model.leaving == nil && model.refused == .signOut && model.refusal.first?.isEmpty == false)
        #expect(model.app.phase == .signedIn && model.app.shell.me != nil && model.app.shell.presented == .settings)
        await model.confirm(.changeServer)
        #expect(model.refused == .changeServer && model.refusal.first?.isEmpty == false)
        #expect(model.app.shell.presented == .settings)
    }

    /// Change server signs out, Settings goes with the shell, and the welcome asks for the address again, this server's in its field.
    @Test func changeServerSignsOutAndAsksForTheAddressAgain() async {
        let model = await settings()
        #expect(model.app.shell.presented == .settings)
        await model.confirm(.changeServer)
        #expect(model.refusal.isEmpty && model.app.phase == .welcome && model.app.shell.presented == nil)
        #expect(model.app.welcome.welcome.screen == .address && model.app.welcome.address == DemoServer.host)
    }

    /// The launch's step of Settings is taken once: a frame of it, and no later Settings.
    @Test func theLaunchsStepOfSettingsIsTakenOnce() async {
        let (environment, _) = PhoneEnvironment.demo(goldens: Support.goldens, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: suite())
        let app = PhoneApp(environment: environment, launch: PhoneLaunch(settings: SettingsLaunch(signOut: .asking)))
        #expect(app.takeSettingsLaunch() == SettingsLaunch(signOut: .asking))
        #expect(app.takeSettingsLaunch() == nil)
        await app.launchApp()
        _ = await Support.eventually { app.shell.me != nil }
        let model = SettingsModel(app: app)
        model.show(SettingsLaunch(signOut: .underWay))
        #expect(model.leaving == .signOut)
    }

    // MARK: The thread looked at

    /// The app over a store on a desk the test plays the server of, live on the stream `stream`.
    private func playing(stream: String = "str_00000000000000000000000000000002") async throws -> (app: PhoneApp, desk: StreamDesk, opened: StreamDesk.Opened) {
        let desk = StreamDesk()
        let store = SessionStore(client: SailClient(transport: desk, token: "tok"))
        let (environment, _) = PhoneEnvironment.demo(goldens: Support.goldens, health: .ok, signedOut: false, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)")
        let app = PhoneApp(environment: environment, launch: PhoneLaunch(), makeSession: { _ in PhoneSession(store: store) })
        await app.launchApp()
        let me = try #require(await desk.asked.next())
        #expect(me.line == "GET /v1/me")
        me.answer(try Wire.answer("me", seq: 0) { $0["channels"] = [] })
        let opened = try #require(await desk.opened.next())
        opened.write(Wire.hello(stream: stream), Wire.live(cursor: 0))
        #expect(await Support.eventually { store.connection == .live })
        return (app, desk, opened)
    }

    private func focus(_ asked: StreamDesk.Asked) throws -> [String] {
        let body = try #require(asked.request.body)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: [String]])
        return object["thread_ids"] ?? []
    }

    @Test func theThreadOnTopIsToldToTheServerWhileTheSceneIsInFrontAndTakenBackWhenItLeaves() async throws {
        let (app, desk, _) = try await playing()
        app.scene(inFront: true)
        app.shell.select(.thread("t-1"))
        app.reportViewedThread()
        let set = try #require(await desk.asked.next())
        #expect(set.line == "PUT /v1/stream/str_00000000000000000000000000000002/focus")
        #expect(try focus(set) == ["t-1"])
        set.answer(HTTPResponse(status: 204, headers: [:], body: Data()))
        app.scene(inFront: false)
        let cleared = try #require(await desk.asked.next())
        #expect(try focus(cleared).isEmpty)
        cleared.answer(HTTPResponse(status: 204, headers: [:], body: Data()))
    }

    @Test func aSceneNotInFrontLooksAtNothingWhateverIsOnTop() async throws {
        let (app, desk, _) = try await playing()
        app.shell.select(.thread("t-1"))
        app.reportViewedThread()
        app.scene(inFront: false)
        #expect(desk.asked.count == 0)
    }

    @Test func aSessionOpenedLaterIsToldWhatIsOnTop() async throws {
        let desk = StreamDesk()
        let store = SessionStore(client: SailClient(transport: desk, token: "tok"))
        let (environment, _) = PhoneEnvironment.demo(goldens: Support.goldens, health: .ok, signedOut: false, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)")
        let app = PhoneApp(environment: environment, launch: PhoneLaunch(place: .destination(.thread("t-9"))), makeSession: { _ in PhoneSession(store: store) })
        app.scene(inFront: true)
        await app.launchApp()
        try #require(await desk.asked.next()).answer(try Wire.answer("me", seq: 0) { $0["channels"] = [] })
        try #require(await desk.opened.next()).write(Wire.hello(stream: "str_1"), Wire.live(cursor: 0))
        let set = try #require(await desk.asked.next())
        #expect(set.line == "PUT /v1/stream/str_1/focus")
        #expect(try focus(set) == ["t-9"])
        set.answer(HTTPResponse(status: 204, headers: [:], body: Data()))
    }

    // MARK: The count on the icon

    private func counting(_ icon: FakeNoticeCenter, needsYou: Int, token: Data? = nil) async throws -> (app: PhoneApp, desk: StreamDesk, opened: StreamDesk.Opened) {
        let desk = StreamDesk()
        let store = SessionStore(client: SailClient(transport: desk, token: "tok"))
        let (demo, _) = PhoneEnvironment.demo(goldens: Support.goldens, health: .ok, signedOut: false, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)")
        let environment = PhoneEnvironment(
            device: demo.device, authenticator: demo.authenticator, vault: demo.vault, connect: { [connect = demo.connect] in Routing(desk: desk, demo: connect($0)) },
            longPoll: demo.longPoll, defaults: demo.defaults,
            reachWithin: demo.reachWithin, notices: icon, pushEnvironment: .development
        )
        let app = PhoneApp(environment: environment, launch: PhoneLaunch(), makeSession: { _ in PhoneSession(store: store) })
        if let token { app.notices.tokenArrived(token) }
        await app.launchApp()
        try #require(await desk.asked.next()).answer(try Wire.answer("me", seq: 0) { me in
            me["channels"] = []
            me["inbox_open"] = needsYou + 1
            me["inbox_needs_you"] = needsYou
        })
        let opened = try #require(await desk.opened.next())
        opened.write(Wire.hello(), Wire.live(cursor: 0))
        return (app, desk, opened)
    }

    @Test func theIconSaysTheServersCountAsItChangesAndNothingOnceSignedOut() async throws {
        let icon = FakeNoticeCenter()
        icon.permissionNow = .denied
        let (app, _, opened) = try await counting(icon, needsYou: 3)
        #expect(await Support.eventually { icon.badges == [3] })
        opened.write(try Wire.frame("inbox-removed", id: 1) { $0["object"] = ["id": "00000000-0000-7000-8000-000000000031", "inbox_open": 2, "inbox_needs_you": 2] })
        #expect(await Support.eventually { icon.badges == [3, 2] })
        _ = app.signOut()
        #expect(await Support.eventually { icon.badges == [3, 2, 0] })
    }

    @Test func noCountIsNoCallBeforeThereIsOne() async throws {
        let icon = FakeNoticeCenter()
        icon.permissionNow = .denied
        let (app, _, _) = try await counting(icon, needsYou: 0)
        #expect(await Support.eventually { app.shell.me != nil })
        #expect(icon.badges.isEmpty)
    }

    // MARK: Pushes

    private static let token = Data(repeating: 0xAB, count: 32)

    @Test func aTokenThatCameBeforeAnyoneWasReadIsRegisteredForThemOnceTheyAre() async throws {
        let icon = FakeNoticeCenter()
        icon.permissionNow = .denied
        let (_, desk, _) = try await counting(icon, needsYou: 0, token: Self.token)
        let registration = try #require(await desk.asked.next())
        #expect(registration.line.hasPrefix("PUT /v1/me/devices/"), "\(registration.line)")
        let sent = try sentObject(registration)
        #expect(sent["token"] as? String == String(repeating: "ab", count: 32) && sent["platform"] as? String == "ios")
        registration.answer(HTTPResponse(status: 200, headers: [:], body: try Exchange("me-device-registered", in: "wire-next").body))
    }

    @Test func aPersonWhoSignsOutRemovesThePhoneAndASessionThatEndsDoesNot() async throws {
        let icon = FakeNoticeCenter()
        icon.permissionNow = .denied
        let (app, desk, _) = try await counting(icon, needsYou: 0, token: Self.token)
        try #require(await desk.asked.next()).answer(HTTPResponse(status: 200, headers: [:], body: try Exchange("me-device-registered", in: "wire-next").body))
        _ = app.signOut()
        let removed = try #require(await desk.asked.next())
        #expect(removed.line.hasPrefix("DELETE /v1/me/devices/"))
        removed.answer(HTTPResponse(status: 204, headers: [:], body: Data()))

        let (second, other, _) = try await counting(icon, needsYou: 0, token: Self.token)
        try #require(await other.asked.next()).answer(HTTPResponse(status: 200, headers: [:], body: try Exchange("me-device-registered", in: "wire-next").body))
        second.flow.show(nil)
        await second.notices.settled()
        #expect(other.asked.count == 0)
    }

    @Test func aLaunchByANotificationLandsOnItsThreadOnceThePersonIsRead() async throws {
        let icon = FakeNoticeCenter()
        icon.permissionNow = .denied
        let desk = StreamDesk()
        let store = SessionStore(client: SailClient(transport: desk, token: "tok"))
        let (environment, _) = PhoneEnvironment.demo(goldens: Support.goldens, health: .ok, signedOut: false, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)")
        let app = PhoneApp(environment: environment, launch: PhoneLaunch(), makeSession: { _ in PhoneSession(store: store) })
        await app.notices.tapped(PushTap(.open, payload: PushPayload(kind: .mention, threadID: "t-77")))
        #expect(app.shell.me == nil)
        await app.launchApp()
        try #require(await desk.asked.next()).answer(try Wire.answer("me", seq: 0) { $0["channels"] = [] })
        #expect(await Support.eventually { app.shell.selection == .thread("t-77") })
    }

    // MARK: A locked Keychain

    @Test func aSessionHeldThatTheLockedKeychainWillNotGiveUpIsNoOneSignedOutAndNoWelcome() async throws {
        let (demo, _) = PhoneEnvironment.demo(goldens: Support.goldens, health: .ok, signedOut: false, passkeys: DemoPasskeys(), reachWithin: .seconds(1), suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)")
        let locked = MemoryVault(failing: VaultFailure(status: "User interaction is not allowed.", locked: true))
        let environment = PhoneEnvironment(
            device: demo.device, authenticator: demo.authenticator, vault: locked, connect: demo.connect, longPoll: demo.longPoll, defaults: demo.defaults,
            reachWithin: demo.reachWithin
        )
        let app = PhoneApp(environment: environment, launch: PhoneLaunch())
        await app.launchApp()
        #expect(app.phase == .launching && app.session == nil)
        app.becameActive()
        await app.launchApp()
        #expect(app.phase == .launching, "the welcome showed with a session held")
    }
}

/// A wait a test holds shut until it opens it: what a way out of the server awaits, so the test sees it under way.
@MainActor
private final class Gate {
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        opened = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}
