import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import Testing

/// What the knowledge pages say, from the recorded wire (WIRE.md 4zu): a folder's entries from flat paths, folders first; a row's line
/// with only the parts there are; whose knowledge the title's card offers; who may write; a new file's name; a table's rows; and the
/// editor's exact save, conflict and refusal.
@Suite struct KnowledgeFactsTests {
    private static let utc = TimeZone(identifier: "UTC") ?? .current
    private static let now = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-12-26T12:01:00.000Z")) ?? .distantPast

    private func recorded<Response>(_ name: String, _ endpoint: Endpoint<Response>) throws -> Response {
        let exchange = try Goldens.object("wire/\(name).json")
        let response = try #require(exchange["response"] as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: try #require(response["body"]))
        return try endpoint.decode(HTTPResponse(status: response["status"] as? Int ?? 200, body: body))
    }

    private func file(_ path: String, protected: Bool = false, lines: Int = 4, by name: String? = "Bob", daysAgo: Double = 0, size: Int = 10) -> KnowledgeFile {
        let at = Self.now.addingTimeInterval(-daysAgo * 86_400 - 7200)
        return KnowledgeFile(
            id: "knw_" + path, scope: .known(.company), path: path, sizeBytes: size, lineCount: lines, revision: 1, protected: protected,
            createdBy: "fde_1", createdAt: at, updatedBy: "fde_2", updatedByName: name, updatedAt: at
        )
    }

    @Test func theRecordedFileIsARowSayingWhoChangedItAndWhen() throws {
        let page = try recorded("knowledge-list", .knowledge(.channel("c")))
        let listing = KnowledgeListing(folders: [], files: page.files, now: Self.now, timeZone: Self.utc)
        guard case let .file(row)? = listing.entries.first else {
            Issue.record("the recorded file is a row")
            return
        }
        #expect(listing.entries.map(\.id) == ["file:knw_00000000-0000-7000-8000-000000000183"])
        #expect(row.name == "decisions.md" && row.detail == "Bob · 2 h ago" && row.symbol == .docText && !row.locked)
    }

    /// One level as the server reads it (WIRE.md 4zw, AA3): its folders first, each counted where it holds files and locked where the
    /// server says it is protected, then its own files by name.
    @Test func aLevelListsItsFoldersCountedThenItsFiles() throws {
        let level = try recorded("knowledge-list-depth1", .knowledgeLevel(.company))
        let listing = KnowledgeListing(folders: level.folders, files: level.files, now: Self.now, timeZone: Self.utc)
        #expect(listing.entries.map(\.id) == ["folder:playbooks/", "folder:policies/", "file:knw_00000000-0000-7000-8000-000000000188"])
        let folders = listing.entries.compactMap { (entry: KnowledgeListing.Entry) -> KnowledgeListing.Folder? in
            if case let .folder(folder) = entry { folder } else { nil }
        }
        #expect(folders.map(\.detail) == ["1 file", "1 file"] && folders.map(\.locked) == [false, true] && folders.map(\.name) == ["playbooks", "policies"])
        let nested = [KnowledgeLevel.Folder(path: "customers/deep", fileCount: 0), KnowledgeLevel.Folder(path: "customers/acme", fileCount: 12)]
        let files = [file("customers/pricing.md"), file("customers/AGENTS.md", protected: true), file("customers/accounts.csv", lines: 413, by: "Codex", daysAgo: 1)]
        let deeper = KnowledgeListing(folders: nested, files: files, now: Self.now, timeZone: Self.utc)
        #expect(deeper.entries.map(\.id) == [
            "folder:customers/acme/", "folder:customers/deep/", "file:knw_customers/accounts.csv", "file:knw_customers/AGENTS.md", "file:knw_customers/pricing.md",
        ])
        let details = deeper.entries.map { (entry: KnowledgeListing.Entry) -> String? in
            switch entry {
            case let .folder(folder): folder.detail
            case let .file(row): row.detail
            }
        }
        #expect(details == ["12 files", nil, "Codex · Yesterday", "Bob · 2 h ago", "Bob · 2 h ago"], "a folder holding nothing says nothing")
    }

    /// A nested level (WIRE.md 4zy, AC4), as recorded: a folder is named by its last part and opens the prefix of its whole path from the
    /// scope's top, its slash added; a file by its name.
    @Test func aNestedLevelsFolderOpensItsWholePath() throws {
        let level = try recorded("knowledge-list-depth1-prefix", .knowledgeLevel(.company, prefix: "guides/"))
        let listing = KnowledgeListing(folders: level.folders, files: level.files, now: Self.now, timeZone: Self.utc)
        #expect(listing.entries.map(\.id) == ["folder:guides/getting-started/", "file:knw_00000000-0000-7000-8000-000000000193"])
        guard case let .folder(folder)? = listing.entries.first, case let .file(row)? = listing.entries.last else {
            Issue.record("the recorded level holds a folder, then a file")
            return
        }
        #expect(folder.name == "getting-started" && folder.detail == "1 file" && row.name == "overview.md")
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

    /// The card says a scope's count where it holds files, and nothing where it holds none or the counts are not read (WIRE.md 4zw, AA5).
    @Test func theCardSaysAScopesCountOnlyWhereItHoldsFiles() throws {
        let counts = try recorded("knowledge-counts", .knowledgeCounts)
        let deals = Channel(id: "00000000-0000-7000-8000-000000000182", name: "deals", agentsPaused: false, unread: false)
        let app = Channel(id: "c2", name: "app", agentsPaused: false, unread: false)
        let counted = KnowledgeScopes(channels: [deals, app], current: .company, counts: counts)
        #expect(counted.groups.map { $0.map(\.value) } == [["3", "1"], ["2", nil]])
        let empty = KnowledgeScopes(channels: [deals], current: .company, counts: KnowledgeCounts(company: 0, person: 1_204))
        #expect(empty.groups.map { $0.map(\.value) } == [[nil, "1,204"], [nil]])
        #expect(KnowledgeScopes(channels: [deals], current: .company).groups.joined().allSatisfy { $0.value == nil })
    }

    /// A row to add to a table: one value a column in the header's order, sent once something is typed, busy while it goes, the
    /// server's words kept where it is refused, and every value as typed.
    @Test func aRowIsSentInTheHeadersOrderOnceSomethingIsTyped() {
        var row = KnowledgeRowDraft(columns: ["account", "owner", "seats"])
        #expect(row.values == ["", "", ""] && !row.saves && row.send() == nil, "nothing typed sends nothing")
        row.values[1] = "  "
        #expect(!row.saves, "spaces alone are nothing")
        row.values = ["Initech", "Ada", " 12"]
        #expect(row.saves && row.send() == [["Initech", "Ada", " 12"]] && row.step == .saving && !row.saves && row.send() == nil)
        row.refused("Appended row has 3 columns; expected 2.")
        #expect(row.step == .editing && row.refusal == "Appended row has 3 columns; expected 2." && row.values == ["Initech", "Ada", " 12"])
        row.values[0] = "Initech Ltd"
        #expect(row.refusal == nil, "typing again clears the refusal")
        _ = row.send()
        row.added()
        #expect(row.step == .added)
    }

    /// A rename asks the file's name in its folder: sent only as a new path the server would take, busy while it goes, the server's
    /// words kept where it is refused.
    @Test func aRenameKeepsTheFolderAndSendsOnlyANewPathTheServerWouldTake() {
        var rename = KnowledgeRenameDraft(path: "customers/acme.md", revision: 2, admin: false)
        #expect(rename.typed == "acme.md" && rename.target == nil, "the name as it is renames nothing")
        rename.typed = "acme-2025"
        #expect(rename.target == "customers/acme-2025.md" && rename.note == nil)
        rename.typed = "AGENTS.md"
        #expect(rename.target == nil && rename.note == KnowledgeWords.reserved)
        rename.typed = "acme.csv"
        #expect(rename.send() == KnowledgeRenameDraft.Ask(path: "customers/acme.csv", over: 2) && rename.step == .saving && rename.send() == nil)
        rename.refused("A knowledge file already exists at 'customers/acme.csv'.")
        #expect(rename.step == .editing && rename.note == "A knowledge file already exists at 'customers/acme.csv'.")
        rename.typed = "acme.txt"
        #expect(rename.note == nil, "typing again lets the refusal go")
        var table = KnowledgeRenameDraft(path: "sales/leads.csv", revision: 1, admin: false)
        table.typed = "leads-2025"
        #expect(table.target == "sales/leads-2025.csv", "a name with no kind keeps the file's own, never .md")
        var dotted = KnowledgeRenameDraft(path: ".cursorrules", revision: 1, admin: true)
        dotted.typed = ".windsurfrules"
        #expect(dotted.target == ".windsurfrules", "a dotfile keeps its name")
        dotted.typed = ".notes"
        #expect(dotted.target == nil && dotted.note == KnowledgeWords.useAllowed)
        #expect(KnowledgeName.check(".cursorrules") == .path(".cursorrules.md"), "a new file still gets .md")
    }

    private static let stale = KnowledgeConflict(
        error: Refusal(code: .known(.conflict), message: "Knowledge file 'guides/overview.md' is at revision 3."), currentRevision: 3, updatedBy: "fde_ada",
        updatedByName: "Ada Lovelace", updatedAt: now
    )

    private func file(_ path: String, revision: Int) -> KnowledgeFile {
        KnowledgeFile(
            id: "knw_overview", scope: .known(.company), path: path, sizeBytes: 1, lineCount: 1, revision: revision, createdBy: "fde_1", createdAt: Self.now,
            updatedBy: "fde_ada", updatedAt: Self.now
        )
    }

    /// A rename over a revision the file is no longer at (WIRE.md 4zy, AC6): the name typed stays; the notice says who changed it while
    /// the person was looking and where it is now, until the next rename is sent; the next goes over the revision read again, in the
    /// folder the file is in now.
    @Test func aStaleRenameTellsWhoChangedItAndWhereTheFileIsNow() {
        var rename = KnowledgeRenameDraft(path: "guides/overview.md", revision: 1, admin: false)
        rename.typed = "renamed"
        #expect(rename.send() == KnowledgeRenameDraft.Ask(path: "guides/renamed.md", over: 1))
        rename.conflicted(Self.stale, now: file("archive/overview.md", revision: 3), changed: false)
        #expect(rename.step == .editing && rename.typed == "renamed" && rename.note == nil && !rename.awaitsReread)
        #expect(rename.notice == KnowledgeNotice(words: "Ada Lovelace moved this to archive/.", who: "Ada Lovelace", from: 1, to: 3, changesWords: false, now: "archive/overview.md"))
        #expect(rename.folder == "archive/" && rename.target == "archive/renamed.md", "the name typed, in the folder the notice names")
        rename.typed = ""
        #expect(rename.notice != nil && rename.note == nil && rename.target == nil, "typing again keeps what the person was told")
        rename.typed = "AGENTS.md"
        #expect(rename.notice != nil && rename.note == KnowledgeWords.reserved, "why a name cannot be one is said beside the notice")
        rename.typed = "renamed-2"
        #expect(rename.send() == KnowledgeRenameDraft.Ask(path: "archive/renamed-2.md", over: 3) && rename.notice == nil, "sent again over what was read")
        var untouched = KnowledgeRenameDraft(path: "guides/overview.md", revision: 1, admin: false)
        untouched.reread(file("guides/intro.md", revision: 2))
        #expect(untouched.typed == "intro.md" && untouched.target == nil && untouched.revision == 2, "a name not typed follows the file's, so nothing is moved back")
    }

    /// A stale rename whose file could not be read again sends nothing until it is: the person is not to rename what they have not seen.
    @Test func aStaleRenameWaitsForTheFileReadAgain() {
        var rename = KnowledgeRenameDraft(path: "guides/overview.md", revision: 1, admin: false)
        rename.typed = "renamed"
        _ = rename.send()
        rename.conflicted(Self.stale, now: nil, changed: nil)
        #expect(rename.awaitsReread && rename.target == nil && rename.send() == nil)
        #expect(rename.notice == KnowledgeNotice(words: "Ada Lovelace changed this while you were looking.", who: "Ada Lovelace", from: 1, to: 3))
        rename.reread(file("guides/overview.md", revision: 3))
        #expect(rename.send() == KnowledgeRenameDraft.Ask(path: "guides/renamed.md", over: 3))
    }

    /// What a change while looking says, from the file read again: renamed in its folder, moved (by folder, or whole where its name went
    /// too, "the top" for the scope's top), else changed; See their change offered unless its words are known unchanged.
    @Test func aChangeWhileLookingSaysAMoveOrARenameByTheFileReadAgain() {
        func told(_ path: String, now: String?, changed: Bool?) -> KnowledgeNotice {
            KnowledgeNotice.looking(Self.stale, shown: 1, path: path, now: now.map { (at: String) -> KnowledgeFile in file(at, revision: 3) }, changed: changed)
        }
        #expect(told("plan.md", now: "plan-v2.md", changed: false).words == "Ada Lovelace renamed this to plan-v2.md.")
        #expect(told("a/plan.md", now: "a/b.md", changed: true).words == "Ada Lovelace renamed this to b.md.")
        #expect(told("plan.md", now: "archive/plan.md", changed: false).words == "Ada Lovelace moved this to archive/.")
        #expect(told("archive/plan.md", now: "plan.md", changed: false).words == "Ada Lovelace moved this to the top.")
        #expect(told("plan.md", now: "archive/plan-v2.md", changed: false).words == "Ada Lovelace moved this to archive/plan-v2.md.")
        #expect(told("plan.md", now: "plan.md", changed: true).words == "Ada Lovelace changed this while you were looking.")
        #expect(told("plan.md", now: nil, changed: nil).words == "Ada Lovelace changed this while you were looking.")
        #expect(told("plan.md", now: "plan-v2.md", changed: false).changesWords == false && told("plan.md", now: nil, changed: nil).changesWords)
        #expect(told("plan.md", now: "plan.md", changed: true).now == "plan.md" && told("plan.md", now: nil, changed: nil).now == nil)
        #expect(KnowledgeWords.now("archive/plan.md") == "It is now archive/plan.md." && KnowledgeWords.changedIt(nil) == "Someone changed it.")
        #expect(KnowledgeWords.changedIt("Ada") == "Ada changed it.")
    }

    /// A restore's confirm says what is true of the history: nothing goes below the cap; at it the oldest kept goes, and where that is the
    /// version restored, its words become the newest.
    @Test func aRestoresNoteSaysWhatGoesFromTheHistory() {
        #expect(KnowledgeWords.restoreNote(capped: false, oldest: true) == "It becomes the newest version. Nothing is lost.")
        #expect(KnowledgeWords.restoreNote(capped: true, oldest: false) == "It becomes the newest version. The server keeps 50, so the oldest kept version goes.")
        #expect(KnowledgeWords.restoreNote(capped: true, oldest: true) == "Its words become the newest version. The server keeps 50, so this oldest version then leaves the history.")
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

    /// A file's history (WIRE.md 4zw, AA1), from the recorded versions: newest first, each by its author's mark, its summary only where
    /// one was given, who and when; each diffed against the one before it, the oldest kept against nothing (`0`, WIRE.md 4zy AC3).
    @Test func theHistoryIsNewestFirstEachAgainstTheOneBefore() throws {
        let recorded = try recorded("knowledge-revisions", .knowledgeRevisions("knw"))
        let history = KnowledgeHistory(recorded, now: Self.now, timeZone: Self.utc)
        #expect(history.rows.map(\.id) == [2, 1] && history.rows.map(\.before) == [1, 0] && history.rows.map(\.newest) == [true, false])
        #expect(history.rows.map(\.summary) == ["Add SSO commitment", "Initial sales decisions"])
        #expect(history.rows.map(\.detail) == ["Bob · 2 h ago", "Ada Lovelace · 2 h ago"])
        #expect(history.rows.map(\.mark) == [.person("Bob"), .person("Ada Lovelace")] && !history.capped)
    }

    /// An author's mark is what the server says they are (WIRE.md 4zy, AC2): an agent's square, a person's disc; a kind this app does not
    /// know, or no name, draws no invented mark.
    @Test func anAuthorsMarkIsTheKindTheServerSays() throws {
        let recorded = try recorded("knowledge-revisions-with-agent", .knowledgeRevisions("knw"))
        let history = KnowledgeHistory(recorded, now: Self.now, timeZone: Self.utc)
        #expect(history.rows.map(\.mark) == [.agent("Ops Analyst"), .person("Ada Lovelace")])
        let odd = KnowledgeRevisions.Revision(revision: 1, sizeBytes: 1, lineCount: 1, authorID: "bot_1", authorKind: .unknown("bot"), authorName: "Helper", createdAt: Self.now)
        #expect(KnowledgeHistory(KnowledgeRevisions(fileID: "knw", revisions: [odd]), now: Self.now, timeZone: Self.utc).rows.map(\.mark) == [.none])
    }

    @Test func aVersionSaysOnlyThePartsThereAreAndTheCapOnlyWhenReached() {
        func version(_ number: Int, summary: String = "", by name: String? = nil) -> KnowledgeRevisions.Revision {
            KnowledgeRevisions.Revision(
                revision: number, sizeBytes: 1, lineCount: 1, authorID: "fde_\(number)", authorKind: .known(.person), authorName: name, summary: summary,
                createdAt: Self.now.addingTimeInterval(-86_400)
            )
        }
        let quiet = KnowledgeHistory(KnowledgeRevisions(fileID: "knw", revisions: [version(3, summary: "  "), version(2, by: "Mira")]), now: Self.now, timeZone: Self.utc)
        #expect(quiet.rows.map(\.summary) == [nil, nil] && quiet.rows.map(\.detail) == ["Yesterday", "Mira · Yesterday"])
        #expect(quiet.rows.map(\.mark) == [.none, .person("Mira")], "no name draws no invented mark")
        #expect(quiet.newest == 3 && !quiet.stale(at: 3) && !quiet.stale(at: nil) && quiet.stale(at: 4), "a newer revision told since the read is stale")
        let kept = (1 ... KnowledgeRevisions.kept).reversed().map { version($0) }
        #expect(KnowledgeHistory(KnowledgeRevisions(fileID: "knw", revisions: kept), now: Self.now, timeZone: Self.utc).capped)
        let fewer = Array(kept.dropLast())
        #expect(!KnowledgeHistory(KnowledgeRevisions(fileID: "knw", revisions: fewer), now: Self.now, timeZone: Self.utc).capped)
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
        #expect(draft.changed && draft.save() == KnowledgeDraft.Write(content: "one two", over: 1) && draft.step == .saving && !draft.saves)
        draft.conflicted(try await conflict())
        #expect(draft.text == "one two" && draft.step == .editing)
        #expect(draft.notice == KnowledgeNotice(words: "Bob changed this while you were editing.", who: "Bob", from: 1, to: 2))
        #expect(draft.save() == KnowledgeDraft.Write(content: "one two", over: 2), "saved again past the notice, over the revision it named")
        let saved = file("decisions.md")
        draft.saved(saved)
        #expect(!draft.changed && draft.notice == nil && draft.revision == 1 && draft.file == saved.id && draft.original == "one two")
    }

    /// The rich editor keeps the words itself and marks the draft once; a save of words that came back to the file's writes nothing.
    @Test func aTouchedDraftWhoseWordsAreTheFilesSavesNothing() {
        var draft = KnowledgeDraft(scope: .company, path: "a.md", file: "knw_a", revision: 3, content: "a\nb\n")
        draft.touch()
        #expect(draft.changed && draft.saves)
        draft.text = "a\nb\n"
        #expect(draft.save() == nil && !draft.changed && draft.step == .editing)
        draft.touch()
        draft.text = "a\nB\n"
        #expect(draft.save() == KnowledgeDraft.Write(content: "a\nB\n", over: 3))
    }

    /// An editor opens only an exact, whole read of a file a phone can type in (WIRE.md 4zw, AA6): a windowed read (its final line break
    /// dropped, CRLF joined as LF) or a truncated one would be saved whole over bytes the person never saw.
    @Test func anEditorOpensOnlyAnExactWholeReadWithinTheCeiling() throws {
        let raw = try recorded("knowledge-file-read-raw", .exactKnowledgeFile("knw"))
        #expect(KnowledgeDraft.refusal(opening: raw) == nil)
        let windowed = try recorded("knowledge-file-read", .knowledgeFile("knw"))
        #expect(KnowledgeDraft.refusal(opening: windowed) == KnowledgeWords.notExact)
        let cut = KnowledgeRead(file: raw.file, content: raw.content, startLine: 1, endLine: 2, totalLines: 4, truncated: true, raw: true)
        #expect(KnowledgeDraft.refusal(opening: cut) == KnowledgeWords.notExact)
        let large = file("big.md", size: KnowledgeDraft.largest + 1)
        #expect(KnowledgeDraft.refusal(opening: KnowledgeRead(file: large, content: "", startLine: 1, endLine: 1, totalLines: 1, truncated: false, raw: true)) == KnowledgeWords.tooLargeToEdit)
        let largest = file("edge.md", size: KnowledgeDraft.largest)
        #expect(KnowledgeDraft.refusal(opening: KnowledgeRead(file: largest, content: "", startLine: 1, endLine: 1, totalLines: 1, truncated: false, raw: true)) == nil)
        #expect(KnowledgeDraft.edits(large) == false && KnowledgeDraft.edits(largest))
    }

    /// A restore (WIRE.md 4zy, AC1) is sent over the revision the person was shown as newest, busy while it goes, once; where the file
    /// moved on since, nothing is restored, the notice says who changed it while they were looking and spans the shown newest to the
    /// revision it is at, and no restore is offered again. The client's own withholding (a newer revision told since) asks nothing.
    @Test func aRestoreIsSentOverTheNewestShownAndAConflictTellsWhoChangedIt() async throws {
        var restore = KnowledgeRestore(revision: 2, newest: 4)
        #expect(restore.offered(seen: nil) && restore.offered(seen: 4))
        #expect(!restore.offered(seen: 5) && restore.send(seen: 5) == nil, "a newer revision told since asks nothing")
        #expect(restore.send(seen: 4) == KnowledgeRestore.Ask(revision: 2, over: 4) && restore.step == .restoring)
        #expect(!restore.offered(seen: 4) && restore.send(seen: 4) == nil, "one at a time")
        let stale = KnowledgeConflict(
            error: Refusal(code: .known(.conflict), message: "Knowledge file 'pricing.md' is at revision 5."), currentRevision: 5, updatedBy: "fde_ada",
            updatedByName: "Ada Lovelace", updatedAt: Self.now
        )
        restore.conflicted(stale, path: "pricing.md", now: file("pricing.md", revision: 5), changed: true)
        #expect(restore.step == .ready && restore.refusal == nil)
        #expect(restore.notice == KnowledgeNotice(words: "Ada Lovelace changed this while you were looking.", who: "Ada Lovelace", from: 4, to: 5, now: "pricing.md"))
        #expect(!restore.offered(seen: nil) && restore.send(seen: nil) == nil, "told of a change, it is not offered again")
        var refused = KnowledgeRestore(revision: 1, newest: 3)
        _ = refused.send(seen: nil)
        refused.refused("Only company admins may modify protected knowledge files.")
        #expect(refused.step == .ready && refused.refusal == "Only company admins may modify protected knowledge files." && refused.notice == nil)
        #expect(refused.send(seen: nil) == KnowledgeRestore.Ask(revision: 1, over: 3) && refused.refusal == nil, "asked again, the refusal goes")
        refused.restored()
        #expect(refused.step == .restored && !refused.offered(seen: nil))
        #expect(KnowledgeWords.changedWhileLooking(nil) == "Someone changed this while you were looking.")
        #expect(KnowledgeWords.changedWhileLooking(" ") == "Someone changed this while you were looking.")
    }

    @Test func aNewFileSavesEmptyAndAPathTakenIsTheServersWords() async throws {
        var draft = KnowledgeDraft(scope: .company, path: "pricing.md")
        #expect(draft.saves && draft.save() == KnowledgeDraft.Write(content: "", over: 0))
        draft.conflicted(try await conflict())
        #expect(draft.notice == nil && draft.refusal == "Knowledge file 'decisions.md' is at revision 2 (expected 1).")
        _ = draft.save()
        draft.refused("Only company admins may modify protected knowledge files.")
        #expect(draft.refusal == "Only company admins may modify protected knowledge files." && draft.step == .editing)
    }

    /// The file's first version, diffed against nothing (WIRE.md 4zy, AC3), is said as an added file, every line of it added; any other
    /// version, the oldest kept past the cap among them, says only what it holds.
    @Test func theFirstVersionsChangeIsSaidAsAnAddedFile() throws {
        let diff = try recorded("knowledge-diff-first", .knowledgeDiff("knw", from: 0, to: 1))
        let facts = DiffFacts(knowledge: diff)
        #expect(KnowledgeWords.change(facts, from: diff.from, to: diff.to) == "Added · 3 added")
        guard case let .hunks(hunks) = facts.body, let hunk = hunks.first else {
            Issue.record("the recorded first diff has a hunk")
            return
        }
        #expect(hunk.lines.map(\.kind) == [.added, .added, .added] && hunk.lines.map(\.old) == [nil, nil, nil] && hunk.lines.map(\.new) == [1, 2, 3])
        let later = DiffFacts(knowledge: try recorded("knowledge-diff", .knowledgeDiff("knw", from: 1, to: 2)))
        #expect(KnowledgeWords.change(later, from: 1, to: 2) == "1 added")
        #expect(KnowledgeWords.change(facts, from: 0, to: 37) == "3 added", "the oldest kept past the cap was no new file")
        let empty = KnowledgeDiff(fileID: "knw", path: "empty.md", from: 0, to: 1, changed: false, additions: 0, deletions: 0, hunks: [], unified: "")
        #expect(KnowledgeWords.change(DiffFacts(knowledge: empty), from: 0, to: 1) == "Added", "an empty first version is still an added file")
        #expect(KnowledgeWords.change(DiffFacts(knowledge: empty), from: 2, to: 3) == nil)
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
