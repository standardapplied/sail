import Foundation
import SailAPI
import SailKitTestSupport
import Testing
@testable import SailPhoneSession

/// A phone's registration for pushes against the server's recorded exchange (`wire-next/me-device-registered.json`), in every order
/// its three inputs can come: the token, the person, the person leaving.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct DeviceRegistrationTests {
    private static let token = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    private static let other = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
    private static let done = HTTPResponse(status: 204, headers: [:], body: Data())

    private let desk = StreamDesk()

    private func registration(environment: PushEnvironment? = .development) -> DeviceRegistration {
        DeviceRegistration(id: "iphone-15-pro", app: "sh.standardapplied.sail", environment: environment)
    }

    private func client(_ name: String = "tok") -> SailClient {
        SailClient(transport: desk, token: name)
    }

    private func registered(_ environment: String = "development") throws -> HTTPResponse {
        var exchange = try Exchange("me-device-registered", in: "wire-next")
        exchange = try exchange.altered(at: ["device", "environment"], to: environment)
        return HTTPResponse(status: exchange.status, headers: exchange.headers, body: exchange.body)
    }

    private func body(_ asked: StreamDesk.Asked) throws -> [String: String] {
        let body = try #require(asked.request.body)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
    }

    /// The next request, which must be the registration of `token`, as the server recorded it, in `environment`.
    private func registers(_ token: String, in environment: String = "development", sourceLocation: SourceLocation = #_sourceLocation) async throws -> StreamDesk.Asked {
        let asked = try #require(await desk.asked.next(), sourceLocation: sourceLocation)
        let recorded = try Exchange("me-device-registered", in: "wire-next")
        #expect(asked.line == "\(recorded.method) \(recorded.path)", sourceLocation: sourceLocation)
        #expect(try body(asked) == ["platform": "ios", "token": token, "environment": environment, "app": "sh.standardapplied.sail"], sourceLocation: sourceLocation)
        return asked
    }

    /// Nothing is on its way and nothing waits at the desk: the registration has done all it will do, and did not ask.
    private func nothingAsked(_ device: DeviceRegistration, _ sourceLocation: SourceLocation = #_sourceLocation) async {
        await device.settled()
        #expect(desk.asked.count == 0, "a request was made", sourceLocation: sourceLocation)
    }

    @Test func theTokenThenThePersonRegistersOnceAsRecorded() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        await nothingAsked(device)
        device.personArrived(client: client(), scope: "s.ada")
        let asked = try await registers(Self.token)
        #expect(asked.request.headers["Authorization"] == "Bearer tok")
        asked.answer(try registered())
        device.personArrived(client: client(), scope: "s.ada")
        device.tokenArrived(Self.token)
        await nothingAsked(device)
    }

    @Test func thePersonThenTheTokenRegistersOnce() async throws {
        let device = registration()
        device.personArrived(client: client(), scope: "s.ada")
        await nothingAsked(device)
        device.tokenArrived(Self.token)
        try await registers(Self.token).answer(try registered())
        await nothingAsked(device)
    }

    @Test func aTokenThatChangesIsRegisteredAgain() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client(), scope: "s.ada")
        try await registers(Self.token).answer(try registered())
        device.tokenArrived(Self.other)
        try await registers(Self.other).answer(try registered())
    }

    @Test func aDifferentPersonRegistersTheSameTokenAgain() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client("ada"), scope: "s.ada")
        try await registers(Self.token).answer(try registered())
        device.personLeft()
        device.personArrived(client: client("bob"), scope: "s.bob")
        let asked = try await registers(Self.token)
        #expect(asked.request.headers["Authorization"] == "Bearer bob")
        asked.answer(try registered())
    }

    @Test func theSamePersonSigningInAgainRegistersNothingNew() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client("first"), scope: "s.ada")
        try await registers(Self.token).answer(try registered())
        device.personLeft()
        device.personArrived(client: client("second"), scope: "s.ada")
        await nothingAsked(device)
    }

    @Test func aBuildWithNoPushEntitlementAsksNothingWhateverComes() async throws {
        let device = registration(environment: nil)
        #expect(!device.takesPushes)
        device.tokenArrived(Self.token)
        device.personArrived(client: client(), scope: "s.ada")
        device.retry()
        await nothingAsked(device)
    }

    @Test func theEnvironmentIsTheBuildsNotAGuess() async throws {
        let device = registration(environment: .production)
        device.tokenArrived(Self.token)
        device.personArrived(client: client(), scope: "s.ada")
        try await registers(Self.token, in: "production").answer(try registered("production"))
    }

    @Test func aFailureIsQuietAndIsAskedAgainOnlyWhenSomethingChangesOrTheAppComesToTheFront() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client(), scope: "s.ada")
        try await registers(Self.token).reply(.failure(.unreachable("down")))
        await nothingAsked(device)
        device.personArrived(client: client(), scope: "s.ada")
        await nothingAsked(device)
        device.retry()
        try await registers(Self.token).reply(.failure(.unreachable("down")))
        await nothingAsked(device)
        device.tokenArrived(Self.other)
        try await registers(Self.other).answer(try registered())
    }

    // MARK: Signing out

    @Test func signingOutRemovesThePhoneAsRecorded() async throws {
        let recorded = try Exchange("me-device-deleted", in: "wire-next")
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client(), scope: "s.ada")
        try await registers(Self.token).answer(try registered())
        device.personLeft(removing: client())
        let removed = try #require(await desk.asked.next())
        #expect(removed.line == "\(recorded.method) \(recorded.path)" && removed.request.body == nil)
        removed.answer(Self.done)
        device.personArrived(client: client("bob"), scope: "s.bob")
        try await registers(Self.token).answer(try registered())
    }

    @Test func aRemovalThatFailedIsOwedAndAskedAgainWhenTheAppComesToTheFrontUntilTheServerTakesIt() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client("ada"), scope: "s.ada")
        try await registers(Self.token).answer(try registered())
        device.personLeft(removing: client("ada"))
        try #require(await desk.asked.next()).reply(.failure(.unreachable("down")))
        await nothingAsked(device)
        device.retry()
        let again = try #require(await desk.asked.next())
        #expect(again.line == "DELETE /v1/me/devices/iphone-15-pro" && again.request.headers["Authorization"] == "Bearer ada")
        again.reply(.failure(.unreachable("down")))
        await nothingAsked(device)
        device.retry()
        try #require(await desk.asked.next()).answer(Self.done)
        await nothingAsked(device)
        device.retry()
        await nothingAsked(device)
    }

    @Test func aRemovalStillOwedDoesNotHoldBackTheNextPersonsRegistration() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client("ada"), scope: "s.ada")
        try await registers(Self.token).answer(try registered())
        device.personLeft(removing: client("ada"))
        try #require(await desk.asked.next()).reply(.failure(.unreachable("down")))
        device.personArrived(client: client("bob"), scope: "s.bob")
        try await registers(Self.token).answer(try registered())
    }

    @Test func aSessionThatEndedRemovesNothing() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client(), scope: "s.ada")
        try await registers(Self.token).answer(try registered())
        device.personLeft()
        await nothingAsked(device)
    }

    @Test func aRegistrationStillOnItsWayLandsBeforeTheSignOutThatFollowsIt() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client(), scope: "s.ada")
        let registering = try await registers(Self.token)
        device.personLeft(removing: client())
        for _ in 0 ..< 5 { await Task.yield() }
        #expect(desk.asked.count == 0, "the removal was asked while the registration was on its way")
        registering.answer(try registered())
        let removed = try #require(await desk.asked.next())
        #expect(removed.line == "DELETE /v1/me/devices/iphone-15-pro")
        removed.answer(Self.done)
        await nothingAsked(device)
    }

    @Test func aPersonWhoSignedOutAndInWhileARegistrationWasOnItsWayIsRegisteredAfterIt() async throws {
        let device = registration()
        device.tokenArrived(Self.token)
        device.personArrived(client: client("ada"), scope: "s.ada")
        let first = try await registers(Self.token)
        device.personLeft(removing: client("ada"))
        device.personArrived(client: client("bob"), scope: "s.bob")
        first.answer(try registered())
        let removed = try #require(await desk.asked.next())
        #expect(removed.line == "DELETE /v1/me/devices/iphone-15-pro")
        removed.answer(Self.done)
        let second = try await registers(Self.token)
        #expect(second.request.headers["Authorization"] == "Bearer bob")
        second.answer(try registered())
    }

    @Test func aSignOutBeforeAnyTokenStillRemovesWhatAnEarlierRunRegistered() async throws {
        let device = registration()
        device.personArrived(client: client(), scope: "s.ada")
        device.personLeft(removing: client())
        let removed = try #require(await desk.asked.next())
        #expect(removed.line == "DELETE /v1/me/devices/iphone-15-pro")
        removed.answer(Self.done)
    }

    @Test func aTokenThatArrivesAfterTheSignOutRegistersNobody() async throws {
        let device = registration()
        device.personArrived(client: client(), scope: "s.ada")
        device.personLeft()
        device.tokenArrived(Self.token)
        await nothingAsked(device)
    }
}

// MARK: What the build was signed for

struct PushEntitlementTests {
    /// A provisioning profile as the system keeps it: the property list inside signed bytes.
    private func profile(_ entitlements: String) -> Data {
        var data = Data([0x30, 0x82, 0x0a, 0x1b, 0x06, 0x09])
        data.append(Data("""
        <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>Name</key><string>Sail</string><key>Entitlements</key><dict>\(entitlements)</dict></dict></plist>
        """.utf8))
        data.append(contentsOf: [0xa0, 0x03, 0x02, 0x01, 0x02, 0xff])
        return data
    }

    @Test func aProfileWithPushNamesTheEnvironmentItIsSignedFor() {
        #expect(PushEntitlement.environment(profile: profile("<key>aps-environment</key><string>development</string>"), simulator: false) == .development)
        #expect(PushEntitlement.environment(profile: profile("<key>aps-environment</key><string>production</string>"), simulator: false) == .production)
    }

    @Test func aProfileWithoutPushTakesNone() {
        #expect(PushEntitlement.environment(profile: profile("<key>get-task-allow</key><true/>"), simulator: false) == nil)
        #expect(PushEntitlement.environment(profile: profile("<key>aps-environment</key><string>sandbox</string>"), simulator: false) == nil)
        #expect(PushEntitlement.environment(profile: Data([1, 2, 3]), simulator: false) == nil)
    }

    @Test func aBuildWithNoProfileIsTheStoresAndIsProduction() {
        #expect(PushEntitlement.environment(profile: nil, simulator: false) == .production)
    }

    @Test func aDeviceIdIsMadeOnceAndKept() throws {
        let defaults = try #require(UserDefaults(suiteName: "sh.standardapplied.sail.push.test." + UUID().uuidString))
        let first = PushDeviceID.kept(in: defaults)
        #expect(PushDeviceID.isValid(first) && PushDeviceID.kept(in: defaults) == first)
        defaults.set("not valid!", forKey: PushDeviceID.key)
        #expect(PushDeviceID.kept(in: defaults) != "not valid!")
    }

    @Test func aDeviceIdIsOneTheServerTakes() {
        #expect(PushDeviceID.isValid("iphone-15-pro") && PushDeviceID.isValid("A.b_c-9"))
        #expect(!PushDeviceID.isValid("") && !PushDeviceID.isValid("with space") && !PushDeviceID.isValid(String(repeating: "a", count: 129)))
        #expect(!PushDeviceID.isValid("é") && PushDeviceID.isValid(String(repeating: "a", count: 128)))
    }
}
