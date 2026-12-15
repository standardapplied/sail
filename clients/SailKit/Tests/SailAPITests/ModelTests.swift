import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The models as values an app builds and a cache stores: each is made from its fields, equal to
/// the one the server's answer decodes to, and written as JSON reads back as itself.
@Suite struct ModelTests {
    let at = Date(timeIntervalSince1970: TimeInterval(Goldens.pinnedMilliseconds) / 1000)

    @Test func whoamiIsBuiltFromItsFieldsAsTheServersAnswerReads() throws {
        #expect(try Endpoint.whoami.decode(response(try Exchange("whoami"))) == Whoami(
            fde: "uday", name: "uday", displayName: "Uday", email: "uday@example.com", role: .known(.admin),
            capabilities: [.known(.read), .known(.write), .known(.admin), .known(.build)], version: "1.2.3"
        ))
    }

    @Test func everyModelWrittenAsJSONReadsBackAsItself() throws {
        let whoami = try Endpoint.whoami.decode(response(try Exchange("whoami")))
        #expect(try roundTrip(whoami) == whoami)
        for name in ["logins", "logins-no-default"] {
            let logins = try Endpoint.logins.decode(response(try Exchange(name)))
            #expect(try roundTrip(logins) == logins, "\(name)")
        }
        let stored = try Endpoint.storeLogin("sk-ant-api03-model-tests-fake", kind: "api-key", harness: "claude-code", name: "default").decode(response(try Exchange("login-stored")))
        #expect(try roundTrip(stored) == stored)
    }

    @Test func everyRefusalWrittenAsJSONReadsBackAsItself() throws {
        let refusals = try Goldens.names(in: "http").filter { $0.hasPrefix("refusal-") }
        #expect(refusals.count == 76)
        for name in refusals {
            guard case let .refused(refusal) = SailJSON.refusal(response(try Exchange(name)), route: name) else {
                Issue.record("\(name) holds no refusal")
                continue
            }
            #expect(try roundTrip(refusal) == refusal, "\(name)")
        }
        let remedy = RemedyPart.command(run: .unknown("tugs"), verb: "project apply", args: ["harbor"])
        #expect(String(decoding: try SailJSON.encode([remedy, .words("Aye")]), as: UTF8.self)
            == #"[{"args":["harbor"],"run":"tugs","verb":"project apply"},{"text":"Aye"}]"#)
    }

    @Test func aModelIsWrittenWithTheServersKeys() throws {
        let passkey = try #require(try Endpoint.passkeys.decode(response(try Exchange("passkeys"))).passkeys.first)
        let written = try #require(try JSONSerialization.jsonObject(with: SailJSON.encode(passkey)) as? [String: Any])
        #expect(Set(written.keys) == ["id", "label", "created_at", "last_used_at", "current"])
    }

    @Test(arguments: [
        (0.0, "1970-01-01T00:00:00.000Z"), (1_794_387_600.657, "2026-11-11T09:00:00.657Z"),
        (1_794_387_600.9996, "2026-11-11T09:00:01.000Z"), (-0.001, "1969-12-31T23:59:59.999Z"),
        (-1.5, "1969-12-31T23:59:58.500Z"),
    ])
    func anInstantIsWrittenToTheNearestMillisecond(seconds: Double, written: String) throws {
        let encoded = try SailJSON.encode([Date(timeIntervalSince1970: seconds)])
        #expect(String(decoding: encoded, as: UTF8.self) == #"[""# + written + #""]"#)
        let read = try SailJSON.decode([Date].self, from: encoded, route: "cache")
        #expect(read.map(\.milliseconds) == [Int64((seconds * 1000).rounded())])
    }

    @Test func aWordAModelDoesNotKnowIsWrittenBackAsItCame() throws {
        let whoami = Whoami(
            fde: "uday", name: "uday", displayName: "Uday", email: "uday@example.com", role: .unknown("harbormaster"),
            capabilities: [.known(.read), .unknown("moor")], version: "1.2.3"
        )
        #expect(try roundTrip(whoami) == whoami)
        let written = try #require(try JSONSerialization.jsonObject(with: SailJSON.encode(whoami)) as? [String: Any])
        #expect(written["role"] as? String == "harbormaster" && written["capabilities"] as? [String] == ["read", "moor"])
    }
}

/// `value` written as the client writes JSON and read back as it reads the server's.
func roundTrip<Value: Codable>(_ value: Value) throws -> Value {
    try SailJSON.decode(Value.self, from: SailJSON.encode(value), route: "cache")
}
