import SailAPI
@testable import SailFiles
import SailTerminalWire
import Testing

/// The panel's one quiet line: only when the tree is not the workspace's live truth, in the words the
/// design gives, gone once it no longer applies.
@Suite struct FilesLineTests {
    static let root = FileTree().root

    static func listed(_ entries: [FileEntry], at now: Double = 0) throws -> FileTree {
        var tree = FileTree()
        let id = try #require(FileTreeTests.id(listing: root, in: tree.admitted()))
        _ = tree.receive(.filesListing(FileListing(id: id, version: "v1", entries: entries, more: false, truncated: false)), at: now)
        return tree
    }

    static func line(_ tree: FileTree, _ phase: FilesSession.Phase, at now: Double, treeHoldsKeys: Bool = false) -> FilesLine? {
        FilesLine(tree: tree, phase: phase, workspace: "dock", at: now, newFileKey: treeHoldsKeys ? "⌥⌘N" : nil) { "\(Int($0))s" }
    }

    /// R3-1: the connection's state in words a person reads, one source for the panel's line and a
    /// ⌘-click's card: the session's own reason (a terminal error's description) never said, a
    /// sentence the workspace gave said as given, and never blank.
    @Test(arguments: [
        (FilesSession.Phase.reconnecting("the terminal host closed the connection"), "Reconnecting to dock's files."),
        (.unreachable("the terminal host could not be reached: connection refused"), "Can't reach dock's files."),
        (.stopped("Workspace dock of harbor was stopped by ana."), "Workspace dock of harbor was stopped by ana."),
        (.stopped(""), "dock is stopped."),
        (.stopped(" \n"), "dock is stopped."),
        (.gone(""), "dock is gone."),
        (.refused([]), "Sail may not open dock's files."),
        (.limited(""), "Too many files connections are open to dock."),
        (.limited("You have 16 files connections open; close one to open another."), "You have 16 files connections open; close one to open another."),
    ] as [(FilesSession.Phase, String)])
    func theConnectionsStateIsSaidInWordsAPersonReads(_ phase: FilesSession.Phase, _ words: String) {
        #expect(FilesLine.state(of: phase, workspace: "dock") == words)
        #expect(FilesLine.state(of: .connected, workspace: "dock") == nil && FilesLine.state(of: .connecting, workspace: "dock") == nil)
    }

    @Test func aLiveTreeSaysNothing() throws {
        let tree = try Self.listed([FileTreeTests.file("a.txt")])
        #expect(Self.line(tree, .connected, at: 1) == nil)
    }

    /// A first listing awaited is its panel's skeleton tree, never a line: however long it takes, and until its root is listed,
    /// refused, or its connection gives up.
    @Test func aFirstListingAwaitedIsNoLineButASkeletonsWait() throws {
        var tree = FileTree(openedAt: 10)
        for phase in [FilesSession.Phase.connecting, .connected, .reconnecting("down")] {
            #expect(Self.line(tree, phase, at: 10) == nil && Self.line(tree, phase, at: 40) == nil, "\(phase) said a line of a listing")
            #expect(FilesLine.awaitsListing(tree: tree, phase: phase), "\(phase) awaits no listing")
        }
        for phase in [FilesSession.Phase.stopped(""), .gone(""), .refused([]), .unreachable("refused"), .limited("")] {
            #expect(!FilesLine.awaitsListing(tree: tree, phase: phase), "\(phase) still awaits a listing")
        }
        #expect(FilesLine.listing(tree) == "Listing ~/workspace" && FilesLine.stillListing(tree) == "Still listing ~/workspace. The terminal still works.")
        _ = tree.admitted()
        #expect(FilesLine.awaitsListing(tree: tree, phase: .connected))
        #expect(!FilesLine.awaitsListing(tree: try Self.listed([]), phase: .connected), "a root listed is still awaited")
    }

    @Test func aTreeNotLiveSaysSinceWhenAndIsDimmed() throws {
        var tree = try Self.listed([FileTreeTests.file("a.txt")], at: 100)
        let quiet = try #require(Self.line(tree, .connected, at: 102.5))
        #expect(quiet == FilesLine(words: "Not live since 100s.", mark: .none, dims: true), "M1: said reconnecting while still connected: \(quiet)")
        tree.disconnected()
        #expect(Self.line(tree, .reconnecting("the network is down"), at: 103)?.words == "Not live since 100s. Reconnecting.")
        #expect(Self.line(tree, .connecting, at: 103)?.words == "Not live since 100s. Reconnecting.")
    }

    @Test func unreachableOffersTryAgainAndStoppedOffersStartAsThePersonsOwnAct() throws {
        let tree = try Self.listed([])
        #expect(Self.line(tree, .unreachable("refused"), at: 1) == FilesLine(words: "Can't reach dock's files.", mark: .bad, action: .tryAgain, dims: true))
        #expect(Self.line(FileTree(), .stopped("dock is stopped."), at: 1) == FilesLine(words: "dock is stopped.", mark: .none, action: .start, dims: true))
        #expect(Self.line(tree, .stopped("Workspace dock of harbor was stopped by ana."), at: 1)?.words == "Workspace dock of harbor was stopped by ana.", "M35: not the stop's own record")
        #expect(Self.line(FileTree(), .stopped(""), at: 1)?.words == "dock is stopped.")
    }

    /// Two states at once say the more severe: stopped, then can't reach, then not live, then listing.
    @Test func theMoreSevereStateIsSaid() throws {
        var tree = try Self.listed([FileTreeTests.file("a.txt")])
        tree.disconnected()
        #expect(Self.line(tree, .unreachable("refused"), at: 30)?.words == "Can't reach dock's files.", "not live outranked can't reach")
        #expect(Self.line(tree, .stopped("dock is stopped."), at: 30)?.words == "dock is stopped.")
        #expect(Self.line(tree, .reconnecting("down"), at: 30)?.mark == FilesLine.Mark.none)
    }

    /// M61: past the watch's 1,024 folders the line says which it follows.
    @Test func pastTheWatchCapTheLineSaysWhatIsFollowed() throws {
        var tree = try Self.listed((0 ... FileTree.watchCap).map { FileTreeTests.folder("d\($0)") })
        for index in 0 ... FileTree.watchCap {
            _ = tree.expand(Self.root + "/d\(index)")
        }
        #expect(Self.line(tree, .connected, at: 0) == FilesLine(words: "Following the 1,024 most recent folders live.", mark: .none))
    }

    /// Calm: the panel wakes only when time alone changes what it shows: 2 s after the last tick, a cue's 10 s; never on a
    /// beat, and never for a first listing awaited, whose skeleton keeps its own time.
    @Test func timeAloneChangesTheScreenOnlyAtTheseMoments() throws {
        var waiting = FileTree(openedAt: 10)
        #expect(FilesLine.nextChange(tree: waiting, phase: .connecting, at: 10) == nil && FilesLine.nextChange(tree: waiting, phase: .connecting, at: 16.2) == nil)
        _ = waiting.admitted()
        #expect(FilesLine.nextChange(tree: waiting, phase: .stopped("dock is stopped."), at: 12) == nil, "a stopped workspace's line waits on nothing")
        var tree = try Self.listed([FileTreeTests.file("a.txt")], at: 100)
        #expect(FilesLine.nextChange(tree: tree, phase: .connected, at: 100.5) == 100 + FileTree.silence, "no wake for the silence")
        let id = try #require(FileTreeTests.id(listing: Self.root, in: tree.receive(.filesChanged(paths: [Self.root]), at: 101)))
        _ = tree.receive(.filesListing(FileListing(id: id, version: "v2", entries: [FileTreeTests.file("a.txt"), FileTreeTests.file("b.txt")], more: false, truncated: false)), at: 101)
        _ = tree.receive(.filesTick, at: 110.5)
        #expect(FilesLine.nextChange(tree: tree, phase: .connected, at: 110.6) == 111, "no wake for the cue's end")
        #expect(tree.newPaths(at: 110.6) == [Self.root + "/b.txt"] && tree.newPaths(at: 111.01).isEmpty)
    }

    /// The rows change only when the tree does: what a beat redraws nothing for.
    @Test func theTreesRevisionMovesOnlyWithItsRows() throws {
        var tree = try Self.listed([FileTreeTests.folder("src")])
        let listed = tree.revision
        _ = tree.receive(.filesTick, at: 1)
        #expect(tree.revision == listed, "a tick moved the revision")
        _ = tree.expand(Self.root + "/src")
        #expect(tree.revision != listed, "an expand did not move it")
    }

    /// One connection over a cap says so in the words given, with Try Again, the tree dimmed.
    @Test func overACapItSaysSoWithTryAgain() throws {
        let tree = try Self.listed([FileTreeTests.file("a.txt")])
        #expect(Self.line(tree, .limited("You have 16 files connections open; close one to open another."), at: 1)
            == FilesLine(words: "You have 16 files connections open; close one to open another.", mark: .bad, action: .tryAgain, dims: true))
    }

    /// An empty workspace says so, and names ⌥⌘N only while the tree holds the keys, the one place
    /// its New File reaches.
    @Test func anEmptyWorkspaceSaysSo() throws {
        let empty = try Self.listed([])
        #expect(Self.line(empty, .connected, at: 0, treeHoldsKeys: true) == FilesLine(words: "~/workspace is empty. ⌥⌘N makes a file.", mark: .none))
        #expect(Self.line(empty, .connected, at: 0) == FilesLine(words: "~/workspace is empty.", mark: .none), "⌥⌘N is named while the tree does not hold the keys")
    }

    /// A folder that never settles says so, with when what is shown of it was listed, rather than
    /// showing an old listing as live; the tree is not dimmed, as the rest of it is live.
    @Test func aFolderThatNeverSettlesSaysSo() throws {
        var tree = try Self.listed([FileTreeTests.folder("node_modules")], at: 100)
        let modules = Self.root + "/node_modules"
        var asked = try #require(FileTreeTests.id(listing: modules, in: tree.expand(modules)))
        _ = tree.receive(.filesListing(FileListing(id: asked, version: "m1", entries: [], more: false, truncated: false)), at: 100)
        asked = try #require(FileTreeTests.id(listing: modules, in: tree.receive(.filesChanged(paths: [modules]), at: 101)))
        for tick in 1 ... FileTree.unsettledAfter {
            _ = tree.receive(.filesRefused(id: asked, kind: .known(.changed), message: "node_modules changed while it was listed."), at: 101 + Double(tick) - 0.5)
            let next = tree.receive(.filesTick, at: 101 + Double(tick))
            if tick < FileTree.unsettledAfter { asked = try #require(FileTreeTests.id(listing: modules, in: next)) }
        }
        #expect(Self.line(tree, .connected, at: 104.2) == FilesLine(words: "node_modules keeps changing; shown as of 100s.", mark: .none))
        #expect(Self.line(tree, .connected, at: 104 + FileTree.silence + 0.5)?.words == "Not live since 104s.", "an unsettled folder was said over a tree that is not live")
    }

    @Test func goneRefusedAndARefusedRootAreSaidInTheirOwnWords() throws {
        #expect(Self.line(FileTree(), .gone("Workspace dock of harbor no longer exists."), at: 0) == FilesLine(words: "Workspace dock of harbor no longer exists.", mark: .bad, dims: true))
        #expect(Self.line(FileTree(), .refused(["You may not read dock.", "Ask its owner."]), at: 0) == FilesLine(words: "You may not read dock. Ask its owner.", mark: .bad, dims: true), "a refused tree is not dimmed")
        var tree = FileTree()
        let id = try #require(FileTreeTests.id(listing: Self.root, in: tree.admitted()))
        _ = tree.receive(.filesRefused(id: id, kind: .known(.notPermitted), message: "The workspace's user may not open ~/workspace."), at: 0)
        #expect(Self.line(tree, .connected, at: 0)?.words == "The workspace's user may not open ~/workspace.")
        #expect(tree.rows.isEmpty, "the root's refusal is said twice")
    }
}
