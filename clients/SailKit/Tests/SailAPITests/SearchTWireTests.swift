import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// Section T wire contracts (WIRE.md section 4zp, T1–T5): message author name & kind, artifacts in `GET /v1/search` (`scope=all` and
/// paged `scope=artifacts`), per-kind `more` flags, exact UTF-16 `matches` ranges, and the `GET /v1/artifacts?q=` golden.
@Suite struct SearchTWireTests {
    @Test func artifactsSearchGoldenDecodesCleanly() async throws {
        let exchange = try Exchange("artifacts-search", in: "wire-next")
        let (page, seq) = try await SailClient(transport: RecordedServer([exchange]), token: "tok").read(.artifacts(matching: "Northwind"))
        #expect(seq > Cursor(0))
        #expect(page.artifacts.count == 2)
        #expect(page.artifacts[0].title == "Northwind Q4 board model")
        #expect(page.artifacts[0].kind == .known(.sheet))
        #expect(page.artifacts[1].title == "Northwind Q4 executive summary")
        #expect(page.artifacts[1].kind == .known(.doc))
    }

    @Test func searchAllWithArtifactsCarriesAuthorInfoMoreFlagsAndExactMatchRanges() async throws {
        let exchange = try Exchange("search-all-with-artifacts", in: "wire-next")
        let (results, seq) = try await SailClient(transport: RecordedServer([exchange]), token: "tok").read(.search("Northwind", limit: 1))
        #expect(seq > Cursor(0))
        #expect(results.query == "Northwind")
        #expect(results.next == nil)

        let more = try #require(results.more)
        #expect(more.artifacts == true && more.threads == false)

        let message = try #require(results.messages.first)
        #expect(message.authorName == "Sam")
        #expect(message.authorKind == .known(.person))
        #expect(message.matches == [SearchMatch(start: 10, length: 9)])

        let thread = try #require(results.threads.first)
        #expect(thread.matches == [SearchMatch(start: 0, length: 9)])

        let artifact = try #require(results.artifacts.first)
        #expect(artifact.title.contains("Northwind"))
        #expect(artifact.matches == [SearchMatch(start: 0, length: 9)])

        // Round-trip key parity with recorded golden body (ignoring schema_version).
        let encoded = try JSONSerialization.jsonObject(with: SailJSON.encode(results)) as? [String: Any]
        let expected = (try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any])?.filter { $0.key != "schema_version" }
        #expect(encoded as NSDictionary? == expected as NSDictionary?)
    }

    @Test func searchArtifactsScopePagesAndRoundTrips() async throws {
        #expect(SearchScope.artifacts.pages == true)
        #expect(SearchScope.all.pages == false)
        #expect(SearchScope.people.pages == false)
        #expect(Endpoint.search("Northwind", scope: .artifacts, limit: 1, before: "cur").request.route == "GET /v1/search?q=Northwind&scope=artifacts&limit=1&before=cur")

        let exchange = try Exchange("search-artifacts-paged", in: "wire-next")
        let (results, seq) = try await SailClient(transport: RecordedServer([exchange]), token: "tok").read(.search("Northwind", scope: .artifacts, limit: 1))
        #expect(seq > Cursor(0))
        #expect(results.artifacts.count == 1)
        #expect(results.messages.isEmpty && results.threads.isEmpty && results.people.isEmpty)
        #expect(results.more == SearchResults.More(messages: false, threads: false, people: false, artifacts: true))
        #expect(results.next != nil)

        let encoded = try JSONSerialization.jsonObject(with: SailJSON.encode(results)) as? [String: Any]
        let expected = (try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any])?.filter { $0.key != "schema_version" }
        #expect(encoded as NSDictionary? == expected as NSDictionary?)
    }
}
