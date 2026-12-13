import Foundation
import SailAPI
import SailTerminalWire

/// A pane's identity in its workbench, made once and never given to another pane.
public struct PaneID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let value: Int

    public init(_ value: Int) {
        self.value = value
    }

    public static func < (one: PaneID, other: PaneID) -> Bool {
        one.value < other.value
    }

    public var description: String {
        "pane \(value)"
    }
}

/// A tab's identity in its workbench, made once and never given to another tab.
public struct TabID: Hashable, Sendable {
    public let value: Int

    public init(_ value: Int) {
        self.value = value
    }
}

/// Where a pane's session lives: this Mac's own host, opened in `folder`, or workspace `name` of
/// `project` on the runner the app is signed in to.
public enum Place: Hashable, Codable, Sendable {
    case thisMac(folder: String)
    case workspace(project: String, name: String)

    /// What a session this Mac's host holds for the app is named after: a live one no pane holds is
    /// the app's still, and comes back as a tab.
    public static let thisMacSessions = "mac-"
    /// What a session the app opens on a runner is named after, never taken for one of this Mac's.
    public static let runnerSessions = "app-"

    /// The folder a session here opens in: none in a workspace, whose shell starts where it starts.
    public var folder: String {
        switch self {
        case let .thisMac(folder): folder
        case .workspace: ""
        }
    }

    /// The project and workspace a session here is in; empty on this Mac.
    public var names: (project: String, name: String) {
        guard case let .workspace(project, name) = self else { return ("", "") }
        return (project, name)
    }

    /// Whether a session here is on a runner, which every runner-or-local decision asks.
    public var onRunner: Bool {
        if case .workspace = self { true } else { false }
    }

    public var newSessionName: String {
        let prefix = onRunner ? Self.runnerSessions : Self.thisMacSessions
        return prefix + UUID().uuidString.prefix(8).lowercased()
    }

    /// What a new tab here asks its host to make, the one place the app builds it: a login shell
    /// named `session` at `size`, in this Mac's folder; in a workspace, where the runner starts it in
    /// the instance's own directory, so it names no folder, the shell or `agent`, whose command the
    /// host composes. An agent starts only in a workspace.
    public func sessionCreate(session: String, size: TerminalSize, agent: AgentStart? = nil) -> SessionCreate {
        switch self {
        case let .thisMac(folder):
            precondition(agent == nil, "an agent starts in a workspace on the runner, never on this Mac")
            return SessionCreate(session: session, command: [], workingDirectory: folder, project: "", room: "", size: size)
        case let .workspace(project, name):
            return SessionCreate(
                session: session, command: [], workingDirectory: "", project: project, room: "", size: size, workspace: name,
                agent: agent?.wire ?? .none
            )
        }
    }

    /// What a tab here is called until the person names it, words only: nil on this Mac, where its
    /// program's title names it; in a workspace, where it is ("acme · try"), a thread's computer by
    /// its thread's `title` ("acme · Build check").
    public func label(titled title: String?) -> String? {
        switch self {
        case .thisMac: nil
        case let .workspace(project, name): "\(project) · \(title ?? name)"
        }
    }
}

/// One pane: a terminal, with the harness it runs when it is an agent and what its program last
/// said; a chat, by its id, with its harness, where it stands and its title; or a new chat, which
/// holds no chat yet, only its own name (`new-…`), a place and a harness it may still change, until
/// its first message opens the chat it is bound to. A chat's and a new chat's unsent text is its
/// draft.
public struct Pane: Hashable, Sendable {
    public enum Form: String, Hashable, Codable, Sendable {
        case terminal, chat, newChat

        /// The form of session it holds: a new chat's is the chat it will open.
        public var session: SessionForm {
            self == .terminal ? .terminal : .chat
        }
    }

    /// What a new chat is named after until it is bound.
    static let newChats = "new-"

    public let id: PaneID
    public internal(set) var session: String
    public internal(set) var place: Place
    public internal(set) var agent: AgentStart?
    public internal(set) var form = Form.terminal
    /// The program's title (OSC 0 or 2), empty for none.
    public internal(set) var programTitle = ""
    /// The folder the shell last reported (OSC 7), as it was sent, empty for none.
    public internal(set) var reportedFolder = ""
    public internal(set) var draft = ""
    public internal(set) var chatState: Open<ChatState>?
    /// The chat's title as listed, nil before its first message.
    public internal(set) var chatTitle: String?
    /// Its turn ended while its tab was not in front, and it has not been shown since.
    public internal(set) var unseen = false
    /// When it last came to front, in its workbench's count of panes brought to front; 0 for never.
    public internal(set) var lastFocused = 0

    /// Whether a pane of `form` can be in `place` running `agent`: an agent runs in a workspace on
    /// the runner and opens in the pane's own form, and a chat, new or not, is an agent's.
    static func whole(_ form: Form, place: Place, agent: AgentStart?) -> Bool {
        guard let agent else { return form == .terminal }
        return place.onRunner && agent.form == form.session
    }

    /// A pane in no tab, its session new, running `start`, a harness's own sign-in, in workspace
    /// `place`: a chat's sign-in sheet's. Its id is none a workbench mints.
    public static func signIn(_ start: AgentStart, in place: Place) -> Pane {
        precondition(start.signIn && place.onRunner, "a pane outside the tabs runs a harness's sign-in in a workspace")
        return Pane(id: PaneID(0), session: place.newSessionName, place: place, agent: start)
    }

    /// A terminal in no tab, of session `session` running `agent` (nil for a shell) in workspace `place`: a thread's one
    /// terminal. Its id is none a workbench mints.
    public static func alone(session: String, in place: Place, agent: AgentStart? = nil) -> Pane {
        precondition(place.onRunner, "a pane outside the tabs is in a workspace")
        return Pane(id: PaneID(0), session: session, place: place, agent: agent)
    }

    /// Whether it is a chat or a new chat, the panes with a draft.
    public var converses: Bool {
        form != .terminal
    }

    /// What its tab is called until the person names it: a chat by its title, else "New chat"; an
    /// agent by its harness and workspace ("Claude Code · dock"), a thread's computer by its thread's
    /// `title`; else its place's label.
    public func label(titled title: String?) -> String? {
        if converses { return chatTitle ?? Workbench.newChat }
        guard let agent, case let .workspace(_, name) = place else { return place.label(titled: title) }
        return "\(agent.display) · \(title ?? name)"
    }

    /// The host the shell's first report named ("" for none), nil before its first report.
    public internal(set) var firstHost: String?

    /// Whether the shell reports a folder on another host than its first report named: the person
    /// went to another machine from it, and its output is that machine's. A first report naming no
    /// host compares nothing.
    public var elsewhere: Bool {
        guard let firstHost, !firstHost.isEmpty else { return false }
        return ReportedFolder.host(reportedFolder) != firstHost
    }
}

/// How a split lays its sides out: side by side (split right) or stacked (split down).
public enum Axis: String, Codable, Sendable {
    case sideBySide, stacked
}

public enum Side: Hashable, Sendable {
    case first, second
}

/// A tab's panes: one pane, or a split of two layouts along an axis, the first side taking
/// `ratio` of the room the divider leaves.
public indirect enum Layout: Hashable, Sendable {
    case pane(PaneID)
    case split(Axis, ratio: Double, Layout, Layout)

    /// The panes in reading order: first side before second, depth first.
    public var leaves: [PaneID] {
        switch self {
        case let .pane(id): [id]
        case let .split(_, _, first, second): first.leaves + second.leaves
        }
    }

    func contains(_ pane: PaneID) -> Bool {
        path(to: pane) != nil
    }

    func path(to pane: PaneID) -> [Side]? {
        switch self {
        case let .pane(id): id == pane ? [] : nil
        case let .split(_, _, first, second):
            first.path(to: pane).map { [.first] + $0 } ?? second.path(to: pane).map { [.second] + $0 }
        }
    }

    func node(at path: [Side]) -> Layout? {
        guard let side = path.first else { return self }
        guard case let .split(_, _, first, second) = self else { return nil }
        return (side == .first ? first : second).node(at: Array(path.dropFirst()))
    }

    func replacing(_ pane: PaneID, with layout: Layout) -> Layout {
        switch self {
        case let .pane(id): id == pane ? layout : self
        case let .split(axis, ratio, first, second):
            .split(axis, ratio: ratio, first.replacing(pane, with: layout), second.replacing(pane, with: layout))
        }
    }

    /// The layout without `pane`, its split's other side taking the split's place; nil when the
    /// pane was all there was.
    func removing(_ pane: PaneID) -> Layout? {
        switch self {
        case let .pane(id): return id == pane ? nil : self
        case let .split(axis, ratio, first, second):
            let (kept, other) = (first.removing(pane), second.removing(pane))
            guard let kept, let other else { return kept ?? other }
            return .split(axis, ratio: ratio, kept, other)
        }
    }

    func settingRatio(_ ratio: Double, at path: [Side]) -> Layout {
        guard case let .split(axis, own, first, second) = self else { return self }
        guard let side = path.first else { return .split(axis, ratio: ratio, first, second) }
        let rest = Array(path.dropFirst())
        return side == .first
            ? .split(axis, ratio: own, first.settingRatio(ratio, at: rest), second)
            : .split(axis, ratio: own, first, second.settingRatio(ratio, at: rest))
    }

    /// How many panes share the room along `axis`: a pane is one, a split along the same axis its
    /// sides' sum, a split across it its larger side.
    func weight(along axis: Axis) -> Double {
        switch self {
        case .pane: 1
        case let .split(own, _, first, second):
            own == axis
                ? first.weight(along: axis) + second.weight(along: axis)
                : max(first.weight(along: axis), second.weight(along: axis))
        }
    }

    /// Every split's first share its first side's weight over both.
    func equalized() -> Layout {
        guard case let .split(axis, _, first, second) = self else { return self }
        let share = first.weight(along: axis) / (first.weight(along: axis) + second.weight(along: axis))
        return .split(axis, ratio: share, first.equalized(), second.equalized())
    }
}
