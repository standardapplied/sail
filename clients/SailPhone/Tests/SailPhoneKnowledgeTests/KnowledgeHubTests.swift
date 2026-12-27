import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneKnowledge
import SailPhoneSessionDemo
import SailSession
import Testing

/// Knowledge on the phone over the demo server (its answers in the recorded shapes): a folder read whole then paged, a file read a
/// window at a time, and the stream's changes reading again only what they touch.
@MainActor
@Suite struct KnowledgeHubTests {
    private static let goldens = DemoGoldens(
        root: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "SailKit/Tests/Goldens")
    )

    private func served(_ mode: DemoKnowledge.Mode = .full) -> (KnowledgeHub, DemoServer) {
        let server = DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(mode: mode)])
        let client = SailClient(transport: server, token: "demo")
        return (KnowledgeHub(reach: { client }), server)
    }

    private func asked(_ server: DemoServer, _ path: String) async -> Int {
        await server.asked.filter { $0.path.split(separator: "?").first.map(String.init) == path }.count
    }

    /// Yields until `condition` holds, counted in turns.
    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0 ..< 5000 {
            if await condition() { return true }
            await Task.yield()
        }
        return await condition()
    }

    @Test func theCompanysTopListsItsFoldersFirstAndCountsThemOnceEverythingIsRead() async {
        let (hub, _) = served()
        let top = hub.folder(.company, prefix: "")
        #expect(await eventually { top.state == .read })
        #expect(top.complete)
        let listing = KnowledgeListing(top.files, under: "", complete: top.complete, now: Date())
        #expect(listing.entries.map(\.id).prefix(3) == ["folder:customers/", "folder:playbooks/", "folder:policies/"])
        let folders = listing.entries.compactMap { (entry: KnowledgeListing.Entry) -> KnowledgeListing.Folder? in
            if case let .folder(folder) = entry { folder } else { nil }
        }
        #expect(folders.map(\.detail) == ["3 files", "2 files", "4 files"] && folders.map(\.locked) == [false, false, true])
    }

    @Test func aFileIsReadAWindowOfLinesAtATimeAsItScrolls() async {
        let (hub, server) = served()
        let file = hub.file(DemoKnowledge.Known.accounts)
        #expect(await eventually { file.state == .read })
        #expect(file.nextLine == KnowledgeFileRead.window + 1 && file.content.split(separator: "\n").count == KnowledgeFileRead.window)
        file.more()
        #expect(await eventually { file.nextLine == nil && !file.reachingMore })
        #expect(file.content.split(separator: "\n").count == 413)
        #expect(await asked(server, "/v1/knowledge/\(DemoKnowledge.Known.accounts)") == 2)
    }

    @Test func aChangeReadsAgainOnlyTheFoldersOfItsScopeThatHoldItsPathAndItsFile() async {
        let (hub, server) = served()
        let top = hub.folder(.company, prefix: "")
        let policies = hub.folder(.company, prefix: "policies/")
        let mine = hub.folder(.mine, prefix: "")
        let pricing = hub.file(DemoKnowledge.Known.pricing)
        #expect(await eventually { top.state == .read && policies.state == .read && mine.state == .read && pricing.state == .read })
        #expect(await asked(server, "/v1/knowledge") == 3)
        let change = KnowledgeChange(id: DemoKnowledge.Known.pricing, scope: .known(.company), path: "pricing.md", revision: 9)
        hub.told(KnowledgeTold(changes: [change]))
        #expect(await eventually { await asked(server, "/v1/knowledge") == 4 })
        #expect(await eventually { await asked(server, "/v1/knowledge/\(DemoKnowledge.Known.pricing)") == 2 })
        let gone = KnowledgeChange(id: DemoKnowledge.Known.pricing, scope: .known(.company), path: "pricing.md", revision: 10, deleted: true)
        hub.told(KnowledgeTold(changes: [gone]))
        #expect(pricing.state == .gone)
        #expect(await eventually { await asked(server, "/v1/knowledge") == 5 }, "the top that held it reads again, not policies/ nor Mine")
        hub.told(KnowledgeTold(afterBreak: true))
        #expect(await eventually { await asked(server, "/v1/knowledge") == 8 }, "after a break every folder held is read again")
    }

    @Test func aFolderThatCannotBeReadSaysTheServersWords() async {
        let (hub, _) = served(.failed)
        let top = hub.folder(.company, prefix: "")
        #expect(await eventually { top.state != .reading })
        #expect(top.state == .failed("The server could not read knowledge just now."))
    }

    @Test func theDemosSaveAnswersInTheRecordedShapes() async throws {
        let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(save: .conflict)]), token: "demo")
        let endpoint: Endpoint<KnowledgeSaved> = try .writeKnowledge(.company, path: "pricing.md", content: "x", expectedRevision: 4)
        guard case let .conflict(conflict) = try await client.writeKnowledge(endpoint) else {
            Issue.record("the demo's conflict is one")
            return
        }
        #expect(conflict.currentRevision == 5 && conflict.updatedByName == "Chief of Staff")
        let refusing = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(save: .refused)]), token: "demo")
        await #expect(throws: SailError.self) { _ = try await refusing.writeKnowledge(endpoint) }
    }
}
