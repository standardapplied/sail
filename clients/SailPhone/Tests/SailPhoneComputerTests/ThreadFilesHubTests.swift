import Foundation
import SailAPI
import SailFiles
import SailPanels
@testable import SailPhoneComputer
import SailPhoneComputerDemo
import SailPhoneShell
import SailPhoneShellDemo
import SailTerminalWire
import Testing

/// Each thread's one visit to its files: shared by its pages, kept while any of them is on the shell's path, closed once none is; the
/// server's find asked through its door; and a path a destination names comes back as the same bytes.
@MainActor
@Suite struct ThreadFilesHubTests {
    private static let thread = "t1"

    @Test func everyPageOfAThreadsFilesSharesOneVisitClosedOnceNoneIsOnThePath() async throws {
        let shell = PhoneShellModel(phase: .signedIn(FakeShell.me))
        let door = CountingDoor()
        let hub = ThreadFilesHub(door: door, shell: shell)
        shell.push(.thread(Self.thread))
        shell.push(.computer(thread: Self.thread))
        shell.push(.threadFiles(thread: Self.thread, folder: nil))
        let files = hub.visit(Self.thread)
        shell.push(.threadFiles(thread: Self.thread, folder: "/home/dev/workspace/docs"))
        #expect(hub.visit(Self.thread) === files, "a folder over Files shares its visit")
        hub.leave(Self.thread)
        #expect(hub.visit(Self.thread) === files, "a page covered by another is still on the path")
        shell.pop(.threadFiles(thread: Self.thread, folder: "/home/dev/workspace/docs"))
        shell.pop(.threadFiles(thread: Self.thread, folder: nil))
        hub.leave(Self.thread)
        #expect(await Support.until { door.opened == 1 })
        let again = hub.visit(Self.thread)
        #expect(again !== files, "leaving its files ends the visit, and coming back opens another")
    }

    @Test func aFindIsTheServersThroughTheDoorWithNoVisitOpened() async throws {
        let shell = PhoneShellModel(phase: .signedIn(FakeShell.me))
        let door = CountingDoor()
        let hub = ThreadFilesHub(door: door, shell: shell)
        let found = try await hub.documents(thread: Self.thread, matching: "pricing", limit: 20)
        #expect(found.documents.map(\.path) == ["docs/pricing.md"] && door.finds == ["pricing"] && door.opened == 0)
    }

    /// The app ended by the system with a reader open leaves its file behind: the hub, made once a launch, removes it.
    @Test func aHubMadeAtLaunchRemovesWhatAReaderOfAnEarlierLaunchKept() throws {
        let left = FileRead.root.appendingPathComponent("t-earlier", isDirectory: true).appendingPathComponent("read-1", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try Data("left behind".utf8).write(to: left.appendingPathComponent("notes.md"))
        _ = ThreadFilesHub(door: CountingDoor(), shell: PhoneShellModel(phase: .signedIn(FakeShell.me)))
        #expect(!FileManager.default.fileExists(atPath: FileRead.root.path))
    }

    @Test func aPathsKeyNamesTheSameBytes() {
        let plain = FileName("/home/dev/workspace/docs/pricing.md")
        #expect(FileKey.name(plain.key) == plain)
        let odd = FileName([0x2F, 0x61, 0xFF, 0x62])
        #expect(FileKey.name(odd.key) == odd)
    }

    @Test func theDemosFilesListTwelveChangedAndTheirFolders() async throws {
        let visit = ThreadFilesVisit(thread: Self.thread, door: DemoFilesDoor(), clock: { 0 })
        visit.start()
        #expect(await Support.until { if case .listed = visit.changes { true } else { false } })
        guard case let .listed(changed, _, _) = visit.changes else { return }
        #expect(changed.count == 12)
        let pricing = try #require(changed.first { $0.name == "pricing.md" })
        #expect(pricing.folder == "docs/northwind" && pricing.mark == "M")
        #expect(changed.first { $0.name == "handbook.md" }?.opens == false, "a deleted file is not there to read")
        let found = try await visit.find("quote")
        #expect(found.files.map(\.relative) == ["app/src/billing/quote.ts", "tests/quote.test.ts"], "changed first, then by path")
        #expect(found.files.map(\.changed) == [true, true] && !found.more)
        visit.close()
    }
}

@MainActor
private final class CountingDoor: ThreadFilesDoor {
    private(set) var opened = 0
    private(set) var finds: [String] = []

    func documents(thread _: String, matching words: String, limit _: Int) async throws(SailError) -> ThreadDocuments {
        finds.append(words)
        return ThreadDocuments(documents: [ThreadDocument(path: "docs/pricing.md", name: "pricing.md", kind: .known(.markdown), sizeBytes: 1, modifiedAt: Date(timeIntervalSince1970: 0))])
    }

    func open(thread _: String) async throws(SailError) -> (place: ThreadPlace, source: any FilesSource) {
        opened += 1
        throw .unreachable("no runner in a test")
    }

    func told(_: ChannelThread.Computer?, thread _: String) -> Bool {
        false
    }

    func closed(thread _: String) {}
}

@MainActor
enum Support {
    /// Whether `condition` holds within `turns` turns of the main queue, asked again after each: counted in turns, never on the wall
    /// clock, so a process held up spends none of the wait.
    static func until(turns: Int = 2000, _ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< turns {
            if condition() { return true }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
        }
        return condition()
    }
}
