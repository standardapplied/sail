import Foundation
import SailAPI
import SailChat
import SailDesign
import SailSession

/// A thread's sandbox as its page says it (V8 rule 16, WIRE.md 4i and 4m): one calm card of where it stands and since when, with its
/// one primary and at most one quiet act beside it; what is in it (its files, its terminals) while it runs; and, quiet at the foot,
/// Delete sandbox, which only a stopped sandbox offers. Its owner alone is offered anything: anyone else reads where it stands and
/// one line saying whose it is, and is offered nothing the server would refuse them.
///
/// Every state has its words: none yet, starting, running, stopping, stopped, failed (with the server's reason once its owner's read
/// of it says it), deleting, and deleted from this page; and where it runs, on a runner of its own. A start, stop or delete on its way
/// is said in place in its own button; one refused is said in the server's words under the card; one whose answer never came says it
/// is not known; one that came back having done nothing says why, in the server's words, quietly under the card. Built from what the store
/// holds alone, so it is drawn at once and redrawn by the stream.
public struct SandboxPageModel: Equatable, Sendable {
    /// Where the sandbox stands, as the page's card says it.
    public enum Stand: Equatable, Sendable {
        case none, starting, running, stopping, stopped, failed, deleting
        /// Deleted from this page while it showed: the sandbox is `none` now.
        case deleted
    }

    public enum Act: Hashable, Sendable {
        case start, stop, openTerminal, delete
    }

    /// A button of the card: what it does, its words, and its words while what it sent is on its way.
    public struct Press: Equatable, Sendable {
        public let act: Act
        public let words: String
        public let busyWords: String
        public let busy: Bool
        public let enabled: Bool
    }

    /// The foot: Delete sandbox, and the quiet line under it.
    public struct Foot: Equatable, Sendable {
        public let press: Press
        public let note: String
    }

    /// A row of what is in the sandbox: how many of its files changed, or how many of its terminals are open.
    public struct InIt: Equatable, Sendable {
        public enum Kind: Hashable, Sendable {
            case files, terminals
        }

        public let kind: Kind
        public let title: String
        public let count: String?
    }

    public let stand: Stand
    /// The thread's owner is the person: they are offered its acts.
    public let owner: Bool
    public let title: String
    /// The line under the title: how long it has stood so, and the environment it was made from; or what its state means.
    public let detail: String?
    /// A newer environment is ready than the one it was made from.
    public let newer: String?
    public let primary: Press?
    public let secondary: Press?
    /// A start, stop or delete the server refused, in its words, or one whose answer never came.
    public let refusal: String?
    /// Why the owner's last stop or delete did nothing, in the server's words, while the sandbox stands as it did then.
    public let ended: String?
    /// Whose sandbox it is, said to anyone but its owner.
    public let whose: String?
    public let inIt: [InIt]
    public let foot: Foot?

    /// `thread` as the store holds it, the person `me`; `facts` its owner's sandbox facts (``SessionStore/computerFacts(of:)``);
    /// `ending` a stop or delete of it on its way and `endOutcome` where it stands; `deleted` once a delete asked from the page came
    /// back with the sandbox gone; `ownerName` the owner's name as the channel's members give it; `terminals` how many of its
    /// terminals the person holds open, nil where not known.
    public init(
        thread: ChannelThread, me: String?, facts: ThreadComputerFacts?, ending: ComputerEnd.Verb?, endOutcome: CommandOutcome?, deleted: Bool,
        ownerName: String?, terminals: Int?, now: Date
    ) {
        let owner = thread.owner == me
        let computer = thread.computer
        let stand = Self.stand(of: computer, ending: endOutcome == .underWay ? ending : nil, deleted: deleted)
        self.stand = stand
        self.owner = owner
        title = Self.title(stand)
        detail = Self.detail(stand, computer: computer, facts: facts, now: now)
        if case let .behind(_, current)? = computer.standing { newer = SandboxPageWords.newer(current) } else { newer = nil }
        whose = owner ? nil : SandboxPageWords.whose(ownerName)
        let starting = facts?.start == .underWay
        primary = owner ? Self.primary(stand, starting: starting) : nil
        secondary = owner ? Self.secondary(stand) : nil
        refusal = owner ? Self.refusal(start: facts?.start, ending: ending, outcome: endOutcome) : nil
        ended = owner && refusal == nil ? facts?.ended : nil
        inIt = owner && stand == .running ? Self.inIt(computer: computer, terminals: terminals) : []
        foot = owner ? Self.foot(stand) : nil
    }

    private static func stand(of computer: ChannelThread.Computer, ending: ComputerEnd.Verb?, deleted: Bool) -> Stand {
        if case .delete? = ending { return .deleting }
        switch computer.state {
        case .known(.starting): return .starting
        case .known(.running): return ending == .stop ? .stopping : .running
        case .known(.stopped): return .stopped
        case .known(.failed): return .failed
        case .known(.none), .unknown: return deleted ? .deleted : .none
        }
    }

    private static func title(_ stand: Stand) -> String {
        switch stand {
        case .none: ThreadWords.noSandbox
        case .starting: SandboxPageWords.starting
        case .running: SandboxPageWords.running
        case .stopping: SandboxPageWords.stopping
        case .stopped: SandboxPageWords.stopped
        case .failed: ThreadWords.couldNotStart
        case .deleting: SandboxPageWords.deleting
        case .deleted: SandboxPageWords.deleted
        }
    }

    private static func detail(_ stand: Stand, computer: ChannelThread.Computer, facts: ThreadComputerFacts?, now: Date) -> String? {
        switch stand {
        case .none: return ThreadWords.noSandboxBody
        case .deleted: return SandboxPageWords.deletedBody
        case .starting: return ThreadWords.startingSandboxBody
        case .failed:
            if case let .failed(reason?)? = facts?.state { return reason }
            return SandboxPageWords.failedBody
        case .running, .stopping, .stopped, .deleting:
            let span = computer.since.map { SandboxPageWords.span(now.timeIntervalSince($0)) }
            let runner = computer.runnerName.map(SandboxPageWords.on)
            let made = computer.templateVersion.map(SandboxPageWords.made)
            let said = [span, runner, made].compactMap(\.self).joined(separator: " · ")
            return said.isEmpty ? nil : said
        }
    }

    private static func primary(_ stand: Stand, starting: Bool) -> Press? {
        switch stand {
        case .none, .deleted:
            Press(act: .start, words: ThreadWords.startSandbox, busyWords: ThreadWords.startingWord, busy: starting, enabled: !starting)
        case .stopped:
            // The card says "Stopped" over it: the sandbox is named already.
            Press(act: .start, words: SandboxPageWords.start, busyWords: ThreadWords.startingWord, busy: starting, enabled: !starting)
        case .failed:
            Press(act: .start, words: Said.tryAgain, busyWords: ThreadWords.startingWord, busy: starting, enabled: !starting)
        case .starting:
            // Its mark says it is starting; the button stands only where the person's own start is on its way, busy in place.
            starting ? Press(act: .start, words: ThreadWords.startSandbox, busyWords: ThreadWords.startingWord, busy: true, enabled: false) : nil
        case .running, .stopping:
            Press(act: .openTerminal, words: SandboxPageWords.openTerminal, busyWords: SandboxPageWords.opening, busy: false, enabled: stand == .running)
        case .deleting:
            nil
        }
    }

    private static func secondary(_ stand: Stand) -> Press? {
        switch stand {
        case .running: Press(act: .stop, words: SandboxPageWords.stop, busyWords: SandboxPageWords.stopping, busy: false, enabled: true)
        case .stopping: Press(act: .stop, words: SandboxPageWords.stop, busyWords: SandboxPageWords.stopping, busy: true, enabled: false)
        default: nil
        }
    }

    /// Delete sandbox: offered while it is stopped, busy while its delete is on its way; none while it runs (the server refuses a
    /// running sandbox a delete, so nothing offers one) or where there is nothing to delete.
    private static func foot(_ stand: Stand) -> Foot? {
        let words = SandboxWords.delete
        switch stand {
        case .stopped:
            return Foot(press: Press(act: .delete, words: words, busyWords: SandboxPageWords.deleting, busy: false, enabled: true), note: SandboxPageWords.deleteNote)
        case .deleting:
            return Foot(press: Press(act: .delete, words: words, busyWords: SandboxPageWords.deleting, busy: true, enabled: false), note: SandboxPageWords.deleteNote)
        case .none, .starting, .running, .stopping, .failed, .deleted:
            return nil
        }
    }

    private static func inIt(computer: ChannelThread.Computer, terminals: Int?) -> [InIt] {
        var rows = [InIt(kind: .files, title: SandboxPageWords.files, count: computer.changedFiles.flatMap { $0 > 0 ? SandboxPageWords.changed($0) : nil })]
        if let terminals, terminals > 0 { rows.append(InIt(kind: .terminals, title: SandboxPageWords.terminals, count: terminals.formatted())) }
        return rows
    }

    private static func refusal(start: CommandOutcome?, ending: ComputerEnd.Verb?, outcome: CommandOutcome?) -> String? {
        switch outcome {
        case let .refused(words)?: return words
        case .unconfirmed?: return ending == .stop ? SandboxWords.notKnownStopped : SandboxWords.notKnownDeleted
        case .underWay?, .made?, nil: break
        }
        switch start {
        case let .refused(words)?: return words
        case .unconfirmed?: return ThreadWords.notKnownStartedSandbox
        case .underWay?, .made?, nil: return nil
        }
    }
}

/// The delete's sheet as it stands (V8 rule 16): looking at what the sandbox holds, what that look found (``SandboxLoss``, the Mac's
/// lines), or why it could not look, with Look again; Delete sandbox on only once Sail looked, sending that look's word, and busy while
/// it is on its way.
public struct DeleteSandboxModel: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case looking
        case looked([SandboxLoss.Line])
        case failed(String)
    }

    public let stage: Stage
    /// The word of the look Delete sandbox sends: nil until Sail looked.
    public let confirm: String?
    public let deleting: Bool

    public init(holdings: ComputerHoldings?, failed: SailError?, deleting: Bool) {
        if let holdings {
            stage = .looked(SandboxLoss(holdings).lines)
            confirm = holdings.confirm
        } else if let failed {
            stage = .failed(SandboxWords.lookFailed(ChatWords.refusal(failed) ?? failed.description))
            confirm = nil
        } else {
            stage = .looking
            confirm = nil
        }
        self.deleting = deleting
    }

    /// Whether Delete sandbox may be pressed: Sail looked, and no delete is on its way.
    public var deletes: Bool {
        confirm != nil && !deleting
    }
}

/// The words of a thread's sandbox's page, each once.
public enum SandboxPageWords {
    public static let title = "Sandbox"
    public static let running = "Running", stopped = "Stopped", starting = "Starting", stopping = "Stopping", deleting = "Deleting"
    public static let deleted = "Sandbox deleted", deletedBody = "Start sandbox makes a new one from the channel’s template."
    public static let failedBody = "Try again starts it once more."
    public static let openTerminal = "Terminal", opening = "Opening", stop = "Stop", start = "Start"
    public static let inIt = "In it", files = "Files", terminals = "Terminals"
    public static let deleteNote = "Shows what would be lost before anything is deleted."
    /// The page's foot: what the sandbox is, and how long its files last.
    public static let belongs = "This sandbox belongs to this thread. Its files stay until it is deleted."
    public static let cancel = "Cancel"

    /// How long it has stood so: "2 h".
    public static func span(_ seconds: Double) -> String {
        Ago.span(seconds)
    }

    /// The runner it runs on, where it is not the server's own: "on studio-mini".
    public static func on(_ runner: String) -> String {
        "on \(runner)"
    }

    /// The version of its channel's template it was made from: "environment v4".
    public static func made(_ version: String) -> String {
        "environment \(version)"
    }

    /// A newer version of its channel's template is current than the one it was made from.
    public static func newer(_ current: String) -> String {
        "A new environment is ready (\(current)). New threads start from it."
    }

    /// Whose sandbox it is, to anyone but its owner.
    public static func whose(_ owner: String?) -> String {
        owner.map { "\($0)’s sandbox. Only they can start or open it." } ?? "Only this thread’s owner can start or open its sandbox."
    }

    /// How many of its files changed: "12 changed".
    public static func changed(_ files: Int) -> String {
        "\(files.formatted()) changed"
    }
}
