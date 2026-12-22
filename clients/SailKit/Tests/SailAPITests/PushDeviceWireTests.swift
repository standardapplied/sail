import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// A phone's registration for pushes on the wire (WIRE.md section 4zd), read from the server's recorded examples (`wire-next/`).
@Suite struct PushDeviceWireTests {
    @Test func aDeviceIsRegisteredAsRecordedAndTheAnswerIsRead() async throws {
        let exchange = try Exchange("me-device-registered", in: "wire-next")
        let server = RecordedServer([exchange])
        let sent = try #require(exchange.requestBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: String] })
        let token = try #require(sent["token"]), app = try #require(sent["app"])
        let environment = try #require(sent["environment"].flatMap(PushEnvironment.init(rawValue:)))
        let registered = try await SailClient(transport: server, token: "tok").send(.registerDevice("iphone-15-pro", token: token, environment: environment, app: app))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
        #expect(try JSONSerialization.jsonObject(with: try #require(request.body)) as? NSDictionary == JSONSerialization.jsonObject(with: try #require(exchange.requestBody)) as? NSDictionary)
        #expect(registered.device.deviceID == "iphone-15-pro" && registered.device.environment == "production" && registered.device.app == "sh.standardapplied.sail")
        #expect(registered.device.platform == "ios" && registered.device.updatedAt.timeIntervalSince1970 > 0)
        let written = try JSONSerialization.jsonObject(with: SailJSON.encode(registered.device)) as? NSDictionary
        let recorded = try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any]
        #expect(written == recorded?["device"] as? NSDictionary, "the device holds a key this client drops")
    }

    @Test func aDeviceIsRemovedAsRecorded() async throws {
        let exchange = try Exchange("me-device-deleted", in: "wire-next")
        let server = RecordedServer([exchange])
        try await SailClient(transport: server, token: "tok").send(.removeDevice("iphone-15-pro"))
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path && request.body == nil)
    }

    @Test func aDeviceIdIsEscapedIntoItsPath() {
        #expect(Endpoint.removeDevice("a.b_c-1").request.path == "/v1/me/devices/a%2Eb_c-1")
    }
}
