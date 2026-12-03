import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The welcome's steps over a flow whose control plane answers with `exchanges`, on an iPhone: what
/// each step leaves for a view to draw, and that none leaves a stage under way once it has ended.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct WelcomeFlowTests {
    static let phone = Device.iPhone(.faceID)
    static let signIn = ["passkey-login-start", "passkey-login-finish", "whoami"]

    /// The steps, the claims each change made, and the passkey asked.
    static func steps(
        _ exchanges: [String], passkey: ToldPasskey = ToldPasskey(), defaults: UserDefaults? = nil
    ) throws -> (WelcomeFlow, Claims) {
        let (account, _) = try makeAccount(try exchanges.map { try Exchange($0) }, passkey: passkey)
        let steps = WelcomeFlow(flow: AccountFlow(account: account, memory: SignInMemory(try defaults ?? freshDefaults())), on: phone)
        let claims = Claims()
        steps.onChange = { claims.made.append($0) }
        return (steps, claims)
    }

    @MainActor final class Claims {
        var made: [Bool] = []
    }

    @Test func continueReachesTheControlPlaneAndAsksForATicket() async throws {
        let (steps, claims) = try Self.steps(["health"])
        #expect(steps.welcome.screen == .address)
        steps.reach(preview)
        #expect(steps.welcome.stage == .connecting)
        await steps.flow.underWay?.value
        #expect(steps.welcome.screen == .ticket)
        #expect(steps.welcome.stage == nil)
        #expect(steps.welcome.title == "Enroll this iPhone")
        #expect(try steps.welcome.plane == plane())
        #expect(claims.made == [false, true])
    }

    @Test func anUnreachableControlPlaneIsSaidWithItsRemedyAndNothingIsLeftUnderWay() async throws {
        let (steps, _) = try Self.steps([])
        steps.reach(preview)
        await steps.flow.underWay?.value
        #expect(steps.welcome.screen == .address)
        #expect(steps.welcome.stage == nil)
        #expect(steps.welcome.refusal?.reason == .unreachable)
        #expect(steps.welcome.said.count == 2)
        #expect(!steps.flow.busy)
    }

    @Test func anAddressThatIsNoneIsRefusedInWords() async throws {
        let (steps, _) = try Self.steps([])
        steps.reach("not an address")
        await steps.flow.underWay?.value
        #expect(steps.welcome.stage == nil)
        #expect(steps.welcome.refusal != nil)
        #expect(!steps.welcome.said.isEmpty)
    }

    @Test func signingInWithAPasskeyLeavesThePersonStanding() async throws {
        let (steps, _) = try Self.steps(["health"] + Self.signIn)
        steps.reach(preview)
        await steps.flow.underWay?.value
        steps.signInWithPasskey()
        #expect(steps.welcome.screen == .back)
        #expect(steps.welcome.stage == .signingIn)
        #expect(steps.welcome.note?.words == "Confirm with Face ID.")
        await steps.flow.underWay?.value
        #expect(steps.flow.standing?.fde == "uday")
    }

    @Test func aRefusedPasskeyIsSaidOnWelcomeBack() async throws {
        let (steps, _) = try Self.steps(["health", "passkey-login-start"], passkey: ToldPasskey(failing: .failed("The operation couldn’t be completed. (1004)")))
        steps.reach(preview)
        await steps.flow.underWay?.value
        steps.signInWithPasskey()
        await steps.flow.underWay?.value
        #expect(steps.welcome.screen == .back)
        #expect(steps.welcome.stage == nil)
        #expect(steps.welcome.said.first == "iOS did not finish the passkey request.")
        #expect(steps.flow.standing == nil)
    }

    @Test func aCancelledSheetOnEnrollSaysNothingChanged() async throws {
        let (steps, _) = try Self.steps(["health", "passkey-register-start"], passkey: ToldPasskey(failing: .cancelled))
        steps.reach(preview)
        await steps.flow.underWay?.value
        var read = 0
        steps.createPasskey {
            read += 1
            return aTicket
        }
        #expect(steps.welcome.stage == .creating)
        await steps.flow.underWay?.value
        #expect(read == 1)
        #expect(steps.welcome.stage == nil)
        #expect(steps.welcome.cancelled == "Nothing changed. Paste the ticket again to create your passkey.")
        #expect(steps.welcome.refusal == nil)
    }

    @Test func aStepAskedWhileAnotherIsUnderWayDoesNothingAndReadsNoTicket() async throws {
        let (steps, claims) = try Self.steps(["health"])
        steps.reach(preview)
        steps.createPasskey {
            Issue.record("the ticket was read while Continue was under way")
            return ""
        }
        steps.signInWithPasskey()
        steps.enrollInstead()
        #expect(steps.change() == nil)
        #expect(claims.made == [false])
        #expect(steps.welcome.stage == .connecting)
        await steps.flow.underWay?.value
    }

    @Test func changeGoesBackToTheAddressAndHandsItBackAsTyped() async throws {
        let (steps, _) = try Self.steps(["health"])
        steps.reach(preview)
        await steps.flow.underWay?.value
        #expect(steps.change() == preview)
        #expect(steps.welcome.screen == .address)
    }

    @Test func anEditWhileConnectingStopsTheCheckAndAnEditAtRestChangesNothing() async throws {
        let (steps, claims) = try Self.steps(["health"])
        steps.addressEdited()
        #expect(claims.made.isEmpty)
        steps.reach(preview)
        steps.addressEdited()
        #expect(steps.welcome.stage == nil)
        await steps.flow.underWay?.value
        #expect(steps.welcome.screen == .address)
        #expect(steps.flow.memory.plane == nil)
    }

    @Test func eachScreenLeadsToTheOtherAndResetReadsTheMemoryAgain() async throws {
        let defaults = try freshDefaults()
        SignInMemory(defaults).signedIn(RememberedSignIn(handle: "uday", name: "Uday"), at: try plane())
        let (steps, claims) = try Self.steps([], defaults: defaults)
        #expect(steps.welcome.title == "Welcome back, Uday")
        steps.enrollInstead()
        #expect(steps.welcome.screen == .ticket)
        steps.reset()
        #expect(steps.welcome.screen == .back)
        #expect(claims.made == [true, true])
    }

    @Test func aCheckThatFoundTheSessionEndedSaysSoOnceAndARefusedOneIsSaidUnderThePrimary() async throws {
        let defaults = try freshDefaults()
        SignInMemory(defaults).signedIn(RememberedSignIn(handle: "uday", name: nil), at: try plane())
        let (steps, _) = try Self.steps([], defaults: defaults)
        let refusal = AccountRefusal(.unreachable)
        steps.checked(.success(nil), endedOn: nil)
        #expect(steps.welcome.banner == nil)
        steps.checked(.failure(refusal), endedOn: Date(timeIntervalSince1970: 1_795_000_000))
        #expect(steps.welcome.banner?.hasPrefix("Your sign-in ended on ") == true)
        #expect(steps.welcome.said.isEmpty)
        steps.checked(.failure(refusal), endedOn: nil)
        #expect(steps.welcome.banner == nil)
        #expect(steps.welcome.refusal == refusal)
    }

    @Test func aDriveShowsAnyState() throws {
        let (steps, claims) = try Self.steps([])
        var state = Welcome(plane: try plane(), person: nil, on: Self.phone)
        state.began(.creating)
        steps.show(state)
        #expect(steps.welcome == state)
        #expect(claims.made == [false])
    }
}
