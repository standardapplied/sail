import GhosttyVt

/// What feeding a screen produced besides the screen itself.
public struct Effects: Equatable, Sendable {
    /// Bytes the terminal owes the program, a device status or size report say: the session sends
    /// them to the host as input.
    public var reply: [UInt8]
    public var events: [ScreenEvent]

    public init(reply: [UInt8] = [], events: [ScreenEvent] = []) {
        self.reply = reply
        self.events = events
    }

    public var isEmpty: Bool {
        reply.isEmpty && events.isEmpty
    }
}

/// Something the program asked of the terminal that the app may show.
public enum ScreenEvent: Equatable, Sendable {
    case bell
    case title(String)
    case workingDirectory(String)
    /// The program wrote the clipboard (OSC 52 and its kin) and the policy let it: the text it wrote.
    case clipboardWrite(String)
    case notification(title: String, body: String)
    /// The name the program running gives itself (OSC 7501's `app` on its own record, "claude-code"), nil once it is done with
    /// it: a report without one, its record cleared, a new prompt (OSC 133 A, only once a name was given) or a full reset. Said at
    /// each report, the same name again included: what shows it may have let it go meanwhile (the shell read back in front).
    case program(String?)
    /// What the program running says of its own work (OSC 7501's `state` on its own record) and its one line for people (`msg`, as
    /// sent, "" for none): said at each report, never for history; and its record cleared where a new prompt (OSC 133 A) finds it
    /// still blocked, which the program can be no longer.
    case status(ProgramState, message: String)
    /// The shell marked a prompt, a command's start or its end (OSC 133 A, C, D): what runs in front may have changed.
    case shellMarked

    /// A program's clipboard write: the app takes it only from a session it writes to.
    public var writesTheClipboard: Bool {
        if case .clipboardWrite = self { true } else { false }
    }
}

/// What a program says it is doing (OSC 7501's `state`): at rest at its own prompt, working, done with a piece of work the person may
/// look at, blocked until the person does something (and what it needs of them, where it says), failed and stopped, or its record
/// cleared.
public enum ProgramState: Equatable, Sendable {
    /// What a blocked program needs of the person (OSC 7501's `kind`): leave to do something, an answer typed, or a sign-in.
    public enum Need: Equatable, Sendable {
        case permission, question, auth
    }

    case idle, working, done, error, clear
    case blocked(Need?)
}

/// What a program may write to the person's clipboard: text, at most ``largestText`` bytes of valid
/// UTF-8 at once, so a runaway program cannot fill it with megabytes, nor with bytes that are not
/// text. Whether the write reaches the clipboard at all is the session's (its write token).
public enum ClipboardWrite {
    public static let largestText = 1 << 20
}

/// What the terminal's callbacks collect during one call into it. It lives inside the screen's lock
/// and the callbacks run within the call that holds it, so it is never shared.
final class EffectSink {
    var reply: [UInt8] = []
    var events: [ScreenEvent] = []
    var titleChanged = false
    var workingDirectoryChanged = false
    /// The shell has marked a command's start (OSC 133 C) since the last full reset.
    var commandsMarked = false
    /// A command's start was marked and its end (D) has not come.
    var commandRunning = false
    /// Whether a program gave itself a name since the last prompt: a new prompt then says it is done with it.
    var named = false
    /// Whether the program last said it is blocked: a new prompt then says its record cleared.
    var blocked = false
    /// Between a replay's begin and end the stream is history: a replayed query is not answered
    /// again, nor a bell rung or a clipboard written for it.
    var replaying = false
    var size = GhosttySizeReportSize()
    var isDark: Bool
    /// The render state a hold's start is captured into, set once the screen has one.
    var renderState: GhosttyRenderState?
    /// When the program's current render hold (synchronized output, mode 2026) began, nil with none.
    var heldSince: ContinuousClock.Instant?
    let now: @Sendable () -> ContinuousClock.Instant

    init(isDark: Bool, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.isDark = isDark
        self.now = now
    }

    func take() -> (reply: [UInt8], events: [ScreenEvent], title: Bool, workingDirectory: Bool) {
        defer {
            reply = []
            events = []
            titleChanged = false
            workingDirectoryChanged = false
        }
        return (reply, events, titleChanged, workingDirectoryChanged)
    }

    /// Installs every callback on `terminal`, each reaching this sink through the userdata.
    func install(on terminal: GhosttyTerminal) throws(ScreenError) {
        let me = Unmanaged.passUnretained(self).toOpaque()
        try set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, me)
        let writePty: GhosttyTerminalWritePtyFn = { _, userdata, data, length in
            guard let sink = EffectSink.from(userdata), let data, !sink.replaying else { return }
            sink.reply.append(contentsOf: UnsafeBufferPointer(start: data, count: length))
        }
        let bell: GhosttyTerminalBellFn = { _, userdata in
            guard let sink = EffectSink.from(userdata), !sink.replaying else { return }
            sink.events.append(.bell)
        }
        let title: GhosttyTerminalTitleChangedFn = { _, userdata in
            EffectSink.from(userdata)?.titleChanged = true
        }
        let workingDirectory: GhosttyTerminalPwdChangedFn = { _, userdata in
            EffectSink.from(userdata)?.workingDirectoryChanged = true
        }
        let size: GhosttyTerminalSizeFn = { _, userdata, out in
            guard let sink = EffectSink.from(userdata), let out else { return false }
            out.pointee = sink.size
            return true
        }
        let scheme: GhosttyTerminalColorSchemeFn = { _, userdata, out in
            guard let sink = EffectSink.from(userdata), let out else { return false }
            out.pointee = sink.isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
            return true
        }
        let clipboardWrite: GhosttyTerminalClipboardWriteFn = { _, userdata, write in
            guard let write else { return }
            let sink = EffectSink.from(userdata)
            let text = EffectSink.text(of: write.pointee)
            let allowed = sink.map { !$0.replaying } ?? false && text != nil
            var reply = GhosttyClipboardWriteReply()
            reply.size = MemoryLayout<GhosttyClipboardWriteReply>.size
            reply.result = allowed ? GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS : GHOSTTY_CLIPBOARD_WRITE_RESULT_DENIED
            if allowed, let text {
                sink?.events.append(.clipboardWrite(text))
            }
            write.pointee.reply?(write, &reply)
        }
        let clipboardRead: GhosttyTerminalClipboardReadFn = { _, _, read in
            guard let read else { return }
            var reply = GhosttyClipboardReadReply()
            reply.size = MemoryLayout<GhosttyClipboardReadReply>.size
            reply.result = GHOSTTY_CLIPBOARD_READ_RESULT_DENIED
            read.pointee.reply?(read, &reply)
        }
        let hold: GhosttyTerminalRenderHoldFn = { terminal, userdata, held in
            guard let sink = EffectSink.from(userdata) else { return }
            if held, let terminal, let state = sink.renderState {
                _ = ghostty_render_state_update(state, terminal)
                sink.heldSince = sink.now()
            } else if !held {
                sink.heldSince = nil
            }
        }
        let notification: GhosttyTerminalDesktopNotificationFn = { _, userdata, note in
            guard let sink = EffectSink.from(userdata), let note, !sink.replaying else { return }
            sink.events.append(.notification(title: string(note.pointee.title), body: string(note.pointee.body)))
        }
        try set(terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(writePty, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_BELL, unsafeBitCast(bell, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, unsafeBitCast(title, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_PWD_CHANGED, unsafeBitCast(workingDirectory, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_SIZE, unsafeBitCast(size, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, unsafeBitCast(scheme, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE, unsafeBitCast(clipboardWrite, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ, unsafeBitCast(clipboardRead, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_DESKTOP_NOTIFICATION, unsafeBitCast(notification, to: UnsafeRawPointer.self))
        let prompt: GhosttyTerminalSemanticPromptFn = { _, userdata, event in
            guard let event, let sink = EffectSink.from(userdata) else { return }
            switch event.pointee.kind {
            case GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START:
                sink.commandsMarked = true
                sink.commandRunning = true
                sink.marked()
            case GHOSTTY_SEMANTIC_PROMPT_COMMAND_END:
                sink.commandRunning = false
                sink.marked()
            case GHOSTTY_SEMANTIC_PROMPT_PROMPT_START:
                sink.name(nil, prompt: true)
                if sink.blocked { sink.says(.clear, "") }
                sink.marked()
            default:
                break
            }
        }
        let reset: GhosttyTerminalResetFn = { _, userdata in
            guard let sink = EffectSink.from(userdata) else { return }
            sink.commandsMarked = false
            sink.commandRunning = false
        }
        let status: GhosttyTerminalProgramStatusFn = { _, userdata, report in
            guard let report, let sink = EffectSink.from(userdata), string(report.pointee.id).isEmpty else { return }
            sink.name(report.pointee.state == GHOSTTY_PROGRAM_STATUS_STATE_CLEAR ? nil : ProgramStatus.app(string(report.pointee.app)))
            if let state = ProgramStatus.state(report.pointee.state, report.pointee.kind) { sink.says(state, string(report.pointee.message)) }
        }
        try set(terminal, GHOSTTY_TERMINAL_OPT_RENDER_HOLD, unsafeBitCast(hold, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, unsafeBitCast(prompt, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_RESET, unsafeBitCast(reset, to: UnsafeRawPointer.self))
        try set(terminal, GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS, unsafeBitCast(status, to: UnsafeRawPointer.self))
        let version: GhosttyTerminalXtversionFn = { _, _ in
            GhosttyString(ptr: EffectSink.terminalName.utf8Start, len: EffectSink.terminalName.utf8CodeUnitCount)
        }
        try set(terminal, GHOSTTY_TERMINAL_OPT_XTVERSION, unsafeBitCast(version, to: UnsafeRawPointer.self))
    }

    /// The shell marked a prompt or a command, told as it happens, never for history.
    func marked() {
        guard !replaying else { return }
        events.append(.shellMarked)
    }

    /// The program running named itself `app`, or is done with its name (nil): told, never for history; a prompt's end of a name
    /// only where one was given.
    func name(_ app: String?, prompt: Bool = false) {
        guard !replaying, !prompt || named else { return }
        named = app != nil
        events.append(.program(app))
    }

    /// The program running says it is in `state`, with its line `message`: told, never for history.
    func says(_ state: ProgramState, _ message: String) {
        if case .blocked = state { blocked = true } else { blocked = false }
        guard !replaying else { return }
        events.append(.status(state, message: message))
    }

    /// What XTVERSION (`CSI > q`) answers: this terminal's own name. libghostty-vt's default,
    /// "libghostty", made programs that match on "ghostty" (yazi's `Brand::Ghostty`) send Kitty
    /// graphics without asking, which this app does not draw.
    static let terminalName: StaticString = "Sail"

    private static func from(_ userdata: UnsafeMutableRawPointer?) -> EffectSink? {
        userdata.map { Unmanaged<EffectSink>.fromOpaque($0).takeUnretainedValue() }
    }

    /// The text a clipboard write carries: its first `text/…` representation, nil when it is over
    /// ``ClipboardWrite/largestText`` bytes (measured before any text is made) or not valid UTF-8.
    private static func text(of write: GhosttyClipboardWrite) -> String? {
        guard let contents = write.contents,
              let part = UnsafeBufferPointer(start: contents, count: write.contents_len).first(where: { string($0.mime).hasPrefix("text/") }),
              part.data.len <= ClipboardWrite.largestText
        else { return nil }
        guard let bytes = part.data.ptr else { return "" }
        return String(validating: UnsafeBufferPointer(start: bytes, count: part.data.len), as: UTF8.self)
    }
}

/// The program status protocol's (OSC 7501) record of the program itself (the report with no `id`; a record of a part of its work
/// is not read): its `app`, the name a machine matches on, taken only as a name (lower case letters, digits, `.`, `_` and `-`, at
/// most 64), since the program writes it; its state, with what it needs where it is blocked; and its message, as sent. Its title
/// and its progress are not read.
enum ProgramStatus {
    /// The state a report names, with what a blocked one needs; nil for a state this app does not know.
    static func state(_ state: GhosttyProgramStatusState, _ kind: GhosttyProgramStatusKind) -> ProgramState? {
        switch state {
        case GHOSTTY_PROGRAM_STATUS_STATE_IDLE: .idle
        case GHOSTTY_PROGRAM_STATUS_STATE_WORKING: .working
        case GHOSTTY_PROGRAM_STATUS_STATE_DONE: .done
        case GHOSTTY_PROGRAM_STATUS_STATE_ERROR: .error
        case GHOSTTY_PROGRAM_STATUS_STATE_CLEAR: .clear
        case GHOSTTY_PROGRAM_STATUS_STATE_BLOCKED:
            switch kind {
            case GHOSTTY_PROGRAM_STATUS_KIND_PERMISSION: .blocked(.permission)
            case GHOSTTY_PROGRAM_STATUS_KIND_QUESTION: .blocked(.question)
            case GHOSTTY_PROGRAM_STATUS_KIND_AUTH: .blocked(.auth)
            default: .blocked(nil)
            }
        default: nil
        }
    }

    static func app(_ app: String) -> String? {
        let name = app.lowercased()
        guard !name.isEmpty, name.count <= 64, name.unicodeScalars.allSatisfy({ ("a" ... "z").contains($0) || ("0" ... "9").contains($0) || "._-".unicodeScalars.contains($0) }) else { return nil }
        return name
    }
}

/// The text a borrowed libghostty-vt string holds, invalid UTF-8 repaired.
func string(_ value: GhosttyString) -> String {
    guard let pointer = value.ptr else { return "" }
    return String(decoding: UnsafeBufferPointer(start: pointer, count: value.len), as: UTF8.self)
}

func set(_ terminal: GhosttyTerminal, _ option: GhosttyTerminalOption, _ value: UnsafeRawPointer?) throws(ScreenError) {
    let result = ghostty_terminal_set(terminal, option, value)
    guard result == GHOSTTY_SUCCESS else { throw .refused(call: "ghostty_terminal_set(\(option.rawValue))", result: Int32(result.rawValue)) }
}
