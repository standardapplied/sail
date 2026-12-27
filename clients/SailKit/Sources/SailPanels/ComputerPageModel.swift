import Foundation
import SailAPI
import SailChat
import SailDesign
import SailSession

/// A thread's computer as its page says it (V8 rule 16, WIRE.md 4i and 4m): one calm card of where it stands and since when, with its
/// one primary and at most one quiet act beside it; what is in it (its files, its terminals) while it runs; and, quiet at the foot,
/// Delete computer, which only a stopped computer offers. Its owner alone is offered anything: anyone else reads where it stands and
/// one line saying whose it is, and is offered nothing the server would refuse them.
///
/// Every state has its words: none yet, starting, running, stopping, stopped, failed (with the server's reason once its owner's read
/// of it says it), deleting, and deleted from this page; and where it runs, on a runner of its own. A start, stop or delete on its way
/// is said in place in its own button; one refused is said in the server's words under the card; one whose answer never came says it
/// is not known; one that came back having done nothing says why, in the server's words, quietly under the card. Built from what the store
/// holds alone, so it is drawn at once and redrawn by the stream.
public struct ComputerPageModel: Equatable, Sendable {
    /// Where the computer stands, as the page's card says it.
    public enum Stand: Equatable, Sendable {
        case none, starting, running, stopping, stopped, failed, deleting
        /// Deleted from this page while it showed: the computer is `none` now.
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

    /// The foot: Delete computer, and the quiet line under it.
    public struct Foot: Equatable, Sendable {
        public let press: Press
        public let note: String
    }

    /// A row of what is in the computer: how many of its files changed, or how many of its terminals are open.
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
    /// Why the owner's last stop or delete did nothing, in the server's words, while the computer stands as it did then.
    public let ended: String?
    /// Whose computer it is, said to anyone but its owner.
    public let whose: String?
    public let inIt: [InIt]
    public let foot: Foot?

    /// `thread` as the store holds it, the person `me`; `facts` its owner's computer facts (``SessionStore/computerFacts(of:)``);
    /// `ending` a stop or delete of it on its way and `endOutcome` where it stands; `deleted` once a delete asked from the page came
    /// back with the computer gone; `ownerName` the owner's name as the channel's members give it; `terminals` how many of its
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
        if case let .behind(_, current)? = computer.standing { newer = ComputerPageWords.newer(current) } else { newer = nil }
        whose = owner ? nil : ComputerPageWords.whose(ownerName)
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
        case .none: ThreadWords.noComputer
        case .starting: ComputerPageWords.starting
        case .running: ComputerPageWords.running
        case .stopping: ComputerPageWords.stopping
        case .stopped: ComputerPageWords.stopped
        case .failed: ThreadWords.couldNotStart
        case .deleting: ComputerPageWords.deleting
        case .deleted: ComputerPageWords.deleted
        }
    }

    private static func detail(_ stand: Stand, computer: ChannelThread.Computer, facts: ThreadComputerFacts?, now: Date) -> String? {
        switch stand {
        case .none: return ThreadWords.noComputerBody
        case .deleted: return ComputerPageWords.deletedBody
        case .starting: return ThreadWords.startingComputerBody
        case .failed:
            if case let .failed(reason?)? = facts?.state { return reason }
            return ComputerPageWords.failedBody
        case .running, .stopping, .stopped, .deleting:
            let span = computer.since.map { ComputerPageWords.span(now.timeIntervalSince($0)) }
            let runner = computer.runnerName.map(ComputerPageWords.on)
            let made = computer.templateVersion.map(ComputerPageWords.made)
            let said = [span, runner, made].compactMap(\.self).joined(separator: " · ")
            return said.isEmpty ? nil : said
        }
    }

    private static func primary(_ stand: Stand, starting: Bool) -> Press? {
        switch stand {
        case .none, .deleted:
            Press(act: .start, words: ThreadWords.startComputer, busyWords: ThreadWords.startingWord, busy: starting, enabled: !starting)
        case .stopped:
            // The card says "Stopped" over it: the computer is named already.
            Press(act: .start, words: ComputerPageWords.start, busyWords: ThreadWords.startingWord, busy: starting, enabled: !starting)
        case .failed:
            Press(act: .start, words: Said.tryAgain, busyWords: ThreadWords.startingWord, busy: starting, enabled: !starting)
        case .starting:
            // Its mark says it is starting; the button stands only where the person's own start is on its way, busy in place.
            starting ? Press(act: .start, words: ThreadWords.startComputer, busyWords: ThreadWords.startingWord, busy: true, enabled: false) : nil
        case .running, .stopping:
            Press(act: .openTerminal, words: ComputerPageWords.openTerminal, busyWords: ComputerPageWords.opening, busy: false, enabled: stand == .running)
        case .deleting:
            nil
        }
    }

    private static func secondary(_ stand: Stand) -> Press? {
        switch stand {
        case .running: Press(act: .stop, words: ComputerPageWords.stop, busyWords: ComputerPageWords.stopping, busy: false, enabled: true)
        case .stopping: Press(act: .stop, words: ComputerPageWords.stop, busyWords: ComputerPageWords.stopping, busy: true, enabled: false)
        default: nil
        }
    }

    /// Delete computer: offered while it is stopped, busy while its delete is on its way; none while it runs (the server refuses a
    /// running computer a delete, so nothing offers one) or where there is nothing to delete.
    private static func foot(_ stand: Stand) -> Foot? {
        let words = ComputerWords.delete
        switch stand {
        case .stopped:
            return Foot(press: Press(act: .delete, words: words, busyWords: ComputerPageWords.deleting, busy: false, enabled: true), note: ComputerPageWords.deleteNote)
        case .deleting:
            return Foot(press: Press(act: .delete, words: words, busyWords: ComputerPageWords.deleting, busy: true, enabled: false), note: ComputerPageWords.deleteNote)
        case .none, .starting, .running, .stopping, .failed, .deleted:
            return nil
        }
    }

    private static func inIt(computer: ChannelThread.Computer, terminals: Int?) -> [InIt] {
        var rows = [InIt(kind: .files, title: ComputerPageWords.files, count: computer.changedFiles.flatMap { $0 > 0 ? ComputerPageWords.changed($0) : nil })]
        if let terminals, terminals > 0 { rows.append(InIt(kind: .terminals, title: ComputerPageWords.terminals, count: terminals.formatted())) }
        return rows
    }

    private static func refusal(start: CommandOutcome?, ending: ComputerEnd.Verb?, outcome: CommandOutcome?) -> String? {
        switch outcome {
        case let .refused(words)?: return words
        case .unconfirmed?: return ending == .stop ? ComputerWords.notKnownStopped : ComputerWords.notKnownDeleted
        case .underWay?, .made?, nil: break
        }
        switch start {
        case let .refused(words)?: return words
        case .unconfirmed?: return ThreadWords.notKnownStartedComputer
        case .underWay?, .made?, nil: return nil
        }
    }
}

/// The delete's sheet as it stands (V8 rule 16): looking at what the computer holds, what that look found (``ComputerLoss``, the Mac's
/// lines), or why it could not look, with Look again; Delete computer on only once Sail looked, sending that look's word, and busy while
/// it is on its way.
public struct DeleteComputerModel: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        case looking
        case looked([ComputerLoss.Line])
        case failed(String)
    }

    public let stage: Stage
    /// The word of the look Delete computer sends: nil until Sail looked.
    public let confirm: String?
    public let deleting: Bool

    public init(holdings: ComputerHoldings?, failed: SailError?, deleting: Bool) {
        if let holdings {
            stage = .looked(ComputerLoss(holdings).lines)
            confirm = holdings.confirm
        } else if let failed {
            stage = .failed(ComputerWords.lookFailed(ChatWords.refusal(failed) ?? failed.description))
            confirm = nil
        } else {
            stage = .looking
            confirm = nil
        }
        self.deleting = deleting
    }

    /// Whether Delete computer may be pressed: Sail looked, and no delete is on its way.
    public var deletes: Bool {
        confirm != nil && !deleting
    }
}

/// The words of a thread's computer's page, each once.
public enum ComputerPageWords {
    public static let title = "Computer"
    public static let running = "Running", stopped = "Stopped", starting = "Starting", stopping = "Stopping", deleting = "Deleting"
    public static let deleted = "Computer deleted", deletedBody = "Start computer makes a new one from the channel’s template."
    public static let failedBody = "Try again starts it once more."
    public static let openTerminal = "Terminal", opening = "Opening", stop = "Stop", start = "Start"
    public static let inIt = "In it", files = "Files", terminals = "Terminals"
    public static let deleteNote = "Shows what would be lost before anything is deleted."
    /// The page's foot: what the computer is, and how long its files last.
    public static let belongs = "This computer belongs to this thread. Its files stay until it is deleted."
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

    /// Whose computer it is, to anyone but its owner.
    public static func whose(_ owner: String?) -> String {
        owner.map { "\($0)’s computer. Only they can start or open it." } ?? "Only this thread’s owner can start or open its computer."
    }

    /// How many of its files changed: "12 changed".
    public static func changed(_ files: Int) -> String {
        "\(files.formatted()) changed"
    }
}
