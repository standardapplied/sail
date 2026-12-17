import SailAPI
@testable import SailDesign
import Testing

/// A terminal's program mark: from what a session was launched as, from the arguments of the program in front, from the name a
/// program gives itself; a program nothing names shows the plain terminal, never a wrong mark.
@Suite struct ProgramMarkTests {
    @Test func aHarnessIsItsAgentsMark() {
        #expect(ProgramMark.of(harness: "claude-code") == ProgramMark(.claudeCode, said: "Claude Code"))
        #expect(ProgramMark.of(harness: "codex") == ProgramMark(.codex, said: "Codex"))
        #expect(ProgramMark.of(harness: "antigravity") == ProgramMark(.antigravity, said: "Antigravity"))
        #expect(ProgramMark.of(harness: nil) == .shell && ProgramMark.of(harness: "gemini") == .shell)
    }

    /// Each family by its program's name, as a shell runs it (`claude`) or by its path, a login shell's `-` left out.
    @Test(arguments: [
        (["claude"], ProgramMark.Family.claudeCode), (["/Users/x/.local/bin/claude", "--resume"], .claudeCode), (["codex"], .codex),
        (["/Users/x/.local/bin/agy"], .antigravity), (["antigravity"], .antigravity), (["nvim", "README.md"], .editor), (["vim"], .editor),
        (["emacs", "-nw"], .editor), (["nano"], .editor), (["tmux", "attach"], .multiplexer), (["zellij"], .multiplexer),
        (["ssh", "box"], .remote), (["mosh-client"], .remote), (["python3"], .runtime), (["python3.12", "-i"], .runtime), (["node"], .runtime),
        (["irb"], .runtime), (["git", "log"], .git), (["lazygit"], .git), (["-zsh"], .shell), (["/bin/bash"], .shell), (["fish"], .shell),
    ])
    func eachFamilyByItsProgramsName(_ arguments: [String], _ family: ProgramMark.Family) {
        #expect(ProgramMark.of(arguments: arguments)?.family == family, "\(arguments)")
    }

    /// An interpreter running a script is named by the script where the script names a family (an npm install under `node`, a
    /// wrapper under `sh`), else is itself: a runtime its own, a shell the shell; an option after it is the interpreter's.
    @Test(arguments: [
        (["node", "/usr/local/bin/claude"], ProgramMark.Family.claudeCode), (["node", "/opt/node_modules/@anthropic-ai/claude-code/cli.js"], .claudeCode),
        (["node", "/opt/node_modules/@openai/codex/bin/codex.js"], .codex), (["bun", "/tmp/agy"], .antigravity), (["perl", "/tmp/sail-marks/codex"], .codex),
        (["/bin/sh", "/tmp/sail-marks/claude"], .claudeCode), (["python3", "serve.py"], .runtime), (["node", "/opt/app/index.js"], .runtime),
        (["bash", "deploy.sh"], .shell), (["node", "--inspect", "claude"], .runtime), (["python3", "-m", "codex"], .runtime),
    ])
    func anInterpreterIsNamedByItsScript(_ arguments: [String], _ family: ProgramMark.Family) {
        #expect(ProgramMark.of(arguments: arguments)?.family == family, "\(arguments)")
    }

    /// A release kept under its program's `versions` folder (Claude Code's native install runs `…/claude/versions/2.1.0`) is that
    /// program; a version anywhere else names nothing.
    @Test func aVersionedReleaseIsItsProgram() {
        #expect(ProgramMark.of(arguments: ["/Users/x/.local/share/claude/versions/2.1.0"])?.family == .claudeCode)
        #expect(ProgramMark.of(arguments: ["/opt/2.1.0"]) == nil && ProgramMark.of(arguments: ["2.1.0"]) == nil)
    }

    /// A program nothing names, a wrapper in front of a known one (`sudo`), or no arguments at all, is no family: the row shows the
    /// plain terminal.
    @Test func aProgramNothingNamesIsNone() {
        #expect(ProgramMark.of(arguments: ["top"]) == nil && ProgramMark.of(arguments: ["sudo", "claude"]) == nil)
        #expect(ProgramMark.of(arguments: []) == nil && ProgramMark.of(arguments: [""]) == nil && ProgramMark.of(arguments: ["/"]) == nil)
        #expect(ProgramMark.of(arguments: ["claudette"]) == nil && ProgramMark.of(arguments: ["xcodex"]) == nil)
    }

    /// A program's own name (OSC 7501's `app`) by the same table: the agents' names as their harness says them, a tool by its
    /// name; one no family knows is none.
    @Test func aProgramsOwnNameByTheSameTable() {
        #expect(ProgramMark.of(app: "claude-code") == ProgramMark(.claudeCode, said: "Claude Code") && ProgramMark.of(app: "codex")?.family == .codex)
        #expect(ProgramMark.of(app: "vim") == ProgramMark(.editor, said: "vim"))
        #expect(ProgramMark.of(app: "cargo") == nil && ProgramMark.of(app: "terraform") == nil)
    }

    /// What a terminal runs: the program read in front; the name a program gives itself over it, unless what is in front holds
    /// others (tmux, ssh); the shell back in front ends both; a name no family knows is not taken.
    @Test func whatATerminalRuns() {
        var running = RunningProgram()
        #expect(running.mark == .shell)
        running.read(["node", "/opt/app/server.js"])
        #expect(running.mark == ProgramMark(.runtime, said: "node"))
        running.announce("claude-code")
        #expect(running.mark.family == .claudeCode, "the program's own name did not win")
        running.read(["top"])
        #expect(running.mark.family == .claudeCode && running.probed == .shell)
        running.announce("cargo")
        #expect(running.mark == .shell && running.announced == nil)
        running.announce("codex")
        running.read(["tmux"])
        #expect(running.mark == ProgramMark(.multiplexer, said: "tmux"), "a name from inside tmux won over tmux")
        running.read(["ssh", "box"])
        #expect(running.mark.family == .remote)
        running.read(["codex"])
        running.announce(nil)
        #expect(running.mark.family == .codex)
        running.announce("codex")
        running.read(nil)
        #expect(running.mark == .shell && running.announced == nil, "the shell back in front kept a program's name")
    }

    /// A Cloud session by the program its host reports in front, else what it was launched as; one reported that no family names
    /// is the plain terminal, never its launch's mark.
    @Test func aCloudSessionByItsProgramElseItsLaunch() {
        #expect(ProgramMark.of(program: ForegroundProgram(argv0: "node", argv1: "codex"), harness: nil).family == .codex)
        #expect(ProgramMark.of(program: ForegroundProgram(argv0: "vim"), harness: "claude-code").family == .editor)
        #expect(ProgramMark.of(program: nil, harness: "claude-code").family == .claudeCode && ProgramMark.of(program: nil, harness: nil) == .shell)
        #expect(ProgramMark.of(program: ForegroundProgram(argv0: ""), harness: "codex").family == .codex)
        #expect(ProgramMark.of(program: ForegroundProgram(argv0: "top"), harness: "claude-code") == .shell)
    }

    /// Every family's icon is its own, the shell's the terminal's.
    @Test func everyFamilyHasItsOwnIcon() {
        let icons = ProgramMark.Family.allCases.map(\.icon)
        #expect(Set(icons).count == icons.count && ProgramMark.shell.icon == .terminal)
        #expect(Set(ProgramMark.names.values) == Set(ProgramMark.Family.allCases))
    }
}

/// A row's folder gives way to its title from its head, a part at a time.
@Suite struct PathCutTests {
    @Test func aFolderIsCutFromItsHeadAPartAtATime() {
        #expect(PathCut.ways("/private/tmp/sail-split/deep") == ["/private/tmp/sail-split/deep", "…/tmp/sail-split/deep", "…/sail-split/deep", "…/deep"])
        #expect(PathCut.ways("~/sail-plan") == ["~/sail-plan", "…/sail-plan"])
        #expect(PathCut.ways("~/a/b") == ["~/a/b", "…/a/b", "…/b"])
        #expect(PathCut.ways("Ended") == ["Ended"] && PathCut.ways("/tmp") == ["/tmp"])
    }
}
