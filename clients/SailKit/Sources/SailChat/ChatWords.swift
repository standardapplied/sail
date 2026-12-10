import Foundation
import SailAPI
import SailFiles

/// What a chat says in its own words: its rows, its working line, its header and the line above
/// its composer. Kept here, away from the views, so the words are tested where the model is.
public enum ChatWords {
    /// The ink a line is said in. `needsYou` is the words that call the person to act: ink by the
    /// contract (clients/DESIGN.md), where the accent is the mark's beside them.
    public enum Tone: Equatable, Sendable {
        case error, secondary, tertiary, needsYou
    }

    public static let clipped = "Cut for length"
    public static let ended = "Chat ended"
    public static let working = "Working"
    public static let needsYou = "Needs you"
    /// A request held that this app cannot read, which only Stop answers.
    public static let unreadable = "A request this app cannot read"
    /// Why a message the sign-in ended was not sent, still true once signed in again.
    public static let signInEnded = "Your sign-in ended before it was sent."

    /// The line a turn that found the harness's own sign-in missing says, in place of the
    /// harness's words, which name a command a chat cannot run.
    public static func signedOut(_ display: String) -> String {
        "Not signed in to \(display)"
    }

    /// The sign-in sheet's title.
    public static func signInTitle(_ display: String) -> String {
        "Sign in to \(display)"
    }

    public static let signIn = "Sign In"
    public static let openSignInPage = "Open Sign-In Page"
    public static let tryAgain = "Try Again"
    /// The composer's model control while no model its harness listed is known to be in force.
    public static let model = "Model"
    /// The composer's mode control where the chat's modes could not be read.
    public static let modesUnread = "Couldn’t read the modes"
    public static let cancel = "Cancel"
    public static let copy = "Copy"
    public static let jump = "Jump to Latest"
    /// A card's buttons, and a question's own-words row.
    public static let allow = "Allow", alwaysAllow = "Always Allow", dontAllow = "Don’t Allow"
    public static let answer = "Answer", approve = "Approve", keepPlanning = "Keep Planning"
    public static let other = "Other", ownAnswer = "Type your own answer"
    public static let newChat = "New Chat"
    /// The modes' sheet's title.
    public static let mode = "Mode"
    /// Beside a message waiting for the open turn to end.
    public static let queued = "Queued"

    /// A queued message's words on one line, as said.
    public static func queued(_ said: String) -> String {
        "“\(said.split(whereSeparator: \.isNewline).joined(separator: " "))”"
    }

    /// Under the signed-out line where this device runs no sign-in: the harness's own sign-in
    /// needs a terminal, which only the Mac app has for now.
    public static func signInOnTheMac(_ display: String) -> String {
        "Sign in to \(display) from the Mac for now."
    }

    /// Why New Chat opened nothing in a workspace whose agents chat with none.
    public static let nothingChats = "No agent here chats yet."

    /// A note row's one line.
    public static func note(_ note: ChatModel.Note) -> String {
        switch note {
        case let .told(words): words
        case let .retrying(retrying): "Busy, retrying in \(max(1, (retrying.delayMs + 999) / 1000)) s (attempt \(retrying.attempt) of \(retrying.attempts))"
        case .compacted: "Earlier messages summarised to make room"
        case .stopped: "Stopped"
        case let .refused(refused): refused.words ?? ""
        case let .unreadable(unreadable): unreadable.tooLarge ? "Too large to show" : "This item could not be read"
        case .undecodable: "This item could not be read"
        }
    }

    /// What a call acted on, as its detail names it: the command, the file, the search, the address.
    public static func target(_ detail: ChatDetail) -> String {
        switch detail {
        case let .command(command): command.line ?? ""
        case let .edit(changes): changes.first?.path.map { changes.count > 1 ? "\($0) and \(changes.count - 1) more" : $0 } ?? ""
        case let .read(read): read.path ?? ""
        case let .search(search): [search.what.map { "“\($0)”" }, search.where.map { "in \($0)" }].compactMap(\.self).joined(separator: " ")
        case let .fetch(fetch): fetch.address ?? ""
        case let .other(other): other.name ?? ""
        case .unknown: ""
        }
    }

    /// What `call`'s row says it acted on, after its words: its target, or nothing where that says
    /// only the words again, read without their quotes and escapes: the same words, or for a
    /// command the same command run by a shell (Codex's `/bin/bash -lc "…"`). Words cut for length
    /// (`clipped`, the server's first 120 characters) say it again where the command starts with
    /// them.
    public static func target(of call: ChatItem.Tool) -> String {
        let whole = target(call.detail)
        var run = whole[...]
        if case .command = call.detail { run = launched(run) }
        let (ran, words) = (bare(run), bare((call.words ?? "")[...]))
        return ran == words || call.clipped && !words.isEmpty && ran.hasPrefix(words) ? "" : whole
    }

    /// What a row opens to show of `call`: the target it says; where it says none, the whole
    /// target where the words were cut for length, else the words.
    public static func whole(of call: ChatItem.Tool) -> String {
        let said = target(of: call), all = target(call.detail)
        return !said.isEmpty ? said : call.clipped && !all.isEmpty ? all : call.words ?? ""
    }

    private static let shells: Set<Substring> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]

    /// `line` less the shell and its options that start it, where a shell does.
    private static func launched(_ line: Substring) -> Substring {
        guard let program = line.split(whereSeparator: \.isWhitespace).first, shells.contains(program.split(separator: "/").last ?? "") else { return line }
        var rest = line.drop(while: \.isWhitespace).dropFirst(program.count).drop(while: \.isWhitespace)
        while rest.hasPrefix("-") {
            rest = rest.drop(while: { !$0.isWhitespace }).drop(while: \.isWhitespace)
        }
        return rest
    }

    private static func bare(_ text: Substring) -> String {
        text.filter { !"\"'\\".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `text` for a row one line tall, as a call's words or target can span many (a heredoc): its
    /// first line that is not blank, then "…" when another follows.
    public static func oneLine(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        guard let first = lines.first else { return "" }
        return lines.count == 1 ? String(first) : first.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// After a call's target when it failed.
    public static let failed = "failed"

    /// How a call went, after its target: failed, or the steps a sub-agent it started took.
    public static func outcome(_ tool: ChatModel.Tool) -> String {
        guard tool.state != .failed else { return failed }
        let steps = tool.rows.count
        return steps == 0 ? "" : "\(steps) \(steps == 1 ? "step" : "steps")"
    }

    /// The SF Symbol a call's kind draws.
    public static func symbol(_ kind: Open<ChatToolKind>) -> String {
        switch kind {
        case .known(.command): "terminal"
        case .known(.edit): "pencil"
        case .known(.read): "doc.text"
        case .known(.search): "magnifyingglass"
        case .known(.web): "globe"
        case .known(.agent): "person.2"
        case .known(.mcp): "puzzlepiece"
        default: "wrench.adjustable"
        }
    }

    /// How long a step has run: minutes and seconds, hours past the first.
    public static func elapsed(since: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// A message's first line, cut past 40 characters.
    public static func short(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return first.count > 40 ? first.prefix(39).trimmingCharacters(in: .whitespaces) + "…" : first
    }

    /// The bar's line over a chat, new or open: with what, where, and since when when known.
    public static func place(harness: String, workspace: String, project: String, started: Date?) -> String {
        let since = started.map { " · started " + $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened)) } ?? ""
        return "\(harness) · \(workspace) · \(project)\(since)"
    }
}

extension ChatWords {
    /// What a chat says of words its draft was given back while it was away, and why where known.
    public static func notSent(_ reason: String?) -> String {
        reason.map { "Not sent. \($0)" } ?? "Not sent."
    }

    /// What a chat says of "/" and `command`, one its harness runs itself, which it does not send.
    public static func notInAChat(_ command: String) -> String {
        "/\(command) is not available in a chat."
    }
}

extension ChatWords {
    public static let attachEnded = "This chat has ended, so nothing can be attached."
    public static let waitingForUploads = "Waiting for uploads"
    public static let nothingUploaded = "Nothing was uploaded."
    public static let tooManyFiles = "A message takes up to \(ChatAttachments.most) files."
    public static let tooMuch = "A message takes up to \(OpenFile.amount(ChatAttachments.mostBytes))."

    /// What a drop is refused with when `name`, `bytes` large, is alone more than a message takes.
    public static func tooLarge(_ name: String, _ bytes: Int64) -> String {
        "\(name) is \(OpenFile.amount(bytes)). \(tooMuch) Drop it on Files."
    }

    /// The name a message's attachment stored at `path` is shown by: its stored name, the number
    /// it was uploaded under cut. The log holds only the path, so the person's own name is not known.
    public static func attached(_ path: String) -> String {
        let stored = path.split(separator: "/").last.map(String.init) ?? path
        guard number(stored) != nil, let dash = stored.firstIndex(of: "-") else { return stored }
        return String(stored[stored.index(after: dash)...])
    }

    /// The number the attachment stored at `path`, or named `path`, was uploaded under.
    static func number(_ path: String) -> Int? {
        path.split(separator: "/").last?.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first.flatMap { Int($0) }
    }

    /// What stands for a message where only its words are drawn: its words, or for a message of
    /// attachments alone their names.
    public static func said(_ text: String, attachments: [String]) -> String {
        ComposerBox.hasWords(text) ? text : attachments.map(attached).joined(separator: ", ")
    }
}

extension ChatConversation.Notice {
    /// Its one quiet line.
    public var words: String {
        switch self {
        case let .refused(words): words
        case let .notSent(text, reason): "Not sent: “\(ChatWords.short(text))”. \(reason)"
        case let .maybeSent(reason): "May have been sent: \(reason)"
        case .reconnecting: "Reconnecting"
        }
    }

    /// What its tooltip says more: an unsent message's whole words, why a read failed.
    public var tip: String? {
        switch self {
        case .refused, .maybeSent: nil
        case let .notSent(text, _): text
        case let .reconnecting(why): why
        }
    }

    public var tone: ChatWords.Tone {
        switch self {
        case .refused, .notSent: .error
        case .maybeSent: .secondary
        case .reconnecting: .tertiary
        }
    }
}
