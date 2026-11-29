import Foundation
@testable import SailAPI
import SailKitTestSupport
import Testing

/// This Mac's workspaces: Home first and always there, then the folders added, A to Z by the name
/// Finder shows, a parent said where two share a name; the same folder however reached is chosen,
/// never added twice; a gone folder says so and comes back with it; every change kept in the store
/// at once, and nothing but paths kept.
@Suite struct LocalWorkspacesTests {
    @Test func homeIsFirstAndAlwaysThereAndTheRestAreAToZ() throws {
        let disk = Scratch(), store = MemoryStore()
        let home = disk.folder("home/ud")
        var list = LocalWorkspaces(home: home, store: store)
        #expect(list.all.map(\.name) == ["Home"] && list.homeWorkspace.isHome && list.homeWorkspace.shownPath == "~")
        for name in ["sail", "Notes", "attic", "notes2", "notes10"] {
            _ = try list.add(disk.folder("home/ud/workspace/\(name)"))
        }
        #expect(list.all.map(\.name) == ["Home", "attic", "Notes", "notes2", "notes10", "sail"], "\(list.all.map(\.name))")
        #expect(list.workspace(home + "/workspace/sail")?.shownPath == "~/workspace/sail")
        #expect(store.paths == ["sail", "Notes", "attic", "notes2", "notes10"].map { home + "/workspace/" + $0 }, "kept in the order added, as paths alone")
        let removedHome = list.remove(home)
        #expect(!removedHome && list.all.count == 6, "Home was removed")
    }

    @Test func aFolderAddedIsKeptAndReadBackOnTheNextLaunch() throws {
        let disk = Scratch(), store = MemoryStore()
        let home = disk.folder("home")
        var list = LocalWorkspaces(home: home, store: store)
        let added = try list.add(disk.folder("home/notes"))
        #expect(added == .added(try #require(list.workspace(home + "/notes"))) && store.writes == 1)
        let again = LocalWorkspaces(home: home, store: MemoryStore(store.paths))
        #expect(again.all == list.all)
        let removed = list.remove(home + "/notes"), notListed = list.remove(home + "/notes")
        #expect(removed && store.paths.isEmpty && list.all.map(\.name) == ["Home"])
        #expect(!notListed, "a workspace not listed was removed")
    }

    @Test func aPathKeptThatIsNoWorkspaceIsPassedOver() {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("notes")
        let list = LocalWorkspaces(home: home, store: MemoryStore(["notes", "", home, notes, notes, "/a\u{0}b"]))
        #expect(list.all.map(\.path) == [home, notes], "\(list.all.map(\.path))")
    }

    @Test func theSameFolderHoweverReachedIsChosenNotAdded() throws {
        let disk = Scratch(), store = MemoryStore()
        let home = disk.folder("home"), sail = disk.folder("home/workspace/sail")
        var list = LocalWorkspaces(home: home, store: store)
        let first = try list.add(sail).workspace
        let linked = disk.link("home/sail-link", to: sail)
        for spelling in [sail, sail + "/", home + "/workspace/../workspace/sail", home + "/workspace/./sail", linked] {
            let added = try list.add(spelling)
            #expect(added == .chosen(first), "\(spelling) was added again")
        }
        let homeAgain = try list.add(home + "/")
        #expect(homeAgain == .chosen(list.homeWorkspace))
        #expect(store.writes == 1 && list.all.count == 2)
        let inside = try list.add(disk.folder("home/workspace/sail/clients"))
        #expect(inside == .added(try #require(list.workspace(sail + "/clients"))), "a folder inside another workspace's was refused")
    }

    /// macOS reaches one folder by two paths that each resolve to themselves, through the firmlink
    /// of its data volume (`/private/var/…` and `/System/Volumes/Data/private/var/…`): the same
    /// folder, chosen by its device and inode.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Volumes/Data/private")))
    func theSameFolderByAnotherVolumesPathIsChosen() throws {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("home/notes")
        var list = LocalWorkspaces(home: home, store: MemoryStore())
        let first = try list.add(notes).workspace
        let other = "/System/Volumes/Data" + notes
        let again = try list.add(other)
        #expect(again == .chosen(first), "\(other) was added again")
    }

    @Test func aLinkedFolderIsListedByWhereItLeads() throws {
        let disk = Scratch()
        let home = disk.folder("home"), real = disk.folder("elsewhere/papers")
        var list = LocalWorkspaces(home: home, store: MemoryStore())
        let added = try list.add(disk.link("home/papers", to: real))
        #expect(added.workspace.path == real && added.workspace.shownPath == real && added.workspace.name == "papers")
    }

    @Test func onlyAFolderThatIsThereIsAdded() throws {
        let disk = Scratch(), store = MemoryStore()
        let home = disk.folder("home")
        var list = LocalWorkspaces(home: home, store: store)
        #expect(throws: LocalWorkspaces.Refusal.notFound("~/gone")) { try list.add(home + "/gone") }
        #expect(throws: LocalWorkspaces.Refusal.notAFolder("~/todo.txt")) { try list.add(disk.file("home/todo.txt")) }
        #expect(throws: LocalWorkspaces.Refusal.notAPath("workspace")) { try list.add("workspace") }
        #expect(throws: LocalWorkspaces.Refusal.notAPath("")) { try list.add("") }
        #expect(throws: LocalWorkspaces.Refusal.notAPath("~/a\u{0}b")) { try list.add(home + "/a\u{0}b") }
        #expect(throws: LocalWorkspaces.Refusal.notFound("~/dangling")) { try list.add(disk.link("home/dangling", to: home + "/nowhere")) }
        #expect(store.writes == 0 && list.all.count == 1)
        #expect(LocalWorkspaces.Refusal.notFound("~/gone").description == "No folder at ~/gone.")
        #expect(LocalWorkspaces.Refusal.notAFolder("~/todo.txt").description == "~/todo.txt is not a folder.")
        #expect(LocalWorkspaces.Refusal.notAPath("workspace").description == "workspace is not a folder’s path.")
        #expect(LocalWorkspaces.Refusal.notPermitted("Documents").description == "Sail may not read Documents.")
    }

    @Test func aFolderThatMayNotBeSearchedIsSaidSo() throws {
        let disk = Scratch()
        let home = disk.folder("home"), locked = disk.folder("home/locked")
        disk.folder("home/locked/inside")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        var list = LocalWorkspaces(home: home, store: MemoryStore())
        #expect(throws: LocalWorkspaces.Refusal.notPermitted("inside")) { try list.add(locked + "/inside") }
    }

    @Test func twoOfOneNameSayTheirParentsAndAsManyAsTellThemApart() throws {
        let disk = Scratch()
        let home = disk.folder("home")
        var list = LocalWorkspaces(home: home, store: MemoryStore())
        for path in ["home/work/app", "home/play/app", "home/a/x/lib", "home/b/x/lib", "home/c/Home", "home/solo"] {
            _ = try list.add(disk.folder(path))
        }
        #expect(list.all.map(\.name) == ["Home", "a/x/lib", "b/x/lib", "c/Home", "play/app", "solo", "work/app"], "\(list.all.map(\.name))")
        let removed = list.remove(home + "/play/app")
        #expect(removed && list.workspace(home + "/work/app")?.name == "app", "a clash gone still says the parent")
    }

    @Test func aGoneFolderSaysSoAndComesBackWithIt() throws {
        let disk = Scratch()
        let home = disk.folder("home"), notes = disk.folder("home/notes")
        var list = LocalWorkspaces(home: home, store: MemoryStore())
        _ = try list.add(notes)
        let unchanged = list.refresh()
        #expect(!unchanged, "nothing changed, and the list said it did")
        try FileManager.default.moveItem(atPath: notes, toPath: home + "/moved")
        let gone = list.refresh()
        #expect(gone && list.workspace(notes)?.found == false && list.workspace(notes)?.name == "notes")
        try FileManager.default.moveItem(atPath: home + "/moved", toPath: notes)
        let back = list.refresh()
        #expect(back && list.workspace(notes)?.found == true)
    }

    @Test func aGoneWorkspaceTakesAnotherFolderOrChoosesTheOneListingIt() throws {
        let disk = Scratch(), store = MemoryStore()
        let home = disk.folder("home"), notes = disk.folder("home/notes"), sail = disk.folder("home/sail")
        var list = LocalWorkspaces(home: home, store: store)
        _ = try list.add(notes)
        _ = try list.add(sail)
        try FileManager.default.removeItem(atPath: notes)
        list.refresh()
        let chosen = try list.move(notes, to: sail)
        #expect(chosen == .chosen(list.workspace(sail)!) && list.workspace(notes) != nil)
        let moved = disk.folder("home/archive/notes")
        let movedTo = try list.move(notes, to: moved)
        #expect(movedTo == .added(list.workspace(moved)!))
        #expect(store.paths == [moved, sail] && list.workspace(notes) == nil)
        #expect(throws: LocalWorkspaces.Refusal.notFound("~/nowhere")) { try list.move(moved, to: home + "/nowhere") }
    }

    @Test func aShellIsInTheDeepestWorkspaceHoldingItsFolderElseHome() throws {
        let disk = Scratch()
        let home = disk.folder("home"), sail = disk.folder("home/workspace/sail"), clients = disk.folder("home/workspace/sail/clients")
        var list = LocalWorkspaces(home: home, store: MemoryStore())
        _ = try list.add(sail)
        _ = try list.add(clients)
        #expect(list.holder(of: sail).path == sail && list.holder(of: sail + "/docs").path == sail)
        #expect(list.holder(of: clients + "/SailKit").path == clients && list.holder(of: sail + "-old").isHome)
        #expect(list.holder(of: "/tmp").isHome && list.holder(of: home).isHome)
    }

    @Test func aHomeThatCannotBeResolvedIsListedAsGivenAndTheDisksRootIsAWorkspace() throws {
        let disk = Scratch()
        var list = LocalWorkspaces(home: disk.path + "/no-home", store: MemoryStore())
        #expect(list.homeWorkspace.path == disk.path + "/no-home" && !list.homeWorkspace.found)
        let root = try list.add("/").workspace
        #expect(root.name == "/" && root.shownPath == "/" && list.holder(of: disk.path).path == "/")
    }

    @Test func theMacIsNamedAsItsPersonKnowsIt() {
        #expect(LocalWords.macName(computer: "UD’s MacBook Pro", host: "uds-mbp.local") == "UD’s MacBook Pro")
        #expect(LocalWords.macName(computer: "  ", host: "uds-mbp.local") == "uds-mbp")
        #expect(LocalWords.macName(computer: nil, host: "uds-mbp") == "uds-mbp")
        #expect(LocalWords.macName(computer: nil, host: " ") == "This Mac")
        #expect(LocalWords.macName(computer: nil, host: nil) == "This Mac")
    }

    @Test func aPageSaysItsShellsAndRemovingOneSaysTheFolderStays() throws {
        #expect(LocalWords.removeQuestion("sail", shells: 2) == ("Remove sail?", "Its 2 shells end. The folder stays."))
        #expect(LocalWords.removeQuestion("sail", shells: 1) == ("Remove sail?", "Its shell ends. The folder stays."))
        #expect(LocalWords.removeQuestion("notes", shells: 0) == ("Remove notes?", "The folder stays."))
        #expect(LocalWords.state(ended: nil) == "Running" && LocalWords.state(ended: "exited 0 · 12:07 PM") == "Exited 0 · 12:07 PM")
        #expect(LocalWords.state(ended: "") == "Running")
        #expect(LocalWords.row("sail", in: "sail") == "Shell" && LocalWords.row("sail 2", in: "sail") == "Shell 2")
        #expect(LocalWords.row("sail two", in: "sail") == "sail two" && LocalWords.row("deploy", in: "sail") == "deploy" && LocalWords.row("Home 3", in: "Home") == "Shell 3")
        let disk = Scratch()
        let home = disk.folder("home")
        var list = LocalWorkspaces(home: home, store: MemoryStore())
        let sail = try list.add(disk.folder("home/workspace/sail")).workspace
        #expect(LocalWords.bar(sail) == "sail · ~/workspace/sail" && LocalWords.bar(list.homeWorkspace) == "Home · ~")
        #expect(LocalWords.addWorkspace == "Add Workspace" && LocalWords.add == "Add")
    }
}
