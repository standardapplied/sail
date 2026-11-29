import Foundation
import SailAPI

/// What a chat says in its own words: its rows, its working line, its header and the line above
/// its composer. Kept here, away from the views, so the words are tested where the model is.
public enum ChatWords {
    /// The ink a line is said in.
    public enum Tone: Equatable, Sendable {
        case error, secondary, tertiary
    }

    public static let clipped = "Cut for length"
    public static let ended = "Chat ended"
    public static let working = "Working"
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

    /// The sign-in sheet's one line above its terminal.
    public static let signInLine = "Sign in in your browser, then paste the code here."
    public static let signIn = "Sign In"
    public static let openSignInPage = "Open Sign-In Page"
    public static let tryAgain = "Try Again"
    public static let cancel = "Cancel"

    /// A note row's one line.
    public static func note(_ note: ChatModel.Note) -> String {
        switch note {
        case let .told(words): words
        case let .retrying(retrying): "Busy, retrying in \(max(1, (retrying.delayMs + 999) / 1000)) s (attempt \(retrying.attempt) of \(retrying.attempts))"
        case .compacted: "Earlier messages summarised to make room"
        case .stopped: "Stopped"
        case let .refused(refused): refused.words
        case let .unreadable(unreadable): unreadable.tooLarge ? "Too large to show" : "This item could not be read"
        case .undecodable: "This item could not be read"
        }
    }

    /// What a request asks, and how it closed; open while nothing closed it.
    public static func request(_ request: ChatModel.Request) -> (words: String, open: Bool) {
        let asked: String = switch request.asked {
        case let .permission(permission): permission.words
        case let .question(question): question.questions.first?.question ?? question.questions.first?.header ?? "A question"
        case .plan: "A plan to approve"
        case .unreadable: "A request this app cannot read"
        }
        guard let closed = request.closed else { return (asked, true) }
        let how: String = switch closed {
        case let .answered(answered):
            switch answered.decision {
            case .known(.allow): "allowed"
            case .known(.allowAlways): "always allowed"
            case .known(.deny): "denied"
            default: "answered"
            }
        case .withdrawn: "withdrawn"
        case .ended: "not answered"
        case .refused: "answered elsewhere"
        }
        return ("\(asked) · \(how)", false)
    }

    /// What a call acted on, as its detail names it: the command, the file, the search, the address.
    public static func target(_ detail: ChatDetail) -> String {
        switch detail {
        case let .command(command): command.line ?? ""
        case let .edit(changes): changes.first?.path.map { changes.count > 1 ? "\($0) and \(changes.count - 1) more" : $0 } ?? ""
        case let .read(read): read.path ?? ""
        case let .search(search): [search.what.map { "“\($0)”" }, search.where.map { "in \($0)" }].compactMap(\.self).joined(separator: " ")
        case let .fetch(fetch): fetch.address ?? ""
        case let .other(other): other.name
        case .unknown: ""
        }
    }

    /// How a call went, after its target: failed, or the steps a sub-agent it started took.
    public static func outcome(_ tool: ChatModel.Tool) -> String {
        guard tool.state != .failed else { return "failed" }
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

    /// The header's line under a new chat: where it will work, then with what.
    public static func opening(workspace: String, project: String, harness: String) -> String {
        "in \(workspace) · \(project) · \(harness)"
    }

    /// The header's line once the chat is open: with what, where, and since when when known.
    public static func place(harness: String, workspace: String, project: String, started: Date?) -> String {
        let since = started.map { " · started " + $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened)) } ?? ""
        return "\(harness) · \(workspace) · \(project)\(since)"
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
