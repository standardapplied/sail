import Foundation
import SailAPI
import SailKitTestSupport
import Testing

@Suite struct SchemaVersionTests {
    private func client(answering exchange: Exchange) -> SailClient {
        SailClient(transport: RecordedServer([exchange]), token: "tok")
    }

    @Test func aBodyOfANewerWireIsRefusedWithoutGuessingAtIt() async throws {
        let newer = try Exchange("me", in: "wire").altered(at: ["schema_version"], to: 2)
        do {
            _ = try await client(answering: newer).read(.me)
            Issue.record("a body of schema_version 2 was read")
        } catch {
            #expect(error == .newerThanThisApp(route: "GET /v1/me", version: 2))
            #expect(error.needsUpdate)
            #expect(!error.mayTryAgain)
            #expect(error.description == "Sail needs to be updated to read what your control plane sends.")
        }
    }

    @Test func aNewerWireIsRefusedEvenWhenItsShapesNoLongerFit() async throws {
        let strange = try Exchange("me", in: "wire").altered(at: ["schema_version"], to: 7).altered(at: ["person"], to: "someone")
        do {
            _ = try await client(answering: strange).send(.me)
            Issue.record("a body of schema_version 7 was read")
        } catch {
            #expect(error.needsUpdate)
        }
    }

    @Test func theVersionTheKitKnowsIsRead() async throws {
        let known = try Exchange("me", in: "wire")
        let me = try await client(answering: known).send(.me)
        #expect(me.person.name == "Bob")
    }

    @Test func aBodyWithNoVersionIsRead() async throws {
        let bare = try Exchange("me", in: "wire").altered(at: ["schema_version"], to: nil)
        let me = try await client(answering: bare).send(.me)
        #expect(me.person.name == "Bob")
    }

    @Test func aRefusalIsTheServersWordsWhateverVersionItCarries() async throws {
        let refused = try Exchange("refusal-not-found", in: "wire").altered(at: ["schema_version"], to: 9)
        do {
            _ = try await client(answering: refused).send(.members(channel: "c"))
            Issue.record("a refusal was read as an answer")
        } catch {
            #expect(!error.needsUpdate)
        }
    }
}
