import Foundation
import SailTerminalWire

/// Where a terminal's session lives: this Mac's own host, opened in `folder`, or workspace `name` of `project` on the runner the
/// app is signed in to (a thread's computer, a template's build).
public enum Place: Hashable, Codable, Sendable {
    case thisMac(folder: String)
    case workspace(project: String, name: String)

    /// What a session this Mac's host holds for the app is named after: a live one is the app's still, and comes back as a
    /// terminal when the app lists the host.
    public static let thisMacSessions = "mac-"
    /// What a session the app opens on a runner is named after, never taken for one of this Mac's.
    public static let runnerSessions = "app-"

    /// Whether a session here is on a runner, which every runner-or-local decision asks.
    public var onRunner: Bool {
        if case .workspace = self { true } else { false }
    }

    public var newSessionName: String {
        let prefix = onRunner ? Self.runnerSessions : Self.thisMacSessions
        return prefix + UUID().uuidString.prefix(8).lowercased()
    }

    /// What a new terminal here asks its host to make, the one place the app builds it: a login shell named `session` at `size`,
    /// in this Mac's folder; in a workspace, where the runner starts it in the instance's own directory, so it names no folder.
    public func sessionCreate(session: String, size: TerminalSize) -> SessionCreate {
        switch self {
        case let .thisMac(folder):
            SessionCreate(session: session, command: [], workingDirectory: folder, project: "", room: "", size: size)
        case let .workspace(project, name):
            SessionCreate(session: session, command: [], workingDirectory: "", project: project, room: "", size: size, workspace: name)
        }
    }

    /// What a terminal here is called by its place, words only: nil on this Mac, where its program's title names it; in a
    /// workspace, where it is ("acme · try"), a thread's computer by its thread's `title` ("acme · Build check").
    public func label(titled title: String?) -> String? {
        switch self {
        case .thisMac: nil
        case let .workspace(project, name): "\(project) · \(title ?? name)"
        }
    }
}

/// Where a shell says its folder is (OSC 7), as a path on this Mac: a `file://` URI, percent decoded, or a `kitty-shell-cwd://` URI
/// (Ghostty's zsh integration sends it, its path raw), whose host is empty, `localhost` or one of this Mac's names; or an absolute
/// path. Anything else, a relative path, another host or nothing, names no folder here. A shell on another computer (a thread's) is
/// read with no `hostNames`: any host is that computer's own.
public enum ReportedFolder {
    private static let schemes = [("file://", true), ("kitty-shell-cwd://", false)]

    public static func path(_ reported: String, hostNames: Set<String>?) -> String? {
        if reported.hasPrefix("/") { return reported }
        for (scheme, decoded) in schemes where reported.hasPrefix(scheme) {
            let rest = reported.dropFirst(scheme.count)
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            let host = rest[..<slash].lowercased()
            guard host.isEmpty || host == "localhost" || hostNames?.contains(where: { $0.lowercased() == host }) != false else { return nil }
            let path = String(rest[slash...])
            return decoded ? path.removingPercentEncoding : path
        }
        return nil
    }
}

/// When a session that ended closes its terminal, on this Mac and in the Cloud alike: its program ended by itself (`exit` typed, an
/// agent run directly that finished), which the host says as `exited(N)` (any code), or as an exit whose status a host handoff lost;
/// unless with a non-zero code within ``quickFailure`` of the terminal opening, so a shell that cannot start is said rather than
/// gone. Any other end (the runner lost or restarted, the attach refused, the sign-in needed, the host not answering, the app's own
/// close) keeps the terminal and says how it ended, with what can help.
public enum Ending {
    public static let quickFailure = Duration.seconds(2)
    /// How a host says a program exited whose status was lost across a handoff (`PtySession.STATUS_LOST`).
    public static let statusLost = "exited (status lost across a host handoff)"

    public static func closesPane(reason: String, lived: Duration) -> Bool {
        if reason == statusLost { return true }
        guard reason.hasPrefix("exited("), reason.hasSuffix(")"), let code = Int(reason.dropFirst(7).dropLast()) else { return false }
        return code == 0 || lived >= quickFailure
    }

    /// Whether `end`, of a session whose terminal opened `lived` ago, closes the terminal.
    public static func closes(_ end: SessionEnd, lived: Duration) -> Bool {
        guard case let .ended(reason) = end else { return false }
        return closesPane(reason: reason, lived: lived)
    }
}
