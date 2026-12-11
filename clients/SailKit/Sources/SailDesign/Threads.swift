import Foundation
import SailAPI

/// The words a thread's screens say, each once.
public enum ThreadWords {
    /// A restricted thread's lock, on hover.
    public static let restricted = "Only its participants can read this thread"
    /// Where the person's unread messages begin.
    public static let new = "New"

    /// An agent's folded work (`message.steps`): how long it worked, in the units an age is said in
    /// (``Ago/span(_:)``), and how many steps it took, "Worked for 6 min, 14 steps".
    public static func worked(steps: Int, seconds: Double) -> String {
        "Worked for \(Ago.span(seconds)), \(steps) \(steps == 1 ? "step" : "steps")"
    }

    /// What a thread's composer says before the person writes.
    public static let reply = "Reply", firstMessage = "Write the first message"
    /// Over the composer of a thread whose agent the person may not direct: why it offers no Queue and no Stop, and that the
    /// server hands the agent nothing they write.
    public static let commentsOnly = "Only this thread’s owner directs its agent. Your reply is a comment, and the agent does not see it."

    /// A new thread's title field, which it may go without.
    public static let title = "Title (optional)"
    /// The thread pane when its thread is gone: removed, or no longer the person's to read.
    public static let gone = "This thread is gone"
    /// The thread pane when its read failed.
    public static let unread = "Sail can’t read this thread"
    /// A thread's Terminal and Files before it has a computer.
    public static let noComputer = "No computer yet", noComputerBody = "Terminal and Files come with the thread’s computer."
    /// A thread's Files while they open in Sessions alone.
    public static let filesInSessions = "Files are in Sessions", openInSessions = "Open in Sessions"
    public static let filesInSessionsBody = "Open this thread’s computer in Sessions: its Files are on the bar there."
    /// A new thread's row in its channel's list while the server has not answered, or did not take it.
    public static let starting = "Starting", notStarted = "Not started"
    /// What such a row offers: to ask again for one that may be started, to let go of one that was not.
    public static let askAgain = "Ask Again", discard = "Discard"
    /// A post, under its card, and a new thread, over its composer, whose outcome is not known: the server may have it.
    public static let notKnownSent = "Not known whether it was sent.", notKnownStarted = "Not known whether it was started. Send asks again; Sail keeps asking if you leave."

    /// How an agent's ask was answered, said on its card and as the answer's own line: who answered
    /// and what they decided, in the words the chat's card says it with ("Ada allowed it.", "Ada
    /// approved the plan.", "Ada answered: eu-west-1."), a denial's words after it.
    public static func answered(by name: String, _ decision: Open<ChatDecision>, plan: Bool, message: String? = nil, answers: JSONValue? = nil) -> String {
        let said = message.map { ": \($0)" } ?? ""
        switch decision {
        case .known(.allow): return plan ? "\(name) approved the plan." : "\(name) allowed it."
        case .known(.allowAlways): return "\(name) always allowed it."
        case .known(.deny): return (plan ? "\(name) kept it planning" : "\(name) did not allow it") + said + "."
        default:
            let given = Self.given(answers)
            return given.isEmpty ? "\(name) answered." : "\(name) answered: \(given)."
        }
    }

    /// A question's answers as the server keeps them (`{ question: { chosen: [label] } | { own } }`):
    /// each question's choices or own words, the questions in their order by name.
    private static func given(_ answers: JSONValue?) -> String {
        guard case let .object(questions)? = answers else { return "" }
        return questions.keys.sorted().compactMap { key -> String? in
            guard case let .object(answer)? = questions[key] else { return nil }
            if case let .string(own)? = answer["own"] { return own }
            guard case let .array(chosen)? = answer["chosen"] else { return nil }
            return chosen.compactMap { if case let .string(label) = $0 { label } else { nil } }.joined(separator: ", ")
        }.joined(separator: " · ")
    }
}

/// A part of a thread its header switches between (MODEL, threads rule 5).
public enum ThreadPart: CaseIterable, Equatable, Sendable {
    case conversation, terminal, files

    public var said: String {
        switch self {
        case .conversation: "Conversation"
        case .terminal: "Terminal"
        case .files: "Files"
        }
    }

    /// The parts a thread offers the person: its owner all three, everyone else its conversation.
    public static func offered(owner: Bool) -> [ThreadPart] {
        owner ? allCases : [.conversation]
    }
}

/// What a thread's header says: its title, that only its participants read it, and the parts the
/// person may switch between.
public struct ThreadHeaderFacts: Equatable, Sendable {
    public let title: String
    /// `thread.visibility` is `restricted`.
    public let restricted: Bool
    public let parts: [ThreadPart]

    public init(title: String, restricted: Bool = false, parts: [ThreadPart] = [.conversation]) {
        self.title = title
        self.restricted = restricted
        self.parts = parts
    }

    /// It offers a switch: only where there is more than one part.
    public var switches: Bool {
        parts.count > 1
    }
}

/// A thread's header bar's measures: a channel's header's bar, edges and title; the lock a mark
/// before its label is, after the title; the state in the small style; the switch a small control
/// a group's gap after the state; the title never under the least a channel's name keeps.
public enum ThreadHeaderMeasure {
    public static let height = ChannelHeaderMeasure.height
    public static let leading = ChannelHeaderMeasure.leading, trailing = ChannelHeaderMeasure.trailing
    public static let title = ChannelHeaderMeasure.title, state = TextStyle<TextFace.Sans>.small
    public static let lock = ButtonSize.mark, lockGap = ButtonSize.markGap
    public static let parts = ButtonSize.small.height, gap = Look.Space.m
    public static let titleLeast = ChannelHeaderMeasure.nameLeast
}

/// One row of a thread's conversation as its row draws it.
public enum MessageFacts: Equatable, Sendable {
    /// Someone else's message, `at` the time it came: a person's words as typed, an agent's in
    /// Markdown; under its author's name unless it follows one of theirs (`grouped`).
    case said(by: Author, at: String, text: String, grouped: Bool)
    /// The person's own message, on the trailing side in its card, as its sending stands.
    case mine(text: String, sending: Sending)
    /// An agent's words as it says them, its working mark in the time's place.
    case speaking(by: String, text: String, grouped: Bool)
    /// An agent's folded work: one line, and its steps under it while it is open.
    case steps(Steps)
    /// A quiet line in words: a note of Sail's or the harness's, or an answer ("Ada allowed it").
    case line(String)
    /// Where the person's unread messages begin.
    case new

    /// Who wrote a message: a person, or an agent ("Claude, for Ada").
    public struct Author: Equatable, Sendable {
        public let name: String
        public let agent: Bool

        public init(_ name: String, agent: Bool = false) {
            self.name = name
            self.agent = agent
        }
    }

    /// Where the person's own message stands: on its way, the server's, not known to be either (the server may have it), or
    /// refused with its reason.
    public enum Sending: Equatable, Sendable {
        case pending, sent, unconfirmed
        case failed(String)

        /// What is said under it, with Try Again, while the server did not answer that it has it: that it is not known, or why
        /// it was refused.
        public var why: String? {
            switch self {
            case .pending, .sent: nil
            case .unconfirmed: ThreadWords.notKnownSent
            case let .failed(why): why
            }
        }

        /// Drawn in the pending strength: until the server has it.
        public var dimmed: Bool {
            self != .sent
        }
    }

    /// An agent's folded work (`message.steps`): how many steps, how long it worked in seconds,
    /// and, once read, its steps' lines.
    public struct Steps: Equatable, Sendable {
        public let count: Int
        public let worked: Double
        public let open: Bool
        public let lines: [Step]

        public init(count: Int, worked: Double, open: Bool = false, lines: [Step] = []) {
            self.count = count
            self.worked = worked
            self.open = open
            self.lines = lines
        }

        public var said: String {
            ThreadWords.worked(steps: count, seconds: worked)
        }
    }

    /// One step as its line says it: its words, what it acted on, and how it went.
    public struct Step: Equatable, Sendable {
        public let words: String
        public let target: String
        public let meta: String
        public let failed: Bool

        public init(_ words: String, target: String = "", meta: String = "", failed: Bool = false) {
            self.words = words
            self.target = target
            self.meta = meta
            self.failed = failed
        }
    }

    /// It follows a message of the same author's, and stands nearer it.
    public var grouped: Bool {
        switch self {
        case let .said(_, _, _, grouped), let .speaking(_, _, grouped): grouped
        case .mine, .steps, .line, .new: false
        }
    }
}

/// A conversation row's measures: its author's name strong, the time in the micro style a row's
/// gap after it; its words a cluster's gap under that line; a quiet line in the small style; under
/// the person's refused message, a cluster's gap down, its reason in the small style and Try Again
/// small, a group's gap apart; the unread boundary's word in the eyebrow style a group's gap after
/// its hairline.
public enum MessageRowMeasure {
    public static let author = TextStyle<TextFace.Sans>.labelStrong, time = TextStyle<TextFace.Sans>.micro, words = TextStyle<TextFace.Sans>.body
    public static let timeGap = RowStyle.gap, under = Look.Space.xs
    public static let line = TextStyle<TextFace.Sans>.small
    public static let failedGap = Look.Space.xs, againGap = Look.Space.s, again = ButtonSize.small
    public static let newGap = Look.Space.s

    /// How far a row stands under the one before it: a block's gap within one author's run, a
    /// row's gap otherwise.
    public static func above(_ facts: MessageFacts) -> Double {
        facts.grouped ? ConversationMeasure.blockGap : ConversationMeasure.gap
    }
}
