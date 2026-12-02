#if LOCAL_HOST
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Foundation
@testable import SailAPI
import SailKitTestSupport
import Synchronization
import Testing

/// A throwaway defaults suite, as this Mac keeps the workspaces' paths.
func suite() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "sail-local-\(UUID().uuidString)"))
}

/// This Mac's workspaces: Home first and always there, then the folders added, A to Z by the name
/// Finder shows, a parent said where two share a name; the same folder however reached is chosen,
/// never added twice, as the disk is now; a gone folder says so and comes back with it, and one
/// closed to Sail keeps working, Settings offered only for this Mac's privacy; a folder macOS guards
/// looked at only once opened; a disk that does not answer holds no other look; every change kept
/// in this Mac's defaults at once, and nothing but paths kept. The minute's limit only ends a run
/// that hangs: no test waits on a clock.
@MainActor @Suite(.timeLimit(.minutes(1))) struct LocalWorkspacesTests {
    @Test func homeIsFirstAndAlwaysThereAndTheRestAreAToZ() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home/ud")
        let list = LocalWorkspaces(home: home, defaults: defaults)
        #expect(list.all.map(\.name) == ["Home"] && list.homeWorkspace.isHome && list.homeWorkspace.shownPath == home)
        for name in ["sail", "Notes", "attic", "notes2", "notes10"] {
            _ = try await list.add(disk.folder("home/ud/workspace/\(name)"))
        }
        #expect(list.all.map(\.name) == ["Home", "attic", "Notes", "notes2", "notes10", "sail"], "\(list.all.map(\.name))")
        #expect(list.workspace(home + "/workspace/sail")?.shownPath == "~/workspace/sail")
        #expect(defaults.stringArray(forKey: LocalWorkspaces.key) == ["sail", "Notes", "attic", "notes2", "notes10"].map { home + "/workspace/" + $0 }, "kept in the order added, as paths alone")
        #expect(!list.remove(home) && list.all.count == 6, "Home was removed")
        #expect(try await list.move(home, to: disk.folder("elsewhere")) == nil && list.homeWorkspace.path == home, "Home took another folder")
        #expect(try await list.move(home + "/never", to: disk.folder("elsewhere")) == nil && list.all.count == 6, "a workspace not listed took a folder")
    }

    @Test func aFolderAddedIsKeptAndReadBackOnTheNextLaunch() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home")
        let list = LocalWorkspaces(home: home, defaults: defaults)
        let added = try await list.add(disk.folder("home/notes"))
        #expect(added == .added(try #require(list.workspace(home + "/notes"))))
        let again = LocalWorkspaces(home: home, defaults: defaults)
        await again.refresh()
        #expect(again.all == list.all)
        #expect(list.remove(home + "/notes") && defaults.stringArray(forKey: LocalWorkspaces.key) == [] && list.all.map(\.name) == ["Home"])
        #expect(!list.remove(home + "/notes"), "a workspace not listed was removed")
    }

    /// What was kept by hand is read in its plain spelling, so one path written two ways, or `/` or
    /// the home written another way, is no second workspace; the home is taken by its real path.
    @Test func whatIsKeptThatIsNoWorkspaceIsPassedOver() throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), notes = disk.folder("notes")
        defaults.set(["notes", "", home, notes, notes, "/a\u{0}b", "/", 3, "//", "/./", "/x/..", notes + "/", home + "/", disk.path + "/./notes/../notes"], forKey: LocalWorkspaces.key)
        #expect(LocalWorkspaces(home: home, defaults: defaults).all.map(\.path) == [home, notes])
        #expect(LocalWorkspaces(home: disk.link("home-link", to: home), defaults: defaults).home == home, "the home was kept by its link")
        defaults.set(7, forKey: LocalWorkspaces.key)
        #expect(LocalWorkspaces(home: home, defaults: defaults).all.map(\.path) == [home], "a value that is no list was read as one")
        defaults.set(notes, forKey: LocalWorkspaces.key)
        #expect(LocalWorkspaces(home: home, defaults: defaults).all.map(\.path) == [home], "a lone path was read as a list")
    }

    @Test func theSameFolderHoweverReachedIsChosenNotAdded() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), sail = disk.folder("home/workspace/sail")
        let list = LocalWorkspaces(home: home, defaults: defaults)
        let first = try await list.add(sail).workspace
        let linked = disk.link("home/sail-link", to: sail)
        for spelling in [sail, sail + "/", home + "/workspace/../workspace/sail", home + "/workspace/./sail", linked] {
            let added = try await list.add(spelling)
            #expect(added == .chosen(first), "\(spelling) was added again")
        }
        #expect(try await list.add(home + "/") == .chosen(list.homeWorkspace))
        #expect(defaults.stringArray(forKey: LocalWorkspaces.key) == [sail] && list.all.count == 2)
        let inside = try await list.add(disk.folder("home/workspace/sail/clients"))
        #expect(inside == .added(try #require(list.workspace(sail + "/clients"))), "a folder inside another workspace's was refused")
    }

    /// macOS reaches one folder by two paths that each resolve to themselves, through the firmlink
    /// of its data volume (`/private/var/…` and `/System/Volumes/Data/private/var/…`): the same
    /// folder, chosen by its device and inode.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Volumes/Data/private")))
    func theSameFolderByAnotherVolumesPathIsChosen() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("home/notes")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        let first = try await list.add(notes).workspace
        let other = "/System/Volumes/Data" + notes
        #expect(try await list.add(other) == .chosen(first), "\(other) was added again")
    }

    /// A Mac's disk is case-insensitive: `~/notes` is `~/Notes`, chosen, and kept in the disk's own
    /// case, as its name and the shells in it say it.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Volumes/Data/private")))
    func theSameFolderInAnotherCaseIsChosenAndKeptInTheDisksCase() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), notes = disk.folder("home/Notes")
        let list = LocalWorkspaces(home: home, defaults: defaults)
        let added = try await list.add(home + "/notes")
        #expect(added.workspace.path == notes && added.workspace.name == "Notes", "\(added)")
        #expect(try await list.add(notes) == .chosen(added.workspace) && defaults.stringArray(forKey: LocalWorkspaces.key) == [notes])
    }

    @Test func aLinkedFolderIsListedByWhereItLeads() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), real = disk.folder("elsewhere/papers")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        let added = try await list.add(disk.link("home/papers", to: real))
        #expect(added.workspace.path == real && added.workspace.shownPath == real && added.workspace.name == "papers")
    }

    /// Any folder that is there is added, a disk of its own included; `/`, the start-up disk itself,
    /// is not.
    @Test func onlyAFolderThatIsThereAndNotTheStartUpDiskIsAdded() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home")
        let list = LocalWorkspaces(home: home, defaults: defaults)
        await #expect(throws: LocalWorkspaces.Refusal.notFound("~/gone")) { try await list.add(home + "/gone") }
        await #expect(throws: LocalWorkspaces.Refusal.notAFolder("~/todo.txt")) { try await list.add(disk.file("home/todo.txt")) }
        await #expect(throws: LocalWorkspaces.Refusal.notAPath("workspace")) { try await list.add("workspace") }
        await #expect(throws: LocalWorkspaces.Refusal.notAPath("")) { try await list.add("") }
        await #expect(throws: LocalWorkspaces.Refusal.notAPath("~/a\u{FFFD}b")) { try await list.add(home + "/a\u{0}b") }
        await #expect(throws: LocalWorkspaces.Refusal.notFound("~/dangling")) { try await list.add(disk.link("home/dangling", to: home + "/nowhere")) }
        let disks = FileManager.default.displayName(atPath: "/")
        for root in ["/", "/.", disk.path + "/../../../../../../.."] {
            await #expect(throws: LocalWorkspaces.Refusal.wholeDisk(disks), "\(root) was added") { try await list.add(root) }
        }
        #expect(defaults.object(forKey: LocalWorkspaces.key) == nil && list.all.count == 1)
        #expect(try await list.add("/dev").workspace.path == "/dev", "a disk of its own was refused")
        #expect(LocalWorkspaces.Refusal.notFound("~/gone").description == "No folder at ~/gone.")
        #expect(LocalWorkspaces.Refusal.notAFolder("~/todo.txt").description == "~/todo.txt is not a folder.")
        #expect(LocalWorkspaces.Refusal.notAPath("workspace").description == "workspace is not a folder’s path.")
        #expect(LocalWorkspaces.Refusal.notPermitted("Documents").description == "Sail may not read Documents.")
        #expect(LocalWorkspaces.Refusal.wholeDisk("Macintosh HD").description == "Macintosh HD is a whole disk. Add a folder on it.")
    }

    @Test func aFolderThatMayNotBeSearchedIsSaidSo() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), locked = disk.folder("home/locked")
        disk.folder("home/locked/inside")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        let list = LocalWorkspaces(home: home, defaults: try suite())
        await #expect(throws: LocalWorkspaces.Refusal.notPermitted("inside")) { try await list.add(locked + "/inside") }
    }

    @Test func twoOfOneNameSayTheirParentsAndAsManyAsTellThemApart() async throws {
        let disk = Scratch()
        let home = disk.folder("home")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        for path in ["home/work/app", "home/play/app", "home/a/x/lib", "home/b/x/lib", "home/c/Home", "home/d/home", "home/solo", "home/e/Notes", "home/f/notes"] {
            _ = try await list.add(disk.folder(path))
        }
        #expect(list.all.map(\.name) == ["Home", "a/x/lib", "b/x/lib", "c/Home", "d/home", "e/Notes", "f/notes", "play/app", "solo", "work/app"], "\(list.all.map(\.name))")
        #expect(list.remove(home + "/play/app") && list.workspace(home + "/work/app")?.name == "app", "a clash gone still says the parent")
    }

    @Test func aGoneFolderSaysSoAndComesBackWithIt() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("home/notes")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        _ = try await list.add(notes)
        let heard = Heard()
        list.onChange = heard.hear
        await list.refresh()
        #expect(heard.count == 0, "nothing changed, and the list said it did")
        try FileManager.default.moveItem(atPath: notes, toPath: home + "/moved")
        await list.refresh()
        #expect(heard.count == 1)
        let gone = try #require(list.workspace(notes))
        #expect(gone.presence == .notFound && gone.name == "notes" && gone.rowNote == "Not found" && gone.pageNote == "Folder not found")
        #expect(gone.offers == [.chooseFolder, .remove] && gone.offers.map(\.words) == ["Choose Folder", "Remove"])
        try FileManager.default.moveItem(atPath: home + "/moved", toPath: notes)
        await list.refresh()
        #expect(heard.count == 2)
        let back = try #require(list.workspace(notes))
        #expect(back.presence == .found && back.rowNote == nil && back.pageNote == nil && back.offers.map(\.words) == ["New Shell"])
    }

    @Test func aFolderKeptThatIsNowAFileIsNotFound() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("home/notes")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        _ = try await list.add(notes)
        try FileManager.default.removeItem(atPath: notes)
        disk.file("home/notes", "a file now")
        await list.refresh()
        #expect(list.workspace(notes)?.presence == .notFound)
    }

    @Test func aFolderClosedToSailIsThereAndItsShellsStillOpen() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), locked = disk.folder("home/locked"), notes = disk.folder("home/locked/notes")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        _ = try await list.add(notes)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        await list.refresh()
        let closed = try #require(list.workspace(notes))
        #expect(closed.presence == .mayNotRead("notes", privacy: false) && closed.rowNote == nil && closed.pageNote == "Sail may not read notes.", "\(closed)")
        #expect(closed.offers == [.newShell], "Settings was offered for a folder's own permissions")
        let privacy = LocalWorkspaces.look(.failure(LocalDisk.Failure(code: EPERM)), at: home + "/Documents/papers", home: home)
        #expect(privacy.presence == .mayNotRead("Documents", privacy: true) && privacy.node == nil)
        let kept = LocalWorkspace(path: home + "/Documents/papers", name: "papers", shownPath: "~/Documents/papers", isHome: false, presence: privacy.presence)
        #expect(kept.offers.map(\.words) == ["New Shell", "Open Settings"] && kept.pageNote == "Sail may not read Documents.")
        #expect(LocalWorkspaces.look(.failure(LocalDisk.Failure(code: EACCES)), at: notes, home: home).presence == .mayNotRead("notes", privacy: false))
        #expect(LocalWorkspaces.asked(about: home + "/Documents/papers", home: home) == "Documents")
        #expect(LocalWorkspaces.asked(about: home + "/Downloads", home: home) == "Downloads")
        #expect(LocalWorkspaces.asked(about: home + "/Music/papers", home: home) == "papers")
    }

    @Test func aGoneHomeOffersNothingToChoose() async throws {
        let disk = Scratch()
        let list = LocalWorkspaces(home: disk.path + "/no-home", defaults: try suite())
        await list.refresh()
        #expect(list.homeWorkspace.presence == .notFound && list.homeWorkspace.offers.isEmpty && list.homeWorkspace.name == "Home")
    }

    /// A folder inside Desktop, Documents, Downloads or the Library, or on another disk, is never
    /// looked at by the list alone, which would bring up macOS's question at launch: only once its
    /// workspace is opened, or the person chooses it.
    @Test func aGuardedFolderIsLookedAtOnlyOnceOpened() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), papers = disk.folder("home/Documents/papers"), sail = disk.folder("home/sail")
        defaults.set([papers, sail], forKey: LocalWorkspaces.key)
        let list = LocalWorkspaces(home: home, defaults: defaults)
        try FileManager.default.removeItem(atPath: papers)
        try FileManager.default.removeItem(atPath: sail)
        await list.refresh()
        #expect(list.workspace(papers)?.presence == .found && list.workspace(sail)?.presence == .notFound, "\(list.all)")
        #expect(await list.open(papers)?.presence == .notFound)
        disk.folder("home/Documents/papers")
        await list.refresh()
        #expect(list.workspace(papers)?.presence == .found, "a guarded folder opened was not looked at again")
        #expect(await list.open(home + "/never") == nil)
        for guarded in ["home/Documents", "home/Desktop/a", "home/Downloads/b/c", "home/Library/Mobile Documents/x"].map({ disk.path + "/" + $0 }) + ["/Volumes/Backup/work"] {
            #expect(LocalWorkspaces.isGuarded(guarded, in: LocalWorkspaces.guardedFolders(home: home)), "\(guarded)")
        }
        for open in ["home/Documents-old", "home/Musik/Documents", "home"].map({ disk.path + "/" + $0 }) + ["/Volumes"] {
            #expect(!LocalWorkspaces.isGuarded(open, in: LocalWorkspaces.guardedFolders(home: home)), "\(open)")
        }
    }

    /// The guarded folders are the home's by name, never resolved: a Documents that is itself a link
    /// guards nothing, and a workspace kept by the real path of the folder it leads to is looked at
    /// as any folder.
    @Test func aDocumentsThatIsALinkGuardsNothing() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), papers = disk.folder("home/real-docs/papers")
        disk.link("home/Documents", to: "real-docs")
        defaults.set([papers], forKey: LocalWorkspaces.key)
        let list = LocalWorkspaces(home: home, defaults: defaults)
        try FileManager.default.removeItem(atPath: papers)
        await list.refresh()
        #expect(list.workspace(papers)?.presence == .notFound, "a workspace in a linked Documents was not looked at: \(list.all)")
        #expect(LocalWorkspaces.guardedFolders(home: home) == ["Desktop", "Documents", "Downloads", "Library"].map { home + "/" + $0 })
    }

    /// A Documents linked onto a disk that does not answer holds only the looks on that disk: Home's
    /// look never goes where the link leads, so the other workspaces are looked at, and Home opens
    /// and is chosen, while a workspace on that disk waits for its own look.
    @Test func aHungTargetBehindALinkInHomeDelaysNothingElse() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), notes = disk.folder("home/notes"), papers = disk.folder("share/docs/papers")
        disk.link("home/Documents", to: disk.path + "/share/docs")
        defaults.set([notes, papers], forKey: LocalWorkspaces.key)
        let looks = Looks(holding: [papers]), heard = Heard()
        let list = LocalWorkspaces(home: home, defaults: defaults, run: looks.run)
        list.onChange = heard.hear
        var changes = heard.changes.makeAsyncIterator()
        try FileManager.default.removeItem(atPath: notes)
        let refreshing = Task { await list.refresh() }
        while list.workspace(notes)?.presence != .notFound, await changes.next() != nil {}
        #expect(Set(looks.asked) == [home, notes, papers], "\(looks.asked)")
        #expect(await list.open(home) == list.homeWorkspace)
        #expect(try await list.add(home) == .chosen(list.homeWorkspace))
        await Task { looks.answer() }.value
        await refreshing.value
        #expect(list.workspace(papers)?.presence == .found)
    }

    /// A folder added or chosen is matched against the disk as it is now: one that came back since
    /// the list last looked is chosen found, not gone.
    @Test func addingAndChoosingAnswerFromTheDiskAsItIsNow() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("home/notes"), sail = disk.folder("home/sail")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        _ = try await list.add(notes)
        _ = try await list.add(sail)
        try FileManager.default.moveItem(atPath: notes, toPath: home + "/away")
        await list.refresh()
        try FileManager.default.moveItem(atPath: home + "/away", toPath: notes)
        #expect(try await list.add(notes + "/") == .chosen(LocalWorkspace(path: notes, name: "notes", shownPath: "~/notes", isHome: false, presence: .found)))
        try FileManager.default.moveItem(atPath: sail, toPath: home + "/away")
        await list.refresh()
        try FileManager.default.moveItem(atPath: home + "/away", toPath: sail)
        #expect(try await list.move(notes, to: sail)?.workspace.presence == .found)
    }

    @Test func aGoneWorkspaceTakesAnotherFolderOrChoosesTheOneListingIt() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), notes = disk.folder("home/notes"), sail = disk.folder("home/sail")
        let list = LocalWorkspaces(home: home, defaults: defaults)
        _ = try await list.add(notes)
        _ = try await list.add(sail)
        try FileManager.default.removeItem(atPath: notes)
        await list.refresh()
        let chosen = try await list.move(notes, to: sail)
        #expect(chosen == .chosen(list.workspace(sail)!) && list.workspace(notes) != nil)
        let moved = disk.folder("home/archive/notes")
        #expect(try await list.move(notes, to: moved) == .added(list.workspace(moved)!))
        #expect(defaults.stringArray(forKey: LocalWorkspaces.key) == [moved, sail] && list.workspace(notes) == nil)
        await #expect(throws: LocalWorkspaces.Refusal.notFound("~/nowhere")) { try await list.move(moved, to: home + "/nowhere") }
    }

    /// A folder moved from its workspace's path and added by its new one is added, not chosen as
    /// that workspace: it is looked at again, gone from its path now, and says so.
    @Test func aFolderMovedAndAddedByItsNewPathIsAdded() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("home/notes")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        _ = try await list.add(notes)
        try FileManager.default.moveItem(atPath: notes, toPath: home + "/archive")
        #expect(try await list.add(home + "/archive") == .added(try #require(list.workspace(home + "/archive"))), "a folder moved was chosen as where it was")
        #expect(list.workspace(notes)?.presence == .notFound)
    }

    /// Looks at the disk as a test runs them: each folder asked noted; the first look at each of
    /// `holding` kept until the test answers for it, every other run at once. No clock runs.
    final class Looks: Sendable {
        private let state: Mutex<(asked: [String], holding: Set<String>, held: [@Sendable () -> Void], waiting: [(String, CheckedContinuation<Void, Never>)])>

        init(holding: Set<String>) {
            state = Mutex(([], holding, [], []))
        }

        var asked: [String] {
            state.withLock { $0.asked }
        }

        func run(_ path: String, _ look: @escaping @Sendable () -> Void) {
            let (held, woken) = state.withLock { state in
                state.asked.append(path)
                let held = state.holding.remove(path) != nil
                if held { state.held.append(look) }
                defer { state.waiting.removeAll { $0.0 == path } }
                return (held, state.waiting.filter { $0.0 == path }.map(\.1))
            }
            woken.forEach { $0.resume() }
            if !held { look() }
        }

        /// Returns once `path` has been asked.
        func asked(_ path: String) async {
            await withCheckedContinuation { waiting in
                let now = state.withLock { state in
                    if !state.asked.contains(path) { state.waiting.append((path, waiting)) }
                    return state.asked.contains(path)
                }
                if now { waiting.resume() }
            }
        }

        /// The held looks run: the disk answers at last.
        func answer() {
            for look in state.withLock({ state in defer { state.held = [] }; return state.held }) {
                look()
            }
        }
    }

    /// The list's changes as the app hears them: counted, and waited through.
    final class Heard: Sendable {
        let changes: AsyncStream<Void>
        private let changed: AsyncStream<Void>.Continuation
        private let heard = Mutex(0)

        init() {
            (changes, changed) = AsyncStream.makeStream(of: Void.self)
        }

        var count: Int {
            heard.withLock { $0 }
        }

        func hear() {
            heard.withLock { $0 += 1 }
            changed.yield()
        }
    }

    /// Opening a workspace inside a guarded folder waits for its look, as long as macOS's question
    /// is in front of the person, and says what that look found: never the folder as it was.
    @Test func openingAWorkspaceWaitsForItsLookAndSaysWhatItFound() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), papers = disk.folder("home/Documents/papers")
        defaults.set([papers], forKey: LocalWorkspaces.key)
        let looks = Looks(holding: [papers]), heard = Heard()
        let list = LocalWorkspaces(home: home, defaults: defaults, run: looks.run)
        list.onChange = heard.hear
        let opening = Task { await list.open(papers) }
        await looks.asked(papers)
        try FileManager.default.removeItem(atPath: papers)
        looks.answer()
        #expect(await opening.value?.presence == .notFound, "an open answered before its look did")
        #expect(heard.count == 1 && list.workspace(papers)?.presence == .notFound)
    }

    /// A folder whose disk does not answer holds no other, Home's own as much as any: the rest are
    /// taken as they answer and said, adding another folder looks at that folder alone, a call
    /// about the hung one waits for its one look, and its answer, however late, is taken and said.
    @Test func aFolderThatDoesNotAnswerHoldsNoOtherLook() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), share = disk.folder("home/share"), notes = disk.folder("home/notes")
        defaults.set([share, notes], forKey: LocalWorkspaces.key)
        let looks = Looks(holding: [share, home]), heard = Heard()
        let list = LocalWorkspaces(home: home, defaults: defaults, run: looks.run)
        list.onChange = heard.hear
        var changes = heard.changes.makeAsyncIterator()
        try FileManager.default.removeItem(atPath: notes)
        try FileManager.default.removeItem(atPath: share)
        let refreshing = Task { await list.refresh() }
        while list.workspace(notes)?.presence != .notFound, await changes.next() != nil {}
        try #require(list.workspace(notes)?.presence == .notFound, "Home's look held the others: \(looks.asked)")
        #expect(list.workspace(share)?.presence == .found, "\(list.all)")
        let other = disk.folder("home/other"), before = looks.asked.count
        #expect(try await list.add(other) == .added(try #require(list.workspace(other))))
        #expect(Array(looks.asked.dropFirst(before)) == [other], "adding looked at other folders: \(looks.asked)")
        let adding = Task { try await list.add(share) }
        await Task { looks.answer() }.value
        await refreshing.value
        #expect(list.workspace(share)?.presence == .notFound, "a late answer was not taken")
        await #expect(throws: LocalWorkspaces.Refusal.notFound("~/share")) { try await adding.value }
        #expect(looks.asked.filter { $0 == share }.count == 1, "a folder whose look is under way was asked again")
        await list.refresh()
        #expect(looks.asked.filter { $0 == share }.count == 2, "a folder whose look returned was not asked again")
    }

    /// Opening or adding a folder while a refresh looks at it takes that look's answer: the
    /// folder is looked at once.
    @Test func aCallAboutAFolderBeingLookedAtWaitsForThatLook() async throws {
        let disk = Scratch(), defaults = try suite()
        let home = disk.folder("home"), notes = disk.folder("home/notes")
        defaults.set([notes], forKey: LocalWorkspaces.key)
        let looks = Looks(holding: [notes])
        let list = LocalWorkspaces(home: home, defaults: defaults, run: looks.run)
        let refreshing = Task { await list.refresh() }
        await looks.asked(notes)
        let opening = Task { await list.open(notes) }
        let adding = Task { try await list.add(notes) }
        await Task { looks.answer() }.value
        await refreshing.value
        let found = try #require(list.workspace(notes))
        #expect(await opening.value == found && found.presence == .found)
        #expect(try await adding.value == .chosen(found))
        #expect(looks.asked.filter { $0 == notes }.count == 1, "\(looks.asked)")
    }

    @Test func aShellIsInTheDeepestWorkspaceHoldingItsFolderElseHome() async throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/workspace/sail"), clients = disk.folder("home/workspace/sail/clients")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        _ = try await list.add(sail)
        _ = try await list.add(clients)
        #expect(list.holder(of: sail).path == sail && list.holder(of: sail + "/docs").path == sail)
        #expect(list.holder(of: clients + "/SailKit").path == clients && list.holder(of: sail + "-old").isHome)
        #expect(list.holder(of: "/tmp").isHome && list.holder(of: home).isHome)
    }

    @Test func theMacIsNamedAsItsPersonKnowsIt() {
        #expect(LocalWords.macName(computer: "UD’s MacBook Pro", host: "uds-mbp.local") == "UD’s MacBook Pro")
        #expect(LocalWords.macName(computer: "  ", host: "uds-mbp.local") == "uds-mbp")
        #expect(LocalWords.macName(computer: nil, host: "uds-mbp") == "uds-mbp")
        #expect(LocalWords.macName(computer: nil, host: " ") == "This Mac")
        #expect(LocalWords.macName(computer: nil, host: nil) == "This Mac")
    }

    @Test func aPageSaysItsShellsAndRemovingOneSaysTheFolderStays() async throws {
        #expect(LocalWords.removeQuestion("sail", shells: 2) == ("Remove sail?", "Its 2 shells end. The folder stays."))
        #expect(LocalWords.removeQuestion("sail", shells: 1) == ("Remove sail?", "Its shell ends. The folder stays."))
        #expect(LocalWords.removeQuestion("notes", shells: 0) == ("Remove notes?", "The folder stays."))
        #expect(LocalWords.state(ended: nil) == "Running" && LocalWords.state(ended: "Ended 12:07 PM") == "Ended 12:07 PM")
        let noon = Date(timeIntervalSince1970: 43620), utc = try #require(TimeZone(identifier: "UTC")), us = Locale(identifier: "en_US")
        let american = Said.ended(noon, locale: us, timeZone: utc)
        #expect(american.hasPrefix("Ended 12:07") && american.hasSuffix("PM") && !american.contains("·") && Said.ended(nil) == "Ended", "\(american)")
        #expect(Said.ended(noon, how: "exit 255", locale: Locale(identifier: "en_GB"), timeZone: utc) == "Ended 12:07 · exit 255")
        #expect(LocalWords.state(ended: "") == "Running")
        #expect(LocalWords.row("sail", in: "sail") == "Shell" && LocalWords.row("sail 2", in: "sail") == "Shell 2")
        #expect(LocalWords.row("sail two", in: "sail") == "sail two" && LocalWords.row("deploy", in: "sail") == "deploy" && LocalWords.row("Home 3", in: "Home") == "Shell 3")
        let disk = Scratch()
        let home = disk.folder("home")
        let list = LocalWorkspaces(home: home, defaults: try suite())
        let sail = try await list.add(disk.folder("home/workspace/sail")).workspace
        #expect(LocalWords.bar(sail) == "sail · ~/workspace/sail" && LocalWords.bar(list.homeWorkspace) == "Home · \(home)")
        #expect(LocalWords.place(sail) == "~/workspace/sail" && LocalWords.place(list.homeWorkspace) == "Your home folder")
        #expect(LocalWords.addWorkspace == "Add Workspace" && LocalWords.add == "Add")
    }
}
#endif
