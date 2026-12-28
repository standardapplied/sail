import Foundation
import SailAPI
import SailPanels
@testable import SailPhoneKnowledge
import SailPhoneSessionDemo
import SailPhoneShell
import SailPhoneShellDemo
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

    private func served(_ mode: DemoKnowledge.Mode = .full, moreFails: Bool = false) -> (KnowledgeHub, DemoServer) {
        let server = DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(mode: mode, moreFails: moreFails)])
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

    @Test func theCompanysTopListsItsFoldersFirstWithTheServersCounts() async {
        let (hub, server) = served()
        let top = hub.folder(.company, prefix: "")
        #expect(await eventually { top.state == .read })
        #expect(await server.asked.map(\.path) == ["/v1/knowledge?scope=company&depth=1&limit=200"], "one level, never every file")
        let listing = top.listing
        #expect(listing.entries.map(\.id).prefix(3) == ["folder:customers/", "folder:playbooks/", "folder:policies/"])
        let folders = listing.entries.compactMap { (entry: KnowledgeListing.Entry) -> KnowledgeListing.Folder? in
            if case let .folder(folder) = entry { folder } else { nil }
        }
        #expect(folders.map(\.detail) == ["3 files", "3 files", "4 files"] && folders.map(\.locked) == [false, false, true])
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

    @Test func aChangeIsPatchedInPlaceInTheFoldersOfItsScopeThatHoldItAndItsFileReadAgain() async {
        let (hub, server) = served()
        let top = hub.folder(.company, prefix: "")
        let policies = hub.folder(.company, prefix: "policies/")
        let mine = hub.folder(.mine, prefix: "")
        let pricing = hub.file(DemoKnowledge.Known.pricing)
        #expect(await eventually { top.state == .read && policies.state == .read && mine.state == .read && pricing.state == .read })
        let file = "/v1/knowledge/\(DemoKnowledge.Known.pricing)"
        let lists = await asked(server, "/v1/knowledge"), reads = await asked(server, file)
        #expect(lists == 3 && reads == 1)
        let rows = top.listing.entries.map(\.id)
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: DemoKnowledge.Known.pricing, scope: .known(.company), path: "pricing.md", revision: 9)]))
        #expect(await eventually { await asked(server, file) == 3 }, "the top reads the one file, its page reads it again")
        #expect(await asked(server, "/v1/knowledge") == 3, "no folder is read again whole: not the top, not policies/, not Mine")
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_demo_refunds", scope: .known(.company), path: "policies/refunds.md", revision: 4)]))
        #expect(await eventually { await asked(server, "/v1/knowledge") == 4 }, "a change deeper under the top reads its level again, for its counts")
        #expect(await asked(server, "/v1/knowledge/knw_demo_refunds") == 1, "policies/ holds it right under it and reads it alone")
        #expect(top.listing.entries.map(\.id) == rows)
        let gone = KnowledgeChange(id: DemoKnowledge.Known.pricing, scope: .known(.company), path: "pricing.md", revision: 10, deleted: true)
        hub.told(KnowledgeTold(changes: [gone]))
        #expect(pricing.state == .gone && !top.holds(DemoKnowledge.Known.pricing), "taken out in place")
        hub.told(KnowledgeTold(afterBreak: true))
        #expect(await eventually { await asked(server, "/v1/knowledge") == 7 }, "after a break every folder held is read again")
    }

    @Test func aFileMovedAwayIsReadByTheFolderThatHeldItAndNoOther() async {
        let (hub, server) = served()
        let policies = hub.folder(.company, prefix: "policies/")
        #expect(await eventually { policies.state == .read })
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: DemoKnowledge.Known.pricing, scope: .known(.company), path: "pricing.md", revision: 5)]))
        let refunds = "knw_demo_refunds"
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: refunds, scope: .known(.company), path: "old/refunds.md", revision: 4)]))
        #expect(await eventually { await asked(server, "/v1/knowledge/\(refunds)") == 1 }, "it held the file, so its move reaches it")
        #expect(await asked(server, "/v1/knowledge/\(DemoKnowledge.Known.pricing)") == 0, "a file it never held, elsewhere, touches nothing")
    }

    @Test func readsAskedWhileOneIsOutAreMadeOnceAfterIt() async {
        let (hub, server) = served()
        let top = hub.folder(.company, prefix: "")
        top.refresh()
        top.refresh()
        top.refresh()
        #expect(await eventually { top.state == .read })
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(await asked(server, "/v1/knowledge") == 2, "the first, then one for every ask made while it was out")
    }

    @Test func aNextWindowThatFailsSaysSoAndIsAskedAgain() async {
        let (hub, server) = served(moreFails: true)
        let file = hub.file(DemoKnowledge.Known.accounts)
        #expect(await eventually { file.state == .read })
        file.more()
        #expect(await eventually { file.moreFailure != nil })
        #expect(file.moreFailure == "The server is busy; try again in a moment." && file.nextLine == KnowledgeFileRead.window + 1 && file.state == .read)
        file.more()
        #expect(await eventually { await asked(server, "/v1/knowledge/\(DemoKnowledge.Known.accounts)") == 3 })
    }

    @Test func aTableIsParsedOffTheMainActorIntoRows() async {
        let (hub, _) = served()
        let file = hub.file(DemoKnowledge.Known.accounts)
        #expect(await eventually { file.shown != nil })
        guard case let .table(rows)? = file.shown else {
            Issue.record("a csv is a table")
            return
        }
        #expect(rows.first == ["account", "owner", "seats", "plan", "renews"] && rows.count == KnowledgeFileRead.window)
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

    /// The first version over the demo (WIRE.md 4zy, AC3), in the recorded shape: diffed against nothing, every line added.
    @Test func theDemosFirstVersionIsEveryLineAdded() async throws {
        let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge()]), token: "demo")
        let diff = try await client.send(.knowledgeDiff(DemoKnowledge.Known.pricing, from: 0, to: 1))
        let lines = try #require(diff.hunks.first).lines
        #expect(diff.from == 0 && diff.deletions == 0 && diff.additions == lines.count && lines.allSatisfy { $0.op == .known(.add) })
        #expect(KnowledgeWords.change(DiffFacts(knowledge: diff), from: diff.from, to: diff.to) == "Added · \(lines.count) added")
    }

    /// A file's history over the demo, in the recorded shape: newest first, each against the one before, and one written back as the
    /// file's newest revision.
    @Test func theDemosHistoryReadsNewestFirstAndARestoreIsTheNewestRevision() async throws {
        let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge()]), token: "demo")
        let versions = try await client.send(.knowledgeRevisions(DemoKnowledge.Known.pricing))
        let history = KnowledgeHistory(versions, now: Date())
        #expect(history.rows.map(\.id) == [4, 3, 2, 1] && history.rows.map(\.before) == [3, 2, 1, 0])
        #expect(history.rows.map(\.mark) == [.agent("Chief of Staff"), .person("Ada Lovelace"), .agent("Codex"), .person("Mira Kim")], "marks as the server says")
        #expect(history.rows.map(\.summary).last == "Created")
        let restored = try await client.send(try .restoreKnowledge(DemoKnowledge.Known.pricing, revision: 2, expectedRevision: 4))
        #expect(restored.file.revision == 5)
        let refusing = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(save: .refused)]), token: "demo")
        await #expect(throws: SailError.self) { _ = try await refusing.send(try .restoreKnowledge(DemoKnowledge.Known.pricing, revision: 2, expectedRevision: 4)) }
    }

    /// A restore over a file someone else changed (WIRE.md 4zy, AC1), over the demo in the recorded shape: a conflict naming who and the
    /// revision it is at, never a restore; told it, the hub notes that revision and reads the file's page and history again.
    @Test func aRestoreRefusedForItsRevisionIsTheConflictAndTheFileIsReadAgain() async throws {
        let server = DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(save: .conflict)])
        let client = SailClient(transport: server, token: "demo")
        let endpoint: Endpoint<KnowledgeSaved> = try .restoreKnowledge(DemoKnowledge.Known.pricing, revision: 2, expectedRevision: 4)
        guard case let .conflict(conflict) = try await client.writeKnowledge(endpoint) else {
            Issue.record("the demo's stale restore is a conflict")
            return
        }
        #expect(conflict.currentRevision == 5 && conflict.updatedByName == "Chief of Staff")
        let hub = KnowledgeHub(reach: { client })
        let page = hub.file(DemoKnowledge.Known.pricing)
        let history = hub.history(DemoKnowledge.Known.pricing)
        #expect(await eventually { page.state == .read && history.versions != nil })
        hub.outdated(DemoKnowledge.Known.pricing, at: conflict.currentRevision)
        #expect(hub.seen.revision(DemoKnowledge.Known.pricing) == 5 && hub.seen.path(DemoKnowledge.Known.pricing) == nil, "a refusal names no path")
        #expect(await eventually { await asked(server, "/v1/knowledge/\(DemoKnowledge.Known.pricing)") == 2 }, "its page reads it again")
        #expect(await eventually { await asked(server, "/v1/knowledge/\(DemoKnowledge.Known.pricing)/revisions") == 2 }, "and its history")
        hub.outdated(DemoKnowledge.Known.pricing, at: 3)
        #expect(hub.seen.revision(DemoKnowledge.Known.pricing) == 5, "an older revision never takes a newer one's place")
    }

    /// The counts are read when the card comes up, again on a change while it is up, and never while it is down.
    @Test func theCountsAreReadWhileTheCardIsUpAndOnAChange() async {
        let (hub, server) = served()
        hub.counts.show()
        #expect(await eventually { hub.counts.counts != nil })
        #expect(hub.counts.counts == KnowledgeCounts(company: 14, person: 2, channels: [DemoCompany.recordedChannel: 3]))
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_x", scope: .known(.person), path: "x.md", revision: 1)]))
        #expect(await eventually { await asked(server, "/v1/knowledge/counts") == 2 })
        #expect(await eventually { !hub.counts.isReading })
        hub.counts.hide()
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_y", scope: .known(.person), path: "y.md", revision: 1)]))
        #expect(!hub.counts.isReading, "nothing is asked while the card is down")
        hub.counts.show()
        #expect(hub.counts.counts == nil && hub.counts.isReading, "the card comes up saying no counts until they are read again")
    }

    /// A row added to the demo's table by its id answers in the recorded shape, the file a line longer; refused as the recorded wrong
    /// width is.
    @Test func aRowAddedToTheDemosTableAnswersTheFileALineLonger() async throws {
        let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge()]), token: "demo")
        let endpoint: Endpoint<KnowledgeAppended> = try .appendKnowledgeRows(DemoKnowledge.Known.accounts, rows: [["Initech", "Ada", "12", "Team", "2027-01-15"]])
        let added = try await client.send(endpoint)
        #expect(added.appendedLines == 1 && added.file.revision == 13 && added.file.lineCount == 414)
        let refusing = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(save: .refused)]), token: "demo")
        await #expect(throws: SailError.self) { _ = try await refusing.send(endpoint) }
    }

    /// A rename over the demo answers the file at its new path and next revision; refused as changed since (WIRE.md 4zy, AC6), the
    /// conflict naming who; a path taken, in the server's words.
    @Test func aRenameAnswersTheNewPathAndARefusalTheServersWords() async throws {
        let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge()]), token: "demo")
        let renamed = try await client.send(try .renameKnowledge(DemoKnowledge.Known.pricing, to: "archive/pricing.md", expectedRevision: 4))
        #expect(renamed.file.path == "archive/pricing.md" && renamed.file.revision == 5)
        let endpoint: Endpoint<KnowledgeSaved> = try .renameKnowledge(DemoKnowledge.Known.pricing, to: "glossary.md", expectedRevision: 4)
        let stale = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(save: .conflict)]), token: "demo")
        guard case let .conflict(conflict) = try await stale.writeKnowledge(endpoint) else {
            Issue.record("the demo's stale rename is a conflict")
            return
        }
        #expect(conflict.currentRevision == 5 && conflict.updatedByName == "Chief of Staff")
        let refusing = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(save: .refused)]), token: "demo")
        do {
            _ = try await refusing.writeKnowledge(endpoint)
            Issue.record("a path taken is refused")
        } catch {
            #expect(KnowledgeSaid.words(error) == "A knowledge file already exists at 'glossary.md'.")
        }
    }

    /// The editor opens only an exact, whole read of a file within the ceiling: a read without `raw`, a truncated one and a file past the
    /// ceiling are each said, never opened (and so never saved whole).
    @Test func theEditorOpensOnlyAnExactWholeReadWithinTheCeiling() async throws {
        func read(_ reading: DemoKnowledge.Reading) async throws -> KnowledgeRead {
            let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(reading: reading)]), token: "demo")
            return try await client.send(KnowledgeEditScreen.reading(DemoKnowledge.Known.pricing))
        }
        let exact = try await read(.exact)
        guard case let .draft(made) = KnowledgeEditScreen.opening(exact, scope: .company) else {
            Issue.record("an exact read opens")
            return
        }
        #expect(made.original == exact.content && made.revision == 4)
        #expect(KnowledgeEditScreen.opening(try await read(.windowed), scope: .company) == .closed(KnowledgeWords.notExact))
        #expect(KnowledgeEditScreen.opening(try await read(.large), scope: .company) == .closed(KnowledgeWords.tooLargeToEdit))
        let cut = KnowledgeRead(file: exact.file, content: "# Pricing", startLine: 1, endLine: 1, totalLines: 13, truncated: true, raw: true)
        #expect(KnowledgeEditScreen.opening(cut, scope: .company) == .closed(KnowledgeWords.notExact))
    }

    /// A table offers a row to add only where its header names a column.
    @Test func onlyATableWhoseHeaderNamesAColumnOffersARow() {
        #expect(KnowledgeFileScreen.header(.table([["account", "owner"], ["Acme", "Ada"]])) == ["account", "owner"])
        #expect(KnowledgeFileScreen.header(.table([[""], ["Acme"]])) == nil)
        #expect(KnowledgeFileScreen.header(.table([[" ", ""]])) == nil && KnowledgeFileScreen.header(.table([])) == nil)
        #expect(KnowledgeFileScreen.header(.text(["a,b"])) == nil)
    }

    /// A next page asked before the first page is read again lands nowhere: the newer listing never takes a page of the older one, and
    /// no file is held twice.
    @Test func aNextPageOfAnOlderListingIsDropped() async {
        let gate = PageGate()
        let server = DemoServer(goldens: Self.goldens, scripts: [Paged(gate: gate)])
        let client = SailClient(transport: server, token: "demo")
        let hub = KnowledgeHub(reach: { client })
        let top = hub.folder(.company, prefix: "")
        #expect(await eventually { top.state == .read && top.next == "c2" })
        top.more()
        #expect(await eventually { await gate.waiting == 1 })
        await top.reload()
        await gate.release()
        #expect(await eventually { !top.reachingMore })
        #expect(top.files.map(\.id) == ["knw_a"] && top.next == "c2", "the stale page is dropped")
        top.more()
        #expect(await eventually { top.next == nil })
        #expect(top.files.map(\.id) == ["knw_a", "knw_b"])
    }

    /// The last file held taken out while pages are left keeps the cursor (WIRE.md 4zy, AC5: it resumes from its path even once its
    /// file is gone): nothing is read again, and the next page goes on from it.
    @Test func theLastFileGoneWhilePagesAreLeftKeepsTheCursor() async {
        let gate = PageGate()
        let server = DemoServer(goldens: Self.goldens, scripts: [Paged(gate: gate)])
        let client = SailClient(transport: server, token: "demo")
        let hub = KnowledgeHub(reach: { client })
        let top = hub.folder(.company, prefix: "")
        #expect(await eventually { top.state == .read && top.next == "c2" })
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_a", scope: .known(.company), path: "a.md", revision: 2, deleted: true)]))
        #expect(top.files.isEmpty && top.next == "c2", "taken out in place, the cursor kept")
        await gate.release()
        top.more()
        #expect(await eventually { top.next == nil && !top.reachingMore })
        #expect(top.files.map(\.id) == ["knw_b"] && top.state == .read)
        let paths = await server.asked.map(\.path).filter { $0.hasPrefix("/v1/knowledge?") }
        #expect(paths.filter { !$0.contains("cursor") }.count == 1 && paths.filter { $0.contains("cursor=c2") }.count == 1, "the first page never read again")
    }

    /// A file told made while pages are left goes in where its path sorts at or before the edge the server listed to (the cursor's file,
    /// which a delete never moves), even once every file held up to it is gone; one past the edge waits for the page that holds it.
    @Test func aFileMadeBeforeTheListedEdgeIsShownWhateverWentFromWhatIsHeld() async {
        let server = DemoServer(goldens: Self.goldens, scripts: [Edged()])
        let client = SailClient(transport: server, token: "demo")
        let hub = KnowledgeHub(reach: { client })
        let top = hub.folder(.company, prefix: "")
        #expect(await eventually { top.state == .read && top.next == "c2" })
        #expect(top.files.map(\.path) == ["a.md", "c.md"])
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_c", scope: .known(.company), path: "c.md", revision: 2, deleted: true)]))
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_bb", scope: .known(.company), path: "b.md", revision: 1)]))
        #expect(await eventually { top.holds("knw_bb") }, "b.md sorts before c.md, where the next page resumes")
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_zz", scope: .known(.company), path: "z.md", revision: 1)]))
        #expect(await eventually { await server.asked.contains { $0.path.hasPrefix("/v1/knowledge/knw_zz") } })
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(!top.holds("knw_zz"), "past the edge, the next page holds it")
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_a", scope: .known(.company), path: "a.md", revision: 2, deleted: true)]))
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_bb", scope: .known(.company), path: "b.md", revision: 2, deleted: true)]))
        #expect(top.files.isEmpty && top.next == "c2")
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_00", scope: .known(.company), path: "0.md", revision: 1)]))
        #expect(await eventually { top.holds("knw_00") }, "with nothing held, the edge still decides")
        top.more()
        #expect(await eventually { top.next == nil && !top.reachingMore })
        #expect(top.files.map(\.path) == ["0.md", "d.md"])
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: "knw_zz", scope: .known(.company), path: "z.md", revision: 2)]))
        #expect(await eventually { top.holds("knw_zz") }, "every page read, a file goes in wherever it sorts")
    }

    /// The server's order, paths by their code points then ids, not a person's alphabet: "B.md" sorts before "a.md", and two files at
    /// one path (never, but ordered all the same) by id.
    @Test func theEdgeIsTheServersOrder() {
        #expect(KnowledgeFolderRead.precedes(("B.md", "knw_2"), ("a.md", "knw_1")))
        #expect(!KnowledgeFolderRead.precedes(("a.md", "knw_1"), ("B.md", "knw_2")))
        #expect(KnowledgeFolderRead.precedes(("a.md", "knw_1"), ("a.md", "knw_2")) && !KnowledgeFolderRead.precedes(("a.md", "knw_2"), ("a.md", "knw_2")))
        #expect(KnowledgeFolderRead.precedes(("e\u{301}.md", "knw_1"), ("\u{e9}.md", "knw_1")), "by code points, never folded")
    }

    /// A file's history is read again when the stream says the file changed, and a version is not offered for restore while the file is
    /// known at a newer revision than the history lists.
    @Test func theHistoryReadsAgainOnAChangeAndWithholdsRestoreWhileBehind() async throws {
        let (hub, server) = served()
        let read = hub.history(DemoKnowledge.Known.pricing)
        #expect(await eventually { read.versions != nil })
        let versions = try #require(read.versions)
        let history = KnowledgeHistory(versions, now: Date())
        let older = try #require(history.rows.last)
        #expect(older.before == 0, "the oldest kept is diffed against nothing and offered for restore under the same rules")
        #expect(KnowledgeHistoryScreen.restores(older, of: history, writes: true, seen: hub.seen.revision(DemoKnowledge.Known.pricing)))
        hub.told(KnowledgeTold(changes: [KnowledgeChange(id: DemoKnowledge.Known.pricing, scope: .known(.company), path: "pricing.md", revision: 5)]))
        #expect(await eventually { await asked(server, "/v1/knowledge/\(DemoKnowledge.Known.pricing)/revisions") == 2 })
        #expect(!KnowledgeHistoryScreen.restores(older, of: history, writes: true, seen: hub.seen.revision(DemoKnowledge.Known.pricing)), "behind the file")
        #expect(!KnowledgeHistoryScreen.restores(try #require(history.rows.first), of: history, writes: true, seen: nil), "never the newest")
        #expect(!KnowledgeHistoryScreen.restores(older, of: history, writes: false, seen: nil), "never by one who may not write")
    }

    /// A restore that took goes back to the file's page already under it, taking the history and the version off the path, and pushes
    /// no new page: Back from the file reaches no second Restore.
    @Test func aRestoreGoesBackToTheFilesPageUnderIt() {
        let shell = PhoneShellModel(phase: .signedIn(FakeShell.me))
        let named = KnowledgeFileName(scope: .company, id: DemoKnowledge.Known.pricing, path: "pricing.md", protected: false)
        let file = PhoneDestination.knowledge(.file(.company, id: named.id))
        let version = PhoneDestination.knowledge(.version(named, KnowledgeVersion(from: 2, to: 3, detail: "Ada", newest: 4, capped: false, restores: true)))
        shell.select(.knowledge(.top(.company)))
        for page in [file, .knowledge(.history(named)), version] { shell.push(page) }
        #expect(KnowledgeDiffScreen.backToFile(named, in: shell))
        #expect(shell.holds(file) && !shell.holds(version) && !shell.holds(.knowledge(.history(named))))
        let other = KnowledgeFileName(scope: .company, id: "knw_other", path: "other.md", protected: false)
        #expect(!KnowledgeDiffScreen.backToFile(other, in: shell) && !shell.holds(.knowledge(.file(.company, id: "knw_other"))), "never a new page")
    }

    /// A restore answered once the person has left its version page moves nothing: the page is no longer on top, so its answer is said
    /// by a toast and the path stays where they went.
    @Test func aRestoreAnsweredAfterThePersonLeftMovesNothing() {
        let shell = PhoneShellModel(phase: .signedIn(FakeShell.me))
        let named = KnowledgeFileName(scope: .company, id: DemoKnowledge.Known.pricing, path: "pricing.md", protected: false)
        let version = PhoneDestination.knowledge(.version(named, KnowledgeVersion(from: 2, to: 3, detail: "Ada", newest: 4, capped: false, restores: true)))
        shell.select(.knowledge(.top(.company)))
        for page in [PhoneDestination.knowledge(.file(.company, id: named.id)), .knowledge(.history(named)), version] { shell.push(page) }
        #expect(KnowledgeDiffScreen.onTop(version, in: shell) && KnowledgeDiffScreen.onTop(version, in: nil))
        let elsewhere = PhoneDestination.knowledge(.diff(file: named.id, path: "pricing.md", from: 3, to: 4))
        shell.push(elsewhere)
        #expect(!KnowledgeDiffScreen.onTop(version, in: shell))
        shell.selectTab(.inbox)
        #expect(!KnowledgeDiffScreen.onTop(version, in: shell), "another tab shown is somewhere else too")
    }

    /// A file moved out of a folder leaves it, and the folder it now sits deeper under reads its level again for its counts.
    @Test func aFileMovedLeavesTheFolderThatHeldItAndTheFolderAboveReadsAgain() async throws {
        let server = DemoServer(goldens: Self.goldens, scripts: [Moving()])
        let client = SailClient(transport: server, token: "demo")
        let hub = KnowledgeHub(reach: { client })
        let top = hub.folder(.company, prefix: "")
        let sub = hub.folder(.company, prefix: "sub/")
        #expect(await eventually { top.state == .read && sub.holds("knw_b") })
        let old = try #require(sub.files.first)
        let moved = KnowledgeFile(
            id: "knw_b", scope: .known(.company), path: "other/b.md", sizeBytes: 1, lineCount: 1, revision: 2, createdBy: "fde_1", createdAt: old.createdAt,
            updatedBy: "fde_1", updatedAt: old.updatedAt
        )
        hub.moved(from: old, to: moved)
        #expect(!sub.holds("knw_b"), "taken out where it was at once")
        #expect(await eventually { await server.asked.filter { $0.path.hasPrefix("/v1/knowledge?scope=company&depth=1") }.count == 2 }, "the top reads its level again")
        #expect(hub.seen.path("knw_b") == "other/b.md" && hub.seen.revision("knw_b") == 2, "titles follow the move")
    }

    /// A refused write is told by the file read again and whether its words changed between the two revisions, each read once; neither
    /// is guessed where it cannot be read.
    @Test func aRefusedWriteIsToldByTheFileReadAgainAndItsDiff() async {
        let (hub, server) = served()
        let now = await hub.reread(DemoKnowledge.Known.pricing, from: 4, to: 5)
        #expect(now.file?.path == "pricing.md" && now.file?.id == DemoKnowledge.Known.pricing && now.changed == true)
        let (reads, diffs) = (await asked(server, "/v1/knowledge/\(DemoKnowledge.Known.pricing)"), await asked(server, "/v1/knowledge/\(DemoKnowledge.Known.pricing)/diff"))
        #expect(reads == 1 && diffs == 1)
        let gone = await hub.reread("knw_gone", from: 1, to: 2)
        #expect(gone.file == nil && gone.changed == nil)
    }

    /// Someone else's move over the demo (`moved`): the restore refused as the recorded conflict, then the file read again in
    /// `archive/` a revision on, its words unchanged; the notice says the move in words and offers no change to see.
    @Test func aRestoreRefusedForAMoveIsToldAsTheMove() async throws {
        let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge(save: .moved)]), token: "demo")
        let hub = KnowledgeHub(reach: { client })
        let endpoint: Endpoint<KnowledgeSaved> = try .restoreKnowledge(DemoKnowledge.Known.pricing, revision: 2, expectedRevision: 4)
        guard case let .conflict(conflict) = try await client.writeKnowledge(endpoint) else {
            Issue.record("the demo's move is a conflict")
            return
        }
        let now = await hub.reread(DemoKnowledge.Known.pricing, from: 4, to: conflict.currentRevision)
        #expect(now.file?.path == "archive/pricing.md" && now.file?.revision == 5 && now.changed == false)
        var restore = KnowledgeRestore(revision: 2, newest: 4)
        _ = restore.send(seen: nil)
        restore.conflicted(conflict, path: "pricing.md", now: now.file, changed: now.changed)
        #expect(restore.notice?.words == "Chief of Staff moved this to archive/." && restore.notice?.changesWords == false)
    }

    /// A rename typed with no kind keeps the file's own, is sent over the revision read, and answers the file at its new path.
    @Test func aRenameIsSentAsANewPathOverTheRevisionRead() async throws {
        var draft = KnowledgeRenameDraft(path: "accounts.csv", revision: 12, admin: false)
        draft.typed = "accounts-2025"
        let sent = draft.send()
        let ask = try #require(sent)
        let endpoint: Endpoint<KnowledgeSaved> = try .renameKnowledge(DemoKnowledge.Known.accounts, to: ask.path, expectedRevision: ask.over)
        let body = try #require(try JSONSerialization.jsonObject(with: endpoint.request.body ?? Data()) as? [String: Any])
        #expect(body["path"] as? String == "accounts-2025.csv" && body["expected_revision"] as? Int == 12 && draft.step == .saving)
        let client = SailClient(transport: DemoServer(goldens: Self.goldens, scripts: [DemoKnowledge()]), token: "demo")
        let renamed = try await client.send(endpoint)
        #expect(renamed.file.path == "accounts-2025.csv" && renamed.file.revision == 13)
    }
}

/// Holds every next page until released.
private actor PageGate {
    private var held: [CheckedContinuation<Void, Never>] = []
    private var open = false

    var waiting: Int {
        held.count
    }

    func pass() async {
        if open { return }
        await withCheckedContinuation { (wait: CheckedContinuation<Void, Never>) in held.append(wait) }
    }

    func release() {
        open = true
        for wait in held { wait.resume() }
        held = []
    }
}

/// A company's top in two pages: `a.md` with a cursor, then `b.md`, the second held by `gate`.
private struct Paged: DemoScript {
    let gate: PageGate

    func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        guard request.path.hasPrefix("/v1/knowledge?") else { return nil }
        guard request.path.contains("cursor=") else { return Self.page(["a.md"], next: "c2") }
        await gate.pass()
        return Self.page(["b.md"], next: nil)
    }

    static func page(_ paths: [String], next: String?) -> HTTPResponse {
        let files = paths.map { (path: String) -> [String: Any] in
            [
                "id": "knw_" + path.prefix(1), "scope": "company", "path": path, "size_bytes": 1, "line_count": 1, "revision": 1, "protected": false,
                "created_by": "fde_1", "created_at": "2026-12-26T10:00:00.000Z", "updated_by": "fde_1", "updated_at": "2026-12-26T10:00:00.000Z",
            ]
        }
        var body: [String: Any] = ["folders": [], "files": files, "schema_version": 1]
        if let next { body["next_cursor"] = next }
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return HTTPResponse(status: 200, headers: ["content-type": "application/json"], body: data)
    }
}

/// A company's top in two pages: `a.md` and `c.md` with a cursor, then `d.md`; a file read by its id is the file at the path its id
/// names after `knw_`, doubled letters a single one (`knw_bb` is `b.md`).
private struct Edged: DemoScript {
    func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        if request.path.hasPrefix("/v1/knowledge/knw_") {
            let id = String(request.path.dropFirst("/v1/knowledge/".count).prefix { $0 != "?" })
            let path = String(id.dropFirst("knw_".count).prefix(1)) + ".md"
            let file = Moving.file(path, revision: 1).merging(["id": id]) { (_: Any, named: Any) -> Any in named }
            return Moving.json(["file": file, "content": "x", "start_line": 1, "end_line": 1, "total_lines": 1, "truncated": false])
        }
        guard request.path.hasPrefix("/v1/knowledge?") else { return nil }
        if request.path.contains("cursor=c2") { return Moving.json(["folders": [], "files": [Self.file("d.md")]]) }
        return Moving.json(["folders": [], "files": [Self.file("a.md"), Self.file("c.md")], "next_cursor": "c2"])
    }

    static func file(_ path: String) -> [String: Any] {
        Moving.file(path, revision: 1).merging(["id": "knw_" + path.prefix(1)]) { (_: Any, named: Any) -> Any in named }
    }
}

/// A company's top holding `a.md` and a folder `sub/` holding `sub/b.md`, which the server reads at `other/b.md` once moved.
private struct Moving: DemoScript {
    func answer(_ request: HTTPRequest, goldens _: DemoGoldens) async -> HTTPResponse? {
        if request.path.hasPrefix("/v1/knowledge/knw_b") {
            return Self.json(["file": Self.file("other/b.md", revision: 2), "content": "b", "start_line": 1, "end_line": 1, "total_lines": 1, "truncated": false])
        }
        guard request.path.hasPrefix("/v1/knowledge?") else { return nil }
        if request.path.contains("prefix=sub/") { return Self.json(["folders": [], "files": [Self.file("sub/b.md", revision: 1)]]) }
        return Self.json(["folders": [["path": "sub", "file_count": 1]], "files": [Self.file("a.md", revision: 1)]])
    }

    static func file(_ path: String, revision: Int) -> [String: Any] {
        let id = path.hasSuffix("b.md") ? "knw_b" : "knw_a"
        return [
            "id": id, "scope": "company", "path": path, "size_bytes": 1, "line_count": 1, "revision": revision, "protected": false, "created_by": "fde_1",
            "created_at": "2026-12-26T10:00:00.000Z", "updated_by": "fde_1", "updated_at": "2026-12-26T10:00:00.000Z",
        ]
    }

    static func json(_ body: [String: Any]) -> HTTPResponse {
        var body = body
        body["schema_version"] = 1
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return HTTPResponse(status: 200, headers: ["content-type": "application/json"], body: data)
    }
}
