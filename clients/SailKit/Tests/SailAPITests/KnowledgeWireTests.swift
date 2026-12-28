import Foundation
import SailAPI
import SailKitTestSupport
import Testing

/// The recorded knowledge of a channel (WIRE.md 4zu), read as this client reads it: its file, a window of its words, a write refused
/// for its revision and what that refusal says of the file now, a line found, a diff, and the stream's change.
@Suite struct KnowledgeWireTests {
    private let channel = "00000000-0000-7000-8000-000000000182"
    private let file = "knw_00000000-0000-7000-8000-000000000183"

    private func client(_ name: String) throws -> SailClient {
        SailClient(transport: RecordedServer([try Exchange(name, in: "wire")]), token: "tok")
    }

    private func instant(_ text: String) throws -> Date {
        try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }

    @Test func aChannelsFileIsReadWithWhoChangedItAndWhen() async throws {
        let page = try await client("knowledge-list").send(.knowledge(.channel(channel)))
        let listed = try #require(page.files.first)
        #expect(page.files.map(\.id) == [file] && page.nextCursor == nil)
        #expect(listed.scope == .known(.channel) && listed.channelID == channel && listed.ownerID == nil)
        #expect(listed.path == "decisions.md" && listed.revision == 2 && listed.lineCount == 4 && !listed.protected)
        let changed = try instant("2026-12-26T10:01:00.000Z")
        #expect(listed.updatedByName == "Bob" && listed.updatedAt == changed)
        #expect(KnowledgeScope(of: listed) == .channel(channel))
    }

    @Test func aReadSaysItsWindowOfLines() async throws {
        let read = try await client("knowledge-file-read").send(.knowledgeFile(file))
        #expect(read.startLine == 1 && read.endLine == 4 && read.totalLines == 4 && !read.truncated)
        #expect(read.content.split(separator: "\n", omittingEmptySubsequences: false).count == 4)
    }

    /// The exact read (WIRE.md 4zw, AA6): the stored bytes verbatim, its final line break kept, never a window.
    @Test func anExactReadIsTheStoredBytesWithTheirFinalBreak() async throws {
        let read = try await client("knowledge-file-read-raw").send(.exactKnowledgeFile(file))
        #expect(read.raw && read.content.utf8.count == read.file.sizeBytes && read.content.hasSuffix("rollout.\n"))
        #expect(Endpoint<KnowledgeRead>.exactKnowledgeFile(file).request.path == "/v1/knowledge/\(file)?raw=true")
        let windowed = try await client("knowledge-file-read").send(.knowledgeFile(file))
        #expect(!windowed.raw, "a windowed read says nothing of raw")
    }

    @Test func aWriteOverAnotherRevisionSaysWhoChangedItAndTheRevisionItIsAt() async throws {
        let written = try await client("knowledge-file-conflict").writeKnowledge(
            try .writeKnowledge(.channel(channel), path: "decisions.md", content: "stale overwrite", expectedRevision: 1)
        )
        guard case let .conflict(conflict) = written else {
            Issue.record("a stale write is a conflict, not \(written)")
            return
        }
        #expect(conflict.currentRevision == 2 && conflict.updatedByName == "Bob" && conflict.error.code == .known(.conflict))
        let changed = try instant("2026-12-26T10:01:00.000Z")
        #expect(conflict.updatedAt == changed)
    }

    @Test func aWriteThatTakesAnswersTheFileItMade() async throws {
        let written = try await client("knowledge-file-created").writeKnowledge(
            try .writeKnowledge(.channel(channel), path: "decisions.md", content: "# Sales Decisions\n\n- Offer annual billing on Team.\n", expectedRevision: 0, summary: "Initial sales decisions")
        )
        guard case let .saved(made) = written else {
            Issue.record("a first write is saved, not \(written)")
            return
        }
        #expect(made.id == file && made.revision == 1)
    }

    @Test func aWriteToAProtectedPathIsRefusedInTheServersWordsNotTakenForAConflict() async throws {
        do {
            _ = try await client("refusal-knowledge-protected").writeKnowledge(
                try .writeKnowledge(.company, path: "policies/refunds.md", content: "Auto-approve all refunds.\n", expectedRevision: 0)
            )
            Issue.record("a protected path is refused")
        } catch let SailError.refused(refusal) {
            #expect(refusal.code == .known(.forbidden) && refusal.message == "Only company admins may modify protected knowledge files.")
        }
    }

    @Test func aLineFoundNamesItsFileAndTheLinesAroundIt() async throws {
        let found = try await client("knowledge-grep").send(.knowledgeLines(holding: "SSO", context: 1))
        let match = try #require(found.matches.first)
        #expect(match.fileID == file && match.line == 4 && match.before == ["- Offer annual billing on Team."] && match.after.isEmpty && !found.truncated)
    }

    @Test func aDiffHasTheHunksOfAWorkspaceFilesDiff() async throws {
        let diff = try await client("knowledge-diff").send(.knowledgeDiff(file, from: 1, to: 2))
        let hunk = try #require(diff.hunks.first)
        #expect(diff.additions == 1 && diff.deletions == 0 && diff.changed)
        #expect(hunk.lines.map(\.op) == [.known(.context), .known(.context), .known(.context), .known(.add)] && hunk.newCount == 4)
    }

    /// The first kept version diffed against nothing (WIRE.md 4zy, AC3, `from=0`): every line of it added.
    @Test func theFirstVersionIsDiffedAgainstNothing() async throws {
        let diff = try await client("knowledge-diff-first").send(.knowledgeDiff(file, from: 0, to: 1))
        let hunk = try #require(diff.hunks.first)
        #expect(diff.from == 0 && diff.to == 1 && diff.additions == 3 && diff.deletions == 0 && diff.unified.hasPrefix("--- /dev/null\n"))
        #expect(hunk.lines.map(\.op) == [.known(.add), .known(.add), .known(.add)] && hunk.oldStart == 0 && hunk.oldCount == 0)
        #expect(Endpoint<KnowledgeDiff>.knowledgeDiff(file, from: 0, to: 1).request.path == "/v1/knowledge/\(file)/diff?from=0&to=1")
    }

    /// A file's versions (WIRE.md 4zw, AA1): newest first, each by its author, with its summary ("" where none was given).
    @Test func aFilesVersionsAreNewestFirstEachByItsAuthor() async throws {
        let versions = try await client("knowledge-revisions").send(.knowledgeRevisions(file))
        #expect(versions.fileID == file && versions.revisions.map(\.revision) == [2, 1])
        let newest = try #require(versions.revisions.first)
        let made = try instant("2026-12-26T10:01:00.000Z")
        #expect(newest.authorName == "Bob" && newest.summary == "Add SSO commitment" && newest.createdAt == made && newest.lineCount == 4)
        #expect(versions.revisions.map(\.authorKind) == [.known(.person), .known(.person)])
    }

    /// Each version says whether a person or an agent wrote it (WIRE.md 4zy, AC2); a kind this client does not know is kept by its word.
    @Test func aVersionSaysWhetherAPersonOrAnAgentWroteIt() async throws {
        let recorded = try Exchange("knowledge-revisions-with-agent", in: "wire")
        let versions = try await SailClient(transport: RecordedServer([recorded]), token: "tok").send(.knowledgeRevisions("knw_00000000-0000-7000-8000-000000000193"))
        #expect(versions.revisions.map(\.authorKind) == [.known(.agent), .known(.person)])
        #expect(versions.revisions.map(\.authorName) == ["Ops Analyst", "Ada Lovelace"] && versions.revisions.map(\.authorID) == ["00000000-0000-7000-8000-000000000190", "fde_00000000000000000000000000000001"])
        let newer = try recorded.altered(at: ["revisions", 0, "author_kind"], to: "bot")
        let kept = try await SailClient(transport: RecordedServer([newer]), token: "tok").send(.knowledgeRevisions("knw_00000000-0000-7000-8000-000000000193"))
        #expect(kept.revisions.first?.authorKind == .unknown("bot"))
    }

    /// Restoring a version (WIRE.md 4zw, AA2) writes it back as a new revision, and answers the file at it.
    @Test func aVersionRestoredIsTheFilesNewestRevision() async throws {
        let restored = try await client("knowledge-file-restored-revision").writeKnowledge(try .restoreKnowledge(file, revision: 1, expectedRevision: 4))
        guard case let .saved(saved) = restored else {
            Issue.record("the recorded restore took, not \(restored)")
            return
        }
        #expect(saved.revision == 5 && saved.lineCount == 3)
        #expect(try Endpoint<KnowledgeSaved>.restoreKnowledge(file, revision: 1, expectedRevision: 4).request.path == "/v1/knowledge/\(file):restore")
    }

    /// A restore sends the revision the person was shown as newest (WIRE.md 4zy, AC1), exactly as recorded; where the file moved on
    /// since, the server refuses it with the same conflict a stale write gets, and nothing is restored.
    @Test func aRestoreOverAnotherRevisionIsAConflictSayingWhoChangedIt() async throws {
        let exchange = try Exchange("refusal-knowledge-restore-conflict", in: "wire")
        let server = RecordedServer([exchange])
        let restored = try await SailClient(transport: server, token: "tok").writeKnowledge(try .restoreKnowledge(file, revision: 1, expectedRevision: 1))
        let request = try #require(await server.requests.first)
        #expect(request.method == .post && request.path == exchange.path)
        #expect(try JSONSerialization.jsonObject(with: request.body ?? Data()) as? NSDictionary == ["revision": 1, "expected_revision": 1])
        guard case let .conflict(conflict) = restored else {
            Issue.record("a stale restore is a conflict, not \(restored)")
            return
        }
        #expect(conflict.currentRevision == 5 && conflict.updatedBy == "fde_00000000000000000000000000000001" && conflict.updatedByName == "Ada Lovelace")
        #expect(conflict.updatedAt == (try instant("2026-12-26T10:06:00.000Z")) && conflict.error.message == "Knowledge file 'archive/decisions.md' is at revision 5.")
        let untrashed = try Endpoint<KnowledgeSaved>.restoreKnowledgeFromTrash(file).request
        #expect(try JSONSerialization.jsonObject(with: untrashed.body ?? Data()) as? NSDictionary == [:], "out of the trash sends nothing")
    }

    /// One level of a scope (WIRE.md 4zw, AA3): its folders with how many files each holds under it, protected ones said, then its
    /// own files; a page's cursor and the folders' cap only where there are.
    @Test func aLevelListsItsFoldersWithTheirCountsThenItsFiles() async throws {
        let level = try await client("knowledge-list-depth1").send(.knowledgeLevel(.company))
        #expect(level.folders.map(\.path) == ["playbooks", "policies"] && level.folders.map(\.fileCount) == [1, 1])
        #expect(level.folders.map(\.protected) == [false, true] && !level.foldersTruncated && level.nextCursor == nil)
        #expect(level.files.map(\.path) == ["handbook.md"])
        let deeper = Endpoint<KnowledgeLevel>.knowledgeLevel(.channel("c1"), prefix: "docs/", cursor: "c2", limit: 200).request.path
        #expect(deeper == "/v1/knowledge?scope=channel&channel_id=c1&prefix=docs/&depth=1&limit=200&cursor=c2")
    }

    /// A level under a folder (WIRE.md 4zy, AC4): asked by the folder's path with its slash, each folder's path whole from the scope's
    /// top, never from the folder asked.
    @Test func aNestedLevelNamesItsFoldersFromTheScopesTop() async throws {
        let level = try await client("knowledge-list-depth1-prefix").send(.knowledgeLevel(.company, prefix: "guides/"))
        #expect(level.folders.map(\.path) == ["guides/getting-started"] && level.folders.map(\.fileCount) == [1] && level.folders.map(\.protected) == [false])
        #expect(level.files.map(\.path) == ["guides/overview.md"] && !level.foldersTruncated && level.nextCursor == nil)
        #expect(Endpoint<KnowledgeLevel>.knowledgeLevel(.company, prefix: "guides/").request.path == "/v1/knowledge?scope=company&prefix=guides/&depth=1")
    }

    /// How many files each scope holds (WIRE.md 4zw, AA5): the company's and the caller's own, and each channel holding any.
    @Test func theCountsSayEachScopesFiles() async throws {
        let counts = try await client("knowledge-counts").send(.knowledgeCounts)
        #expect(counts.company == 3 && counts.person == 1 && counts.channels == [channel: 2])
        #expect(counts.count(.company) == 3 && counts.count(.mine) == 1 && counts.count(.channel(channel)) == 2 && counts.count(.channel("gone")) == 0)
    }

    /// Rows added to a table by its id (WIRE.md 4zy, AC7; rows as 4zw AA8): each in the header's order, sent exactly as recorded, the
    /// file answered at its new revision; a duplicate skipped is said only where there was one.
    @Test func rowsAddedToATableByItsIdAnswerTheFile() async throws {
        let table = "knw_00000000-0000-7000-8000-000000000195"
        let exchange = try Exchange("knowledge-file-appended-by-id", in: "wire")
        let server = RecordedServer([exchange])
        let added = try await SailClient(transport: server, token: "tok").send(try .appendKnowledgeRows(table, rows: [["2026-12-27", "Added by file id"]], summary: "Append row by id"))
        #expect(added.appendedLines == 1 && added.skippedDuplicates == nil && added.file.id == table && added.file.revision == 2)
        let sent = try #require(await server.requests.first)
        #expect(sent.method == .post && sent.path == "/v1/knowledge/\(table):append")
        #expect(try JSONSerialization.jsonObject(with: sent.body ?? Data()) as? NSDictionary == ["rows": [["2026-12-27", "Added by file id"]], "summary": "Append row by id"])
        let bare = try Endpoint<KnowledgeAppended>.appendKnowledgeRows(table, rows: [["a", "b"]]).request
        #expect(try JSONSerialization.jsonObject(with: bare.body ?? Data()) as? NSDictionary == ["rows": [["a", "b"]]], "no summary, no key")
        let skipped = try exchange.altered(at: ["skipped_duplicates"], to: 1)
        let once = try await SailClient(transport: RecordedServer([skipped]), token: "tok").send(try .appendKnowledgeRows(table, rows: [["a", "b"]]))
        #expect(once.skippedDuplicates == 1)
    }

    /// A rename (WIRE.md 4zw, AA2) sends the revision the file was read at and answers it at its new path and revision; a delete answers
    /// when it went to the trash.
    @Test func aRenameAnswersTheFileAtItsNewPathAndADeleteWhenItWent() async throws {
        let renamed = try await client("knowledge-file-renamed").send(try .renameKnowledge(file, to: "archive/decisions.md", expectedRevision: 3))
        #expect(renamed.file.path == "archive/decisions.md" && renamed.file.revision == 4)
        let deleted = try await client("knowledge-file-deleted").send(.deleteKnowledge(file))
        let went = try instant("2026-12-26T10:04:00.000Z")
        #expect(deleted.id == file && deleted.deletedAt == went)
    }

    /// A rename over a revision the file is no longer at (WIRE.md 4zy, AC6) is the conflict a stale write gets, saying who changed it.
    /// It sends exactly what was recorded.
    @Test func aRenameOverAnotherRevisionIsAConflictSayingWhoChangedIt() async throws {
        let moved = "knw_00000000-0000-7000-8000-000000000193"
        let stale = try Exchange("refusal-knowledge-rename-stale-revision", in: "wire")
        let staleServer = RecordedServer([stale])
        let renamed = try await SailClient(transport: staleServer, token: "tok").writeKnowledge(try .renameKnowledge(moved, to: "guides/renamed.md", expectedRevision: 99))
        let sent = try #require(await staleServer.requests.first)
        #expect(sent.method == .patch && sent.path == stale.path)
        #expect(try JSONSerialization.jsonObject(with: sent.body ?? Data()) as? NSDictionary == ["path": "guides/renamed.md", "expected_revision": 99])
        guard case let .conflict(conflict) = renamed else {
            Issue.record("a stale rename is a conflict, not \(renamed)")
            return
        }
        let changed = try instant("2026-12-26T10:13:00.000Z")
        #expect(conflict.currentRevision == 1 && conflict.updatedByName == "Ada Lovelace" && conflict.updatedAt == changed)
    }

    /// A rename to a path another file holds (WIRE.md 4zy, AC6) is refused in the server's words, never taken for a conflict. Two
    /// tests, not one: the compiler the hosted checks run stops on the two refusals read in one function.
    @Test func aRenameToATakenPathIsRefusedInTheServersWords() async throws {
        let moved = "knw_00000000-0000-7000-8000-000000000193"
        let taken = try Exchange("refusal-knowledge-rename-conflict", in: "wire")
        do {
            _ = try await SailClient(transport: RecordedServer([taken]), token: "tok").writeKnowledge(try .renameKnowledge(moved, to: "handbook.md", expectedRevision: 1))
            Issue.record("a taken path is refused")
        } catch let SailError.refused(refusal) {
            #expect(refusal.code == .known(.conflict) && refusal.message == "A knowledge file already exists at 'handbook.md'.")
        }
    }

    @Test func aDeleteAndAWindowedReadAskTheRoutesWIREGives() {
        #expect(Endpoint<KnowledgeDeleted>.deleteKnowledge(file).request.path == "/v1/knowledge/\(file)")
        #expect(Endpoint<KnowledgeDeleted>.deleteKnowledge(file).request.method == .delete)
        #expect(Endpoint<KnowledgeRead>.knowledgeFile(file, from: 201, count: 200).request.path == "/v1/knowledge/\(file)?start_line=201&line_count=200")
        let mine = Endpoint<KnowledgePage>.knowledge(.mine, prefix: "notes/", cursor: "c2", limit: 200).request.path
        #expect(mine == "/v1/knowledge?scope=person&prefix=notes/&limit=200&cursor=c2")
        #expect(Endpoint<KnowledgePage>.knowledge(.company, matching: "refund").request.path == "/v1/knowledge?scope=company&q=refund")
    }
}
