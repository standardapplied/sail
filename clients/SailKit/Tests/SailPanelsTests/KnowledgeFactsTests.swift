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
        #expect(rows.map(\.detail) == ["Codex · Yesterday", "Bob · 2 h ago", "Bob · 2 h ago"], "rows are said by the file, once parsed")
        #expect(rows.map(\.symbol) == [.sheet, .docText, .docText] && rows.map(\.locked) == [false, true, false])
        let partial = KnowledgeListing(files, under: "", complete: false, now: Self.now, timeZone: Self.utc)
        #expect(partial.entries.compactMap { (entry: KnowledgeListing.Entry) -> String?? in
            if case let .folder(folder) = entry { folder.detail } else { nil }
        } == [nil, nil], "a count is said only once every file is read")
        #expect(partial.entries.compactMap { (entry: KnowledgeListing.Entry) -> Bool? in
            if case let .folder(folder) = entry { folder.locked } else { nil }
        } == [false, false], "nor a lock: a page not read may hold a file that is not protected")
        let customers = KnowledgeListing(files, under: "customers/", complete: true, now: Self.now, timeZone: Self.utc)
        #expect(customers.entries.map(\.id) == ["folder:customers/deep/", "file:knw_customers/acme.md"])
    }

    @Test func aRowSaysOnlyThePartsThereAre() {
        #expect(KnowledgeWords.line(file("notes.md", by: nil), now: Self.now, timeZone: Self.utc) == "2 h ago")
        #expect(KnowledgeWords.line(file("leads.csv", lines: 1, by: "  "), now: Self.now, timeZone: Self.utc) == "2 h ago")
        #expect(KnowledgeWords.line(file("leads.tsv", lines: 2, daysAgo: 14), now: Self.now, timeZone: Self.utc) == "Bob · 12 Dec")
        #expect([0, 1, 412].map(KnowledgeWords.rows) == [nil, "1 row", "412 rows"])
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

    /// The names only admins write, and the names the server refuses, said before the editor opens (WIRE.md 4zu).
    @Test func reservedAndMalformedNamesAreRefusedBeforeTheEditorOpens() {
        #expect(KnowledgeName.check("AGENTS.md") == .refused(KnowledgeWords.reserved))
        #expect(KnowledgeName.check("AGENTS.md", admin: true) == .path("AGENTS.md"))
        #expect(KnowledgeName.check("refunds", under: "policies/") == .refused(KnowledgeWords.reserved))
        #expect(KnowledgeName.check("notes/.github/ci.md") == .refused(KnowledgeWords.reserved))
        #expect(KnowledgeName.check("team/Claude.MD") == .refused(KnowledgeWords.reserved))
        let malformed = ["/abs.md", "a//b.md", "a/./b.md", "../up.md", "trail/", "bidi\u{202E}.md", "tab\u{0009}x.md"]
        #expect(malformed.map { KnowledgeName.check($0) } == Array(repeating: .refused(KnowledgeWords.badName), count: malformed.count))
        #expect(KnowledgeName.check(String(repeating: "a", count: 510) + ".md") == .refused(KnowledgeWords.longName))
        #expect(KnowledgeName.protectedFolder("policies/") && KnowledgeName.protectedFolder("x/.claude/") && !KnowledgeName.protectedFolder("customers/"))
        #expect(KnowledgeReach(role: .known(.member)).makes(in: "") && !KnowledgeReach(role: .known(.member)).makes(in: "policies/"))
        #expect(KnowledgeReach(role: .known(.admin)).makes(in: "policies/") && !KnowledgeReach(role: .known(.viewer)).makes(in: ""))
    }

    /// The changed lines a partial save replaces: never empty, widened until unique in the file as stored.
    @Test func theChangedLinesAreTheSmallestUniqueRunOfWholeLines() {
        let file = "# Pricing\n\n- Team: $20\n- Scale: $34\n\nDone."
        func span(_ edited: String, _ lineBreak: String = "\n") -> KnowledgeSpan.Found {
            KnowledgeSpan.find(from: file, to: edited, lineBreak: lineBreak)
        }
        #expect(span(file) == .unchanged)
        #expect(span("# Pricing\n\n- Team: $20\n- Scale: $30\n\nDone.") == .span(KnowledgeSpan(old: "- Scale: $34", new: "- Scale: $30")), "the middle")
        #expect(span("Intro\n" + file) == .span(KnowledgeSpan(old: "# Pricing", new: "Intro\n# Pricing")), "inserted at the start")
        #expect(span(file + "\nMore.") == .span(KnowledgeSpan(old: "Done.", new: "Done.\nMore.")), "inserted at the end")
        #expect(span("# Pricing\n\n- Scale: $34\n\nDone.") == .span(KnowledgeSpan(old: "\n- Team: $20", new: "")), "a line taken away")
        #expect(span("New\nfile") == .span(KnowledgeSpan(old: file, new: "New\nfile")), "the whole file replaced")
        let repeated = "a\nx\nb\na\nx\nc"
        #expect(KnowledgeSpan.find(from: repeated, to: "a\ny\nb\na\nx\nc") == .span(KnowledgeSpan(old: "a\nx\nb", new: "a\ny\nb")), "widened past a repeat")
        #expect(KnowledgeSpan.find(from: "x\nx\nx", to: "x\nx\nx\nx") == .span(KnowledgeSpan(old: "x\nx\nx", new: "x\nx\nx\nx")), "at worst the whole")
        #expect(KnowledgeSpan.find(from: "", to: "a") == .notUnique, "an empty read has nothing to place a change by")
        #expect(span("# Pricing\n\n- Team: $20\n- Scale: $30\n\nDone.", "\r\n") == .span(KnowledgeSpan(old: "- Scale: $34", new: "- Scale: $30")))
        #expect(span("Intro\n" + file, "\r\n") == .span(KnowledgeSpan(old: "# Pricing", new: "Intro\r\n# Pricing")), "a CRLF file keeps its breaks")
    }

    /// Whether a read is the stored file, from the recorded write and read (sail-plan/BACKEND-GAPS.md AA6).
    @Test func aReadThatLostItsFinalBreakIsKnownByItsSize() throws {
        let read = try recorded("knowledge-file-read", .knowledgeFile("knw"))
        #expect(KnowledgeBytes(content: read.content, sizeBytes: read.file.sizeBytes) == .lines(lineBreak: "\n"), "the recorded read lost its final break")
        #expect(KnowledgeBytes(content: "a\nb", sizeBytes: 3) == .exact)
        let created = "# Sales Decisions\n\n- Offer annual billing on Team.\n"
        #expect(KnowledgeBytes(content: String(created.dropLast()), sizeBytes: created.utf8.count) == .lines(lineBreak: "\n"))
        #expect(KnowledgeBytes(content: "a\nb\nc", sizeBytes: "a\r\nb\r\nc".utf8.count) == .lines(lineBreak: "\r\n"))
        #expect(KnowledgeBytes(content: "a\nb\nc", sizeBytes: "a\r\nb\r\nc\r\n".utf8.count) == .lines(lineBreak: "\r\n"))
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
        var draft = KnowledgeDraft(scope: .channel("c"), path: "decisions.md", file: "knw_1", revision: 1, content: "one", sizeBytes: 3)
        #expect(!draft.saves && draft.save() == nil, "nothing changed saves nothing")
        draft.text = "one two"
        #expect(draft.changed && draft.save() == .whole(content: "one two", over: 1) && draft.step == .saving && !draft.saves)
        draft.conflicted(try await conflict())
        #expect(draft.text == "one two" && draft.step == .editing)
        #expect(draft.notice == KnowledgeDraft.Notice(words: "Bob changed this while you were editing.", who: "Bob", from: 1, to: 2))
        #expect(draft.save() == .whole(content: "one two", over: 2), "saved again past the notice, over the revision it named")
        let saved = file("decisions.md")
        draft.saved(saved)
        #expect(!draft.changed && draft.notice == nil && draft.revision == 1 && draft.file == saved.id && draft.original == "one two")
    }

    /// The rich editor keeps the words itself and marks the draft once; a save of words that came back to the file's writes nothing.
    @Test func aTouchedDraftWhoseWordsAreTheFilesSavesNothing() {
        var draft = KnowledgeDraft(scope: .company, path: "a.md", file: "knw_a", revision: 3, content: "a\nb\n", sizeBytes: 4)
        draft.touch()
        #expect(draft.changed && draft.saves)
        draft.text = "a\nb\n"
        #expect(draft.save() == nil && !draft.changed && draft.step == .editing)
        draft.touch()
        draft.text = "a\nB\n"
        #expect(draft.save() == .whole(content: "a\nB\n", over: 3))
    }

    /// A read that is not the stored file is saved by its changed lines alone, never whole, and refused here where they cannot be placed.
    @Test func aReadThatIsNotTheFileIsSavedByItsChangedLinesAlone() {
        var draft = KnowledgeDraft(scope: .company, path: "a.md", file: "knw_a", revision: 3, content: "a\nb\nc", sizeBytes: 6)
        draft.text = "a\nB\nc"
        #expect(draft.save() == .lines(KnowledgeSpan(old: "b", new: "B"), over: 3))
        var blank = KnowledgeDraft(scope: .company, path: "x.md", file: "knw_x", revision: 1, content: "", sizeBytes: 1)
        blank.text = "x"
        #expect(blank.save() == nil && blank.refusal == KnowledgeWords.notPlaced && blank.step == .editing && blank.text == "x", "never whole")
    }

    @Test func aNewFileSavesEmptyAndAPathTakenIsTheServersWords() async throws {
        var draft = KnowledgeDraft(scope: .company, path: "pricing.md")
        #expect(draft.saves && draft.save() == .whole(content: "", over: 0))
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
