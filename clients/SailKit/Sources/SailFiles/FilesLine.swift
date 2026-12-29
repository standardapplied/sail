import Foundation
import SailAPI
/// The files panel's one quiet line: said only when the tree is not the workspace's live truth, and
/// gone once that no longer applies; "Reconnecting." only while the connection truly is; of two at once, the more severe (stopped, then can't reach, then
/// not live). A first listing awaited is no line: its panel draws a skeleton tree in the rows' place, by the loading rules every
/// wait follows (``awaitsListing(tree:phase:)``, ``stillListing(_:)``).
/// A reason the workspace gave is said as given (a stop's own record), never one guessed.
public struct FilesLine: Equatable, Sendable {
    /// What the line offers beside its words.
    public enum Action: Equatable, Sendable {
        /// Asks for the connection again.
        case tryAgain
        /// Starts the stopped workspace: the person's own act, since looking never starts one.
        case start
        /// Opens this Mac's privacy settings for files and folders, where Sail may be let in.
        case openSettings
    }

    /// How the line draws besides its words: the words alone say every state.
    public enum Mark: Equatable, Sendable {
        /// The words in `error`.
        case bad
        case none
    }

    public let words: String
    public let mark: Mark
    public let action: Action?
    /// Whether the tree under it is shown dimmed, as no longer the workspace's truth.
    public let dims: Bool

    public init(words: String, mark: Mark, action: Action? = nil, dims: Bool = false) {
        self.words = words
        self.mark = mark
        self.action = action
        self.dims = dims
    }

    /// The next moment after `now` when time alone may change the line or the rows, nil for none:
    /// the tick's silence running out, a cue's 10 s. A panel wakes then and at no beat of its own.
    public static func nextChange(tree: FileTree, phase: FilesSession.Phase, at now: Double) -> Double? {
        var moments: [Double] = []
        if let cue = tree.nextCueEnd(after: now) { moments.append(cue) }
        switch phase {
        case .stopped, .gone, .refused, .unreachable, .limited:
            return moments.min()
        case .connecting, .connected, .reconnecting:
            break
        }
        if tree.rootKnown, tree.isLive(at: now), let heard = tree.heard {
            moments.append(heard + FileTree.silence)
        }
        return moments.min()
    }

    /// Whether `tree`'s first listing is awaited with its connection at `phase`: its root not yet listed nor refused, while the
    /// connection is being made, is up, or is tried again. What a panel shows its skeleton tree for.
    public static func awaitsListing(tree: FileTree, phase: FilesSession.Phase) -> Bool {
        switch phase {
        case .stopped, .gone, .refused, .unreachable, .limited: false
        case .connecting, .connected, .reconnecting: !tree.rootKnown && tree.refusals[tree.root] == nil
        }
    }

    /// What a first listing awaited is, as VoiceOver hears its skeleton.
    public static func listing(_ tree: FileTree) -> String {
        "Listing \(tree.rootName)"
    }

    /// The one line a slow first listing adds under its skeleton.
    public static func stillListing(_ tree: FileTree) -> String {
        "Still listing \(tree.rootName). The terminal still works."
    }

    /// The files connection's state at `phase` in words a person reads, nil while it is being made
    /// or is up: the line's words and a ⌘-click's card alike. A sentence the workspace gave (a
    /// stop's record, a refusal) is said as given, the session's own reason never, and never
    /// blank.
    public static func state(of phase: FilesSession.Phase, workspace: String) -> String? {
        func given(_ words: String, else fallback: String) -> String {
            words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : words
        }
        return switch phase {
        case .connecting, .connected: nil
        case .reconnecting: "Reconnecting to \(workspace)'s files."
        case .unreachable: "Can't reach \(workspace)'s files."
        case let .stopped(record): given(record, else: "\(workspace) is stopped.")
        case let .gone(message): given(message, else: "\(workspace) is gone.")
        case let .refused(lines): given(lines.joined(separator: " "), else: "Sail may not open \(workspace)'s files.")
        case let .limited(message): given(message, else: "Too many files connections are open to \(workspace).")
        }
    }

    /// The line for `tree` with its connection at `phase`, at `now` in the tree's seconds; nil when
    /// nothing is to be said. `time` names an instant in those seconds as a time of day. New File's
    /// key, `newFileKey` as the shortcut registry says it, is named only while the tree holds the keys (nil otherwise), the one
    /// place New File reaches. A folder inside that this
    /// Mac's privacy keeps Sail out of is said with
    /// Open Settings, as its note row cannot offer it.
    public init?(tree: FileTree, phase: FilesSession.Phase, workspace: String, at now: Double, newFileKey: String?, time: (Double) -> String) {
        let shown = tree.rootKnown
        let state = Self.state(of: phase, workspace: workspace) ?? ""
        switch phase {
        case .stopped:
            self.init(words: state, mark: .none, action: .start, dims: true)
            return
        case .gone, .refused:
            self.init(words: state, mark: .bad, dims: true)
            return
        case .limited, .unreachable:
            self.init(words: state, mark: .bad, action: .tryAgain, dims: shown)
            return
        case .connecting, .connected, .reconnecting:
            break
        }
        if let refusal = tree.refusals[tree.root] {
            self.init(words: refusal.words, mark: .bad, action: tree.offersSettings(refusal) ? .openSettings : nil)
        } else if !shown {
            return nil
        } else if !tree.isLive(at: now) {
            let trying = phase == .connecting || { if case .reconnecting = phase { true } else { false } }()
            self.init(words: "Not live since \(time(tree.heard ?? tree.opened)).\(trying ? " Reconnecting." : "")", mark: .none, dims: true)
        } else if let unsettled = tree.unsettled {
            let name = tree.shownName(of: unsettled.path)
            self.init(words: unsettled.shownAsOf.map { "\(name) keeps changing; shown as of \(time($0))." } ?? "\(name) keeps changing.", mark: .none)
        } else if tree.folders[tree.root]?.entries.isEmpty == true {
            self.init(words: "\(tree.rootName) is empty.\(newFileKey.map { " \($0) makes a file." } ?? "")", mark: .none)
        } else if let refused = tree.refusals.filter({ tree.offersSettings($0.value) }).min(by: { $0.key.description < $1.key.description }) {
            self.init(words: refused.value.words, mark: .bad, action: .openSettings)
        } else if !tree.followsAll {
            self.init(words: "Following the \(FileTree.watchCap.formatted()) most recent folders live.", mark: .none)
        } else {
            return nil
        }
    }
}
