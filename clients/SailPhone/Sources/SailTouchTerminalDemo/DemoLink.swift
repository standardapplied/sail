import Foundation
import SailSurface
import SailTerminal
import SailVT
import Synchronization

/// A terminal session played from memory, for a simulator with no server: a real screen fed the colour a shell and a full-screen
/// program write, which echoes what is typed and answers a few commands, so the phone's keyboard, its row, a paste and a scroll
/// are seen working. It is the stand-in for a Cloud session reached through a runner's door.
public final class DemoLink: TerminalLink {
    public let screen: Screen
    public let events: AsyncStream<SessionEvent>
    private let sink: AsyncStream<SessionEvent>.Continuation
    private let listener = Relay<ContinuousClock.Instant>()
    private let state = Mutex(State())

    private struct State {
        var line = ""
        var program: Program?
        var size = GridSize(columns: 80, rows: 24)
        var ticks = 0
        var outputs = 0
        var lost = false
    }

    private enum Program { case top }

    /// A session at `size`, showing a shell's morning and, with `fullScreen`, a program drawn over the whole screen after it.
    public init(size: GridSize = GridSize(columns: 80, rows: 24), fullScreen: Bool = false) throws {
        screen = try Screen(size: size, scrollbackBytes: 1 << 20, palette: .dark)
        (events, sink) = AsyncStream.makeStream(of: SessionEvent.self)
        state.withLock { $0.size = size }
        sink.yield(.phase(.attached))
        feed(Self.morning)
        if fullScreen { run(.top) }
    }

    /// The word at the cell a person long-presses in the demo's listing: a selection to look at.
    public func selectListing() {
        _ = screen.select(.word(at: CellPoint(x: 2, y: Self.listingRow)))
        listener(.now)
    }

    /// The connection drops and is made again, for as long as the demo runs: what a screen says of a lost connection.
    public func lose() {
        state.withLock { $0.lost = true }
        sink.yield(.phase(.reconnecting(attempt: 1)))
    }

    /// Whether ``lose()`` was asked.
    public var lost: Bool {
        state.withLock { $0.lost }
    }

    // MARK: TerminalLink

    public var outputs: Int {
        state.withLock { $0.outputs }
    }

    public func onScreenChange(_ listener: (@Sendable (ContinuousClock.Instant) -> Void)?) {
        self.listener.set(listener)
    }

    public func send(_ key: KeyInput) {
        guard key.action != .release else { return }
        if state.withLock({ $0.program }) != nil { return leave(on: key) }
        switch key.key {
        case .enter: submit()
        case .backspace: erase()
        case .tab, .escape, .arrowUp, .arrowDown, .arrowLeft, .arrowRight: break
        default:
            if key.modifiers.contains(.control) {
                guard key.text == "c" else { return }
                state.withLock { $0.line = "" }
                feed("^C\r\n" + Self.prompt)
            } else if !key.text.isEmpty, !key.modifiers.contains(.super) {
                type(key.text)
            }
        }
    }

    public func paste(_ text: String, confirmed _: Bool) -> PasteOutcome {
        type(text.replacingOccurrences(of: "\n", with: " "))
        return .send([])
    }

    public func send(_: MouseInput) {}

    public func scroll(lines: Int, x: Double, y: Double) {
        _ = screen.scroll(lines: lines, x: x, y: y)
    }

    public func setFocused(_: Bool) {}

    public func setPalette(_ palette: Palette) throws(ScreenError) {
        _ = try screen.setPalette(palette)
        listener(.now)
    }

    public func resize(_ size: GridSize) throws(ScreenError) {
        _ = try screen.resize(size)
        let redraw = state.withLock { state in
            state.size = size
            return state.program
        }
        if redraw != nil { run(.top) }
        listener(.now)
    }

    public func setCellPixels(width: Int, height: Int) throws(ScreenError) {
        _ = try screen.setCellPixels(width: width, height: height)
    }

    // MARK: The shell

    private func type(_ text: String) {
        state.withLock { $0.line += text }
        feed(text)
    }

    private func erase() {
        guard state.withLock({ state in state.line.popLast() }) != nil else { return }
        feed("\u{8} \u{8}")
    }

    private func submit() {
        let command = state.withLock { state in
            defer { state.line = "" }
            return state.line.trimmingCharacters(in: .whitespaces)
        }
        switch command {
        case "": feed("\r\n" + Self.prompt)
        case "ls": feed("\r\n" + Self.listing + Self.prompt)
        case "git status", "git status -sb": feed("\r\n" + Self.status + Self.prompt)
        case "top", "htop": run(.top)
        case "clear": feed("\u{1b}[2J\u{1b}[H" + Self.prompt)
        default: feed("\r\nsh: \(command.split(separator: " ").first ?? ""): command not found\r\n" + Self.prompt)
        }
    }

    private func leave(on key: KeyInput) {
        guard key.text == "q" || key.modifiers.contains(.control) else { return }
        state.withLock { $0.program = nil }
        feed("\u{1b}[?1049l")
    }

    private func run(_ program: Program) {
        let size = state.withLock { state in
            state.program = program
            return state.size
        }
        feed("\u{1b}[?1049h\u{1b}[?25l\u{1b}[2J\u{1b}[H" + Self.top(columns: size.columns, rows: size.rows))
    }

    private func feed(_ text: String) {
        screen.feed(Array(text.utf8)).events.forEach { sink.yield(.screen($0)) }
        state.withLock { $0.outputs += 1 }
        listener(.now)
    }

    // MARK: What the shell wrote

    private static let esc = "\u{1b}["
    static let prompt = "\(esc)1;32muday@harbor\(esc)0m:\(esc)1;34m~/sail\(esc)0m$ "
    /// The row the listing's names stand on.
    static let listingRow = 6

    private static let morning =
        prompt + "git status -sb\r\n"
        + "\(esc)1;32m## main\(esc)0m...origin/main \(esc)31m[behind 2]\(esc)0m\r\n"
        + "\(esc)31m M\(esc)0m Package.swift\r\n"
        + "\(esc)31m M\(esc)0m Sources/Term/View.swift\r\n"
        + "\(esc)31m??\(esc)0m Tests/KeyRowTests.swift\r\n"
        + prompt + "ls\r\n" + listing
        + "\(esc)32m[12/14]\(esc)0m Compiling SailTouchTerminal\r\n"
        + "\(esc)33mwarning:\(esc)0m unused variable \u{2018}row\u{2019}\r\n"
        + "\(esc)1;32mBuild complete!\(esc)0m \(esc)2m(31.4s)\(esc)0m\r\n"
        + prompt

    private static let listing =
        "\(esc)1;34mSources\(esc)0m  \(esc)1;34mTests\(esc)0m  \(esc)1;34mci\(esc)0m  Package.swift\r\n"
        + "\(esc)1;32mbundle\(esc)0m   README.md  \(esc)31mlogs.tar.gz\(esc)0m\r\n"

    private static let status =
        "\(esc)1;32m## main\(esc)0m...origin/main\r\n\(esc)31m M\(esc)0m Package.swift\r\n"

    /// A full-screen process monitor of `columns` by `rows`: meters, a table with its header turned over, and a foot of keys.
    static func top(columns: Int, rows: Int) -> String {
        func bar(_ name: String, _ share: Double, _ colour: Int) -> String {
            let width = max(4, columns - 14), filled = Int(Double(width) * share)
            let percent = "\(Int(share * 100))%"
            return "\(esc)1;36m\(name)\(esc)0m[\(esc)\(colour)m" + String(repeating: "|", count: max(0, filled))
                + "\(esc)0m" + String(repeating: " ", count: max(0, width - filled - percent.count)) + percent + "]"
        }
        func fit(_ text: String) -> String { String(text.prefix(columns)) + String(repeating: " ", count: max(0, columns - text.count)) }
        let processes = [
            ("4127", "swift-build", "98.2", "4.1"), ("2210", "sail", "21.7", "2.3"), ("886", "node", "11.0", "5.8"),
            ("5301", "claude", "6.4", "1.9"), ("120", "sshd", "0.3", "0.1"), ("1", "systemd", "0.0", "0.1"),
        ]
        var lines = [
            bar("1", 0.82, 32), bar("2", 0.41, 32), bar("3", 0.17, 32), bar("Mem", 0.58, 34),
            "\(esc)1mTasks:\(esc)0m 94, \(esc)1;32m3 running\(esc)0m  \(esc)1mLoad:\(esc)0m 2.41 1.88 1.52",
            "",
            "\(esc)7;36m" + fit("  PID COMMAND            CPU%  MEM%") + "\(esc)0m",
        ]
        for (index, process) in processes.enumerated() {
            let name = process.1.padding(toLength: 16, withPad: " ", startingAt: 0)
            let row = String(repeating: " ", count: max(0, 5 - process.0.count)) + process.0 + " " + name + String(repeating: " ", count: max(0, 7 - process.2.count)) + process.2
                + String(repeating: " ", count: max(0, 6 - process.3.count)) + process.3
            lines.append(index == 0 ? "\(esc)7;32m" + fit(row) + "\(esc)0m" : row)
        }
        let foot = "\(esc)7;36m" + fit(" q Quit  k Kill  / Search  F6 Sort") + "\(esc)0m"
        var out = ""
        for (index, line) in lines.prefix(max(0, rows - 1)).enumerated() {
            out += "\(esc)\(index + 1);1H" + line
        }
        return out + "\(esc)\(rows);1H" + foot
    }
}
