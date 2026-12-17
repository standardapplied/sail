import Foundation
import SailDesign
@testable import SailShell
import SailTerminal
import Testing

/// This Mac's terminals as the Terminals place lists them, a value with no view: what a listing of the host brings back of what
/// was kept, the list as terminals open, close and are chosen, each row's words, and where a new terminal opens; and where the
/// window lands.
@MainActor @Suite struct LocalTerminalsTests {
    static let home = "/Users/ada"
    static let folders: Set<String> = ["/Users/ada", "/Users/ada/sail", "/Users/ada/a b", "/tmp", "/opt"]

    static func rows(_ terminals: LocalTerminals) -> [LocalTerminals.Row] {
        terminals.rows(home: home, hostNames: ["box.local"], isFolder: folders.contains)
    }

    static func kept(_ sessions: [String], chosen: String?) -> LocalTerminals.Kept {
        LocalTerminals.Kept(terminals: sessions.map { LocalTerminals.Terminal(session: $0, folder: "/tmp", title: $0.uppercased()) }, chosen: chosen)
    }

    /// A listing brings back each kept terminal the host still runs, in its kept order, then every other session of this Mac's
    /// the app opened, in the listing's order, in the home folder; never a runner's or another program's session.
    @Test func aListingBringsBackTheKeptTerminalsItRunsThenTheAppsOthers() {
        let kept = Self.kept(["mac-b", "mac-gone", "mac-a"], chosen: "mac-a")
        let restored = LocalTerminals.restored(kept, live: ["mac-a", "other", "mac-new", "app-1", "mac-b"], home: Self.home)
        #expect(restored.terminals.map(\.session) == ["mac-b", "mac-a", "mac-new"])
        #expect(restored.terminals.map(\.title) == ["MAC-B", "MAC-A", ""] && restored.terminals.last?.folder == Self.home)
        #expect(restored.chosen == "mac-a")
    }

    /// The kept choice comes back only where its terminal did; else the first is chosen, and with none, none.
    @Test func theChoiceComesBackWithItsTerminalElseTheFirstIsChosen() {
        #expect(LocalTerminals.restored(Self.kept(["mac-a", "mac-b"], chosen: "mac-b"), live: ["mac-a"], home: Self.home).chosen == "mac-a")
        #expect(LocalTerminals.restored(nil, live: ["mac-x", "mac-y"], home: Self.home).chosen == "mac-x")
        #expect(LocalTerminals.restored(Self.kept(["mac-a"], chosen: "mac-a"), live: [], home: Self.home) == LocalTerminals())
    }

    /// What is kept is the list in its order, each terminal's folder, title and report, and the choice; how a session ended is not:
    /// it ended in the run that saw it.
    @Test func whatIsKeptIsTheListAndTheChoiceNotHowOneEnded() throws {
        var terminals = LocalTerminals()
        terminals.open("mac-a", in: "/tmp")
        terminals.title("vim", of: "mac-a")
        terminals.report("file:///opt", of: "mac-a")
        terminals.ended("Ended 11:02 · exit 3", of: "mac-a")
        let data = try JSONEncoder().encode(terminals.kept)
        let read = try JSONDecoder().decode(LocalTerminals.Kept.self, from: data)
        #expect(read == LocalTerminals.Kept(terminals: [LocalTerminals.Terminal(session: "mac-a", folder: "/tmp", title: "vim", reported: "file:///opt")], chosen: "mac-a"))
    }

    /// A row shows what runs in its terminal: the shell until the system reads a program in front, a program's own name over
    /// that, the shell again once it is back in front; live, never kept between launches.
    @Test func aRowShowsWhatRunsInItsTerminal() throws {
        var terminals = LocalTerminals()
        terminals.open("mac-a", in: Self.home)
        terminals.open("mac-b", in: Self.home)
        #expect(Self.rows(terminals).map(\.program) == [.shell, .shell])
        terminals.read(["node", "/opt/app/server.js"], of: "mac-a")
        terminals.read(["nvim"], of: "mac-b")
        #expect(Self.rows(terminals).map(\.program) == [ProgramMark(.runtime, said: "node"), ProgramMark(.editor, said: "nvim")])
        terminals.announce("claude-code", of: "mac-a")
        #expect(Self.rows(terminals).first?.program == ProgramMark(.claudeCode, said: "Claude Code"), "the program's own name did not win")
        let data = try JSONEncoder().encode(terminals.kept)
        let read = try JSONDecoder().decode(LocalTerminals.Kept.self, from: data)
        #expect(read.terminals.map(\.running) == [RunningProgram(), RunningProgram()], "what runs was kept")
        terminals.read(nil, of: "mac-a")
        terminals.announce(nil, of: "mac-b")
        #expect(Self.rows(terminals).map(\.program) == [.shell, ProgramMark(.editor, said: "nvim")])
        terminals.read(["claude"], of: "mac-gone")
        #expect(Self.rows(terminals).count == 2)
    }

    /// A name the person gives stands over the program's title and the folder's name, as typed less the spaces round it, and is
    /// numbered with no other; it is kept between launches, a kept list from before names existed reads as named by none, and a
    /// name of nothing but spaces clears it, the title it stood over shown again.
    @Test func aNameStandsOverTheTitleUntilClearedAndIsKept() throws {
        var terminals = LocalTerminals()
        terminals.open("mac-a", in: Self.home)
        terminals.open("mac-b", in: Self.home)
        terminals.title("vim", of: "mac-a")
        terminals.rename("mac-a", to: "  Home  ")
        terminals.rename("mac-gone", to: "Nothing")
        #expect(Self.rows(terminals).map(\.title) == ["Home", "Home"])
        let read = try JSONDecoder().decode(LocalTerminals.Kept.self, from: try JSONEncoder().encode(terminals.kept))
        #expect(read.terminals.map(\.name) == ["Home", nil])
        let older = Data(#"{"terminals":[{"session":"mac-a","folder":"/tmp","title":"","reported":""}],"chosen":"mac-a"}"#.utf8)
        #expect(try JSONDecoder().decode(LocalTerminals.Kept.self, from: older).terminals.map(\.name) == [nil])
        terminals.rename("mac-a", to: " ")
        #expect(Self.rows(terminals).map(\.title) == ["vim", "Home"])
    }

    /// A terminal opened goes last and is chosen; closing the chosen one chooses the one after it, else the one before; closing
    /// another leaves the choice; Show Next and Previous wrap round.
    @Test func theListOpensClosesAndChoosesInOrder() {
        var terminals = LocalTerminals()
        for session in ["mac-a", "mac-b", "mac-c"] {
            terminals.open(session, in: Self.home)
        }
        #expect(terminals.terminals.map(\.session) == ["mac-a", "mac-b", "mac-c"] && terminals.chosen == "mac-c")
        terminals.step(1)
        #expect(terminals.chosen == "mac-a")
        terminals.step(-1)
        #expect(terminals.chosen == "mac-c")
        terminals.choose("mac-b")
        terminals.close("mac-b")
        #expect(terminals.chosen == "mac-c")
        terminals.close("mac-c")
        #expect(terminals.chosen == "mac-a")
        terminals.open("mac-d", in: Self.home)
        terminals.close("mac-a")
        #expect(terminals.chosen == "mac-d" && terminals.terminals.map(\.session) == ["mac-d"])
        terminals.choose("mac-gone")
        #expect(terminals.chosen == "mac-d")
        terminals.close("mac-d")
        #expect(terminals.chosen == nil && terminals.shown == nil)
    }

    /// A row is titled by its program, else by its folder's name, the home's "Home", numbered after the first of the same
    /// title; under it, and as its mark, its folder written one way: from `~` only when truly under the home, else its real path;
    /// nothing for the home itself; and how its session ended.
    @Test func eachRowIsTitledAndSaysWhereItIsAndHowItEnded() {
        var terminals = LocalTerminals()
        terminals.open("mac-1", in: Self.home)
        terminals.open("mac-2", in: Self.home)
        terminals.open("mac-3", in: "/Users/ada/sail")
        terminals.open("mac-4", in: "/tmp")
        terminals.title("npm run dev", of: "mac-4")
        terminals.ended("Ended 11:02 · exit 1", of: "mac-4")
        terminals.open("mac-5", in: "/private/tmp/sail-explore")
        terminals.open("mac-6", in: "/Users/ada/src/app")
        terminals.open("mac-7", in: "/Users/adam/notes")
        #expect(Self.rows(terminals) == [
            LocalTerminals.Row(session: "mac-1", title: "Home", detail: ""), LocalTerminals.Row(session: "mac-2", title: "Home 2", detail: ""),
            LocalTerminals.Row(session: "mac-3", title: "sail", detail: "~/sail", mark: "~/sail"),
            LocalTerminals.Row(session: "mac-4", title: "npm run dev", detail: "/tmp · Ended 11:02 · exit 1", ended: true, mark: TerminalsWords.ended),
            LocalTerminals.Row(session: "mac-5", title: "sail-explore", detail: "/private/tmp/sail-explore", mark: "/private/tmp/sail-explore"),
            LocalTerminals.Row(session: "mac-6", title: "app", detail: "~/src/app", mark: "~/src/app"),
            LocalTerminals.Row(session: "mac-7", title: "notes", detail: "/Users/adam/notes", mark: "/Users/adam/notes"),
        ])
    }

    /// A terminal is where its shell last said it is, when that names a folder here (a `file://` of this Mac's, decoded, or a
    /// path); else where it opened. A new terminal opens where the chosen one is, else in the home folder.
    @Test(arguments: [
        ("file://box.local/Users/ada/a%20b", "/Users/ada/a b"), ("file:///tmp", "/tmp"), ("kitty-shell-cwd://localhost/opt", "/opt"),
        ("file://BOX.local/tmp", "/tmp"), ("file://elsewhere/opt", "/Users/ada/sail"), ("/opt", "/opt"), ("rel", "/Users/ada/sail"), ("", "/Users/ada/sail"),
        ("file:///missing", "/Users/ada/sail"),
    ])
    func aTerminalIsWhereItsShellLastSaidWhenThatIsAFolderHere(_ reported: String, _ folder: String) {
        var terminals = LocalTerminals()
        #expect(terminals.folderForNew(home: Self.home, hostNames: ["box.local"], isFolder: Self.folders.contains) == Self.home)
        terminals.open("mac-1", in: "/Users/ada/sail")
        terminals.report(reported, of: "mac-1")
        #expect(terminals.folderForNew(home: Self.home, hostNames: ["box.local"], isFolder: Self.folders.contains) == folder)
    }

    /// A shell on another computer (a thread's) says its folder under that computer's own name: read with no host names, any host
    /// is its own; a relative path or nothing still names none.
    @Test func aCloudShellsFolderIsReadWhateverItsHost() {
        #expect(ReportedFolder.path("file://t-1a2b3c4d/home/dev/workspace/app", hostNames: nil) == "/home/dev/workspace/app")
        #expect(ReportedFolder.path("kitty-shell-cwd://box/home/dev", hostNames: nil) == "/home/dev")
        #expect(ReportedFolder.path("file://t-1a2b3c4d/home/dev", hostNames: ["box.local"]) == nil)
        #expect(ReportedFolder.path("rel", hostNames: nil) == nil && ReportedFolder.path("", hostNames: nil) == nil)
    }

    /// The window lands on the channel the person last had open on this Mac while it is still theirs, else on their Inbox.
    @Test func theWindowLandsOnTheLastChannelElseTheInbox() {
        #expect(ShellApp.landing(last: "c2", channels: ["c1", "c2"]) == .channel("c2", part: .threads, thread: nil))
        #expect(ShellApp.landing(last: "gone", channels: ["c1"]) == .inbox(nil))
        #expect(ShellApp.landing(last: nil, channels: ["c1"]) == .inbox(nil))
        #expect(ShellApp.landing(last: "c1", channels: []) == .inbox(nil))
        #expect(ShellApp.lastChannelKey(plane: "sail.example.com", handle: "ada") != ShellApp.lastChannelKey(plane: "sail.example.com", handle: "grace"))
    }

    /// The terminal shown once the one shown closes is the one after it in the side panel's order (this Mac's, then the Cloud's),
    /// else the one before, else none; one not listed gives way to the first.
    @Test func aClosedTerminalGivesWayToTheNextElseThePrevious() {
        let rows = ["mac-a", "mac-b", "t1/s1", "t1/s2"]
        #expect(TerminalChoice.after(closing: "mac-a", in: rows) == "mac-b")
        #expect(TerminalChoice.after(closing: "mac-b", in: rows) == "t1/s1")
        #expect(TerminalChoice.after(closing: "t1/s1", in: rows) == "t1/s2")
        #expect(TerminalChoice.after(closing: "t1/s2", in: rows) == "t1/s1")
        #expect(TerminalChoice.after(closing: "mac-a", in: ["mac-a"]) == nil && TerminalChoice.after(closing: "x", in: []) == nil)
        #expect(TerminalChoice.after(closing: "t1/", in: rows) == "mac-a")
        var model = LocalTerminals()
        ["mac-a", "mac-b", "mac-c"].forEach { model.open($0, in: "/") }
        model.choose("mac-c")
        model.close("mac-c")
        #expect(model.chosen == "mac-b")
        model.close("mac-a")
        #expect(model.chosen == "mac-b" && model.terminals.map(\.session) == ["mac-b"])
        model.close("mac-b")
        #expect(model.chosen == nil)
    }
}
