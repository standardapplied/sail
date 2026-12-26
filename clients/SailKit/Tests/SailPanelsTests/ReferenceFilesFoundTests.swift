import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailPanels
import SailSession
import Testing

/// What the `@` list offers of a thread's files (WIRE.md 4zg, 4zr W5): nothing to anyone but its owner, Start where its computer does
/// not run, what the server found while it runs, or its refusal; and only a path the server takes as a file reference's `id`.
@Suite struct ReferenceFilesFoundTests {
    private let pricing = ReferenceFile(path: "docs/northwind/pricing.md", changed: true)

    @Test func aPathIsOfferedOnlyAsTheServerTakesIt() {
        let taken = ["README.md", "docs/northwind/pricing.md", ".github/workflows/ci.yml", "src/.env.example", "a b/c.txt", "notes..md"]
        #expect(taken.compactMap(ReferenceFile.workspacePath) == taken)
        let refused = [
            "", "/home/dev/workspace/README.md", "../secrets", "docs/../../etc/passwd", "./README.md", "docs/./a.md", "docs//a.md", "docs/",
            ".git/config", "src/.git/HEAD", ".sail/state.json", ".sail-thread/notes.md", "a\\b.md", "\\a.md", "bad\u{7}name.md", "line\nbreak.md",
            String(repeating: "a", count: 1_025),
        ]
        #expect(refused.compactMap(ReferenceFile.workspacePath).isEmpty)
        #expect(ReferenceFile.workspacePath(String(repeating: "a", count: 1_024)) != nil)
    }

    /// The server lowercases each part before it refuses git's and Sail's names, refuses a blank path by Java's `isBlank`, and counts
    /// its 1024 in UTF-16 units (`WorkspaceFiles.requireSafeWorkspacePath`).
    @Test func aPathIsRefusedAsTheServerRefusesItInAnyCaseBlankOrLong() {
        let refused = [
            ".GIT/config", "src/.Git/HEAD", ".SAIL/state.json", "notes/.Sail-Thread/a.md", " ", "\u{2003}\u{2028}", "a\u{85}b.md", "a\u{7F}b.md",
            String(repeating: "é", count: 1_025), String(repeating: "😀", count: 513),
        ]
        #expect(refused.compactMap(ReferenceFile.workspacePath).isEmpty)
        let taken = [" a.md", "\u{A0}", "docs/ notes.md", ".gitignore", "a.git/b", String(repeating: "😀", count: 512), String(repeating: "é", count: 1_024)]
        #expect(taken.compactMap(ReferenceFile.workspacePath) == taken)
    }

    @Test func aFileTheServerFoundIsOfferedByItsPathMarkedWhereItChangedUnlessTheServerWouldRefuseIt() throws {
        let at = Date(timeIntervalSince1970: 0)
        let found = try Self.recorded("thread-documents-search", .documents(thread: "t1", matching: "app", limit: 2))
        #expect(found.documents.compactMap(ReferenceFile.init(document:)) == [ReferenceFile(path: "src/App.swift", changed: true), ReferenceFile(path: "docs/app-guide.md")])
        let git = ThreadDocument(path: ".git/config", name: "config", kind: .known(.other), sizeBytes: 1, modifiedAt: at)
        #expect(ReferenceFile(document: git) == nil)
    }

    @Test func noneIsOfferedToAnyoneButTheOwnerOfAComputerTheAppKnows() {
        #expect(ReferenceFiles.offered(facts: nil, found: [pricing]) == .absent)
    }

    @Test func aComputerThatDoesNotRunOffersStartAsItsPageDoes() {
        let none = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .none), found: nil)
        let stopped = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .stopped), found: nil)
        let failed = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .failed(reason: nil)), found: nil)
        #expect([none, stopped, failed] == [.stopped(starting: false), .stopped(starting: false), .stopped(starting: false)])
        let pressed = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .stopped, start: .underWay), found: nil)
        let starting = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .starting), found: [pricing], failed: "Stopped.")
        #expect([pressed, starting] == [.stopped(starting: true), .stopped(starting: true)])
    }

    @Test func aRunningComputerOffersWhatWasFoundReadingMeanwhileAndTheFindsRefusal() {
        let running = ThreadComputerFacts(state: .running)
        #expect(ReferenceFiles.offered(facts: running, found: [pricing]) == .found([pricing]))
        #expect(ReferenceFiles.offered(facts: running, found: nil) == .reading)
        #expect(ReferenceFiles.offered(facts: running, found: [pricing], failed: "Only its owner can.") == .failed("Only its owner can."))
    }

    /// The recorded answer `name` (`wire/`) as the client decodes it with `endpoint`.
    private static func recorded<Response>(_ name: String, _ endpoint: Endpoint<Response>) throws -> Response {
        let exchange = try Goldens.object("wire/\(name).json")
        let response = try #require(exchange["response"] as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: try #require(response["body"]))
        return try endpoint.decode(HTTPResponse(status: response["status"] as? Int ?? 200, body: body))
    }
}
