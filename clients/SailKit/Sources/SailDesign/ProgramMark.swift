import SailAPI

/// The program a terminal's row shows in its glyph column (DESIGN-SYSTEM.md section 6, Terminals): a family's own line icon in the
/// one ink, never a vendor's logo, and the program's name VoiceOver says after the row's title. Known by what launched the session
/// (a Cloud session's harness), by the arguments of the program in front of the terminal (This Mac's), or by the name a program
/// gives itself (OSC 7501's `app`); a program none of them names shows the plain terminal, never a wrong mark.
public struct ProgramMark: Equatable, Sendable {
    public enum Family: String, CaseIterable, Sendable {
        case shell, claudeCode, codex, antigravity, editor, multiplexer, remote, runtime, git

        /// Its icon: the terminal's frame holding its sign, so every mark weighs the same in the column.
        public var icon: LineIcon {
            switch self {
            case .shell: .terminal
            case .claudeCode: .claudeCode
            case .codex: .codex
            case .antigravity: .antigravity
            case .editor: .editor
            case .multiplexer: .multiplexer
            case .remote: .remote
            case .runtime: .runtime
            case .git: .commit
            }
        }
    }

    public let family: Family
    /// What VoiceOver says after the row's title, the program's name; nil for the shell itself.
    public let said: String?

    public init(_ family: Family, said: String?) {
        self.family = family
        self.said = said
    }

    public static let shell = ProgramMark(.shell, said: nil)

    public var icon: LineIcon {
        family.icon
    }

    /// Whether it stands between the person and every program inside it (tmux, ssh): what runs inside is not this terminal's to
    /// show, so it wins over a name a program inside gives itself.
    public var holdsOthers: Bool {
        family == .multiplexer || family == .remote
    }

    /// The mark of what a session was launched as (`agent.harness`); the shell for none or a harness this app does not know.
    public static func of(harness: String?) -> ProgramMark {
        guard let harness, let known = Member.Harness(rawValue: harness) else { return .shell }
        let family: Family = switch known {
        case .claudeCode: .claudeCode
        case .codex: .codex
        case .antigravity: .antigravity
        }
        return ProgramMark(family, said: EnvironmentWords.agent(harness))
    }

    /// The mark of a Cloud session: the program its host reports in front (basenames, BACKEND-GAPS I28), a program no family names
    /// the plain terminal; where none is reported (the shell in front, or a host that does not say), what it was launched as.
    public static func of(program: ForegroundProgram?, harness: String?) -> ProgramMark {
        guard let program, !program.argv0.isEmpty else { return of(harness: harness) }
        return of(arguments: [program.argv0] + (program.argv1.isEmpty ? [] : [program.argv1])) ?? .shell
    }

    /// The mark of the program a process runs, by its arguments: argv[0]'s name, or, where that is an interpreter, its script's
    /// (argv[1], unless an option); nil for a program no family names. An interpreter whose script names none is its own mark
    /// (a shell running a script shows the shell).
    public static func of(arguments: [String]) -> ProgramMark? {
        guard let first = arguments.first, let name = ProgramName.of(first) else { return nil }
        if Self.interpreters.contains(name), arguments.count > 1, !arguments[1].hasPrefix("-"), let script = ProgramName.of(arguments[1]), let mark = known(script) {
            return mark
        }
        return known(name)
    }

    /// The mark of the name a program gives itself (OSC 7501's `app`, "claude-code"); nil for a name no family knows.
    public static func of(app: String) -> ProgramMark? {
        ProgramName.of(app).flatMap(known)
    }

    /// The mark shown for what was read of the terminal (`probed`, the program in front) and what a program said of itself
    /// (`announced`): the name a program gives itself, unless what is in front holds others (tmux, ssh), which is what is honest.
    public static func shown(probed: ProgramMark, announced: ProgramMark?) -> ProgramMark {
        probed.holdsOthers ? probed : announced ?? probed
    }

    private static func known(_ name: String) -> ProgramMark? {
        guard let family = names[name] else { return nil }
        switch family {
        case .shell: return .shell
        case .claudeCode: return of(harness: Member.Harness.claudeCode.rawValue)
        case .codex: return of(harness: Member.Harness.codex.rawValue)
        case .antigravity: return of(harness: Member.Harness.antigravity.rawValue)
        default: return ProgramMark(family, said: name)
        }
    }

    /// Programs that run a script named after them, whose script names the program.
    static let interpreters: Set<String> = ["node", "bun", "deno", "python", "ruby", "perl", "sh", "bash", "zsh", "dash", "ksh"]

    /// Each program's name, as ``ProgramName`` makes it, and its family: the table a new program is added to.
    static let names: [String: Family] = {
        let families: [(Family, [String])] = [
            (.shell, ["sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "csh", "nu"]),
            (.claudeCode, ["claude", "claude-code"]),
            (.codex, ["codex"]),
            (.antigravity, ["agy", "antigravity"]),
            (.editor, ["vi", "vim", "nvim", "view", "vimdiff", "emacs", "emacsclient", "nano", "micro", "hx", "kak"]),
            (.multiplexer, ["tmux", "screen", "zellij"]),
            (.remote, ["ssh", "mosh", "mosh-client"]),
            (.runtime, ["node", "bun", "deno", "python", "ipython", "ruby", "irb", "perl", "php", "lua", "julia", "ghci", "iex", "erl"]),
            (.git, ["git", "lazygit", "tig", "gitui"]),
        ]
        return Dictionary(families.flatMap { family, names in names.map { ($0, family) } }, uniquingKeysWith: { first, _ in first })
    }()
}

/// A program's name as the marks' table knows it, from an argument naming it: its path's last part, lower case, a login shell's
/// `-` and a version's trailing digits (`python3.12`) left out, a script's extension too (`codex.js`); a script with a name every
/// package uses (`cli.js`, `index.js`) is named by its package's folder (`…/claude-code/cli.js`), and a release under its
/// program's `versions` folder by that program (`…/claude/versions/2.1.0`). Nil where nothing is left.
enum ProgramName {
    static let extensions: Set<String> = ["js", "mjs", "cjs", "ts", "py", "rb", "pl", "sh"]
    static let generic: Set<String> = ["cli", "index", "main", "run", "entry"]
    static let folders: Set<String> = ["bin", "dist", "lib", "src", "build", "out"]

    static func of(_ argument: String) -> String? {
        var parts = argument.split(separator: "/", omittingEmptySubsequences: true).map { String($0).lowercased() }
        guard var last = parts.popLast() else { return nil }
        if last.hasPrefix("-"), parts.isEmpty { last.removeFirst() }
        if last.allSatisfy({ $0.isNumber || $0 == "." }) {
            guard parts.count >= 2, parts[parts.count - 1] == "versions" else { return nil }
            return trimmed(parts[parts.count - 2])
        }
        if let dot = last.lastIndex(of: "."), extensions.contains(String(last[last.index(after: dot)...])) {
            last = String(last[..<dot])
        }
        if generic.contains(last) {
            guard let package = parts.last(where: { !folders.contains($0) }) else { return nil }
            return trimmed(package)
        }
        return trimmed(last)
    }

    private static func trimmed(_ name: String) -> String? {
        let stem = String(name.reversed().drop { $0.isNumber || $0 == "." }.reversed())
        return stem.isEmpty ? nil : stem
    }
}

/// What runs in a terminal of this Mac's, as far as anything says: the program the system last read in front of it (the shell
/// while none), and the name a program last gave itself (OSC 7501), cleared when the shell is back in front or a program says
/// it is done with it. Live state: never kept between launches.
public struct RunningProgram: Equatable, Sendable {
    public private(set) var probed = ProgramMark.shell
    public private(set) var announced: ProgramMark?

    public init() {}

    /// The system read the program in front: its arguments, nil while the shell itself is; a program no family names shows the
    /// plain terminal. The shell back in front ends what a program said of itself.
    public mutating func read(_ arguments: [String]?) {
        guard let arguments else {
            probed = .shell
            announced = nil
            return
        }
        probed = ProgramMark.of(arguments: arguments) ?? .shell
    }

    /// A program named itself (`app`), or said it is done (nil); a name no family knows is not taken.
    public mutating func announce(_ app: String?) {
        announced = app.flatMap(ProgramMark.of(app:))
    }

    public var mark: ProgramMark {
        ProgramMark.shown(probed: probed, announced: announced)
    }
}
