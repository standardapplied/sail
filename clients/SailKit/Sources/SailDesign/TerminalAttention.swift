import SailVT

/// A terminal that wants the person (DESIGN-SYSTEM.md section 6, Terminals): why, and since when. What a program running in it
/// asked of them while they were not looking: it rang the bell, sent a notification (OSC 9, OSC 777), or said of its own work
/// (OSC 7501) that it is done, failed, or blocked until they do something. Its words are a program's, so each is made plain
/// (``TerminalAttention/plain(_:most:)``) before it is kept.
public struct TerminalAttention: Equatable, Sendable {
    /// Why it wants the person, the weakest first: a bell, a notification and its words, then what the program said of its work,
    /// each with its one line for people ("" for none): done, failed, blocked, and what it needs where it says.
    public enum Reason: Equatable, Sendable {
        case bell
        case notification(title: String, body: String)
        case done(String)
        case failed(String)
        case blocked(ProgramState.Need?, String)

        /// How strongly it asks: a stronger one stands over a weaker one.
        var rank: Int {
            switch self {
            case .bell: 0
            case .notification: 1
            case .done: 2
            case .failed: 3
            case .blocked: 4
            }
        }

        /// Whether the program said it of its own work (OSC 7501): its next report stands in its place, whatever it says.
        var isTheProgramsWord: Bool {
            switch self {
            case .done, .failed, .blocked: true
            case .bell, .notification: false
            }
        }
    }

    public let reason: Reason
    public let since: ContinuousClock.Instant

    public init(_ reason: Reason, since: ContinuousClock.Instant) {
        self.reason = reason
        self.since = since
    }

    /// The most a row says of a notification, and the most a notification says of a program's line.
    public static let rowWords = 18, noticeWords = 240

    /// What its row says at its end, never cut: what the program needs, that it finished or failed, a notification's own title
    /// (its body where it has none) at most ``rowWords`` long, and for a bare bell that it wants the person.
    public var said: String {
        switch reason {
        case .bell: AttentionWords.wantsYou
        case let .notification(title, body):
            [title, body].first { !$0.isEmpty }.map { Self.plain($0, most: Self.rowWords) } ?? AttentionWords.wantsYou
        case .done: AttentionWords.finished
        case .failed: AttentionWords.failed
        case .blocked(.question?, _): AttentionWords.askedAQuestion
        case .blocked(.permission?, _): AttentionWords.needsPermission
        case .blocked(.auth?, _): AttentionWords.needsSignIn
        case .blocked(nil, _): AttentionWords.needsYou
        }
    }

    /// What a notification of it says under the terminal's title: the program's own line where it sent one, a notification's title
    /// and body, else what its row says.
    public var message: String {
        switch reason {
        case .bell: said
        case let .notification(title, body):
            title.isEmpty || body.isEmpty ? [title, body].first { !$0.isEmpty } ?? said : "\(title): \(body)"
        case let .done(line), let .failed(line), let .blocked(_, line): line.isEmpty ? said : line
        }
    }

    /// The glyph its row leads with: `Failed`, in the danger's ink, for work that failed; `Needs you`, the one strong mark, for
    /// every other.
    public var status: Status {
        if case .failed = reason { return Status(.failed, said: AttentionWords.failed) }
        return Status(.needsYou, said: AttentionWords.needsYou)
    }

    /// The two invisible characters words need (the zero-width joiner and non-joiner: an emoji's parts, a script's joins), kept.
    static let joiners: Set<Unicode.Scalar> = ["\u{200C}", "\u{200D}"]

    /// `text`, a program's, as it may be shown outside its terminal: on one line, with no control or invisible formatting
    /// character but the two joiners (a direction override would let it reorder the words beside it), its spaces single, at most `most` characters,
    /// the last an ellipsis where it was cut.
    public static func plain(_ text: String, most: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .format where Self.joiners.contains(scalar): scalars.append(scalar)
            case .format, .surrogate, .privateUse, .unassigned: continue
            case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator: scalars.append(" ")
            default: scalars.append(scalar)
            }
        }
        let words = String(scalars).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return words.count > most ? words.prefix(max(most - 1, 0)) + "…" : words
    }
}

/// What a terminal that wants the person says, each once (DESIGN-SYSTEM.md section 7).
public enum AttentionWords {
    public static let wantsYou = "Wants you", needsYou = "Needs you", finished = "Finished", failed = "Failed"
    public static let askedAQuestion = "Asked a question", needsPermission = "Needs permission", needsSignIn = "Needs sign-in"

    /// How many terminals want the person, as the rail's Terminals says it to VoiceOver.
    public static func want(_ count: Int) -> String {
        count == 1 ? "1 wants you" : "\(count) want you"
    }
}

/// Which terminals want the person, by the name each is listed under, and the one place that decides it. A terminal the person is
/// looking at (shown, in the key window of the app in front) raises nothing. Any other keeps the newest thing its program asked
/// until it is next shown to them (``shown(_:)``): a stronger reason stands over a weaker one (blocked, failed, done, a
/// notification, a bell), an equal one takes its place and its time, a weaker one is not heard; but what the program says of its
/// own work is one record, so its next report stands over its last whatever each says, and a report that it works again or
/// cleared its record takes back what it said, one that it rests only that it was blocked (never a bell or a notification, which
/// only being shown answers). Nothing is kept
/// between launches.
public struct TerminalAttentions: Equatable, Sendable {
    /// What hearing something changed.
    public enum Change: Equatable, Sendable {
        case none
        /// The terminal wants the person, newly or for a new reason: `sounds` unless it last asked within ``quiet`` (a bell and
        /// the notification after it sound once); `notifies` where that, or its reason, is new.
        case raised(TerminalAttention, sounds: Bool, notifies: Bool)
        /// The terminal wants the person no longer.
        case cleared
    }

    /// How long after a terminal asked it asks again without a sound.
    public static let quiet = Duration.seconds(2)

    public private(set) var wanting: [String: TerminalAttention] = [:]
    /// When each terminal last asked since it was last shown, kept past a take-back: a program that asks, works and asks again
    /// within ``quiet`` sounds once.
    private var asked: [String: ContinuousClock.Instant] = [:]

    public init() {}

    /// How many terminals want the person.
    public var count: Int {
        wanting.count
    }

    /// Why `terminal` wants the person, nil while it does not.
    public subscript(terminal: String) -> TerminalAttention? {
        wanting[terminal]
    }

    /// The program in `terminal` asked `event` of the terminal at `now`, the person looking at it (`watched`) or not.
    public mutating func heard(_ event: ScreenEvent, of terminal: String, watched: Bool, at now: ContinuousClock.Instant) -> Change {
        let held = wanting[terminal]
        guard let reason = Self.reason(of: event) else {
            guard let held, Self.takesBack(held.reason, event) else { return .none }
            wanting[terminal] = nil
            return .cleared
        }
        guard !watched else { return .none }
        if let held, reason.rank < held.reason.rank, !(reason.isTheProgramsWord && held.reason.isTheProgramsWord) { return .none }
        let quiet = asked[terminal].map { now - $0 < Self.quiet } ?? false
        let raised = TerminalAttention(reason, since: now)
        wanting[terminal] = raised
        asked[terminal] = now
        return .raised(raised, sounds: !quiet, notifies: !quiet || held?.reason != reason)
    }

    /// `terminal` is shown to the person: it wants them no longer. Whether it did.
    @discardableResult
    public mutating func shown(_ terminal: String) -> Bool {
        asked[terminal] = nil
        return wanting.removeValue(forKey: terminal) != nil
    }

    /// Why `event` has a terminal want the person, its words made plain; nil for one that asks nothing of them.
    static func reason(of event: ScreenEvent) -> TerminalAttention.Reason? {
        let line = { (text: String) in TerminalAttention.plain(text, most: TerminalAttention.noticeWords) }
        return switch event {
        case .bell: .bell
        case let .notification(title, body): .notification(title: line(title), body: line(body))
        case let .status(.done, message): .done(line(message))
        case let .status(.error, message): .failed(line(message))
        case let .status(.blocked(need), message): .blocked(need, line(message))
        default: nil
        }
    }

    /// Whether `event` takes back `said`, what the program said of its work: saying it works again or clearing its record takes
    /// back anything it said; saying it rests takes back only that it was blocked, since a program that finished or failed and
    /// then rests at its prompt has still finished or failed, and the person has not seen it.
    static func takesBack(_ said: TerminalAttention.Reason, _ event: ScreenEvent) -> Bool {
        guard said.isTheProgramsWord else { return false }
        switch event {
        case .status(.working, _), .status(.clear, _): return true
        case .status(.idle, _): if case .blocked = said { return true } else { return false }
        default: return false
        }
    }
}
