import Foundation
import SailAPI
@testable import SailPanels
import SailSession
import Testing

/// What the `@` list offers of a thread's files (WIRE.md 4zg, 4k): nothing to anyone but its owner, Start where its computer does not
/// run, what was found while it runs; and only a path the server takes as a file reference's `id`.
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

    @Test func noneIsOfferedToAnyoneButTheOwnerOfAComputerTheAppKnows() {
        #expect(ReferenceFiles.offered(facts: nil, connection: .open, found: [pricing]) == .absent)
    }

    @Test func aComputerThatDoesNotRunOffersStartAsItsPageDoes() {
        let none = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .none), connection: nil, found: nil)
        let stopped = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .stopped), connection: nil, found: nil)
        let failed = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .failed(reason: nil)), connection: nil, found: nil)
        #expect([none, stopped, failed] == [.stopped(starting: false), .stopped(starting: false), .stopped(starting: false)])
        let pressed = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .stopped, start: .underWay), connection: nil, found: nil)
        let starting = ReferenceFiles.offered(facts: ThreadComputerFacts(state: .starting), connection: .stopped("Stopped."), found: [pricing])
        #expect([pressed, starting] == [.stopped(starting: true), .stopped(starting: true)])
    }

    @Test func aRunningComputerOffersWhatWasFoundReadingMeanwhileAndItsConnectionsFailure() {
        let running = ThreadComputerFacts(state: .running)
        #expect(ReferenceFiles.offered(facts: running, connection: .open, found: [pricing]) == .found([pricing]))
        #expect(ReferenceFiles.offered(facts: running, connection: .reconnecting("Lost."), found: [pricing]) == .found([pricing]))
        #expect(ReferenceFiles.offered(facts: running, connection: .opening, found: nil) == .reading)
        #expect(ReferenceFiles.offered(facts: running, connection: .stopped("Stopped."), found: nil) == .reading)
        #expect(ReferenceFiles.offered(facts: running, connection: nil, found: nil) == .reading)
        #expect(ReferenceFiles.offered(facts: running, connection: .lost("The runner did not answer."), found: nil) == .failed("The runner did not answer."))
        #expect(ReferenceFiles.offered(facts: running, connection: .refused("Only its owner can."), found: [pricing]) == .failed("Only its owner can."))
    }
}
