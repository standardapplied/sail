import Foundation
import SailAPI
import SailKitTestSupport
import Testing

@Suite struct ThreadActivityTests {
    private func page(_ exchange: Exchange) async throws -> ThreadPage {
        try await SailClient(transport: RecordedServer([exchange]), token: "tok").send(.threads(channel: "00000000-0000-7000-8000-000000000001", limit: 50))
    }

    @Test func aThreadWithNoActivityIsReadWithoutAndWrittenBackWithout() async throws {
        let read = try await page(try Exchange("channel-threads", in: "wire").altered(at: ["threads", 0, "activity"], to: nil)).threads[0]
        #expect(read.activity == nil)
        let written = try String(decoding: SailJSON.encode(read), as: UTF8.self)
        #expect(!written.contains("activity"))
    }

    @Test func aThreadWithActivityIsReadAndWrittenBack() async throws {
        let read = try await page(try Exchange("channel-threads", in: "wire").altered(at: ["threads", 0, "activity"], to: 42)).threads[0]
        #expect(read.activity == 42)
        let written = try String(decoding: SailJSON.encode(read), as: UTF8.self)
        #expect(written.contains("\"activity\":42"))
    }
}
