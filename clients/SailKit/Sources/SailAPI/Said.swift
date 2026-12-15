import Foundation

/// What a person reads in the app of a session's end, and of a refusal: the server's sentence, then
/// what they can do. A fix that names a command is said as who acts, never as the command, since a
/// person on the team types none; one the app does not know is left out, the sentence alone.
public enum Said {
    /// What a failure offers where asking again may mend it, and what an ended sign-in offers.
    public static let tryAgain = "Try again", signInAgain = "Sign in again"
    /// What the person can do about a refusal whose remedy is `remedy`: its first command said as
    /// who acts when the app knows it, nothing when it does not; `words` when it names no command.
    /// A missing git token or email of a workspace's owner is set by an admin for now: the server's
    /// sentence says whose and what.
    public static func fix(_ remedy: [RemedyPart], otherwise words: String?) -> String? {
        let commands = remedy.compactMap { part -> (verb: String, args: [String])? in
            if case let .command(_, verb, args) = part { (verb, args) } else { nil }
        }
        guard let command = commands.first else { return words }
        switch command.verb {
        case "project template build": return "An admin builds \(command.args.first ?? "the project")'s template on the runner first."
        case "git login": return "An admin stores it on the runner for now."
        case "fde update": return "An admin sets it on main for now."
        case "project workspace delete" where command.args.contains("--force"): return "Ask an admin to delete it."
        default: return nil
        }
    }

    /// What a person reads of a refusal, a line each: its sentence, then what they can do (``fix(_:otherwise:)``).
    /// The one composition every refusal is said by, the API's and a terminal host's alike.
    public static func lines(_ message: String, remedy: [RemedyPart], otherwise words: String?) -> [String] {
        [message] + (fix(remedy, otherwise: words).map { [$0] } ?? [])
    }

    /// A session's end, a shell's or a chat's: "Ended" and its time as `locale` tells it ("Ended
    /// 12:07 PM"), then `how` where it says more than that it ended ("Ended 12:07 PM · exit 255").
    /// Workspaces stop; sessions end.
    public static func ended(_ date: Date?, how: String? = nil, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let time = date.map { " " + $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone)) } ?? ""
        return "Ended" + time + (how.map { " · " + $0 } ?? "")
    }

    /// `text` as a sentence: its first letter upper case and a full stop at its end.
    public static func sentence(_ text: String) -> String {
        let capital = text.prefix(1).uppercased() + text.dropFirst()
        return capital.hasSuffix(".") ? capital : capital + "."
    }
}

extension Refusal {
    public var lines: [String] {
        Said.lines(message, remedy: remedy, otherwise: action)
    }
}
