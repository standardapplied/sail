import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import Testing

/// What the knowledge pages say, from the recorded wire (WIRE.md 4zu): a folder's entries from flat paths, folders first; a row's line
/// with only the parts there are; whose knowledge the title's card offers; who may write; a new file's name; a table's rows; and the
/// raw editor's save, conflict and refusal.
@Suite struct KnowledgeFactsTests {
    private static let utc = TimeZone(identifier: "UTC") ?? .current
    private static let now = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-12-26T12:01:00.000Z")) ?? .distantPast

    private func recorded<Response>(_ name: String, _ endpoint: Endpoint<Response>) throws -> Response {
        let exchange = try Goldens.object("wire/\(name).json")
        let response = try #require(exchange["response"] as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: try #require(response["body"]))
        return try endpoint.decode(HTTPResponse(status: response["status"] as? Int ?? 200, body: body))
    }

    private func file(_ path: String, protected: Bool = false, lines: Int = 4, by name: String? = "Bob", daysAgo: Double = 0) -> KnowledgeFile {
        let at = Self.now.addingTimeInterval(-daysAgo * 86_400 - 7200)
        return KnowledgeFile(
            id: "knw_" + path, scope: .known(.company), path: path, sizeBytes: 10, lineCount: lines, revision: 1, protected: protected,
            createdBy: "fde_1", createdAt: at, updatedBy: "fde_2", updatedByName: name, updatedAt: at
        )
    }

    @Test func theRecordedFileIsARowSayingWhoChangedItAndWhen() throws {
        let page = try recorded("knowledge-list", .knowledge(.channel("c")))
        let listing = KnowledgeListing(page.files, under: "", complete: page.nextCursor == nil, now: Self.now, timeZone: Self.utc)
        guard case let .file(row)? = listing.entries.first else {
            Issue.record("the recorded file is a row")
            return
        }
        #expect(listing.entries.map(\.id) == ["file:knw_00000000-0000-7000-8000-000000000183"])
        #expect(row.name == "decisions.md" && row.detail == "Bob · 2 h ago" && row.symbol == .docText && !row.locked)
    }

    @Test func foldersComeFirstFromTheFlatPathsCountedOnlyOnceEveryFileIsRead() {
        let files = [
            file("policies/refunds.md", protected: true), file("policies/discounts.md", protected: true), file("customers/acme.md"),
            file("customers/deep/northwind.md"), file("pricing.md"), file("AGENTS.md", protected: true), file("accounts.csv", lines: 413, by: "Codex", daysAgo: 1),
        ]
        let whole = KnowledgeListing(files, under: "", complete: true, now: Self.now, timeZone: Self.utc)
        #expect(whole.entries.map(\.id) == [
            "folder:customers/", "folder:policies/", "file:knw_accounts.csv", "file:knw_AGENTS.md", "file:knw_pricing.md",
        ])
        let folders = whole.entries.compactMap { (entry: KnowledgeListing.Entry) -> KnowledgeListing.Folder? in
            if case let .folder(folder) = entry { folder } else { nil }
        }
        #expect(folders.map(\.detail) == ["2 files", "2 files"] && folders.map(\.locked) == [false, true])
        let rows = whole.entries.compactMap { (entry: KnowledgeListing.Entry) -> KnowledgeListing.Row? in
            if case let .file(row) = entry { row } else { nil }
        }
        #expect(rows.map(\.detail) == ["Codex · Yesterday · 412 rows", "Bob · 2 h ago", "Bob · 2 h ago"])
        #expect(rows.map(\.symbol) == [.sheet, .docText, .docText] && rows.map(\.locked) == [false, true, false])
        let partial = KnowledgeListing(files, under: "", complete: false, now: Self.now, timeZone: Self.utc)
        #expect(partial.entries.compactMap { (entry: KnowledgeListing.Entry) -> String?? in
            if case let .folder(folder) = entry { folder.detail } else { nil }
        } == [nil, nil], "a count is said only once every file is read")
        let customers = KnowledgeListing(files, under: "customers/", complete: true, now: Self.now, timeZone: Self.utc)
        #expect(customers.entries.map(\.id) == ["folder:customers/deep/", "file:knw_customers/acme.md"])
    }

    @Test func aRowSaysOnlyThePartsThereAre() {
        #expect(KnowledgeWords.line(file("notes.md", by: nil), now: Self.now, timeZone: Self.utc) == "2 h ago")
        #expect(KnowledgeWords.line(file("leads.csv", lines: 1, by: "  "), now: Self.now, timeZone: Self.utc) == "2 h ago", "a header alone is no rows")
        #expect(KnowledgeWords.line(file("leads.tsv", lines: 2, daysAgo: 14), now: Self.now, timeZone: Self.utc) == "Bob · 12 Dec · 1 row")
        #expect(KnowledgeWords.line(file("old.md", daysAgo: 400), now: Self.now, timeZone: Self.utc) == "Bob · 21 Nov 2025")
    }

    @Test func theCardOffersTheCompanyAndMineThenEachChannelTheCurrentMarked() {
        let deals = Channel(id: "c1", name: "deals", agentsPaused: false, unread: false)
        let app = Channel(id: "c2", name: "app", agentsPaused: false, unread: false)
        let scopes = KnowledgeScopes(channels: [deals, app], current: .channel("c2"))
        #expect(scopes.groups.map { $0.map(\.title) } == [["Company", "Mine"], ["deals", "app"]])
        #expect(scopes.groups.joined().filter(\.isCurrent).map(\.id) == ["channel:c2"])
        #expect(scopes.scope("mine") == .mine && scopes.scope("channel:c1") == .channel("c1") && scopes.scope("gone") == nil)
        #expect(KnowledgeScopes(channels: [], current: .company).groups.count == 1, "no channels draws no empty group")
        #expect(KnowledgeScopes.name(.channel("c1"), channels: [deals]) == "# deals" && KnowledgeScopes.name(.mine, channels: []) == "Mine")
    }

    @Test func aViewerWritesNothingAnAdminEverythingAnyoneElseWhatIsNotProtected() {
        #expect(!KnowledgeReach(role: .known(.viewer)).writes(protected: false))
        #expect(KnowledgeReach(role: .known(.admin)).writes(protected: true))
        #expect(KnowledgeReach(role: .known(.member)).writes(protected: false) && !KnowledgeReach(role: .known(.member)).writes(protected: true))
        #expect(KnowledgeReach(role: nil).writes(protected: false) && !KnowledgeReach(role: nil).writes(protected: true))
    }

    @Test func aNewNameIsAPathOfAnAllowedKindMarkdownWhereItNamesNone() {
        #expect(KnowledgeName.check("  ") == .empty)
        #expect(KnowledgeName.check("pricing") == .path("pricing.md"))
        #expect(KnowledgeName.check("leads.CSV", under: "sales/") == .path("sales/leads.CSV"))
        #expect(KnowledgeName.check("deck.pptx") == .refused("Use .md, .txt, .csv, .tsv, .json, .jsonl, .yaml, .yml or .toml."))
        #expect(KnowledgeName.check(".cursorrules") == .path(".cursorrules.md"))
        #expect(KnowledgeKind("a/b.tsv") == .table(separator: "\t") && KnowledgeKind("README") == .text && KnowledgeKind("x.MD") == .markdown)
    }

    @Test func aTablesQuotedFieldsHoldSeparatorsBreaksAndQuotes() {
        let text = "account,owner,note\r\nNorthwind,Ada,\"120, annual\"\nContoso,Mira,\"said \"\"yes\"\"\nlater\"\n"
        #expect(KnowledgeTable.rows(of: text, separator: ",") == [
            ["account", "owner", "note"], ["Northwind", "Ada", "120, annual"], ["Contoso", "Mira", "said \"yes\"\nlater"],
        ])
        #expect(KnowledgeTable.rows(of: "a\tb\n1\t", separator: "\t") == [["a", "b"], ["1", ""]])
    }

    /// The recorded `409`, as the client reads it.
    private func conflict() async throws -> KnowledgeConflict {
        let client = SailClient(transport: RecordedServer([try Exchange("knowledge-file-conflict", in: "wire")]), token: "tok")
        let written = try await client.writeKnowledge(try .writeKnowledge(.channel("00000000-0000-7000-8000-000000000182"), path: "decisions.md", content: "stale overwrite", expectedRevision: 1))
        guard case let .conflict(conflict) = written else { throw SailError.unsendable("the recorded write is a conflict") }
        return conflict
    }

    @Test func aSaveSendsTheRevisionReadAndAConflictKeepsTheWordsAndSaysWhoWrote() async throws {
        var draft = KnowledgeDraft(scope: .channel("c"), path: "decisions.md", file: "knw_1", revision: 1, content: "one")
        #expect(!draft.saves && draft.save() == nil, "nothing changed saves nothing")
        draft.text = "one two"
        #expect(draft.changed && draft.save() == 1 && draft.step == .saving && !draft.saves)
        draft.conflicted(try await conflict())
        #expect(draft.text == "one two" && draft.step == .editing)
        #expect(draft.notice == KnowledgeDraft.Notice(words: "Bob changed this while you were editing.", from: 1, to: 2))
        #expect(draft.save() == 2, "saved again past the notice, it is sent over the revision the notice named")
        let saved = file("decisions.md")
        draft.saved(saved, content: "one two")
        #expect(!draft.changed && draft.notice == nil && draft.revision == 1 && draft.file == saved.id)
    }

    @Test func aNewFileSavesEmptyAndAPathTakenIsTheServersWords() async throws {
        var draft = KnowledgeDraft(scope: .company, path: "pricing.md")
        #expect(draft.saves && draft.save() == 0)
        draft.conflicted(try await conflict())
        #expect(draft.notice == nil && draft.refusal == "Knowledge file 'decisions.md' is at revision 2 (expected 1).")
        _ = draft.save()
        draft.refused("Only company admins may modify protected knowledge files.")
        #expect(draft.refusal == "Only company admins may modify protected knowledge files." && draft.step == .editing)
    }

    @Test func aKnowledgeDiffIsDrawnAsAWorkspaceFilesSayingOnlyWhatItHolds() throws {
        let diff = try recorded("knowledge-diff", .knowledgeDiff("knw", from: 1, to: 2))
        let facts = DiffFacts(knowledge: diff)
        #expect(facts.name == "decisions.md" && facts.folder == "" && facts.summary == "1 added")
        guard case let .hunks(hunks) = facts.body, let hunk = hunks.first else {
            Issue.record("the recorded diff has a hunk")
            return
        }
        #expect(hunk.lines.map(\.kind) == [.kept, .kept, .kept, .added] && hunk.lines.map(\.new) == [1, 2, 3, 4])
    }
}
