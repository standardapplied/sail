#if LOCAL_HOST
import Foundation
import SailAPI
@testable import SailFiles
import SailKitTestSupport
import SailTerminal
import SailTerminalWire
import Testing

/// A drop into a folder of this Mac's own is copied there with no connection: each item whole under its own name, or the next free
/// one where the folder holds it (Keep Both), a folder with what it holds; nothing half copied is left.
@Suite(.timeLimit(.minutes(1))) struct LocalDropTests {
    static func drop(_ sources: [String], into folder: String) async -> FileDrop.Outcome {
        let request = DropRequest(project: "", workspace: "", folder: FileName(folder), place: folder, sources: sources)
        return await FileDrop(request, door: .local(.unix(path: "/nowhere")), on: .mac).run()
    }

    @Test func itemsAreCopiedUnderTheirNamesOrTheNextFreeOne() async throws {
        let disk = Scratch()
        let into = disk.folder("into"), notes = disk.file("from/notes.txt", "kept"), held = disk.file("into/plan.md", "old")
        let plan = disk.file("from/plan.md", "new"), docs = disk.folder("from/docs")
        _ = disk.file("from/docs/a.txt", "a")
        let outcome = await Self.drop([notes, plan, docs], into: into)
        #expect(outcome == .landed(names: [FileName("notes.txt"), FileName("plan 2.md"), FileName("docs")], skipped: 0))
        let read = { (path: String) in (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
        #expect([into + "/notes.txt", held, into + "/plan 2.md", into + "/docs/a.txt"].map(read) == ["kept", "old", "new", "a"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: into).sorted() == ["docs", "notes.txt", "plan 2.md", "plan.md"], "a hidden copy was left")
    }

    /// A folder that cannot be copied whole, a file in it unreadable, leaves nothing of itself, its hidden copy removed.
    @Test func aFolderCopiedInPartLeavesNothingOfItself() async throws {
        let disk = Scratch()
        let into = disk.folder("into"), docs = disk.folder("from/docs")
        _ = disk.file("from/docs/a.txt", "a")
        let locked = disk.file("from/docs/b.txt", "b")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked) }
        guard case .failed = await Self.drop([docs], into: into) else { Issue.record("an unreadable file was copied"); return }
        #expect(try FileManager.default.contentsOfDirectory(atPath: into).isEmpty, "a part copy was left")
    }

    /// What is neither a file nor a folder at the top, a link or a name gone meanwhile, is skipped as the walk counts it; a folder
    /// is never dropped into itself.
    @Test func linksAndGoneNamesAreSkippedAndAFolderNeverGoesIntoItself() async throws {
        let disk = Scratch()
        let into = disk.folder("into"), notes = disk.file("from/notes.txt", "kept")
        let link = disk.link("from/link", to: "notes.txt")
        guard case let .landed(names, _) = await Self.drop([notes, link, disk.path + "/from/gone.txt"], into: into) else { Issue.record("not landed"); return }
        let held = try FileManager.default.contentsOfDirectory(atPath: into)
        #expect(names == [FileName("notes.txt")] && held == ["notes.txt"])
        let from = disk.path + "/from", inner = disk.folder("from/inner")
        #expect(await Self.drop([from], into: inner) == .failed("from cannot be dropped into itself, so nothing was added."))
    }
}
#endif
