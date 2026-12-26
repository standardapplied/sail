import Foundation
import SailAPI
import SailFiles

/// What a thread's conversation says in its own words: an agent's calls, its asks' cards and the refusals of what the person
/// sent. Kept here, away from the views, so the words are tested where the model is.
public enum ChatWords {
    /// The ink a line is said in. `needsYou` is the words that call the person to act: ink by the
    /// contract (clients/DESIGN.md), where the accent is the mark's beside them.
    public enum Tone: Equatable, Sendable {
        case error, secondary, tertiary, needsYou
    }

    public static let copy = "Copy"
    /// A card's buttons, and a question's own-words row.
    public static let allow = "Allow", alwaysAllow = "Always allow", dontAllow = "Don’t allow"
    public static let answer = "Answer", approve = "Approve", keepPlanning = "Keep planning"
    /// A plan's answers while on their way.
    public static let approving = "Approving", sending = "Sending"
    public static let other = "Other", ownAnswer = "Type your own answer"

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
}
