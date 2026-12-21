import Foundation
import SailAPI
import SailPhoneShell
import Testing
@testable import SailPhoneSession

@MainActor
struct PhoneAppTests {
    private func app(signedOut: Bool = false, health: DemoServer.Health = .ok, _ arguments: [String] = [], passkeys: DemoPasskeys = DemoPasskeys()) -> PhoneApp {
        let (environment, _) = PhoneEnvironment.demo(goldens: Support.goldens, health: health, signedOut: signedOut, passkeys: passkeys, reachWithin: .seconds(1), suite: "sh.standardapplied.sail.demo.test.\(UUID().uuidString)")
        return PhoneApp(environment: environment, launch: PhoneLaunch(arguments: arguments))
    }

    @Test func launchArgumentsAreRead() {
        let launch = PhoneLaunch(arguments: ["-fake-signed-out", "-address", "a.b", "-continue", "-fake-health", "down", "-place", "channel:infra", "-drawer"])
        #expect(launch.fake && launch.signedOut && launch.pressContinue && launch.drawer)
        #expect(launch.address == "a.b" && launch.health == .down && launch.place == .channel(named: "infra"))
        #expect(PhoneLaunch(arguments: ["-place", "account"]).place == .destination(.account))
        #expect(!PhoneLaunch(arguments: []).fake)
    }

    @Test func theLaunchNamesHomeAThreadAndASubthreadOverIt() {
        #expect(PhoneLaunch(arguments: ["-place", "home"]).place == .destination(.home))
        #expect(PhoneLaunch(arguments: ["-place", "thread:a"]).place == .destination(.thread("a")))
        #expect(PhoneLaunch(arguments: ["-place", "thread:a/b"]).place == .subthread(of: "a", "b"))
    }

    @Test func aSubthreadLaunchedIsPushedOverItsThread() async {
        let app = app(["-place", "thread:t-1/t-2"])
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

    @Test func aHeldSessionLaunchesIntoTheShellWithTheLivePerson() async {
        let app = app(["-place", "channel:infra", "-drawer"])
        #expect(app.phase == .launching)
        await app.launchApp()
        #expect(await Support.eventually { app.shell.me != nil })
        #expect(app.phase == .signedIn)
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
        #expect(!app.welcome.canContinue)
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
        #expect(model.passkeyRows.first?.said.hasPrefix("This iPhone") == true)
        #expect(model.subtitle == "@uday · Admin")
        #expect(model.ending?.said.hasPrefix("Signed in · 29 days") == true)
        #expect(!model.offersSignInAgain)
        model.signOut()
        #expect(model.signOutLines.isEmpty)
        #expect(app.phase == .welcome)
    }
}
